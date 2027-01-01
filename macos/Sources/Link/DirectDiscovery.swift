import Foundation

struct DiscoveredLinkHost: Equatable, Sendable {
    let name: String
    let hosts: [String]
    let port: Int
    let os: String
    let serviceType: String
    let advertisedURL: String?
    let mac: String?
    let broadcast: String?
    let clientID: String?
    let addressPorts: [String: Int]

    var host: String { hosts.first ?? "" }
    var displayURL: String {
        advertisedURL ?? "http://\(host):\(port)/"
    }

    func port(forAddress address: String) -> Int {
        addressPorts[address] ?? port
    }
}

/// Synchronous Bonjour browse/resolve used by the `lk ls` and `lk cc` commands.
/// Both the new `_link._tcp` type and the pre-rename `_tailremote._tcp` type are queried
/// so existing installations remain discoverable during migration.
final class DirectHostBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate, @unchecked Sendable {
    private let newServiceType = "_link._tcp."
    private let legacyServiceType = "_tailremote._tcp."
    private let browserDomain = "local."
    private var browsers: [NetServiceBrowser] = []
    private var resolving: [NetService] = []
    private var finishedTypes: Set<String> = []
    private var results: [DiscoveredLinkHost] = []
    private var labels: [ObjectIdentifier: String] = [:]
    private var timeout: TimeInterval = 2.5

    static func discover(timeout: TimeInterval = 2.5) -> [DiscoveredLinkHost] {
        let browser = DirectHostBrowser()
        browser.timeout = max(0.2, timeout)
        let raw = DirectRawMdnsBrowser(timeout: browser.timeout)
        raw.start()
        let bonjour = browser.run()
        let rawResults = raw.finish()
        return Self.deduplicatedSorted(bonjour + rawResults)
    }

    private func run() -> [DiscoveredLinkHost] {
        let types = [newServiceType, legacyServiceType]
        for type in types {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browsers.append(browser)
            browser.searchForServices(ofType: type, inDomain: browserDomain)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let allSearchesDone = finishedTypes.count == types.count && resolving.isEmpty
            if allSearchesDone && !results.isEmpty { break }
            let slice = min(deadline, Date().addingTimeInterval(0.05))
            RunLoop.current.run(mode: .default, before: slice)
        }
        for browser in browsers { browser.stop() }
        for service in resolving { service.stop() }
        return Self.deduplicatedSorted(results)
    }

    private static func deduplicatedSorted(_ results: [DiscoveredLinkHost]) -> [DiscoveredLinkHost] {
        var unique: [String: DiscoveredLinkHost] = [:]
        for item in results {
            let key = "\(item.name.lowercased())|\(item.host.lowercased())|\(item.port)"
            if unique[key] == nil { unique[key] = item }
        }
        return unique.values.sorted {
            if $0.name.localizedCaseInsensitiveCompare($1.name) != .orderedSame {
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            return "\($0.host):\($0.port)" < "\($1.host):\($1.port)"
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let type = service.type.hasSuffix(".") ? service.type : service.type + "."
        labels[ObjectIdentifier(service)] = type
        resolving.append(service)
        service.delegate = self
        service.resolve(withTimeout: max(0.3, timeout))
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        // A failed type must not hold discovery open for the whole timeout.
        if let idx = browsers.firstIndex(where: { $0 === browser }) {
            let type = idx == 0 ? newServiceType : legacyServiceType
            finishedTypes.insert(type)
        }
    }

    func netServiceBrowserDidStopSearch(_ browser: NetServiceBrowser) {
        if let idx = browsers.firstIndex(where: { $0 === browser }) {
            finishedTypes.insert(idx == 0 ? newServiceType : legacyServiceType)
        }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        let rawTXT = sender.txtRecordData().flatMap { NetService.dictionary(fromTXTRecord: $0) } ?? [:]
        let txt = rawTXT.mapValues { String(decoding: $0, as: UTF8.self) }
        let serviceType = labels[ObjectIdentifier(sender)] ?? sender.type
        var candidates: [String] = []
        let txtHost = (txt["host"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !txtHost.isEmpty { candidates.append(txtHost) }
        if let advertised = txt["addresses"] {
            for value in advertised.split(separator: ",") {
                let address = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if WakeOnLAN.parseIPv4(address) != nil, !candidates.contains(address) { candidates.append(address) }
            }
        }
        for address in resolvedAddresses(sender.addresses ?? []) where !candidates.contains(address) {
            candidates.append(address)
        }
        if candidates.isEmpty, let hostName = sender.hostName, !hostName.isEmpty {
            candidates.append(hostName.trimmingCharacters(in: CharacterSet(charactersIn: ".")))
        }
        let port = sender.port > 0 ? sender.port : Int(txt["port"] ?? "") ?? Int(DirectNetworkConfig.defaultPort)
        guard !candidates.isEmpty, port > 0 else { removeResolving(sender); return }
        let name = (txt["name"] ?? sender.name).trimmingCharacters(in: .whitespacesAndNewlines)
        let advertised = txt["url"].flatMap { $0.isEmpty ? nil : $0 }
        var addressPorts: [String: Int] = [:]
        if let rawPorts = txt["ports"] {
            for entry in rawPorts.split(separator: ",") {
                let parts = entry.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, WakeOnLAN.parseIPv4(String(parts[0])) != nil,
                      let value = Int(parts[1]), (1024...65535).contains(value) else { continue }
                addressPorts[String(parts[0])] = value
            }
        }
        let result = DiscoveredLinkHost(
            name: name.isEmpty ? candidates[0] : name,
            hosts: candidates,
            port: port,
            os: txt["os"] ?? "",
            serviceType: serviceType,
            advertisedURL: advertised,
            mac: txt["mac"].flatMap { WakeOnLAN.normalizeMAC($0) },
            broadcast: txt["broadcast"].flatMap { WakeOnLAN.isValidBroadcastIPv4($0) ? $0 : nil },
            clientID: ClientIdentity.normalize(txt["id"]),
            addressPorts: addressPorts
        )
        if !results.contains(result) { results.append(result) }
        removeResolving(sender)
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        removeResolving(sender)
    }

    private func removeResolving(_ service: NetService) {
        resolving.removeAll { $0 === service }
        labels.removeValue(forKey: ObjectIdentifier(service))
    }

    private func resolvedAddresses(_ addresses: [Data]) -> [String] {
        var out: [String] = []
        for data in addresses {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = data.withUnsafeBytes { raw -> Int32 in
                guard let base = raw.bindMemory(to: sockaddr.self).baseAddress else { return EINVAL }
                return getnameinfo(base, socklen_t(data.count), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            }
            guard result == 0 else { continue }
            let value = String(cString: host)
            if !value.isEmpty, !out.contains(value) { out.append(value) }
        }
        return out
    }
}

struct WakeClientRecord: Codable, Equatable {
    let clientID: String?
    let name: String
    let host: String
    let port: Int
    let mac: String
    let broadcast: String
}

/// Remembers wake-capable Link clients discovered while they were online.
enum WakeClientCache {
    private static var fileURL: URL {
        SettingsStore.defaultURL.deletingLastPathComponent().appendingPathComponent("clients.json")
    }

    static func load() -> [WakeClientRecord] {
        guard let data = try? Data(contentsOf: fileURL),
              let records = try? JSONDecoder().decode([WakeClientRecord].self, from: data) else { return [] }
        return records
    }

    static func save(_ records: [WakeClientRecord]) {
        let url = fileURL
        let directory = url.deletingLastPathComponent()
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil,
              let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func remember(_ hosts: [DiscoveredLinkHost]) {
        let fresh = hosts.compactMap { item -> WakeClientRecord? in
            guard let mac = item.mac else { return nil }
            return WakeClientRecord(
                clientID: item.clientID,
                name: item.name,
                host: item.host,
                port: item.port,
                mac: mac,
                broadcast: item.broadcast ?? "255.255.255.255"
            )
        }
        guard !fresh.isEmpty else { return }
        var records = load()
        for item in fresh {
            records.removeAll {
                (item.clientID != nil && $0.clientID?.caseInsensitiveCompare(item.clientID!) == .orderedSame)
                    || $0.name.caseInsensitiveCompare(item.name) == .orderedSame
                    || $0.mac.caseInsensitiveCompare(item.mac) == .orderedSame
            }
            records.append(item)
        }
        save(records.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }

    static func find(_ query: String) -> WakeClientRecord? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return load().first {
            ($0.clientID?.caseInsensitiveCompare(needle) == .orderedSame)
                || $0.name.caseInsensitiveCompare(needle) == .orderedSame
                || $0.host.caseInsensitiveCompare(needle) == .orderedSame
                || $0.mac.caseInsensitiveCompare(needle) == .orderedSame
        }
    }
}
