import CoreGraphics
import Darwin
import Foundation
import ImageIO

struct HostRequest: Sendable {
    let method: String
    let path: String
    let body: Data
    let local: Bool
    let direct: Bool
    let directToken: String?
    let clientIP: String?
    let hostHeader: String?
    let query: [String: String]

    init(
        method: String,
        path: String,
        body: Data,
        local: Bool,
        direct: Bool,
        directToken: String?,
        clientIP: String?,
        hostHeader: String?,
        query: [String: String] = [:]
    ) {
        self.method = method
        self.path = path
        self.body = body
        self.local = local
        self.direct = direct
        self.directToken = directToken
        self.clientIP = clientIP
        self.hostHeader = hostHeader
        self.query = query
    }
}

struct HostResponse: Sendable {
    let status: Int
    let headers: [String: String]
    var body = Data()
    var file: HTTPFileBody?

    init(status: Int, headers: [String: String], body: Data = Data(), file: HTTPFileBody? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.file = file
    }

    @inline(never)
    init(status: Int, type: String, body: Data, extraHeaders: [String: String] = [:]) {
        var headers: [String: String] = [
            "content-type": type,
            "cache-control": "no-store",
            "x-frame-options": "DENY",
            "x-content-type-options": "nosniff"
        ]
        for (key, value) in extraHeaders {
            headers[key.lowercased()] = value
        }
        self.status = status
        self.headers = headers
        self.body = body
    }

    @inline(never)
    static func json(_ value: Any, status: Int = 200, extraHeaders: [String: String] = [:]) throws -> Self {
        Self(status: status, type: "application/json", body: try JSONSerialization.data(withJSONObject: value), extraHeaders: extraHeaders)
    }

    @inline(never)
    static func error(_ message: String, status: Int, code: String? = nil, authRequired: Bool = false, extraHeaders: [String: String] = [:]) -> Self {
        var fields: [String: Any] = ["error": message]
        if let code { fields["code"] = code }
        if authRequired { fields["authRequired"] = true }
        return Self(status: status, type: "application/json", body: (try? JSONSerialization.data(withJSONObject: fields)) ?? Data(), extraHeaders: extraHeaders)
    }
}

actor HostHTTPServer {
    typealias Handler = @Sendable (HostRequest) async throws -> HostResponse
    typealias UploadCreator = @Sendable (String, String, String?, String?, Bool, String?) async throws -> (url: URL, handle: FileHandle?, relativePath: String, releaseLease: (@Sendable () -> Void)?)
    typealias DownloadLookup = @Sendable (String) async -> (url: URL, name: String)?
    private let listener: TailHTTPServer
    private let pacer: HTTPTransferPacer
    private var directListeners: [String: TailHTTPServer] = [:]
    private var directTasks: [String: Task<Void, Never>] = [:]
    private var directListenerPorts: [String: UInt16] = [:]
    private let directAdvertiser = DirectNetworkAdvertiser()
    var directConfig = DirectNetworkConfig()
    private var directBoundPort: UInt16 = 0
    private var directGeneration: UInt64 = 0
    var authFailures: [String: [Date]] = [:]
    struct DirectSession {
        let id: String
        var lastActive: Date
    }
    var directSessions: [String: DirectSession] = [:]
    let directSessionGrace: TimeInterval
    let directApprovalBroker: DirectApprovalBroker?
    let onDirectTokenRotated: (@Sendable (DirectNetworkConfig) async throws -> Void)?

    private let webRoot: URL
    private let handler: Handler
    private let createUpload: UploadCreator
    private let downloadLookup: DownloadLookup
    private let appleTouchIconProvider: (@Sendable () -> Data?)?
    nonisolated let localKey: String
    private let localKeyURL: URL?
    private var persistedLocalKey = false
    private var stopped = false
    /// Thread-safe lazily-cached 180×180 PNG rendered once from `Link.icns` in the app bundle.
    static let cachedAppleTouchIconPNG: Data? = {
        guard let url = Bundle.main.url(forResource: "Link", withExtension: "icns") else {
            return nil
        }
        return renderAppleTouchIconPNG(from: url)
    }()

    static func renderAppleTouchIconPNG(from icnsURL: URL, size: Int = 180) -> Data? {
        guard let source = CGImageSourceCreateWithURL(icnsURL as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
        guard let scaled = ctx.makeImage(),
              let data = CFDataCreateMutable(nil, 0),
              let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, scaled, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    init(
        webRoot: URL,
        port: UInt16 = DirectNetworkConfig.localAPIPort,
        handler: @escaping Handler,
        createUpload: @escaping UploadCreator,
        downloadLookup: @escaping DownloadLookup,
        appleTouchIconProvider: (@Sendable () -> Data?)? = nil,
        pacer: HTTPTransferPacer = .shared,
        localKey: String = LocalKeyStore.generateKey(),
        localKeyURL: URL? = nil,
        directSessionGrace: TimeInterval = 300,
        directApprovalBroker: DirectApprovalBroker? = nil,
        onDirectTokenRotated: (@Sendable (DirectNetworkConfig) async throws -> Void)? = nil
    ) {
        self.pacer = pacer
        self.listener = TailHTTPServer(host: "127.0.0.1", port: port, pacer: pacer)
        self.webRoot = webRoot
        self.handler = handler
        self.createUpload = createUpload
        self.downloadLookup = downloadLookup
        self.appleTouchIconProvider = appleTouchIconProvider
        self.localKey = localKey
        self.localKeyURL = localKeyURL
        self.directSessionGrace = directSessionGrace
        self.directApprovalBroker = directApprovalBroker
        self.onDirectTokenRotated = onDirectTokenRotated
    }

    private func syncAdvertiser() {
        directAdvertiser.sync(
            directPort: directConfig.enabled ? directBoundPort : nil,
            disabledInterfaces: directConfig.disabledInterfaces,
            interfacePorts: directConfig.interfacePorts
        )
    }
    func waitUntilListening() async throws { try await listener.waitUntilListening() }

    var listeningPort: UInt16? {
        get async {
            await listener.listeningPort
        }
    }

    func stop() async {
        stopped = true
        directGeneration &+= 1
        directConfig.enabled = false
        directSessions.removeAll()
        await directApprovalBroker?.revokeAll()
        await stopDirect()
        await listener.stop()
        if persistedLocalKey, let localKeyURL {
            LocalKeyStore.remove(at: localKeyURL, matching: localKey)
            persistedLocalKey = false
        }
    }

    func run() async throws {
        defer {
            if persistedLocalKey, let localKeyURL {
                LocalKeyStore.remove(at: localKeyURL, matching: localKey)
                persistedLocalKey = false
            }
        }
        try await listener.run(onListening: { try await self.persistLocalKey() }) {
            request in await self.httpResponse(to: request)
        }
    }

    private func persistLocalKey() throws {
        guard !stopped else { throw CancellationError() }
        if let localKeyURL {
            try LocalKeyStore.write(localKey, to: localKeyURL)
            persistedLocalKey = true
        }
    }

    func configureDirect(_ config: DirectNetworkConfig) async throws {
        directGeneration &+= 1
        let gen = directGeneration
        let shouldRevoke = !config.enabled || config.token != directConfig.token || config.password != directConfig.password

        if !config.enabled {
            directConfig = config
            if shouldRevoke {
                directSessions.removeAll()
                await directApprovalBroker?.revokeAll()
            }
            clearAllAuthFailures()
            await stopDirect()
            return
        }

        var existingAlive = !directListeners.isEmpty
        var deadAddresses: [String] = []
        for (address, server) in directListeners {
            if await server.listeningPort == nil {
                existingAlive = false
                deadAddresses.append(address)
            }
        }
        guard gen == directGeneration else { return }

        let enabled = DirectNetwork.listeningInterfaces(for: config)
        var desiredPorts: [String: UInt16] = [:]
        for iface in enabled { desiredPorts[iface.address] = config.port(forInterfaceName: iface.name) }
        desiredPorts["127.0.0.1"] = config.port
        let listenerAddresses = Set(desiredPorts.keys)
        let needsRestart = !existingAlive || Set(directListeners.keys) != listenerAddresses || directListenerPorts != desiredPorts
        if !needsRestart {
            directConfig = config
            if shouldRevoke {
                directSessions.removeAll()
                await directApprovalBroker?.revokeAll()
            }
            clearAllAuthFailures()
            directBoundPort = config.port
            guard gen == directGeneration else { return }
            syncAdvertiser()
            return
        }

        for address in deadAddresses {
            if let server = directListeners.removeValue(forKey: address) { await server.stop() }
            directTasks.removeValue(forKey: address)?.cancel()
            directListenerPorts.removeValue(forKey: address)
        }

        var candidateServers: [String: TailHTTPServer] = [:]
        var candidateTasks: [String: Task<Void, Never>] = [:]
        var candidatePorts: [String: UInt16] = [:]
        var newlyStartedAddresses: [String] = []
        for (address, server) in directListeners where listenerAddresses.contains(address) && directListenerPorts[address] == desiredPorts[address] {
            candidateServers[address] = server
            candidateTasks[address] = directTasks[address]
            candidatePorts[address] = directListenerPorts[address]
        }

        do {
            for address in listenerAddresses.sorted() where candidateServers[address] == nil {
                guard let port = desiredPorts[address] else { continue }
                let server = TailHTTPServer(host: address, port: port, reuse: true, pacer: pacer)
                let task = Task {
                    do { try await server.run { request in await self.httpResponseDirect(to: request) } }
                    catch is CancellationError { }
                    catch { NSLog("Link Direct HTTP (%@): %@", address, error.localizedDescription) }
                }
                do {
                    try await server.waitUntilListening()
                } catch {
                    await server.stop()
                    task.cancel()
                    throw error
                }
                candidateServers[address] = server
                candidateTasks[address] = task
                candidatePorts[address] = port
                newlyStartedAddresses.append(address)
                guard gen == directGeneration else {
                    for (_, started) in candidateServers { await started.stop() }
                    for (_, task) in candidateTasks { task.cancel() }
                    return
                }
            }
        } catch {
            for address in newlyStartedAddresses {
                if let server = candidateServers[address] { await server.stop() }
                candidateTasks[address]?.cancel()
            }
            throw error
        }

        let oldServers = directListeners
        let oldTasks = directTasks
        directListeners = candidateServers
        directTasks = candidateTasks
        directListenerPorts = candidatePorts
        directConfig = config
        if shouldRevoke {
            directSessions.removeAll()
            await directApprovalBroker?.revokeAll()
        }
        directBoundPort = config.port
        clearAllAuthFailures()
        syncAdvertiser()

        for (address, server) in oldServers where candidateServers[address] !== server {
            await server.stop()
            oldTasks[address]?.cancel()
        }
    }

    private func stopDirect() async {
        directBoundPort = 0
        syncAdvertiser()
        let servers = directListeners
        let tasks = directTasks
        directListeners = [:]
        directTasks = [:]
        directListenerPorts = [:]
        for server in servers.values { await server.stop() }
        for task in tasks.values { task.cancel() }
    }

    // MARK: - Loopback API Handler

    private func httpResponse(to request: HTTPRequest) async -> HostResponse {
        let headers = request.headers
        guard let host = headers["host"] else {
            return .error("Private connection required.", status: 403)
        }
        let boundPort = await listeningPort
        let localAuthority = boundPort.map { "127.0.0.1:\($0)" }
        let local = host == localAuthority
            && headers["x-forwarded-for"] == nil
            && !localKey.isEmpty
            && headers["x-link-local"].map { DirectNetworkConfig.constantTimeEqual($0, localKey) } == true
        guard local else {
            return .error("Unknown host.", status: 403)
        }
        let origin = "http://" + host
        return await response(to: request, local: true, direct: false, origin: origin, clientIP: nil, hostHeader: host)
    }

    func originMatches(_ actual: String?, expected: String) -> Bool {
        guard let actual else { return false }
        return actual.lowercased() == expected.lowercased()
    }

    // MARK: - Shared File & API Handlers

    private nonisolated func handleFileUpload(_ request: HTTPRequest) async -> HostResponse {
        let filename = request.headers["x-filename"] ?? "file"
        let relativePath = request.headers["x-relative-path"]
        let transferId = request.headers["x-transfer-id"]
        let isDirectory = (request.headers["x-entry-type"] ?? "").lowercased() == "directory"
        let destination = (request.headers["x-destination"] ?? "downloads").lowercased()
        let destinationPath = request.headers["x-destination-path"]
        do {
            let (targetURL, handle, storedPath, releaseLease) = try await createUpload(filename, destination, relativePath, transferId, isDirectory, destinationPath)
            defer { releaseLease?() }
            var bytesWritten: Int64 = 0
            if isDirectory || handle == nil {
                while (try await request.nextBodyChunk()) != nil {}
                return try .json([
                    "name": targetURL.lastPathComponent,
                    "path": storedPath,
                    "destination": destination,
                    "size": 0
                ])
            }
            let fileHandle = handle!
            let writeThreshold = 65536
            var pending = Data()
            do {
                while let chunk = try await request.nextBodyChunk() {
                    try await pacer.pace(bytes: chunk.count)
                    let batch: Data
                    if pending.isEmpty && chunk.count >= writeThreshold {
                        batch = chunk
                    } else {
                        pending.append(chunk)
                        guard pending.count >= writeThreshold else { continue }
                        batch = pending
                        pending = Data()
                    }
                    try await HTTPFileIO.run { try fileHandle.write(contentsOf: batch) }
                    bytesWritten += Int64(batch.count)
                }
                let tail = pending
                try await HTTPFileIO.run {
                    if !tail.isEmpty { try fileHandle.write(contentsOf: tail) }
                    try fileHandle.close()
                }
                bytesWritten += Int64(tail.count)
            } catch {
                try? await HTTPFileIO.run {
                    try? fileHandle.close()
                    try FileManager.default.removeItem(at: targetURL)
                }
                throw error
            }
            return try .json([
                "name": targetURL.lastPathComponent,
                "path": storedPath,
                "destination": destination,
                "size": bytesWritten
            ])
        } catch let error as TailHTTPConnection.FramingError {
            return .error("Invalid HTTP request body.", status: error.status)
        } catch let error as PlatformError {
            return .error(error.localizedDescription, status: error.status)
        } catch {
            return .error(error.localizedDescription, status: 500)
        }
    }

    private nonisolated func handleFileDownload(_ request: HTTPRequest) async -> HostResponse {
        guard let token = request.query["token"], !token.isEmpty,
              let entry = await downloadLookup(token),
              let body = try? await HTTPFileIO.run({ try HTTPFileBody(url: entry.url) }) else {
            return .error("File is no longer available.", status: 404)
        }
        let encoded = entry.name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "download"
        var asciiFallback = ""
        asciiFallback.reserveCapacity(entry.name.count)
        for ch in entry.name {
            asciiFallback.append(ch.isASCII && ch != "\"" ? ch : "_")
        }
        return HostResponse(
            status: 200,
            headers: [
                "content-type": "application/octet-stream",
                "cache-control": "no-store",
                "x-frame-options": "DENY",
                "content-disposition": "attachment; filename=\"\(asciiFallback)\"; filename*=UTF-8''\(encoded)"
            ],
            file: body
        )
    }

    private static func staticResource(for path: String) -> (file: String, mime: String)? {
        if path == "/" || path.hasPrefix("/display/") {
            return ("index.html", "text/html; charset=utf-8")
        }
        // The bundle ships flat, read-only web assets.
        let file = String(path.dropFirst())
        guard !file.contains("/") else { return nil }
        switch (file as NSString).pathExtension {
        case "js": return (file, "text/javascript")
        case "css": return (file, "text/css")
        case "svg": return (file, "image/svg+xml")
        case "webmanifest": return (file, "application/manifest+json")
        case "png": return (file, "image/png")
        case "webp": return (file, "image/webp")
        default: return nil
        }
    }

    private static func inlineStatusHTML(_ body: Data, statusJSON: Data) -> Data? {
        guard let html = String(data: body, encoding: .utf8),
              let range = html.range(of: "<script"),
              let json = String(data: statusJSON, encoding: .utf8) else { return nil }
        var script = "<script>window.__trInitialStatus="
        script.reserveCapacity(json.count + 48)
        for scalar in json.unicodeScalars {
            switch scalar.value {
            case 0x3C: script += "\\u003c"
            case 0x3E: script += "\\u003e"
            case 0x26: script += "\\u0026"
            case 0x2028: script += "\\u2028"
            case 0x2029: script += "\\u2029"
            default: script.unicodeScalars.append(scalar)
            }
        }
        script += ";</script>"
        var inlined = html
        inlined.insert(contentsOf: script, at: range.lowerBound)
        return inlined.data(using: .utf8)!
    }

    func response(to request: HTTPRequest, local: Bool, direct: Bool, origin: String, clientIP: String?, hostHeader: String?, inlineStatus: Bool = true) async -> HostResponse {
        if request.path == "/api/files/upload" && request.method == "POST" {
            guard originMatches(request.headers["origin"], expected: origin) else {
                return .error("Open this action from Link.", status: 403)
            }
            return await handleFileUpload(request)
        }
        if request.path == "/api/files/download" && request.method == "GET" {
            return await handleFileDownload(request)
        }
        if request.path.hasPrefix("/api/") {
            if request.method != "GET" && !originMatches(request.headers["origin"], expected: origin) {
                return .error("Open this action from Link.", status: 403)
            }
            // JSON can encode each clipboard byte as a six-byte Unicode escape.
            let maxBytes = request.path == "/api/clipboard" ? (12 * 1024 * 1024 + 4096) : (512 * 1024)
            let token = direct ? directConfig.token : nil
            do {
                let input = HostRequest(
                    method: request.method,
                    path: request.path,
                    body: try await request.readBodyData(maxBytes: maxBytes),
                    local: local,
                    direct: direct,
                    directToken: token,
                    clientIP: clientIP,
                    hostHeader: hostHeader,
                    query: request.query
                )
                return try await handler(input)
            } catch HTTPBodyError.payloadTooLarge {
                return .error("Request body too large.", status: 413)
            } catch {
                return .error(error.localizedDescription, status: 400)
            }
        }

        guard request.method == "GET" || request.method == "HEAD" else {
            return .error("Method not supported.", status: 405)
        }
        guard let resource = Self.staticResource(for: request.path) else {
            return .error("Not found.", status: 404)
        }
        let url = webRoot.appendingPathComponent(resource.file)
        if let body = try? await HTTPFileIO.run({ try Data(contentsOf: url) }) {
            if resource.file == "index.html", request.method == "GET", inlineStatus,
               let statusResp = try? await handler(HostRequest(
                   method: "GET",
                   path: "/api/status",
                   body: Data(),
                   local: local,
                   direct: direct,
                   directToken: direct ? directConfig.token : nil,
                   clientIP: clientIP,
                   hostHeader: hostHeader
               )),
               statusResp.status == 200,
               let inlined = Self.inlineStatusHTML(body, statusJSON: statusResp.body) {
                return HostResponse(status: 200, type: resource.mime, body: inlined, extraHeaders: ["Cache-Control": "no-store"])
            }
            return HostResponse(status: 200, type: resource.mime, body: body)
        }
        if resource.file == "icon-180.png", let png = appleTouchIconProvider?() ?? Self.cachedAppleTouchIconPNG {
            return HostResponse(status: 200, type: "image/png", body: png, extraHeaders: [
                "Cache-Control": "public, max-age=86400"
            ])
        }
        return .error("Web resource not found.", status: 404)
    }
}
