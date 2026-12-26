import Foundation
import Security

struct DirectConnectRequest: Sendable, Equatable {
    let id: String
    let clientID: String?
    let clientName: String
    let peerIP: String
    let expiresAt: Date
}

enum DirectApprovalStatus: Sendable, Equatable {
    case pending
    case approved(grant: String)
    case denied
    case expired
    case consumed
}

enum DirectApprovalError: LocalizedError, Sendable {
    case unavailable
    case throttled(retryAfter: Int)
    case tooManyPending

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "Link GUI approval is unavailable. Enter the access token in the browser."
        case .throttled:
            return "A connection request was just sent. Wait a moment and try again."
        case .tooManyPending:
            return "Too many connection requests are waiting for approval."
        }
    }
}

/// In-memory broker for interactive "approve on the target Mac" requests.
/// Pending requests, approved grants, and denial state disappear when the host stops.
actor DirectApprovalBroker {
    struct Entry {
        let info: DirectConnectRequest
        var status: DirectApprovalStatus
        let expiresAt: Date
    }

    let ttl: TimeInterval
    let cooldown: TimeInterval
    let grantTTL: TimeInterval
    let maxPending: Int
    private var entries: [String: Entry] = [:]
    private var lastRequestByPeer: [String: Date] = [:]
    private var grants: [String: Date] = [:]
    private var notifier: (@Sendable (DirectConnectRequest) async -> Bool)?

    init(ttl: TimeInterval = 90, cooldown: TimeInterval = 3, grantTTL: TimeInterval = 30, maxPending: Int = 8) {
        self.ttl = ttl
        self.cooldown = cooldown
        self.grantTTL = grantTTL
        self.maxPending = maxPending
    }

    func setNotifier(_ notifier: (@Sendable (DirectConnectRequest) async -> Bool)?) {
        self.notifier = notifier
    }

    private static func randomHex(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess { return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
        let hex = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(count * 2)
        for byte in bytes {
            out.append(hex[Int(byte >> 4)])
            out.append(hex[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func prune(now: Date) {
        for (id, entry) in entries where entry.expiresAt <= now {
            entries.removeValue(forKey: id)
        }
        for (grant, expiresAt) in grants where expiresAt <= now {
            grants.removeValue(forKey: grant)
        }
        for (peer, date) in lastRequestByPeer where now.timeIntervalSince(date) > max(cooldown, ttl) {
            lastRequestByPeer.removeValue(forKey: peer)
        }
    }

    private func expirePending(now: Date) {
        for (id, entry) in entries where entry.expiresAt <= now {
            if case .pending = entry.status {
                entries.removeValue(forKey: id)
            }
        }
    }

    func request(
        clientID: String?,
        clientName: String?,
        peerIP: String,
        now: Date = Date()
    ) async throws -> DirectConnectRequest {
        prune(now: now)
        expirePending(now: now)

        let peer = peerIP.lowercased()
        if let existing = entries.values.first(where: { $0.info.peerIP == peer && $0.status == .pending }) {
            return existing.info
        }
        if let previous = lastRequestByPeer[peer], now.timeIntervalSince(previous) < cooldown {
            let remaining = Int(ceil(cooldown - now.timeIntervalSince(previous)))
            throw DirectApprovalError.throttled(retryAfter: max(1, remaining))
        }
        let pendingCount = entries.values.filter {
            if case .pending = $0.status { return true }
            return false
        }.count
        guard pendingCount < maxPending else { throw DirectApprovalError.tooManyPending }

        let trimmedName = (clientName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let safeName = String(trimmedName.prefix(64))
        let info = DirectConnectRequest(
            id: Self.randomHex(16),
            clientID: ClientIdentity.normalize(clientID),
            clientName: safeName.isEmpty ? "Link client" : safeName,
            peerIP: peer,
            expiresAt: now.addingTimeInterval(ttl)
        )
        lastRequestByPeer[peer] = now
        guard let notifier else { throw DirectApprovalError.unavailable }
        entries[info.id] = Entry(info: info, status: .pending, expiresAt: info.expiresAt)
        let presented = await notifier(info)
        guard presented else {
            entries.removeValue(forKey: info.id)
            throw DirectApprovalError.unavailable
        }
        return info
    }

    func status(_ id: String, now: Date = Date()) -> DirectApprovalStatus {
        prune(now: now)
        guard let entry = entries[id] else { return .expired }
        if entry.expiresAt <= now {
            if case .pending = entry.status { entries.removeValue(forKey: id) }
            return .expired
        }
        if case .approved(let grant) = entry.status, grants[grant] == nil {
            entries[id]?.status = .expired
            return .expired
        }
        return entry.status
    }

    @discardableResult
    func approve(_ id: String, now: Date = Date()) -> Bool {
        prune(now: now)
        guard var entry = entries[id], entry.expiresAt > now,
              case .pending = entry.status else { return false }
        let grant = Self.randomHex(32)
        grants[grant] = now.addingTimeInterval(grantTTL)
        entry.status = .approved(grant: grant)
        entries[id] = entry
        return true
    }

    @discardableResult
    func deny(_ id: String, now: Date = Date()) -> Bool {
        prune(now: now)
        guard var entry = entries[id], entry.expiresAt > now,
              case .pending = entry.status else { return false }
        entry.status = .denied
        entries[id] = entry
        return true
    }

    func consumeGrant(_ grant: String, now: Date = Date()) -> Bool {
        prune(now: now)
        guard let expiresAt = grants[grant], expiresAt > now else { return false }
        grants.removeValue(forKey: grant)
        for (id, var entry) in entries {
            if case .approved(let existingGrant) = entry.status, existingGrant == grant {
                entry.status = .consumed
                entries[id] = entry
                break
            }
        }
        return true
    }

    func revokeAll() {
        entries.removeAll()
        grants.removeAll()
        lastRequestByPeer.removeAll()
    }
}
