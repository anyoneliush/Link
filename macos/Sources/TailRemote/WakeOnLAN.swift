import Darwin
import Foundation

struct LANInterface: Equatable, Sendable {
    var name: String = ""
    let mac, ip, broadcast, subnet: String
    var dictionary: [String: Any] { ["mac": mac, "ip": ip, "broadcast": broadcast, "subnet": subnet] }
}

extension LANInterface {
    init?(dictionary dict: [String: Any]) {
        guard let rawMAC = dict["mac"] as? String, let mac = WakeOnLAN.normalizeMAC(rawMAC),
              let ip = dict["ip"] as? String, WakeOnLAN.parseIPv4(ip) != nil,
              let broadcast = dict["broadcast"] as? String, WakeOnLAN.isValidBroadcastIPv4(broadcast) else { return nil }
        let subnet = (dict["subnet"] as? String) ?? ""
        guard subnet.isEmpty || WakeOnLAN.parseCIDR(subnet) != nil else { return nil }
        self.init(name: (dict["name"] as? String) ?? "", mac: mac, ip: ip, broadcast: broadcast, subnet: subnet)
    }
}

enum WakeOnLAN {
    static let magicPacketLength = 102
    static let wolPort: UInt16 = 9

    // MARK: - MAC Parsing & Magic Packet

    static func parseMAC(_ raw: String) -> [UInt8]? {
        let bytes = Array(raw.utf8)
        guard bytes.count == 17 else { return nil }
        var mac = [UInt8](repeating: 0, count: 6)
        for i in 0..<6 {
            if i > 0 && bytes[i * 3 - 1] != UInt8(ascii: ":") { return nil }
            guard let hi = hexNibble(bytes[i * 3]), let lo = hexNibble(bytes[i * 3 + 1]) else { return nil }
            mac[i] = (hi << 4) | lo
        }
        return (mac.allSatisfy { $0 == 0x00 } || mac.allSatisfy { $0 == 0xFF }) ? nil : mac
    }

    static func normalizeMAC(_ raw: String) -> String? { parseMAC(raw).map(formatMAC) }
    static func formatMAC(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02X", $0) }.joined(separator: ":") }

    static func magicPacket(macBytes: [UInt8]) -> Data? {
        guard macBytes.count == 6 else { return nil }
        var bytes = [UInt8](repeating: 0xFF, count: 6)
        bytes.reserveCapacity(magicPacketLength)
        for _ in 0..<16 { bytes.append(contentsOf: macBytes) }
        return Data(bytes)
    }

    static func magicPacket(mac: String) -> Data? { parseMAC(mac).flatMap(magicPacket(macBytes:)) }

    private static func hexNibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): c - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    // MARK: - IPv4 & Subnet Helpers

    static func parseIPv4(_ ip: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, ip, &addr) == 1 else { return nil }
        let val = UInt32(bigEndian: addr.s_addr)
        return formatIPv4(val) == ip ? val : nil
    }

    static func formatIPv4(_ addr: UInt32) -> String {
        "\((addr >> 24) & 0xFF).\((addr >> 16) & 0xFF).\((addr >> 8) & 0xFF).\(addr & 0xFF)"
    }

    static func isValidBroadcastIPv4(_ ip: String) -> Bool {
        guard let addr = parseIPv4(ip) else { return false }
        return addr != 0 && (addr >> 24) != 127
    }

    static func isAllowedLocalBroadcast(_ ip: String, localLANs: [LANInterface]) -> Bool {
        isValidBroadcastIPv4(ip) && (ip == "255.255.255.255" || localLANs.contains { $0.broadcast == ip })
    }

    static func computeSubnet(ip: UInt32, mask: UInt32) -> (network: UInt32, broadcast: UInt32, prefixLength: Int, cidr: String)? {
        let prefix = mask.nonzeroBitCount
        guard (1...30).contains(prefix), mask == (~UInt32(0) << UInt32(32 - prefix)) else { return nil }
        let network = ip & mask
        return (network, network | ~mask, prefix, "\(formatIPv4(network))/\(prefix)")
    }

    static func parseCIDR(_ cidr: String) -> (network: UInt32, mask: UInt32, prefixLength: Int)? {
        let parts = cidr.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, let ip = parseIPv4(String(parts[0])),
              let prefix = Int(parts[1]), (1...30).contains(prefix) else { return nil }
        let mask: UInt32 = ~UInt32(0) << UInt32(32 - prefix)
        return (ip & mask, mask, prefix)
    }

    static func ipInSubnet(_ ip: String, cidr: String) -> Bool {
        guard let addr = parseIPv4(ip), let parsed = parseCIDR(cidr) else { return false }
        return (addr & parsed.mask) == parsed.network
    }

    static func subnetsMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard let a = parseCIDR(lhs), let b = parseCIDR(rhs) else { return false }
        return a.network == b.network && a.prefixLength == b.prefixLength
    }

    // MARK: - Active LAN Interface Discovery (macOS)

    static func activeLANInterfaces() -> [LANInterface] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(first) }
        let excludedPrefixes = ["lo", "utun", "awdl", "llw", "anpi", "bridge", "wg", "zt", "tun", "tap", "gif", "stf", "ipsec", "ppp", "feth", "vmenet", "ap"]
        let isExcludedName: (String) -> Bool = { n in excludedPrefixes.contains { n.hasPrefix($0) } }

        var macByName: [String: String] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = cursor {
            defer { cursor = cur.pointee.ifa_next }
            guard let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_LINK) else { continue }
            let name = String(cString: cur.pointee.ifa_name)
            guard !isExcludedName(name) else { continue }
            let sdl = UnsafeRawPointer(addr).assumingMemoryBound(to: sockaddr_dl.self).pointee
            guard sdl.sdl_alen == 6 else { continue }
            let nlen = Int(sdl.sdl_nlen)
            let raw = withUnsafeBytes(of: sdl.sdl_data) { buf in nlen + 6 <= buf.count ? Array(buf[nlen..<(nlen + 6)]) : [] }
            guard raw.count == 6, !raw.allSatisfy({ $0 == 0x00 }), !raw.allSatisfy({ $0 == 0xFF }), (raw[0] & 0x01) == 0 else { continue }
            macByName[name] = formatMAC(raw)
        }

        var seen: [String] = [], ranked: [(iface: LANInterface, rank: Int)] = []
        cursor = first
        while let cur = cursor {
            defer { cursor = cur.pointee.ifa_next }
            let flags = Int32(cur.pointee.ifa_flags)
            guard (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING), (flags & (IFF_LOOPBACK | IFF_POINTOPOINT)) == 0,
                  let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET),
                  let maskAddr = cur.pointee.ifa_netmask, maskAddr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: cur.pointee.ifa_name)
            guard !isExcludedName(name), let mac = macByName[name] else { continue }
            let ipVal = UInt32(bigEndian: UnsafeRawPointer(addr).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr)
            let maskVal = UInt32(bigEndian: UnsafeRawPointer(maskAddr).assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr.s_addr)
            let a = (ipVal >> 24) & 0xFF, b = (ipVal >> 16) & 0xFF
            let excluded = a == 0 || a == 127 || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b)) || (a == 198 && (b == 18 || b == 19))
            guard !excluded, let sub = computeSubnet(ip: ipVal, mask: maskVal) else { continue }
            let ipStr = formatIPv4(ipVal)
            let key = "\(mac)|\(ipStr)"
            guard !seen.contains(key) else { continue }
            seen.append(key)
            let isPriv = a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
            ranked.append((LANInterface(name: name, mac: mac, ip: ipStr, broadcast: formatIPv4(sub.broadcast), subnet: sub.cidr), (name.hasPrefix("en") ? 0 : 2) + (isPriv ? 0 : 1)))
        }
        return ranked.insertionSorted { ($0.rank, $0.iface.name, $0.iface.ip) < ($1.rank, $1.iface.name, $1.iface.ip) }.map(\.iface)
    }

    // MARK: - UDP Magic Packet Transmission

    static func sendMagicPacket(mac: String, broadcast: String? = nil, localLANs: [LANInterface]? = nil) throws {
        guard let packet = magicPacket(mac: mac) else {
            throw PlatformError("Invalid MAC address. Expected XX:XX:XX:XX:XX:XX.", status: 400)
        }
        let activeLANs = localLANs ?? activeLANInterfaces()
        var targets: [String] = []
        let push: (String) -> Void = { if !targets.contains($0) { targets.append($0) } }
        if let broadcast, !broadcast.isEmpty {
            guard isAllowedLocalBroadcast(broadcast, localLANs: activeLANs) else {
                throw PlatformError("Broadcast address must match a local LAN broadcast address or 255.255.255.255.", status: 400)
            }
            push(broadcast)
        } else {
            activeLANs.forEach { push($0.broadcast) }
        }
        push("255.255.255.255")

        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw PlatformError("Could not create UDP socket: \(String(cString: strerror(errno)))", status: 500) }
        defer { Darwin.close(fd) }
        var enable: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &enable, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw PlatformError("Could not enable UDP broadcast: \(String(cString: strerror(errno)))", status: 500)
        }
        var sentCount = 0, lastError: Int32 = 0
        for target in targets {
            var dst = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                                  sin_port: wolPort.bigEndian, sin_addr: in_addr(), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
            guard inet_pton(AF_INET, target, &dst.sin_addr) == 1 else { continue }
            let sent = packet.withUnsafeBytes { rawBuf -> ssize_t in
                guard let base = rawBuf.baseAddress else { return -1 }
                return withUnsafePointer(to: &dst) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.sendto(fd, base, packet.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            if sent == packet.count { sentCount += 1 } else { lastError = errno }
        }
        guard sentCount > 0 else {
            throw PlatformError("Could not send Wake-on-LAN packet: \(lastError != 0 ? String(cString: strerror(lastError)) : "UDP send failed")", status: 500)
        }
    }
}
