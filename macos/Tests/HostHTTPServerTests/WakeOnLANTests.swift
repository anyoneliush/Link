import Foundation
import XCTest
@testable import TailRemote

final class WakeOnLANTests: XCTestCase {
    func testMagicPacketExact102ByteFormat() {
        let mac = "aa:bb:cc:11:22:33"
        let packet = WakeOnLAN.magicPacket(mac: mac)
        XCTAssertNotNil(packet)
        guard let packet else { return }

        XCTAssertEqual(packet.count, 102)
        XCTAssertEqual(Array(packet[0..<6]), [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])

        let expectedMAC: [UInt8] = [0xAA, 0xBB, 0xCC, 0x11, 0x22, 0x33]
        for repetition in 0..<16 {
            let start = 6 + repetition * 6
            XCTAssertEqual(Array(packet[start..<(start + 6)]), expectedMAC, "Mismatch at repetition \(repetition)")
        }
    }

    func testMACParsingAndStrictValidation() {
        XCTAssertEqual(WakeOnLAN.normalizeMAC("00:11:22:aa:bb:cc"), "00:11:22:AA:BB:CC")
        XCTAssertEqual(WakeOnLAN.parseMAC("DE:AD:BE:EF:01:23"), [0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x23])

        XCTAssertNil(WakeOnLAN.parseMAC("AA-BB-CC-DD-EE-FF"))
        XCTAssertNil(WakeOnLAN.parseMAC("AABBCCDDEEFF"))
        XCTAssertNil(WakeOnLAN.parseMAC("AA:BB:CC:DD:EE"))
        XCTAssertNil(WakeOnLAN.parseMAC("AA:BB:CC:DD:EE:FF:00"))
        XCTAssertNil(WakeOnLAN.parseMAC("GG:11:22:33:44:55"))
        XCTAssertNil(WakeOnLAN.parseMAC("00:00:00:00:00:00"))
        XCTAssertNil(WakeOnLAN.parseMAC("FF:FF:FF:FF:FF:FF"))
        XCTAssertNil(WakeOnLAN.parseMAC("ff:ff:ff:ff:ff:ff"))
        XCTAssertNil(WakeOnLAN.parseMAC(" AA:BB:CC:DD:EE:FF"))
        XCTAssertNil(WakeOnLAN.magicPacket(mac: "invalid"))
    }

    func testSubnetComputationAndMatching() {
        let ip = WakeOnLAN.parseIPv4("192.168.1.42")!
        let mask24 = WakeOnLAN.parseIPv4("255.255.255.0")!
        let sub24 = WakeOnLAN.computeSubnet(ip: ip, mask: mask24)
        XCTAssertNotNil(sub24)
        XCTAssertEqual(sub24?.cidr, "192.168.1.0/24")
        XCTAssertEqual(WakeOnLAN.formatIPv4(sub24!.broadcast), "192.168.1.255")

        let ip25 = WakeOnLAN.parseIPv4("10.0.4.130")!
        let mask25 = WakeOnLAN.parseIPv4("255.255.255.128")!
        let sub25 = WakeOnLAN.computeSubnet(ip: ip25, mask: mask25)
        XCTAssertEqual(sub25?.cidr, "10.0.4.128/25")
        XCTAssertEqual(WakeOnLAN.formatIPv4(sub25!.broadcast), "10.0.4.255")

        XCTAssertNil(WakeOnLAN.computeSubnet(ip: ip, mask: 0xFFFFFFFF))
        XCTAssertNil(WakeOnLAN.computeSubnet(ip: ip, mask: 0xFFFFFFFE))
        XCTAssertNil(WakeOnLAN.computeSubnet(ip: ip, mask: 0x00000000))
        XCTAssertNil(WakeOnLAN.computeSubnet(ip: ip, mask: 0xFF00FF00))

        XCTAssertTrue(WakeOnLAN.ipInSubnet("192.168.1.99", cidr: "192.168.1.0/24"))
        XCTAssertFalse(WakeOnLAN.ipInSubnet("192.168.2.99", cidr: "192.168.1.0/24"))
        XCTAssertTrue(WakeOnLAN.subnetsMatch("192.168.1.0/24", "192.168.1.50/24"))
        XCTAssertFalse(WakeOnLAN.subnetsMatch("192.168.1.0/24", "192.168.1.0/16"))

        XCTAssertTrue(WakeOnLAN.isValidBroadcastIPv4("192.168.1.255"))
        XCTAssertTrue(WakeOnLAN.isValidBroadcastIPv4("255.255.255.255"))
        XCTAssertFalse(WakeOnLAN.isValidBroadcastIPv4("127.0.0.1"))
        XCTAssertFalse(WakeOnLAN.isValidBroadcastIPv4("0.0.0.0"))
        XCTAssertFalse(WakeOnLAN.isValidBroadcastIPv4("not-an-ip"))
    }

    func testAllowedLocalBroadcastRejectsUnicastAndForeignBroadcasts() {
        let localLAN = [
            LANInterface(name: "en0", mac: "AA:11:22:33:44:55", ip: "192.168.1.10", broadcast: "192.168.1.255", subnet: "192.168.1.0/24")
        ]
        XCTAssertTrue(WakeOnLAN.isAllowedLocalBroadcast("192.168.1.255", localLANs: localLAN))
        XCTAssertTrue(WakeOnLAN.isAllowedLocalBroadcast("255.255.255.255", localLANs: localLAN))
        XCTAssertFalse(WakeOnLAN.isAllowedLocalBroadcast("8.8.8.8", localLANs: localLAN))
        XCTAssertFalse(WakeOnLAN.isAllowedLocalBroadcast("192.168.1.42", localLANs: localLAN))
        XCTAssertFalse(WakeOnLAN.isAllowedLocalBroadcast("10.0.0.255", localLANs: localLAN))
    }

    @MainActor
    func testWakeEndpointValidatesMACAndBroadcast() async {
        let host = HostController()
        let badMac = HostRequest(
            method: "POST", path: "/api/wake",
            body: Data("{\"mac\":\"AA-BB-CC-DD-EE-01\"}".utf8),
            local: true, direct: false, directToken: nil,
            clientIP: nil, hostHeader: "127.0.0.1:17581"
        )
        let badMacResp = await host.handle(badMac)
        XCTAssertEqual(badMacResp.status, 400)

        for broadcast in ["127.0.0.1", "8.8.8.8"] {
            let badBroadcast = HostRequest(
                method: "POST", path: "/api/wake",
                body: Data("{\"mac\":\"AA:BB:CC:DD:EE:01\",\"broadcast\":\"\(broadcast)\"}".utf8),
                local: true, direct: false, directToken: nil,
                clientIP: nil, hostHeader: "127.0.0.1:17581"
            )
            let badBroadcastResp = await host.handle(badBroadcast)
            XCTAssertEqual(badBroadcastResp.status, 400)
        }
    }
}
