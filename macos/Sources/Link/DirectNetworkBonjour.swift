import Foundation

final class DirectNetworkAdvertiser: NSObject, NetServiceDelegate, @unchecked Sendable {
    static let serviceType = "_link._tcp."
    static let serviceDomain = "local."

    private struct AdvertisedConfig: Equatable {
        let name: String
        let host: String?
        let port: UInt16
        let scheme: String
        let url: String?
        let mac: String?
        let broadcast: String?
        let clientID: String?
        let addresses: [String]
        let portMap: [String: Int]
    }

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var service: NetService?
    private var published = false
    private var activeConfig: AdvertisedConfig?

    deinit {
        stop()
    }

    static func buildTXTRecord(
        name: String,
        host: String?,
        port: UInt16,
        scheme: String = "http",
        url: String? = nil,
        mac: String? = nil,
        broadcast: String? = nil,
        clientID: String? = nil,
        addresses: [String] = [],
        portMap: [String: Int] = [:]
    ) -> [String: Data] {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = trimmedName.isEmpty ? "Mac" : trimmedName
        let trimmedURL = url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedHost = host?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedScheme = scheme.trimmingCharacters(in: .whitespacesAndNewlines)

        var txt: [String: Data] = [
            "name": Data(displayName.utf8),
            "os": Data("macOS".utf8),
        ]
        if !trimmedURL.isEmpty {
            txt["url"] = Data(trimmedURL.utf8)
        }
        let includeDirect = trimmedURL.isEmpty || (!trimmedHost.isEmpty && !trimmedScheme.isEmpty)
        if includeDirect {
            let resolvedScheme = trimmedScheme.isEmpty ? "http" : trimmedScheme
            txt["port"] = Data(String(port).utf8)
            txt["scheme"] = Data(resolvedScheme.utf8)
            if !trimmedHost.isEmpty {
                txt["host"] = Data(trimmedHost.utf8)
            }
        }
        if let mac {
            let trimmed = mac.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { txt["mac"] = Data(trimmed.utf8) }
        }
        if let broadcast {
            let trimmed = broadcast.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { txt["broadcast"] = Data(trimmed.utf8) }
        }
        if let clientID, let normalized = ClientIdentity.normalize(clientID) {
            txt["id"] = Data(normalized.utf8)
        }
        let validAddresses = addresses.filter { WakeOnLAN.parseIPv4($0) != nil }
        let uniqueAddresses = validAddresses.reduce(into: [String]()) { result, value in
            if !result.contains(value) { result.append(value) }
        }
        if !uniqueAddresses.isEmpty {
            txt["addresses"] = Data(uniqueAddresses.joined(separator: ",").utf8)
        }
        if !portMap.isEmpty {
            let encoded = portMap.keys.sorted().compactMap { address -> String? in
                guard uniqueAddresses.contains(address), let port = portMap[address], (1024...65535).contains(port) else { return nil }
                return "\(address):\(port)"
            }.joined(separator: ",")
            if !encoded.isEmpty { txt["ports"] = Data(encoded.utf8) }
        }
        return txt
    }

    func sync(directPort: UInt16?, disabledInterfaces: [String] = [], interfacePorts: [String: UInt16] = [:]) {
        if let directPort, directPort > 0 {
            let wakeInterface = WakeOnLAN.activeLANInterfaces().first
            let enabled = DirectNetwork.interfaces().filter { !disabledInterfaces.contains($0.name) }
            guard !enabled.isEmpty else {
                stop()
                return
            }
            let addresses = enabled.map(\.address)
            let ports = Dictionary(uniqueKeysWithValues: enabled.map { iface in
                (iface.address, Int(interfacePorts[iface.name] ?? directPort))
            })
            start(
                host: enabled.first?.address,
                port: directPort,
                mac: wakeInterface?.mac,
                broadcast: wakeInterface?.broadcast,
                clientID: SettingsStore.loadClientID(),
                addresses: addresses,
                portMap: ports
            )
            return
        }
        stop()
    }

    func start(
        name: String? = nil,
        host: String? = nil,
        port: UInt16,
        scheme: String = "http",
        url: String? = nil,
        mac: String? = nil,
        broadcast: String? = nil,
        clientID: String? = nil,
        addresses: [String] = [],
        portMap: [String: Int] = [:]
    ) {
        guard port > 0 else {
            stop()
            return
        }

        let resolvedName = (name ?? Host.current().localizedName ?? "Mac")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = resolvedName.isEmpty ? "Mac" : resolvedName
        let trimmedURL = url?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedURL = (trimmedURL?.isEmpty == false) ? trimmedURL : nil
        let resolvedHost = resolvedURL == nil ? (host ?? DirectNetwork.interfaces().first?.address) : nil
        var seenAddresses: [String] = []
        for value in (resolvedURL == nil ? addresses : []) where WakeOnLAN.parseIPv4(value) != nil && !seenAddresses.contains(value) {
            seenAddresses.append(value)
        }
        let nextConfig = AdvertisedConfig(
            name: displayName,
            host: resolvedHost,
            port: port,
            scheme: scheme,
            url: resolvedURL,
            mac: resolvedURL == nil ? mac : nil,
            broadcast: resolvedURL == nil ? broadcast : nil,
            clientID: resolvedURL == nil ? ClientIdentity.normalize(clientID) : nil,
            addresses: seenAddresses,
            portMap: portMap.filter { seenAddresses.contains($0.key) }
        )

        lock.lock()
        if published && activeConfig == nextConfig {
            lock.unlock()
            return
        }
        lock.unlock()

        stop()

        let txtData = NetService.data(
            fromTXTRecord: Self.buildTXTRecord(
                name: displayName,
                host: resolvedHost,
                port: port,
                scheme: scheme,
                url: resolvedURL,
                mac: resolvedURL == nil ? mac : nil,
                broadcast: resolvedURL == nil ? broadcast : nil,
                clientID: resolvedURL == nil ? ClientIdentity.normalize(clientID) : nil,
                addresses: seenAddresses,
                portMap: portMap.filter { seenAddresses.contains($0.key) }
            )
        )

        lock.lock()
        generation &+= 1
        let workerGeneration = generation
        lock.unlock()

        let ready = DispatchSemaphore(value: 0)
        let worker = Thread { [weak self] in
            guard let self else {
                ready.signal()
                return
            }
            let rl = RunLoop.current
            let cfRL = rl.getCFRunLoop()
            let svc = NetService(
                domain: Self.serviceDomain,
                type: Self.serviceType,
                name: displayName,
                port: Int32(port)
            )

            self.lock.lock()
            guard self.generation == workerGeneration else {
                self.lock.unlock()
                ready.signal()
                return
            }
            self.runLoop = cfRL
            self.service = svc
            self.published = true
            self.activeConfig = nextConfig
            self.lock.unlock()

            svc.delegate = self
            svc.setTXTRecord(txtData)
            svc.schedule(in: rl, forMode: .common)
            svc.publish()
            ready.signal()

            CFRunLoopRun()

            svc.delegate = nil
            svc.stop()
            svc.remove(from: rl, forMode: .common)

            self.lock.lock()
            if self.generation == workerGeneration {
                self.thread = nil
                self.service = nil
                self.runLoop = nil
                self.published = false
                self.activeConfig = nil
            }
            self.lock.unlock()
        }
        worker.name = "Link.DirectBonjour"

        lock.lock()
        let shouldStart = (generation == workerGeneration)
        if shouldStart {
            thread = worker
        }
        lock.unlock()

        guard shouldStart else { return }
        worker.start()
        _ = ready.wait(timeout: .now() + .seconds(2))
    }

    func stop() {
        lock.lock()
        generation &+= 1
        let activeThread = thread
        let activeRunLoop = runLoop
        let activeService = service
        thread = nil
        runLoop = nil
        service = nil
        published = false
        activeConfig = nil
        lock.unlock()

        if let activeRunLoop {
            let done = DispatchSemaphore(value: 0)
            CFRunLoopPerformBlock(activeRunLoop, CFRunLoopMode.commonModes.rawValue) {
                if let activeService {
                    activeService.delegate = nil
                    activeService.stop()
                    activeService.remove(from: .current, forMode: .common)
                }
                CFRunLoopStop(activeRunLoop)
                done.signal()
            }
            CFRunLoopWakeUp(activeRunLoop)
            if Thread.current != activeThread {
                _ = done.wait(timeout: .now() + .seconds(2))
            }
        }
    }

    var isAdvertising: Bool {
        lock.lock()
        defer { lock.unlock() }
        return published
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        NSLog("Link Bonjour: failed to publish %@", errorDict.description)
    }
}
