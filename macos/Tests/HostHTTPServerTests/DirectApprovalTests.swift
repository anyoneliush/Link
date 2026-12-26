import Foundation
import XCTest
@testable import Link

private actor ApprovalTestRecorder {
    var notifications: [DirectConnectRequest] = []
    var rotated: [DirectNetworkConfig] = []

    func append(_ request: DirectConnectRequest) {
        notifications.append(request)
    }

    func appendRotated(_ config: DirectNetworkConfig) {
        rotated.append(config)
    }
}

final class DirectApprovalTests: XCTestCase {
    private var root: URL!
    private var broker: DirectApprovalBroker!
    private var server: HostHTTPServer!
    private var runTask: Task<Void, Error>!
    private var recorder: ApprovalTestRecorder!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Link-approval-\(UUID())")
        let webRoot = root.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: webRoot, withIntermediateDirectories: true)
        try Data("<!doctype html><title>Link</title>".utf8).write(to: webRoot.appendingPathComponent("index.html"))
        broker = DirectApprovalBroker(ttl: 5, cooldown: 0.4, grantTTL: 5)
        let recorder = ApprovalTestRecorder()
        self.recorder = recorder
        await broker.setNotifier { request in
            await recorder.append(request)
            return true
        }
        server = HostHTTPServer(
            webRoot: webRoot,
            port: 0,
            handler: { request in
                try .json([
                    "ok": true,
                    "direct": request.direct,
                    "clientIP": request.clientIP ?? "",
                    "token": request.directToken ?? ""
                ])
            },
            createUpload: { _, _, _, _, _, _ in
                throw PlatformError("unused", status: 500)
            },
            downloadLookup: { _ in nil },
            directApprovalBroker: broker,
            onDirectTokenRotated: { config in
                await recorder.appendRotated(config)
            }
        )
        runTask = Task { try await server.run() }
        try await server.waitUntilListening()
    }

    override func tearDown() async throws {
        if let server { await server.stop() }
        runTask?.cancel()
        if let root { try? FileManager.default.removeItem(at: root) }
        try await super.tearDown()
    }

    private func unusedPort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = INADDR_ANY
        addr.sin_port = 0
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(Darwin.listen(fd, 4), 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        XCTAssertEqual(got, 0)
        let port = UInt16(bigEndian: addr.sin_port)
        Darwin.close(fd)
        return port
    }

    private func request(
        port: UInt16,
        path: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data = Data()
    ) throws -> WireResponse {
        let client = try TCPClient(host: "127.0.0.1", port: port)
        var lines = ["\(method) \(path) HTTP/1.1", "Host: 127.0.0.1:\(port)", "Connection: close"]
        for (k, v) in headers { lines.append("\(k): \(v)") }
        if !body.isEmpty { lines.append("Content-Length: \(body.count)") }
        try client.write(lines.joined(separator: "\r\n") + "\r\n\r\n")
        if !body.isEmpty { try client.write(body) }
        return try client.response()
    }

    private func cookiePair(_ response: WireResponse) -> String? {
        response.headers["set-cookie"]?.split(separator: ";", maxSplits: 1).first.map(String.init)
    }

    func testApprovalRequestPendingApproveGrantAndSingleUseSession() async throws {
        let directPort = try unusedPort()
        let token = "F8R2T6"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))

        let create = try request(
            port: directPort,
            path: "/api/connect/request",
            method: "POST",
            headers: ["Content-Type": "application/json"],
            body: Data("{\"clientId\":\"38DE65BC\",\"name\":\"豆汁儿的Mac mini\"}".utf8)
        )
        XCTAssertEqual(create.status, 202)
        let requestID = try XCTUnwrap(create.json["requestId"] as? String)
        XCTAssertGreaterThan(create.json["expiresIn"] as? Int ?? 0, 0)
        let notifyCount = await recorder.notifications.count
        XCTAssertEqual(notifyCount, 1)
        let firstInfo = await recorder.notifications.first
        let info = try XCTUnwrap(firstInfo)
        XCTAssertEqual(info.clientID, "38de65bc")
        XCTAssertEqual(info.clientName, "豆汁儿的Mac mini")

        // A repeated request while still pending reuses the same notification.
        let duplicate = try request(
            port: directPort,
            path: "/api/connect/request",
            method: "POST",
            body: Data("{\"name\":\"again\"}".utf8)
        )
        XCTAssertEqual(duplicate.status, 202)
        XCTAssertEqual(duplicate.json["requestId"] as? String, requestID)
        let notifyCountAfterDuplicate = await recorder.notifications.count
        XCTAssertEqual(notifyCountAfterDuplicate, 1)

        let pending = try request(port: directPort, path: "/api/connect/status?request=\(requestID)")
        XCTAssertEqual(pending.json["status"] as? String, "pending")
        let approvedBroker = await broker.approve(requestID)
        XCTAssertTrue(approvedBroker)

        let approved = try request(port: directPort, path: "/api/connect/status?request=\(requestID)")
        XCTAssertEqual(approved.json["status"] as? String, "approved")
        let grant = try XCTUnwrap(approved.json["grant"] as? String)
        XCTAssertGreaterThanOrEqual(grant.count, 64)

        let tokenBeforeGrant = await server.directConfig.token
        let bootstrap = try request(port: directPort, path: "/?token=\(grant)")
        XCTAssertEqual(bootstrap.status, 302)
        XCTAssertEqual(bootstrap.headers["location"], "/")
        let cookie = try XCTUnwrap(cookiePair(bootstrap))
        XCTAssertTrue(cookie.hasPrefix("link_session="))
        XCTAssertFalse(cookie.contains(grant))
        let tokenAfterGrant = await server.directConfig.token
        XCTAssertEqual(tokenAfterGrant, tokenBeforeGrant, "approval grant is independent of the rotating token")
        let rotatedCount = await recorder.rotated.count
        XCTAssertEqual(rotatedCount, 0)

        let state = try request(port: directPort, path: "/api/state", headers: ["Cookie": cookie])
        XCTAssertEqual(state.status, 200)
        XCTAssertEqual(state.json["direct"] as? Bool, true)

        let consumed = try request(port: directPort, path: "/api/connect/status?request=\(requestID)")
        XCTAssertEqual(consumed.json["status"] as? String, "consumed")
        let secondApproval = await broker.approve(requestID)
        XCTAssertTrue(secondApproval == false)
        let replay = try request(port: directPort, path: "/?token=\(grant)")
        XCTAssertEqual(replay.status, 200)
        XCTAssertNil(replay.headers["set-cookie"])
        XCTAssertEqual(try request(port: directPort, path: "/api/state", headers: ["Cookie": cookie]).status, 200)
    }

    func testDeniedThrottledAndUnavailableApprovalFlows() async throws {
        let directPort = try unusedPort()
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: "G9S3U7"))
        let first = try request(port: directPort, path: "/api/connect/request", method: "POST", body: Data("{}".utf8))
        XCTAssertEqual(first.status, 202)
        let firstID = try XCTUnwrap(first.json["requestId"] as? String)

        // While pending, a second call reuses it; it still counts as no new notification.
        let reuse = try request(port: directPort, path: "/api/connect/request", method: "POST", body: Data("{}".utf8))
        XCTAssertEqual(reuse.json["requestId"] as? String, firstID)
        let deniedResult = await broker.deny(firstID)
        XCTAssertTrue(deniedResult)
        let denied = try request(port: directPort, path: "/api/connect/status?request=\(firstID)")
        XCTAssertEqual(denied.json["status"] as? String, "denied")
        let approveDenied = await broker.approve(firstID)
        XCTAssertFalse(approveDenied)

        // A new request immediately after denial is rate limited; after cooldown a new notification is allowed.
        let throttled = try request(port: directPort, path: "/api/connect/request", method: "POST", body: Data("{}".utf8))
        XCTAssertEqual(throttled.status, 429)
        XCTAssertNotNil(throttled.headers["retry-after"])
        try await Task.sleep(for: .milliseconds(450))
        let second = try request(port: directPort, path: "/api/connect/request", method: "POST", body: Data("{}".utf8))
        XCTAssertEqual(second.status, 202)
        let secondID = try XCTUnwrap(second.json["requestId"] as? String)
        XCTAssertNotEqual(secondID, firstID)
        let deniedSecond = await broker.deny(secondID)
        XCTAssertTrue(deniedSecond)
        try await Task.sleep(for: .milliseconds(450))

        await broker.setNotifier(nil)
        let unavailable = try request(port: directPort, path: "/api/connect/request", method: "POST", body: Data("{}".utf8))
        XCTAssertEqual(unavailable.status, 503)
        let unknownStatus = try request(port: directPort, path: "/api/connect/status?request=unknown")
        XCTAssertEqual(unknownStatus.json["status"] as? String, "expired")
    }

    func testTokenUseRotatesAndCallsPersistenceCallback() async throws {
        let directPort = try unusedPort()
        let initial = "H2T4V8"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: initial))
        let response = try request(port: directPort, path: "/?token=\(initial)")
        XCTAssertEqual(response.status, 302)
        let cookie = try XCTUnwrap(cookiePair(response))
        XCTAssertTrue(cookie.hasPrefix("link_session="))
        let current = await server.directConfig.token
        XCTAssertNotEqual(current, initial)
        XCTAssertTrue(DirectNetworkConfig.isShortToken(current))
        let rotatedTokens = await recorder.rotated.map(\.token)
        XCTAssertEqual(rotatedTokens, [current])
        let state = try request(port: directPort, path: "/api/state", headers: ["Cookie": cookie])
        XCTAssertEqual(state.status, 200)
        XCTAssertEqual(state.json["token"] as? String, current)

        // Old token cannot replay after the one-time rotation.
        let replay = try request(port: directPort, path: "/?token=\(initial)")
        XCTAssertEqual(replay.status, 200)
        XCTAssertNil(replay.headers["set-cookie"])
    }

    func testDirectApprovalBrokerExpiryTTLAndSanitization() async throws {
        let local = DirectApprovalBroker(ttl: 2, cooldown: 0.01, grantTTL: 2)
        await local.setNotifier { _ in true }
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let info = try await local.request(
            clientID: "38de65bc",
            clientName: String(repeating: "x", count: 120),
            peerIP: "10.0.0.7",
            now: base
        )
        XCTAssertEqual(info.clientName.count, 64)
        let pendingStatus = await local.status(info.id, now: base.addingTimeInterval(1))
        XCTAssertEqual(pendingStatus, .pending)
        let expiredStatus = await local.status(info.id, now: base.addingTimeInterval(3))
        XCTAssertEqual(expiredStatus, .expired)
        let lateApproval = await local.approve(info.id, now: base.addingTimeInterval(3))
        XCTAssertFalse(lateApproval)

        let expiring = DirectApprovalBroker(ttl: 2, cooldown: 0.01, grantTTL: 1)
        await expiring.setNotifier { _ in true }
        let info2 = try await expiring.request(clientID: nil, clientName: " ", peerIP: "10.0.0.8", now: base)
        XCTAssertEqual(info2.clientName, "Link client")
        let firstApproval = await expiring.approve(info2.id, now: base)
        XCTAssertTrue(firstApproval)
        let firstApprovedStatus = await expiring.status(info2.id, now: base.addingTimeInterval(0.5))
        guard case .approved(let grant) = firstApprovedStatus else {
            return XCTFail("expected approved status")
        }
        let consumed = await expiring.consumeGrant(grant, now: base.addingTimeInterval(0.6))
        XCTAssertTrue(consumed)
        let consumedAgain = await expiring.consumeGrant(grant, now: base.addingTimeInterval(0.6))
        XCTAssertFalse(consumedAgain)

        // A grant that is not consumed expires after grantTTL.
        let info3 = try await expiring.request(clientID: "deadbeef", clientName: "Peer", peerIP: "10.0.0.9", now: base.addingTimeInterval(1))
        let approvedInfo3 = await expiring.approve(info3.id, now: base.addingTimeInterval(1))
        XCTAssertTrue(approvedInfo3)
        let beforeGrantExpiry = await expiring.status(info3.id, now: base.addingTimeInterval(1.5))
        guard case .approved(let secondGrant) = beforeGrantExpiry else {
            return XCTFail("expected second approval")
        }
        let expiredGrantConsume = await expiring.consumeGrant(secondGrant, now: base.addingTimeInterval(2.1))
        XCTAssertFalse(expiredGrantConsume)
        let afterGrantExpiry = await expiring.status(info3.id, now: base.addingTimeInterval(2.2))
        XCTAssertEqual(afterGrantExpiry, .expired)
    }

    func testCLIApprovalHelperWaitsForApprovalAndReturnsGrantURL() async throws {
        let directPort = try unusedPort()
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: "J3V5W9"))
        let localBroker = try XCTUnwrap(broker)
        await localBroker.setNotifier { request in
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                _ = await localBroker.approve(request.id)
            }
            return true
        }
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:\(directPort)/"))
        let returned = await Task.detached {
            LinkCLI.requestInteractiveApproval(baseURL: baseURL, clientLabel: "Test viewer")
        }.value
        let approvedURL = try XCTUnwrap(returned)
        let components = try XCTUnwrap(URLComponents(url: approvedURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "127.0.0.1")
        XCTAssertEqual(components.port, Int(directPort))
        let grant = try XCTUnwrap(components.queryItems?.first(where: { $0.name == "token" })?.value)
        XCTAssertGreaterThanOrEqual(grant.count, 64)
        let bootstrap = try request(port: directPort, path: "/?token=\(grant)")
        XCTAssertEqual(bootstrap.status, 302)
        let cookie = try XCTUnwrap(cookiePair(bootstrap))
        XCTAssertTrue(cookie.hasPrefix("link_session="))
        XCTAssertEqual(try request(port: directPort, path: "/api/state", headers: ["Cookie": cookie]).status, 200)
    }
}
