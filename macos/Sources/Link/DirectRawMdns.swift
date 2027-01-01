import Darwin
import Foundation

/// Raw multicast DNS fallback for point-to-point Direct interfaces.
///
/// macOS mDNSResponder does not browse service discovery on interfaces such as
/// EasyTier's utun, even when the tunnel forwards IPv4 multicast. Send the
/// existing Link service queries ourselves from that interface and read the
/// unicast QU responses, then feed them into the same DiscoveredLinkHost model
/// as the Bonjour path.
final class DirectRawMdnsBrowser: @unchecked Sendable {
    private let timeout: TimeInterval
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var stored: [DiscoveredLinkHost] = []

    init(timeout: TimeInterval) {
        self.timeout = max(0.2, timeout)
    }

    func start() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let results = self.run()
            self.lock.lock()
            self.stored = results
            self.lock.unlock()
            self.done.signal()
        }
    }

    func finish() -> [DiscoveredLinkHost] {
        let wait = done.wait(timeout: .now() + timeout + 0.5)
        lock.lock()
        defer { lock.unlock() }
        return wait == .success ? stored : []
    }

    private func run() -> [DiscoveredLinkHost] {
        let interfaces = Self.directPointToPointInterfaces()
        guard !interfaces.isEmpty, let fd = Self.openSocket() else { return [] }
        defer { Darwin.close(fd) }

        let queries = [
            Self.query(labels: ["_link", "_tcp", "local"]),
            Self.query(labels: ["_tailremote", "_tcp", "local"]),
        ]
        let sendTimes: [TimeInterval] = [0, 0.35, 0.85]
        let start = Date()
        let deadline = start.addingTimeInterval(timeout)
        let collector = RawMdnsCollector()
        var nextSend = 0

        while true {
            let now = Date()
            if nextSend < sendTimes.count, now.timeIntervalSince(start) >= sendTimes[nextSend] {
                Self.send(queries: queries, fd: fd, interfaces: interfaces)
                nextSend += 1
                continue
            }
            Self.drain(fd: fd, collector: collector)
            let afterDrain = Date()
            if afterDrain >= deadline { break }
            let untilDeadline = deadline.timeIntervalSince(afterDrain)
            let untilSend: TimeInterval = nextSend < sendTimes.count
                ? max(0.001, sendTimes[nextSend] - afterDrain.timeIntervalSince(start))
                : untilDeadline
            let wait = max(0.001, min(0.2, min(untilDeadline, untilSend)))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            _ = Darwin.poll(&pfd, 1, Int32(max(1, wait * 1000)))
        }
        Self.drain(fd: fd, collector: collector)
        return collector.buildHosts()
    }

    private static func directPointToPointInterfaces() -> [String] {
        let direct = Set(DirectNetwork.interfaces().map(\.address))
        guard !direct.isEmpty else { return [] }
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(first) }
        var result: [String] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let flags = Int32(current.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0,
                  (flags & IFF_RUNNING) != 0,
                  (flags & IFF_POINTOPOINT) != 0,
                  (flags & IFF_MULTICAST) != 0,
                  let addr = current.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                              &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            guard direct.contains(ip), !result.contains(ip) else { continue }
            result.append(ip)
        }
        return result
    }

    private static func openSocket() -> Int32? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }
        let currentFlags = fcntl(fd, F_GETFL, 0)
        if currentFlags >= 0 { _ = fcntl(fd, F_SETFL, currentFlags | O_NONBLOCK) }
        var local = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
                                sin_family: sa_family_t(AF_INET), sin_port: 0,
                                sin_addr: in_addr(), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        let bound = withUnsafePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            return nil
        }
        var ttl: UInt8 = 255
        _ = setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size))
        return fd
    }

    private static func query(labels: [String]) -> [UInt8] {
        var packet: [UInt8] = [0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in labels {
            let bytes = Array(label.utf8)
            guard bytes.count <= 63 else { return [] }
            packet.append(UInt8(bytes.count))
            packet.append(contentsOf: bytes)
        }
        packet.append(0)
        packet.append(contentsOf: [0, 12, 0x80, 0x01]) // PTR, QU + IN
        return packet
    }

    private static func send(queries: [[UInt8]], fd: Int32, interfaces: [String]) {
        var destination = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
                                      sin_family: sa_family_t(AF_INET), sin_port: UInt16(5353).bigEndian,
                                      sin_addr: in_addr(), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        guard inet_pton(AF_INET, "224.0.0.251", &destination.sin_addr) == 1 else { return }
        for ip in interfaces {
            var iface = in_addr()
            guard inet_pton(AF_INET, ip, &iface) == 1 else { continue }
            guard setsockopt(fd, IPPROTO_IP, IP_MULTICAST_IF, &iface,
                             socklen_t(MemoryLayout<in_addr>.size)) == 0 else { continue }
            for packet in queries where !packet.isEmpty {
                packet.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    _ = withUnsafePointer(to: &destination) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            Darwin.sendto(fd, base, packet.count, 0, $0,
                                          socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }
    }

    private static func drain(fd: Int32, collector: RawMdnsCollector) {
        var buffer = [UInt8](repeating: 0, count: 9000)
        while true {
            let received = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recvfrom(fd, base, raw.count, 0, nil, nil)
            }
            guard received > 0 else { return }
            collector.ingest(Data(buffer[0..<Int(received)]))
        }
    }
}

private final class RawMdnsCollector {
    private struct PtrRecord {
        let service: String
        let instance: String
    }

    private var ptrs: [PtrRecord] = []
    private var seenPtrs: Set<String> = []
    private var srvs: [String: (target: String, port: UInt16)] = [:]
    private var txts: [String: [String: String]] = [:]
    private var aRecords: [String: [String]] = [:]

    func ingest(_ packet: Data) {
        let bytes = [UInt8](packet)
        guard bytes.count >= 12 else { return }
        let flags = u16(bytes, 2)
        guard flags & 0x8000 != 0 else { return }
        let questions = Int(u16(bytes, 4))
        let answerCount = Int(u16(bytes, 6))
        let authorityCount = Int(u16(bytes, 8))
        let additionalCount = Int(u16(bytes, 10))
        var offset = 12

        for _ in 0..<questions {
            guard let name = readName(bytes, offset) else { return }
            offset = name.next + 4
            guard offset <= bytes.count else { return }
        }
        let recordCount = answerCount + authorityCount + additionalCount
        for _ in 0..<recordCount {
            guard let owner = readName(bytes, offset) else { return }
            offset = owner.next
            guard offset + 10 <= bytes.count else { return }
            let type = u16(bytes, offset)
            let dataLength = Int(u16(bytes, offset + 8))
            offset += 10
            guard offset + dataLength <= bytes.count else { return }
            let dataStart = offset
            let dataEnd = offset + dataLength

            switch type {
            case 12: // PTR
                if let target = readName(bytes, dataStart) {
                    let serviceKey = nameKey(owner.name)
                    guard serviceKey == "_link._tcp.local" || serviceKey == "_tailremote._tcp.local" else { break }
                    let key = serviceKey + "|" + nameKey(target.name)
                    if seenPtrs.insert(key).inserted {
                        ptrs.append(PtrRecord(service: owner.name, instance: target.name))
                    }
                }
            case 33: // SRV
                guard dataLength >= 6, let target = readName(bytes, dataStart + 6) else { break }
                srvs[nameKey(owner.name)] = (target.name, u16(bytes, dataStart + 4))
            case 16: // TXT
                let parsed = parseTXT(bytes, start: dataStart, end: dataEnd)
                if !parsed.isEmpty {
                    let key = nameKey(owner.name)
                    txts[key] = (txts[key] ?? [:]).merging(parsed) { _, new in new }
                }
            case 1: // A
                guard dataLength == 4 else { break }
                let ip = "\(bytes[dataStart]).\(bytes[dataStart + 1]).\(bytes[dataStart + 2]).\(bytes[dataStart + 3])"
                let key = nameKey(owner.name)
                if !(aRecords[key] ?? []).contains(ip) {
                    aRecords[key, default: []].append(ip)
                }
            default:
                break
            }
            offset = dataEnd
        }
    }

    func buildHosts() -> [DiscoveredLinkHost] {
        var output: [DiscoveredLinkHost] = []
        for ptr in ptrs {
            let serviceKey = nameKey(ptr.service)
            guard serviceKey == "_link._tcp.local" || serviceKey == "_tailremote._tcp.local" else { continue }
            let instanceKey = nameKey(ptr.instance)
            guard let srv = srvs[instanceKey] else { continue }
            let txt = txts[instanceKey] ?? [:]
            let localSuffix = "." + serviceKey
            let fallbackName = ptr.instance.lowercased().hasSuffix(localSuffix)
                ? String(ptr.instance.dropLast(localSuffix.count)) : ptr.instance
            let txtName = (txt["name"] ?? fallbackName).trimmingCharacters(in: .whitespacesAndNewlines)
            var hosts: [String] = []
            func add(_ raw: String) {
                let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty && !hosts.contains(value) { hosts.append(value) }
            }
            if let host = txt["host"] { add(host) }
            if let list = txt["addresses"] {
                for entry in list.split(separator: ",") {
                    let value = String(entry).trimmingCharacters(in: .whitespacesAndNewlines)
                    if WakeOnLAN.parseIPv4(value) != nil { add(value) }
                }
            }
            for value in aRecords[nameKey(srv.target)] ?? [] { add(value) }
            if hosts.isEmpty { add(srv.target) }
            guard !hosts.isEmpty else { continue }
            var port = Int(srv.port)
            if port <= 0 {
                port = Int((txt["port"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
                    ?? Int(DirectNetworkConfig.defaultPort)
            }
            guard port > 0 else { continue }
            let serviceType = serviceKey.hasSuffix(".local")
                ? String(serviceKey.dropLast(6)) + "." : serviceKey + "."
            let url = txt["url"]?.trimmingCharacters(in: .whitespacesAndNewlines)
            var addressPorts: [String: Int] = [:]
            if let rawPorts = txt["ports"] {
                for entry in rawPorts.split(separator: ",") {
                    let parts = entry.split(separator: ":", maxSplits: 1)
                    guard parts.count == 2 else { continue }
                    let ip = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
                    let portText = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard WakeOnLAN.parseIPv4(ip) != nil, let value = Int(portText),
                          (1024...65535).contains(value) else { continue }
                    addressPorts[ip] = value
                }
            }
            output.append(DiscoveredLinkHost(
                name: txtName.isEmpty ? hosts[0] : txtName,
                hosts: hosts,
                port: port,
                os: txt["os"] ?? "",
                serviceType: serviceType,
                advertisedURL: (url?.isEmpty == false) ? url : nil,
                mac: txt["mac"].flatMap { WakeOnLAN.normalizeMAC($0) },
                broadcast: txt["broadcast"].flatMap { WakeOnLAN.isValidBroadcastIPv4($0) ? $0 : nil },
                clientID: ClientIdentity.normalize(txt["id"]),
                addressPorts: addressPorts
            ))
        }
        return output
    }

    private func nameKey(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasSuffix(".") { value.removeLast() }
        return value
    }

    private func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    private func readName(_ bytes: [UInt8], _ start: Int) -> (name: String, next: Int)? {
        var labels: [String] = []
        var index = start
        var next = start
        var jumped = false
        var jumps = 0
        while index < bytes.count {
            let length = Int(bytes[index])
            if length == 0 {
                index += 1
                if !jumped { next = index }
                return (labels.joined(separator: "."), next)
            }
            if (length & 0xC0) == 0xC0 {
                guard index + 1 < bytes.count else { return nil }
                let pointer = ((length & 0x3F) << 8) | Int(bytes[index + 1])
                if !jumped {
                    next = index + 2
                    jumped = true
                }
                index = pointer
                jumps += 1
                guard jumps <= 64 else { return nil }
                continue
            }
            guard (length & 0xC0) == 0 else { return nil }
            let end = index + 1 + length
            guard end <= bytes.count, let label = String(bytes: bytes[index + 1..<end], encoding: .utf8) else {
                return nil
            }
            labels.append(label)
            index = end
            guard labels.count <= 128 else { return nil }
        }
        return nil
    }

    private func parseTXT(_ bytes: [UInt8], start: Int, end: Int) -> [String: String] {
        var result: [String: String] = [:]
        var index = start
        while index < end {
            let length = Int(bytes[index])
            index += 1
            guard index + length <= end else { break }
            if let entry = String(bytes: bytes[index..<(index + length)], encoding: .utf8) {
                if let equals = entry.firstIndex(of: "=") {
                    let key = String(entry[..<equals]).lowercased()
                    if !key.isEmpty { result[key] = String(entry[entry.index(after: equals)...]) }
                } else if !entry.isEmpty {
                    result[entry.lowercased()] = ""
                }
            }
            index += length
        }
        return result
    }
}
