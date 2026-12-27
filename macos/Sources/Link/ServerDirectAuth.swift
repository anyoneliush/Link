import AppKit
import Foundation

extension HostHTTPServer {
    private static let directCookieName = "link_session"
    private static let authWindowSeconds: TimeInterval = 60
    private static let authMaxFailures = 5
    private static let authMaxTrackedPeers = 256
    static let directSessionGraceSeconds: TimeInterval = 300

    // MARK: - Direct Network (LAN / VPN) Handler

    func httpResponseDirect(to request: HTTPRequest) async -> HostResponse {
        guard directConfig.enabled, !directConfig.token.isEmpty else {
            return .error("Direct Network is disabled.", status: 403)
        }
        let headers = request.headers
        guard let host = headers["host"], !host.isEmpty else {
            return .error("Direct connection required.", status: 403)
        }

        // Direct Network listener is plain HTTP exposed directly on LAN/VPN; never trust
        // client-supplied X-Forwarded-Proto or X-Forwarded-For headers.
        let origin = "http://" + host
        let peerIP = request.clientIP

        // Interactive connection approval triggered by `lk cc` on a nearby client.
        if request.path == "/api/connect/request" && request.method == "POST" {
            return await handleConnectApprovalRequest(request, peerIP: peerIP)
        }
        if request.path == "/api/connect/status" && request.method == "GET" {
            return await handleConnectApprovalStatus(request)
        }

        // Canonical one-click bootstrap: GET /?token=<one-time token>.
        // Legacy /T/<token> and /t/<token> remain accepted as aliases.
        if request.method == "GET" {
            var pathToken: String?
            if request.path.hasPrefix("/T/") || request.path.hasPrefix("/t/") {
                let candidate = String(request.path.dropFirst(3))
                if !candidate.isEmpty && !candidate.contains("/") { pathToken = candidate }
            }
            if let pathToken {
                if let retryAfter = rateLimitRetryAfter(peerIP) {
                    return rateLimitedResponse(retryAfter: retryAfter)
                }
                if await authenticateDirectCandidate(pathToken, peerIP: peerIP, allowPassword: false) {
                    clearAuthFailures(peerIP)
                    return makeSessionRedirect(cookie: makeDirectCookie(sessionID: createDirectSession()))
                }
                recordAuthFailure(peerIP)
                return HostResponse(status: 302, headers: [
                    "location": "/",
                    "cache-control": "no-store",
                    "x-frame-options": "DENY",
                    "x-content-type-options": "nosniff"
                ])
            }
            if let queryToken = request.query["token"], !queryToken.isEmpty {
                if let retryAfter = rateLimitRetryAfter(peerIP) {
                    return rateLimitedResponse(retryAfter: retryAfter)
                }
                if await authenticateDirectCandidate(queryToken, peerIP: peerIP, allowPassword: false) {
                    clearAuthFailures(peerIP)
                    return makeSessionRedirect(cookie: makeDirectCookie(sessionID: createDirectSession()))
                }
                recordAuthFailure(peerIP)
                // Fall through to the login page so a stale token can be replaced manually.
            }
        }

        // Handle POST /api/auth before checking cookie.
        if request.path == "/api/auth" && request.method == "POST" {
            guard originMatches(headers["origin"], expected: origin) else {
                return .error("Open this action from Link.", status: 403)
            }
            return await handleDirectAuth(request, peerIP: peerIP)
        }

        var authenticated = false
        var sessionID: String?
        var clearStaleCookie = false
        let now = Date()
        if let cookieValue = extractDirectCookie(request) {
            if let retryAfter = rateLimitRetryAfter(peerIP) {
                return rateLimitedResponse(retryAfter: retryAfter)
            }
            if validDirectSession(cookieValue, now: now) {
                authenticated = true
                sessionID = cookieValue
            } else {
                recordAuthFailure(peerIP)
                if let retryAfter = rateLimitRetryAfter(peerIP) {
                    return rateLimitedResponse(retryAfter: retryAfter, clearCookie: true)
                }
                clearStaleCookie = true
            }
        }
        if request.path.hasPrefix("/api/"), !authenticated {
            var extra: [String: String] = [:]
            if clearStaleCookie { extra["Set-Cookie"] = makeClearDirectCookie() }
            return .error("Authentication required.", status: 401, authRequired: true, extraHeaders: extra)
        }

        // Browsers call this only while a remote connection is actually live.
        // It extends the session indefinitely while connected; once heartbeats stop,
        // the session expires after the disconnect grace period.
        if request.path == "/api/session/heartbeat" {
            guard request.method == "POST" else { return .error("Method not supported.", status: 405) }
            guard originMatches(request.headers["origin"], expected: origin) else {
                return .error("Open this action from Link.", status: 403)
            }
            guard let sessionID, var session = directSessions[sessionID] else {
                return .error("Authentication required.", status: 401, authRequired: true, extraHeaders: ["Set-Cookie": makeClearDirectCookie()])
            }
            session.lastActive = Date()
            directSessions[sessionID] = session
            return (try? .json(["ok": true])) ?? .error("Encode error.", status: 500)
        }

        if request.path == "/api/peers" {
            return .error("Unknown endpoint.", status: 404)
        }

        let resp = await response(to: request, local: false, direct: true, origin: origin, clientIP: peerIP, hostHeader: host, inlineStatus: authenticated)
        if clearStaleCookie {
            var respHeaders = resp.headers
            respHeaders["set-cookie"] = makeClearDirectCookie()
            return HostResponse(status: resp.status, headers: respHeaders, body: resp.body, file: resp.file)
        }
        return resp
    }

    private func makeSessionRedirect(cookie: String) -> HostResponse {
        HostResponse(status: 302, headers: [
            "location": "/",
            "cache-control": "no-store",
            "referrer-policy": "no-referrer",
            "set-cookie": cookie,
            "x-frame-options": "DENY",
            "x-content-type-options": "nosniff"
        ])
    }

    private func handleConnectApprovalRequest(_ request: HTTPRequest, peerIP: String?) async -> HostResponse {
        guard let broker = directApprovalBroker else {
            return .error("Link GUI approval is unavailable. Enter the access code in the browser.", status: 503)
        }
        do {
            let body = try await request.readBodyData(maxBytes: 4096)
            let dict = (try? JSONObject.decode(body)) ?? [:]
            let clientID = dict["clientId"] as? String
            let clientName = (dict["name"] as? String) ?? Host.current().localizedName ?? "Link client"
            let info = try await broker.request(
                clientID: clientID,
                clientName: clientName,
                peerIP: peerIP ?? request.clientIP
            )
            let remaining = max(1, Int(ceil(info.expiresAt.timeIntervalSinceNow)))
            return try .json(["requestId": info.id, "expiresIn": remaining], status: 202)
        } catch let error as DirectApprovalError {
            if case .throttled(let retryAfter) = error {
                return .error(error.localizedDescription, status: 429, extraHeaders: ["Retry-After": String(retryAfter)])
            }
            let status: Int
            switch error {
            case .unavailable: status = 503
            default: status = 409
            }
            return .error(error.localizedDescription, status: status)
        } catch {
            return .error("Invalid connection request.", status: 400)
        }
    }

    private func handleConnectApprovalStatus(_ request: HTTPRequest) async -> HostResponse {
        guard let broker = directApprovalBroker else {
            return .error("Link GUI approval is unavailable.", status: 503)
        }
        guard let id = request.query["request"], !id.isEmpty else {
            return .error("Missing request id.", status: 400)
        }
        switch await broker.status(id) {
        case .pending:
            return (try? .json(["status": "pending"])) ?? .error("Encode error.", status: 500)
        case .approved(let grant):
            return (try? .json(["status": "approved", "grant": grant])) ?? .error("Encode error.", status: 500)
        case .denied:
            return (try? .json(["status": "denied"])) ?? .error("Encode error.", status: 500)
        case .expired:
            return (try? .json(["status": "expired"])) ?? .error("Encode error.", status: 500)
        case .consumed:
            return (try? .json(["status": "consumed"])) ?? .error("Encode error.", status: 500)
        }
    }

    private func rateLimitRetryAfter(_ peerIP: String) -> Int? {
        let now = Date()
        let recentPeer = (authFailures[peerIP] ?? []).filter { now.timeIntervalSince($0) < Self.authWindowSeconds }
        authFailures[peerIP] = recentPeer.isEmpty ? nil : recentPeer

        guard recentPeer.count >= Self.authMaxFailures, let oldest = recentPeer.first else {
            return nil
        }
        let remaining = Int(ceil(Self.authWindowSeconds - now.timeIntervalSince(oldest)))
        return max(1, min(Int(Self.authWindowSeconds), remaining))
    }

    private func rateLimitedResponse(retryAfter: Int, clearCookie: Bool = false) -> HostResponse {
        var extra = ["Retry-After": String(retryAfter)]
        if clearCookie { extra["Set-Cookie"] = makeClearDirectCookie() }
        return .error(
            "Too many failed attempts. Try again in a minute.",
            status: 429,
            authRequired: true,
            extraHeaders: extra
        )
    }

    private func recordAuthFailure(_ peerIP: String) {
        let now = Date()
        if authFailures[peerIP] == nil && authFailures.count >= Self.authMaxTrackedPeers {
            for (ip, stamps) in authFailures {
                let kept = stamps.filter { now.timeIntervalSince($0) < Self.authWindowSeconds }
                authFailures[ip] = kept.isEmpty ? nil : kept
            }
            if authFailures.count >= Self.authMaxTrackedPeers,
               let oldestIP = authFailures.min(by: { ($0.value.last ?? .distantPast) < ($1.value.last ?? .distantPast) })?.key {
                authFailures.removeValue(forKey: oldestIP)
            }
        }
        var recent = (authFailures[peerIP] ?? []).filter { now.timeIntervalSince($0) < Self.authWindowSeconds }
        recent.append(now)
        authFailures[peerIP] = recent
    }

    private func clearAuthFailures(_ peerIP: String) {
        authFailures[peerIP] = nil
    }

    func clearAllAuthFailures() {
        authFailures.removeAll()
    }

    private func handleDirectAuth(_ request: HTTPRequest, peerIP: String) async -> HostResponse {
        if let retryAfter = rateLimitRetryAfter(peerIP) {
            return rateLimitedResponse(retryAfter: retryAfter)
        }
        guard directConfig.enabled else {
            return .error("Direct access has expired.", status: 401, authRequired: true)
        }
        let body: Data
        do {
            body = try await request.readBodyData(maxBytes: 4096)
        } catch HTTPBodyError.payloadTooLarge {
            return .error("Request body too large.", status: 413, authRequired: true)
        } catch {
            return .error("Enter the access code to connect.", status: 400, authRequired: true)
        }
        guard let dict = try? JSONObject.decode(body), let token = dict["token"] as? String else {
            return .error("Enter the access code to connect.", status: 400, authRequired: true)
        }
        if let retryAfter = rateLimitRetryAfter(peerIP) {
            return rateLimitedResponse(retryAfter: retryAfter)
        }
        let candidate = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard await authenticateDirectCandidate(candidate, peerIP: peerIP, allowPassword: true) else {
            recordAuthFailure(peerIP)
            return .error("Incorrect passcode.", status: 401, authRequired: true)
        }
        clearAuthFailures(peerIP)
        let sid = createDirectSession()
        do {
            return try .json(["ok": true], status: 200, extraHeaders: [
                "Set-Cookie": makeDirectCookie(sessionID: sid)
            ])
        } catch {
            return .error(error.localizedDescription, status: 500)
        }
    }

    /// Accept either the current rotating one-time token (consumes/rotates it)
    /// an optional persistent password (never rotates), or an approval grant
    /// produced by an interactive notification approval.
    private func authenticateDirectCandidate(_ candidate: String, peerIP: String, allowPassword: Bool) async -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if DirectNetworkConfig.tokenMatches(trimmed, expected: directConfig.token) {
            return await rotateConsumedDirectToken()
        }
        if allowPassword, !directConfig.password.isEmpty,
           DirectNetworkConfig.constantTimeEqual(trimmed, directConfig.password) {
            return true
        }
        if let broker = directApprovalBroker, await broker.consumeGrant(trimmed) {
            return true
        }
        return false
    }

    private func rotateConsumedDirectToken() async -> Bool {
        let oldToken = directConfig.token
        var next = directConfig
        next.token = DirectNetworkConfig.generateToken()
        directConfig.token = next.token
        if let onDirectTokenRotated {
            do {
                try await onDirectTokenRotated(next)
            } catch {
                if directConfig.token == next.token { directConfig.token = oldToken }
                return false
            }
        }
        return true
    }

    private func createDirectSession(now: Date = Date()) -> String {
        let id = LocalKeyStore.generateKey()
        directSessions[id] = DirectSession(id: id, lastActive: now)
        return id
    }

    private func validDirectSession(_ id: String, now: Date = Date()) -> Bool {
        directSessions = directSessions.filter { now.timeIntervalSince($0.value.lastActive) <= directSessionGrace }
        return directSessions[id] != nil
    }

    func expireDirectSessions(now: Date = Date()) {
        directSessions = directSessions.filter { now.timeIntervalSince($0.value.lastActive) <= directSessionGrace }
    }

    func refreshDirectSession(_ id: String, now: Date = Date()) -> Bool {
        guard var session = directSessions[id],
              now.timeIntervalSince(session.lastActive) <= directSessionGrace else { return false }
        session.lastActive = now
        directSessions[id] = session
        return true
    }

    private func extractDirectCookie(_ request: HTTPRequest) -> String? {
        guard let cookieHeader = request.headers["cookie"] else { return nil }
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            if trimmed[..<eq] == Self.directCookieName {
                return String(trimmed[trimmed.index(after: eq)...])
            }
        }
        return nil
    }

    private func makeDirectCookie(sessionID: String) -> String {
        "\(Self.directCookieName)=\(sessionID); HttpOnly; SameSite=Lax; Path=/; Max-Age=31536000"
    }

    private func makeClearDirectCookie() -> String {
        "\(Self.directCookieName)=; HttpOnly; SameSite=Lax; Path=/; Max-Age=0"
    }
}
