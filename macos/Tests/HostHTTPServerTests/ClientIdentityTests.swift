import Foundation
import XCTest
@testable import Link

final class ClientIdentityTests: XCTestCase {
    func testGeneratedClientIDsAreStableEightHexCharacters() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("link-client-id-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")

        let first = SettingsStore.loadClientID(from: file)
        XCTAssertTrue(ClientIdentity.isValid(first))
        XCTAssertEqual(first.utf8.count, 8)
        XCTAssertEqual(first, first.lowercased())
        XCTAssertEqual(SettingsStore.loadClientID(from: file), first)
        XCTAssertEqual(try SettingsStore.loadDirectNetwork(from: file).enabled, true)
        XCTAssertEqual(SettingsStore.loadClientID(from: file), first)
    }

    func testExplicitValidClientIDIsPreserved() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("link-client-id-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{\"clientId\":\"A1B2C3D4\"}".utf8).write(to: file)

        XCTAssertTrue(ClientIdentity.isValid("A1B2C3D4"))
        XCTAssertEqual(ClientIdentity.normalize(" A1B2C3D4 "), "a1b2c3d4")
        XCTAssertEqual(SettingsStore.loadClientID(from: file), "a1b2c3d4")
    }

    func testInvalidClientIDsAreRejected() {
        for value in ["", "1234567", "123456789", "zzzzzzzz", "1234-567", "1234567g"] {
            XCTAssertFalse(ClientIdentity.isValid(value), value)
        }
        XCTAssertNil(ClientIdentity.normalize("1234567g"))
    }

    func testTXTRecordCarriesClientIDWithWakeData() {
        let txt = DirectNetworkAdvertiser.buildTXTRecord(
            name: "Link Mac",
            host: "192.168.1.20",
            port: 7444,
            mac: "AA:BB:CC:DD:EE:FF",
            broadcast: "192.168.1.255",
            clientID: "A1B2C3D4",
            addresses: ["192.168.1.20", "10.0.0.8", "192.168.1.20", "bad"],
            portMap: ["192.168.1.20": 7444, "10.0.0.8": 7445]
        )
        let decoded = txt.mapValues { String(decoding: $0, as: UTF8.self) }
        XCTAssertEqual(decoded["id"], "a1b2c3d4")
        XCTAssertEqual(decoded["mac"], "AA:BB:CC:DD:EE:FF")
        XCTAssertEqual(decoded["broadcast"], "192.168.1.255")
        XCTAssertEqual(decoded["addresses"], "192.168.1.20,10.0.0.8")
        XCTAssertEqual(decoded["ports"], "10.0.0.8:7445,192.168.1.20:7444")
        XCTAssertNil(decoded["token"])
    }

    func testDirectSubnetMatchPrefersLocalOverlayRanges() {
        let mask = WakeOnLAN.parseIPv4("255.255.255.0")!
        let easyTier = DirectNetwork.InterfaceSubnet(
            address: "10.0.0.7",
            network: WakeOnLAN.parseIPv4("10.0.0.7")! & mask,
            mask: mask
        )
        let zeroTier = DirectNetwork.InterfaceSubnet(
            address: "10.10.10.7",
            network: WakeOnLAN.parseIPv4("10.10.10.7")! & mask,
            mask: mask
        )
        XCTAssertTrue(easyTier.contains("10.0.0.8"))
        XCTAssertFalse(easyTier.contains("10.10.10.8"))
        XCTAssertFalse(easyTier.contains("192.168.1.11"))
        XCTAssertFalse(easyTier.contains("10.0.0.7"))
        XCTAssertTrue(zeroTier.contains("10.10.10.8"))
        XCTAssertFalse(zeroTier.contains("10.0.0.8"))
    }

    func testInterfaceKindsUseTUNForOverlayAndVirtualTunnels() {
        XCTAssertEqual(DirectNetwork.classify(ip: "10.0.0.7", interfaceName: "utun0"), "TUN")
        XCTAssertEqual(DirectNetwork.classify(ip: "10.10.10.7", interfaceName: "feth3432"), "TUN")
        XCTAssertEqual(DirectNetwork.classify(ip: "100.80.1.2", interfaceName: "en0"), "TUN")
        XCTAssertEqual(DirectNetwork.classify(ip: "192.168.1.20", interfaceName: "en0"), "LAN")
        XCTAssertEqual(DirectNetwork.classify(ip: "10.1.0.2", interfaceName: "en2"), "LAN")
        XCTAssertEqual(DirectNetwork.classify(ip: "169.254.1.2", interfaceName: "en4"), "en4")
    }

    func testDisabledInterfacesAndPasswordRoundTripThroughSettings() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("link-direct-config-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("settings.json")
        let config = DirectNetworkConfig(
            enabled: true,
            port: 8123,
            token: "A3K9M7",
            password: "Test@Passw0rd-42",
            disabledInterfaces: ["utun0", "en2"],
            interfacePorts: ["utun0": 8124, "en2": 8125]
        )
        try SettingsStore.saveDirectNetwork(config, to: file)
        let loaded = SettingsStore.loadDirectNetwork(from: file)
        XCTAssertEqual(loaded.port, 8123)
        XCTAssertEqual(loaded.password, "Test@Passw0rd-42")
        XCTAssertEqual(Set(loaded.disabledInterfaces), ["utun0", "en2"])
        XCTAssertEqual(loaded.interfacePorts, ["utun0": 8124, "en2": 8125])
        XCTAssertEqual(loaded.port(forInterfaceName: "utun0"), 8124)
        XCTAssertEqual(loaded.port(forInterfaceName: "en0"), 8123)
    }
}
