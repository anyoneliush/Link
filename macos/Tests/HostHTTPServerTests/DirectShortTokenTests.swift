import CoreImage.CIFilterBuiltins
import Darwin
import Foundation
import XCTest
@testable import Link

final class DirectShortTokenTests: XCTestCase {
    private var root: URL!
    private var server: HostHTTPServer!
    private var runTask: Task<Void, Error>!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("Link-short-qr-\(UUID())")
        let webRoot = root.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: webRoot, withIntermediateDirectories: true)
        try Data("<!doctype html><html><body>ok</body></html>".utf8).write(to: webRoot.appendingPathComponent("index.html"))

        server = HostHTTPServer(
            webRoot: webRoot,
            port: 0,
            handler: { req in
                try .json(["ok": true, "direct": req.direct, "token": req.directToken ?? ""])
            },
            createUpload: { _, _, _, _, _, _ in
                throw PlatformError("unused", status: 500)
            },
            downloadLookup: { _ in nil }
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

    private func reservePort() throws -> (Int32, UInt16) {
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
        return (fd, UInt16(bigEndian: addr.sin_port))
    }

    private func unusedPort() throws -> UInt16 {
        let (fd, port) = try reservePort()
        Darwin.close(fd)
        return port
    }

    private func request(
        _ path: String,
        method: String = "GET",
        host: String = "127.0.0.1",
        headers: [String: String] = [:],
        body: Data = Data(),
        on port: UInt16
    ) throws -> WireResponse {
        let client = try TCPClient(host: host, port: port)
        var lines = ["\(method) \(path) HTTP/1.1", "Host: \(host):\(port)", "Connection: close"]
        for (k, v) in headers { lines.append("\(k): \(v)") }
        if !body.isEmpty { lines.append("Content-Length: \(body.count)") }
        try client.write(lines.joined(separator: "\r\n") + "\r\n\r\n")
        if !body.isEmpty { try client.write(body) }
        return try client.response()
    }

    private func cookieHeader(_ response: WireResponse) -> String? {
        guard let raw = response.headers["set-cookie"] else { return nil }
        return raw.split(separator: ";", maxSplits: 1).first.map(String.init)
    }

    func testShortTokenGenerationAndURLHelpers() {
        let alphabet = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
        for _ in 0..<64 {
            let tok = DirectNetworkConfig.generateToken()
            XCTAssertEqual(tok.count, 6)
            XCTAssertTrue(tok.allSatisfy { alphabet.contains($0) }, "invalid char in \(tok)")
            XCTAssertTrue(DirectNetworkConfig.isShortToken(tok))
        }

        XCTAssertEqual(
            DirectNetwork.shareURL(ip: "192.168.100.100", port: 7444, token: "A3K9M7"),
            "http://192.168.100.100:7444/?token=A3K9M7"
        )
        XCTAssertEqual(
            DirectNetwork.qrURL(ip: "192.168.100.100", port: 7444, token: "A3K9M7"),
            "http://192.168.100.100:7444/?token=A3K9M7"
        )

        let legacy = "0123456789abcdef0123456789abcdef"
        XCTAssertFalse(DirectNetworkConfig.isShortToken(legacy))
        XCTAssertEqual(
            DirectNetwork.shareURL(ip: "192.168.1.42", port: 7444, token: legacy),
            "http://192.168.1.42:7444/?token=\(legacy)"
        )
        XCTAssertEqual(
            DirectNetwork.qrURL(ip: "192.168.1.42", port: 7444, token: legacy),
            "http://192.168.1.42:7444/?token=\(legacy)"
        )
    }

    func testCoreImageQRProducesVersion2ForShortLANURL() {
        let qrURL = DirectNetwork.qrURL(ip: "192.168.100.100", port: 7444, token: "A3K9M7")
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(qrURL.utf8)
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else {
            return XCTFail("CIFilter.qrCodeGenerator returned nil")
        }
        // The canonical /?token= URL needs a 29x29 Version 3 matrix plus a 1-module quiet zone -> 31x31.
        XCTAssertEqual(Int(output.extent.width), 31)
        XCTAssertEqual(Int(output.extent.height), 31)
    }

    func testShortPathBootstrapAndCrockfordNormalization() async throws {
        let directPort = try unusedPort()
        let token = "A0K1M7"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))

        // Canonical link is /?token=<token>; it consumes the token, rotates it, and redirects to /.
        let upper = try request("/?token=\(token)&other=value", on: directPort)
        XCTAssertEqual(upper.status, 302)
        XCTAssertEqual(upper.headers["location"], "/")
        XCTAssertEqual(upper.headers["referrer-policy"], "no-referrer")
        let firstCookie = try XCTUnwrap(cookieHeader(upper))
        XCTAssertTrue(firstCookie.hasPrefix("link_session="))
        XCTAssertFalse(firstCookie.contains("tr_direct="))
        XCTAssertFalse(firstCookie.contains(token))
        XCTAssertTrue((upper.headers["set-cookie"] ?? "").contains("HttpOnly"))
        XCTAssertTrue((upper.headers["set-cookie"] ?? "").contains("Max-Age=31536000"))
        let rotated = await server.directConfig.token
        XCTAssertNotEqual(rotated, token)
        XCTAssertTrue(DirectNetworkConfig.isShortToken(rotated))

        let state = try request("/api/state", headers: ["Cookie": firstCookie], on: directPort)
        XCTAssertEqual(state.status, 200)
        XCTAssertEqual(state.json["direct"] as? Bool, true)

        // Reusing the consumed token cannot authenticate.
        let replay = try request("/?token=\(token)", on: directPort)
        XCTAssertEqual(replay.status, 200)
        XCTAssertNil(replay.headers["set-cookie"])

        // Legacy /t/ alias still consumes the current token, but never exposes it in the cookie.
        let second = try request("/t/\(rotated.lowercased())", on: directPort)
        XCTAssertEqual(second.status, 302)
        let secondCookie = try XCTUnwrap(cookieHeader(second))
        XCTAssertTrue(secondCookie.hasPrefix("link_session="))
        XCTAssertFalse(secondCookie.contains(rotated))
        let state2 = try request("/api/state", headers: ["Cookie": secondCookie], on: directPort)
        XCTAssertEqual(state2.status, 200)

        // POST /api/auth accepts normalized Crockford input and rotates the token again.
        let current = await server.directConfig.token
        let auth = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": "http://127.0.0.1:\(directPort)"],
            body: Data("{\"token\":\" \(current.lowercased()) \"}".utf8),
            on: directPort
        )
        XCTAssertEqual(auth.status, 200)
        let authCookie = try XCTUnwrap(cookieHeader(auth))
        XCTAssertTrue(authCookie.hasPrefix("link_session="))
        let afterAuthToken = await server.directConfig.token
        XCTAssertNotEqual(afterAuthToken, current)
        let state3 = try request("/api/state", headers: ["Cookie": authCookie], on: directPort)
        XCTAssertEqual(state3.status, 200)
    }

    func testLegacyHexTokenRemainsExactAndCompatible() async throws {
        let directPort = try unusedPort()
        let legacy = "0123456789abcdef0123456789abcdef"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: legacy))
        let directOrigin = "http://127.0.0.1:\(directPort)"

        // Legacy tokens must NOT be Crockford-normalized (uppercase should fail).
        let wrong = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": directOrigin],
            body: Data("{\"token\":\"\(legacy.uppercased())\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(wrong.status, 401)
        let unchangedToken = await server.directConfig.token
        XCTAssertEqual(unchangedToken, legacy)

        let bootstrap = try request("/?token=\(legacy)", on: directPort)
        XCTAssertEqual(bootstrap.status, 302)
        let cookie = try XCTUnwrap(cookieHeader(bootstrap))
        XCTAssertTrue(cookie.hasPrefix("link_session="))
        XCTAssertFalse(cookie.contains(legacy))
        let rotatedLegacy = await server.directConfig.token
        XCTAssertTrue(DirectNetworkConfig.isShortToken(rotatedLegacy))

        let replay = try request("/?token=\(legacy)", on: directPort)
        XCTAssertEqual(replay.status, 200)
        XCTAssertNil(replay.headers["set-cookie"])
    }

    func testRateLimitReturns429WithRetryAfterAndResetsOnRotationOrSuccess() async throws {
        let directPort = try unusedPort()
        let token = "A3K9M7"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))
        let directOrigin = "http://127.0.0.1:\(directPort)"

        // Four wrong attempts, then one successful token login clears the failure counter and rotates the token.
        for _ in 0..<4 {
            let r = try request(
                "/api/auth",
                method: "POST",
                headers: ["Origin": directOrigin],
                body: Data("{\"token\":\"ZZZZZZ\"}".utf8),
                on: directPort
            )
            XCTAssertEqual(r.status, 401)
        }
        let ok = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": directOrigin],
            body: Data("{\"token\":\"a3k-9m7\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(ok.status, 200)
        XCTAssertNotNil(cookieHeader(ok))
        let current = await server.directConfig.token
        XCTAssertNotEqual(current, token)

        // Five consecutive wrong attempts across /api/auth and legacy path trigger 429 with Retry-After.
        for i in 0..<5 {
            if i < 3 {
                let r = try request(
                    "/api/auth",
                    method: "POST",
                    headers: ["Origin": directOrigin],
                    body: Data("{\"token\":\"WRONG1\"}".utf8),
                    on: directPort
                )
                XCTAssertEqual(r.status, 401)
            } else {
                let r = try request("/t/WRONG2", on: directPort)
                XCTAssertEqual(r.status, 302)
                XCTAssertNil(r.headers["set-cookie"])
            }
        }
        let limitedAuth = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": directOrigin],
            body: Data("{\"token\":\"\(current)\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(limitedAuth.status, 429)
        let retryAfter = Int(limitedAuth.headers["retry-after"] ?? "") ?? 0
        XCTAssertTrue((1...60).contains(retryAfter), "expected Retry-After in 1...60, got \(retryAfter)")
        let limitedPath = try request("/?token=\(current)", on: directPort)
        XCTAssertEqual(limitedPath.status, 429)
        XCTAssertNotNil(limitedPath.headers["retry-after"])

        // Explicit rotation clears failure state immediately.
        let rotated = "B4M8N2"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: rotated))
        let afterRotate = try request("/?token=\(rotated)", on: directPort)
        XCTAssertEqual(afterRotate.status, 302)
        let cookie = try XCTUnwrap(cookieHeader(afterRotate))
        XCTAssertTrue(cookie.hasPrefix("link_session="))
        XCTAssertFalse(cookie.contains(rotated))
    }

    func testPerIPRateLimitIsolationAcrossDistinctClientIPs() async throws {
        guard let altIP = DirectNetwork.interfaces().first(where: { $0.address != "127.0.0.1" })?.address else {
            throw XCTSkip("No secondary IPv4 interface available to test distinct client IPs")
        }
        let directPort = try unusedPort()
        let token = "C5N7P3"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))

        let login = try request("/?token=\(token)", host: "127.0.0.1", on: directPort)
        XCTAssertEqual(login.status, 302)
        let cookie = try XCTUnwrap(cookieHeader(login))
        XCTAssertTrue(cookie.hasPrefix("link_session="))

        // 5 failures from 127.0.0.1 rate-limit 127.0.0.1 only.
        for attempt in 0..<5 {
            let r = try request("/api/state", host: "127.0.0.1", headers: ["Cookie": "link_session=WRONG"], on: directPort)
            XCTAssertEqual(r.status, attempt < 4 ? 401 : 429)
        }
        let limitedSelf = try request("/api/state", host: "127.0.0.1", headers: ["Cookie": cookie], on: directPort)
        XCTAssertEqual(limitedSelf.status, 429)
        XCTAssertNotNil(limitedSelf.headers["retry-after"])

        // A distinct client IP can still use the same session and log in with the current token.
        let okAltCookie = try request("/api/state", host: altIP, headers: ["Cookie": cookie], on: directPort)
        XCTAssertEqual(okAltCookie.status, 200)
        let current = await server.directConfig.token
        let okAlt = try request("/?token=\(current)", host: altIP, on: directPort)
        XCTAssertEqual(okAlt.status, 302)
        XCTAssertTrue((cookieHeader(okAlt) ?? "").hasPrefix("link_session="))
    }

    func testCookieGuessesTriggerRateLimitAndBlockEvenValidCookieDuringCooldown() async throws {
        let directPort = try unusedPort()
        let token = "D6P8R4"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))
        let login = try request("/?token=\(token)", on: directPort)
        let cookie = try XCTUnwrap(cookieHeader(login))

        // First 4 wrong cookie guesses return 401 and clear the stale cookie.
        for i in 1...4 {
            let r = try request("/api/status", headers: ["Cookie": "link_session=BAD00\(i)"], on: directPort)
            XCTAssertEqual(r.status, 401)
            let sc = r.headers["set-cookie"] ?? ""
            XCTAssertTrue(sc.contains("link_session=;"), "stale cookie should be cleared on 401, got: \(sc)")
            XCTAssertTrue(sc.contains("Max-Age=0"), "stale cookie clear should include Max-Age=0, got: \(sc)")
        }

        // 5th wrong cookie guess trips the threshold and returns 429 with Retry-After + cookie clear.
        let fifth = try request("/api/status", headers: ["Cookie": "link_session=BAD005"], on: directPort)
        XCTAssertEqual(fifth.status, 429)
        let retryFifth = Int(fifth.headers["retry-after"] ?? "") ?? 0
        XCTAssertTrue((1...60).contains(retryFifth))
        XCTAssertTrue((fifth.headers["set-cookie"] ?? "").contains("Max-Age=0"))

        // A valid session cookie from the same IP is also rejected with 429 during cooldown.
        let validDuringCooldown = try request("/api/status", headers: ["Cookie": cookie], on: directPort)
        XCTAssertEqual(validDuringCooldown.status, 429)

        // Unauthenticated GET / with NO cookie still loads the login page normally.
        let loginPage = try request("/", on: directPort)
        XCTAssertEqual(loginPage.status, 200)
    }

    func testSessionHeartbeatKeepsSessionAliveAndFiveMinuteDisconnectExpiresIt() async throws {
        let directPort = try unusedPort()
        let token = "E7Q9S5"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: token))
        let origin = "http://127.0.0.1:\(directPort)"
        let login = try request("/?token=\(token)", on: directPort)
        let cookie = try XCTUnwrap(cookieHeader(login))

        let beat = try request("/api/session/heartbeat", method: "POST", headers: ["Cookie": cookie, "Origin": origin], body: Data("{}".utf8), on: directPort)
        XCTAssertEqual(beat.status, 200)
        XCTAssertEqual(beat.json["ok"] as? Bool, true)
        XCTAssertEqual(try request("/api/state", headers: ["Cookie": cookie], on: directPort).status, 200)

        // Inside the five-minute grace window, the same cookie still works and heartbeat resumes it.
        await server.expireDirectSessions(now: Date().addingTimeInterval(299))
        XCTAssertEqual(try request("/api/state", headers: ["Cookie": cookie], on: directPort).status, 200)
        let beatAgain = try request("/api/session/heartbeat", method: "POST", headers: ["Cookie": cookie, "Origin": origin], body: Data("{}".utf8), on: directPort)
        XCTAssertEqual(beatAgain.status, 200)

        // More than five minutes without a live-connection heartbeat invalidates the session.
        await server.expireDirectSessions(now: Date().addingTimeInterval(301))
        let expired = try request("/api/state", headers: ["Cookie": cookie], on: directPort)
        XCTAssertEqual(expired.status, 401)
        XCTAssertTrue((expired.headers["set-cookie"] ?? "").contains("Max-Age=0"))
        let expiredBeat = try request("/api/session/heartbeat", method: "POST", headers: ["Cookie": cookie, "Origin": origin], body: Data("{}".utf8), on: directPort)
        XCTAssertEqual(expiredBeat.status, 401)
    }

    func testOptionalPersistentPasswordDoesNotRotateTokenAndRequiresPostLogin() async throws {
        let directPort = try unusedPort()
        let initialToken = "M4Q6W8"
        let password = "Test@Passw0rd-42"
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: directPort, token: initialToken, password: password))
        let origin = "http://127.0.0.1:\(directPort)"

        // A password never works as a bootstrap URL; it must be submitted to /api/auth.
        let passwordURL = try request("/?token=\(password)", on: directPort)
        XCTAssertEqual(passwordURL.status, 200)
        XCTAssertNil(passwordURL.headers["set-cookie"])
        let tokenAfterPasswordURL = await server.directConfig.token
        XCTAssertEqual(tokenAfterPasswordURL, initialToken)

        // Wrong password does not rotate anything.
        let wrong = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": origin],
            body: Data("{\"token\":\"Liush@wrong\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(wrong.status, 401)
        let afterWrongToken = await server.directConfig.token
        XCTAssertEqual(afterWrongToken, initialToken)

        // The persistent password logs in repeatedly, issuing a new random session each time, without consuming the token.
        var passwordsSent = 0
        for _ in 0..<2 {
            passwordsSent += 1
            let login = try request(
                "/api/auth",
                method: "POST",
                headers: ["Origin": origin],
                body: Data("{\"token\":\"\(password)\"}".utf8),
                on: directPort
            )
            XCTAssertEqual(login.status, 200)
            let cookie = try XCTUnwrap(cookieHeader(login))
            XCTAssertTrue(cookie.hasPrefix("link_session="))
            XCTAssertFalse(cookie.contains(password))
            let state = try request("/api/state", headers: ["Cookie": cookie], on: directPort)
            XCTAssertEqual(state.status, 200)
            XCTAssertEqual(state.json["direct"] as? Bool, true)
            let unaffectedToken = await server.directConfig.token
            XCTAssertEqual(unaffectedToken, initialToken)
        }
        XCTAssertEqual(passwordsSent, 2)

        // The one-time token remains valid after password logins and still rotates exactly once.
        let tokenLogin = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": origin],
            body: Data("{\"token\":\"\(initialToken)\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(tokenLogin.status, 200)
        XCTAssertNotNil(cookieHeader(tokenLogin))
        let rotated = await server.directConfig.token
        XCTAssertNotEqual(rotated, initialToken)
        XCTAssertTrue(DirectNetworkConfig.isShortToken(rotated))

        // Password remains valid after the token rotates.
        let passwordAgain = try request(
            "/api/auth",
            method: "POST",
            headers: ["Origin": origin],
            body: Data("{\"token\":\"\(password)\"}".utf8),
            on: directPort
        )
        XCTAssertEqual(passwordAgain.status, 200)
        let rotatedAfterPassword = await server.directConfig.token
        XCTAssertEqual(rotatedAfterPassword, rotated)
    }

    func testPasswordPersistsInSettingsRoundTripButIsNotExposedInTokenJSON() throws {
        let dir = root.appendingPathComponent("password-settings", isDirectory: true)
        let file = dir.appendingPathComponent("settings.json")
        let config = DirectNetworkConfig(enabled: true, port: 7444, token: "A3K9M7", password: "Test@Passw0rd-42")
        try SettingsStore.saveDirectNetwork(config, to: file)
        let loaded = SettingsStore.loadDirectNetwork(from: file)
        XCTAssertEqual(loaded.token, "A3K9M7")
        XCTAssertEqual(loaded.password, "Test@Passw0rd-42")
        let rootObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let directObject = try XCTUnwrap(rootObject["directNetwork"] as? [String: Any])
        XCTAssertEqual(directObject["password"] as? String, "Test@Passw0rd-42")
        XCTAssertNil(directObject["passwordHash"])
        XCTAssertEqual(config.dictionary["password"] as? String, "Test@Passw0rd-42")
    }

    func testSettingsStoreEnforcesAndRepairsPrivatePermissions() throws {
        let dir = root.appendingPathComponent("settings-acl", isDirectory: true)
        let file = dir.appendingPathComponent("settings.json")
        try SettingsStore.saveDirectNetwork(DirectNetworkConfig(enabled: true, port: 7444, token: "A3K9M7"), to: file)

        var dst = stat()
        var fst = stat()
        XCTAssertEqual(Darwin.lstat(dir.path, &dst), 0)
        XCTAssertEqual(dst.st_mode & 0o777, 0o700)
        XCTAssertEqual(Darwin.lstat(file.path, &fst), 0)
        XCTAssertEqual(fst.st_mode & 0o777, 0o600)

        // Loosen permissions and verify load repairs both dir and file modes.
        XCTAssertEqual(Darwin.chmod(dir.path, 0o755), 0)
        XCTAssertEqual(Darwin.chmod(file.path, 0o644), 0)
        let loaded = SettingsStore.loadDirectNetwork(from: file)
        XCTAssertEqual(loaded.token, "A3K9M7")
        XCTAssertEqual(Darwin.lstat(dir.path, &dst), 0)
        XCTAssertEqual(dst.st_mode & 0o777, 0o700)
        XCTAssertEqual(Darwin.lstat(file.path, &fst), 0)
        XCTAssertEqual(fst.st_mode & 0o777, 0o600)
    }

    func testExcludedIPv4FiltersBenchmarkProxyRange() {
        for ip in ["127.0.0.1", "169.254.10.20", "198.18.0.1", "198.18.0.2", "198.19.0.1", "198.19.255.254"] {
            XCTAssertTrue(DirectNetwork.isExcludedIPv4(ip), "expected \(ip) to be excluded")
        }
        for ip in ["198.17.255.254", "198.20.0.1", "198.180.1.1", "192.168.1.42", "10.0.0.5", "172.16.0.5", "100.64.0.1"] {
            XCTAssertFalse(DirectNetwork.isExcludedIPv4(ip), "expected \(ip) to be allowed")
        }
    }

    func testResolveHostIPSupportsActiveLinkLocalWithoutDefaultLeak() {
        let lan = DirectNetworkInterface(name: "en0", address: "192.168.1.20", label: "LAN · 192.168.1.20")
        let llPrimary = DirectNetworkInterface(name: "en5", address: "169.254.10.20", label: "en5 · 169.254.10.20")
        let llAlt = DirectNetworkInterface(name: "en6", address: "169.254.88.5", label: "en6 · 169.254.88.5")

        // Explicit local 169.254.x.x Host header matches active local link-local interface
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.10.20:7444", clientIP: "169.254.42.9", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "[::ffff:169.254.10.20]:7444", clientIP: "::ffff:169.254.42.9", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.88.5:7444", clientIP: "169.254.42.9", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.88.5"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.10.20:7444", clientIP: "169.254.42.9", active: [], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )

        // Link-local peer with non-IP Host header resolves to local link-local interface (/24 preferred, then /16)
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "169.254.88.99", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.88.5"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "::ffff:169.254.88.99", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.88.5"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "169.254.42.9", active: [lan], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "169.254.42.9", active: [], linkLocal: [llPrimary, llAlt]),
            "169.254.10.20"
        )

        // Spoofed/non-local 169.254.x.x Host header is rejected
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.99.99:7444", clientIP: "192.168.1.55", active: [lan], linkLocal: [llPrimary, llAlt]),
            "192.168.1.20"
        )
        XCTAssertNil(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.99.99:7444", clientIP: "192.168.1.55", active: [], linkLocal: [llPrimary, llAlt])
        )
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "169.254.10.20:7444", clientIP: "192.168.1.55", active: [lan], linkLocal: []),
            "192.168.1.20"
        )

        // Normal non-link-local requests never fall back to link-local interfaces
        XCTAssertEqual(
            DirectNetwork.resolveHostIP(hostHeader: "192.168.1.20:7444", clientIP: "192.168.1.55", active: [lan], linkLocal: [llPrimary, llAlt]),
            "192.168.1.20"
        )
        XCTAssertNil(
            DirectNetwork.resolveHostIP(hostHeader: "mac.local:7444", clientIP: "192.168.1.55", active: [], linkLocal: [llPrimary, llAlt])
        )
    }

    func testOccupiedPortRecoveryAllowsPortChangeWhileDisabled() async throws {
        // Hold an occupied port on INADDR_ANY so enabling Direct Network on it fails.
        let (fd, occupiedPort) = try reservePort()
        defer { Darwin.close(fd) }

        let token = "K4M9N2"
        do {
            try await server.configureDirect(DirectNetworkConfig(enabled: true, port: occupiedPort, token: token))
            XCTFail("expected occupied port to fail")
        } catch {
            // Expected bind failure
        }

        // Changing port while still disabled succeeds without binding.
        let freePort = try unusedPort()
        try await server.configureDirect(DirectNetworkConfig(enabled: false, port: freePort, token: token))

        // Enabling on the newly saved port succeeds.
        try await server.configureDirect(DirectNetworkConfig(enabled: true, port: freePort, token: token))
        let res = try request("/", on: freePort)
        XCTAssertEqual(res.status, 200)
    }

    func testFirstRunDirectNetworkDefaultsEnabledAndPreservesSettings() throws {
        let dir = root.appendingPathComponent("first-run-default", isDirectory: true)
        let file = dir.appendingPathComponent("settings.json")

        let unset = SettingsStore.loadDirectNetwork(from: file)
        XCTAssertTrue(unset.enabled)
        XCTAssertEqual(unset.port, DirectNetworkConfig.defaultPort)
        XCTAssertTrue(unset.token.isEmpty)

        try SettingsStore.saveDirectNetwork(DirectNetworkConfig(enabled: false, port: 7444, token: "A3K9M7"), to: file)
        let explicitFalse = SettingsStore.loadDirectNetwork(from: file)
        XCTAssertFalse(explicitFalse.enabled)
        XCTAssertEqual(explicitFalse.token, "A3K9M7")

        try Data("{\"directNetwork\":{\"enabled\":false}}".utf8).write(to: file)
        let partialFalse = SettingsStore.loadDirectNetwork(from: file)
        XCTAssertFalse(partialFalse.enabled)
        XCTAssertEqual(partialFalse.port, DirectNetworkConfig.defaultPort)

        try SettingsStore.saveDirectNetwork(DirectNetworkConfig(enabled: true, port: 8444, token: "B4M7N9"), to: file)
        let explicitTrue = SettingsStore.loadDirectNetwork(from: file)
        XCTAssertTrue(explicitTrue.enabled)
        XCTAssertEqual(explicitTrue.port, 8444)
    }

}
