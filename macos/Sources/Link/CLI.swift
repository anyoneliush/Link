import AppKit
import Darwin
import Foundation

enum LinkCLI {
    private static let notRunningMsg = "Link is not running. Run `lk start` first."

    /// Keep the shell command in sync with the installed app. This only runs for
    /// stable app locations (not .build, not a mounted DMG), and never overwrites
    /// an unrelated `lk` executable.
    static func installOrUpdateWrapperIfNeeded() {
        let bundlePath = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        let home = NSHomeDirectory()
        guard bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix(home + "/Applications/") else { return }
        let escapedPath = NSRegularExpression.escapedPattern(for: bundlePath)
        let content = """
        #!/bin/sh
        # Link CLI wrapper (managed by Link.app)
        APP="\(bundlePath)"
        BIN="$APP/Contents/MacOS/Link"
        if [ "$#" -eq 0 ]; then
            if /usr/bin/pgrep -f '^\(escapedPath)/Contents/MacOS/Link( |$)' >/dev/null 2>&1; then
                exec "$BIN"
            fi
            exec "$BIN" start
        fi
        exec "$BIN" "$@"
        """
        let fm = FileManager.default
        let candidatePaths = ["/usr/local/bin/lk", home + "/.local/bin/lk", "/opt/homebrew/bin/lk"]
        var target: String?
        for path in candidatePaths {
            guard let existing = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            if existing.hasPrefix("#!/bin/sh"), existing.contains("Contents/MacOS/Link") {
                target = path
                break
            }
        }
        if target == nil {
            for dir in ["/usr/local/bin", home + "/.local/bin", "/opt/homebrew/bin"] {
                if !fm.fileExists(atPath: dir) {
                    guard dir == home + "/.local/bin" else { continue }
                    try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
                }
                let path = dir + "/lk"
                guard !fm.fileExists(atPath: path), fm.isWritableFile(atPath: dir) else { continue }
                target = path
                break
            }
        }
        guard let target else { return }
        if let current = try? String(contentsOfFile: target, encoding: .utf8), current == content { return }
        do {
            try content.write(toFile: target, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target)
        } catch {
            NSLog("Link CLI wrapper install failed: %@", error.localizedDescription)
        }
    }

    static func shouldHandle(_ args: [String]) -> Bool {
        guard args.count >= 2 else { return false }
        let first = args[1]
        if ["--headless", "--daemon", "--ui-smoke", "--ui-fuzz"].contains(first) {
            return false
        }
        if first.hasPrefix("-psn_") || first.hasPrefix("-Apple") || first.hasPrefix("-NS") {
            return false
        }
        return true
    }

    /// Bare `lk`: if Link is already running, report status and exit without surfacing the GUI.
    /// If it is not running, return and let the normal app launch path open the GUI.
    static func exitIfAlreadyRunning() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        guard let existing = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.anyoneliush.link")
            .first(where: { $0.processIdentifier != myPID }) else { return }
        if let status = fetchStatus() {
            let code = emitStatus(status)
            exit(code)
        }
        puts("Link is already running (pid \(existing.processIdentifier)).")
        exit(0)
    }

    static func run(_ args: [String]) -> Never {
        let cmd = args[1]
        let rest = Array(args.dropFirst(2))

        let code: Int32
        switch cmd {
        case "--version":
            print(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev")
            code = 0
        case "help", "--help", "-h":
            printHelp()
            code = 0
        case "start":
            code = runStart(args: rest)
        case "gui", "open":
            code = runGui()
        case "stop":
            code = runStop()
        case "restart":
            code = runRestart()
        case "status":
            code = runStatus()
        case "ls":
            code = runList(args: rest)
        case "cc":
            code = runConnect(args: rest)
        case "wkc":
            code = runWakeClient(args: rest)
        default:
            printHelp()
            code = 2
        }
        exit(code)
    }

    @inline(never)
    private static func printHelp() {
        puts("""
        Link - Direct remote desktop over LAN / VPN

        Usage:
          lk                         Show service status (starts the background service if stopped)
          lk gui                     Open the control window for the running service
          lk start                   Start the background service (no window)
          lk stop                    Stop the running Link host
          lk restart                 Stop and relaunch the local Link host
          lk status                  Show host status, URLs, displays, and sessions
          lk ls [--json]             List clients on the local network
          lk cc <client> [--print]   Open a client URL, or print it without opening
          lk wkc <client>            Wake a discovered or cached client
          lk --help                  Show this help message

        Troubleshooting & agent guide: https://github.com/anyoneliush/Link
        """)
    }

    // MARK: - Commands

    @inline(never)
    private static func runStart(args: [String]) -> Int32 {
        if let status = fetchStatus(), isDirectListening(status) {
            return emitStatus(status)
        }

        let appURL = resolveAppBundleURL()
        do {
            let process = Process()
            process.executableURL = appURL.appendingPathComponent("Contents/MacOS/Link")
            process.arguments = ["--headless"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch {
            return fail("Could not launch Link: " + error.localizedDescription)
        }

        var lastStatus: NSDictionary?
        for _ in 0..<60 {
            if let status = fetchStatus() {
                lastStatus = status
                if isDirectListening(status) {
                    return emitStatus(status)
                }
                if let direct = dictVal(status, "direct"), rawStr(direct, "error") != nil {
                    return emitStatus(status)
                }
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        if let lastStatus {
            return emitStatus(lastStatus)
        }
        return failC("Timed out waiting for Link host on 127.0.0.1:17581.")
    }

    @inline(never)
    private static func runStop() -> Int32 {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.anyoneliush.link")
        let myPID = ProcessInfo.processInfo.processIdentifier
        var targets = running.filter { $0.processIdentifier != myPID }
        guard !targets.isEmpty else {
            puts("Link is not running.")
            return 0
        }
        for app in targets {
            if !app.terminate() {
                _ = Darwin.kill(app.processIdentifier, SIGTERM)
            }
        }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            targets = targets.filter { Darwin.kill($0.processIdentifier, 0) == 0 }
            if targets.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        for app in targets {
            _ = Darwin.kill(app.processIdentifier, SIGKILL)
        }
        if !targets.isEmpty { Thread.sleep(forTimeInterval: 0.2) }
        puts("Stopped Link.")
        return 0
    }

    @inline(never)
    private static func runRestart() -> Int32 {
        _ = runStop()
        for _ in 0..<40 {
            if fetchStatus() == nil { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return runStart(args: [])
    }

    @inline(never)
    private static func runGui() -> Int32 {
        if fetchStatus() == nil {
            let code = runStart(args: [])
            if code != 0 { return code }
        }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("com.anyoneliush.link.showWindow"),
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: "com.anyoneliush.link") {
            app.activate(options: [.activateAllWindows])
        }
        let appURL = resolveAppBundleURL()
        do {
            let status = try runOpen(["-a", appURL.path])
            return status == 0 ? 0 : failC("Could not open the Link control window.")
        } catch {
            return fail("Could not open Link: " + error.localizedDescription)
        }
    }

    @inline(never)
    private static func runList(args: [String]) -> Int32 {
        var jsonOutput = false
        var timeout = 2.5
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--json" {
                jsonOutput = true
            } else if arg == "--timeout" {
                guard index + 1 < args.count, let value = Double(args[index + 1]), value > 0 else {
                    return failC("Usage: lk ls [--json] [--timeout <seconds>]")
                }
                timeout = value
                index += 1
            } else if arg == "--help" || arg == "-h" {
                puts("Usage: lk ls [--json] [--timeout <seconds>]")
                return 0
            } else {
                return fail("Unknown argument: " + arg)
            }
            index += 1
        }
        let hosts = DirectHostBrowser.discover(timeout: timeout)
        WakeClientCache.remember(hosts)
        if jsonOutput {
            let localSubnets = DirectNetwork.interfaceSubnets()
            let payload: [[String: Any]] = hosts.map { host in
                let ordered = candidateOrder(host.hosts, localSubnets: localSubnets)
                let reachable = ordered.ordered.first(where: { canReach(host: $0, port: host.port(forAddress: $0)) })
                let shownHost = reachable ?? ordered.preferred.first ?? host.host
                let shownPort = host.port(forAddress: shownHost)
                let url = host.advertisedURL ?? "http://\(shownHost):\(shownPort)/"
                var row: [String: Any] = [
                    "name": host.name,
                    "host": shownHost,
                    "addresses": host.hosts,
                    "port": shownPort,
                    "ports": host.addressPorts,
                    "url": url,
                    "service": host.serviceType
                ]
                if !host.os.isEmpty { row["os"] = host.os }
                if let clientID = host.clientID { row["id"] = clientID }
                if let mac = host.mac { row["mac"] = mac }
                if let broadcast = host.broadcast { row["broadcast"] = broadcast }
                return row
            }
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                puts(text)
                return 0
            }
            return fail("Could not encode discovery results.")
        }
        guard !hosts.isEmpty else {
            puts("No clients found on the local network.")
            return 0
        }
        puts("ID\tCLIENT\tADDRESS\tMAC")
        let localSubnets = DirectNetwork.interfaceSubnets()
        for host in hosts {
            let ordered = candidateOrder(host.hosts, localSubnets: localSubnets)
            let reachable = ordered.ordered.first(where: { canReach(host: $0, port: host.port(forAddress: $0)) })
            let shownHost = reachable ?? ordered.preferred.first ?? host.host
            let shownPort = host.port(forAddress: shownHost)
            puts("\(host.clientID ?? "-")\t\(host.name)\t\(shownHost):\(shownPort)\t\(host.mac ?? "-")")
        }
        return 0
    }

    @inline(never)
    private static func runConnect(args: [String]) -> Int32 {
        var target: String?
        var portOverride: Int?
        var timeout = 2.0
        var printOnly = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--print":
                printOnly = true
            case "--port":
                guard index + 1 < args.count, let value = Int(args[index + 1]),
                      DirectNetworkConfig.isValidPort(value) else {
                    return failC("--port must be an integer between 1024 and 65535 (excluding the local API port).")
                }
                portOverride = value
                index += 1
            case "--timeout":
                guard index + 1 < args.count, let value = Double(args[index + 1]), value > 0 else {
                    return failC("Missing positive timeout in seconds after --timeout.")
                }
                timeout = value
                index += 1
            case "--help", "-h":
                puts("Usage: lk cc <client|host[:port]|url> [--port <port>] [--timeout <seconds>] [--print]")
                return 0
            default:
                if arg.hasPrefix("-") { return fail("Unknown flag: " + arg) }
                if target == nil {
                    target = arg
                } else {
                    return fail("Unexpected argument: " + arg)
                }
            }
            index += 1
        }
        guard let rawTarget = target, !rawTarget.isEmpty else {
            return failC("Usage: lk cc <client|host[:port]|url> [--port <port>] [--print]")
        }

        var resolvedURL: URL?
        if rawTarget.lowercased().hasPrefix("http://") || rawTarget.lowercased().hasPrefix("https://") {
            guard let parsed = URL(string: rawTarget), parsed.host != nil else {
                return fail("Invalid target URL: " + rawTarget)
            }
            resolvedURL = parsed
        } else {
            let discovered = DirectHostBrowser.discover(timeout: timeout)
            let wantedID = ClientIdentity.normalize(rawTarget)
            if let match = discovered.first(where: {
                (wantedID != nil && ClientIdentity.normalize($0.clientID) == wantedID)
                    || $0.name.caseInsensitiveCompare(rawTarget) == .orderedSame
                    || $0.host.caseInsensitiveCompare(rawTarget) == .orderedSame
            }) {
                let ordered = candidateOrder(match.hosts, localSubnets: DirectNetwork.interfaceSubnets())
                guard let host = ordered.ordered.first(where: {
                    let port = portOverride ?? match.port(forAddress: $0)
                    return canReach(host: $0, port: port)
                }) else {
                    let tried = ordered.ordered.joined(separator: ", ")
                    return fail("Client '\(match.name)' was discovered but no direct address answered as Link (tried \(tried)).")
                }
                let port = portOverride ?? match.port(forAddress: host)
                let urlHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
                guard let url = URL(string: "http://\(urlHost):\(port)/") else {
                    return fail("Could not build URL for discovered host \(match.name).")
                }
                resolvedURL = url
            } else if wantedID != nil {
                return fail("No online client with ID '\(rawTarget)'.")
            } else {
                let hostPort = rawTarget
                var host = hostPort
                var port = portOverride ?? Int(DirectNetworkConfig.defaultPort)
                if hostPort.hasPrefix("["), let close = hostPort.firstIndex(of: "]") {
                    host = String(hostPort[...close])
                    let suffix = hostPort[hostPort.index(after: close)...]
                    if suffix.hasPrefix(":"), let parsedPort = Int(suffix.dropFirst()) {
                        if portOverride == nil { port = parsedPort }
                    }
                } else if hostPort.filter({ $0 == ":" }).count == 1, let colon = hostPort.lastIndex(of: ":") {
                    let candidatePort = hostPort[hostPort.index(after: colon)...]
                    if let parsedPort = Int(candidatePort) {
                        host = String(hostPort[..<colon])
                        if portOverride == nil { port = parsedPort }
                    }
                }
                guard !host.isEmpty, DirectNetworkConfig.isValidPort(port) else {
                    return fail("Invalid host or port: " + rawTarget)
                }
                let urlHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
                guard let url = URL(string: "http://\(urlHost):\(port)/") else {
                    return fail("Invalid host: " + rawTarget)
                }
                resolvedURL = url
            }
        }
        guard let url = resolvedURL else { return fail("Could not resolve Link client.") }
        if printOnly {
            out(url.absoluteString)
            return 0
        }
        let approvedURL = requestInteractiveApproval(baseURL: url, clientLabel: target ?? "client")
        let openURL = approvedURL ?? url
        guard NSWorkspace.shared.open(openURL) else {
            return fail("Could not open " + openURL.absoluteString)
        }
        out("Opened " + openURL.absoluteString)
        return 0
    }

    /// Ask a running Link GUI on the target to approve this client. On approval the host
    /// returns a single-use grant that is redeemed through the normal `?token=` bootstrap.
    /// Headless/older hosts return unavailable; callers fall back to the ordinary login page.
    static func connectionAddressCandidates(for device: DiscoveredLinkHost) -> [String] {
        candidateOrder(device.hosts, localSubnets: DirectNetwork.interfaceSubnets()).ordered
    }

    static func reachableBaseURL(for device: DiscoveredLinkHost, preferredAddress: String? = nil, timeout: TimeInterval = 1.2) -> URL? {
        var candidates = connectionAddressCandidates(for: device)
        if let preferredAddress, let index = candidates.firstIndex(of: preferredAddress) {
            candidates.remove(at: index)
            candidates.insert(preferredAddress, at: 0)
        }
        guard let address = candidates.first(where: {
            canReach(host: $0, port: device.port(forAddress: $0), timeout: timeout)
        }) else { return nil }
        let port = device.port(forAddress: address)
        let urlHost = address.contains(":") && !address.hasPrefix("[") ? "[\(address)]" : address
        return URL(string: "http://\(urlHost):\(port)/")
    }

    static func requestInteractiveApproval(baseURL: URL, clientLabel: String) -> URL? {
        guard let scheme = baseURL.scheme, let host = baseURL.host else { return nil }
        let port = baseURL.port ?? Int(DirectNetworkConfig.defaultPort)
        var requestComponents = URLComponents()
        requestComponents.scheme = scheme
        requestComponents.host = host
        requestComponents.port = port
        requestComponents.path = "/api/connect/request"
        guard let requestURL = requestComponents.url else { return nil }

        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        // The host may wait for the first notification-permission prompt before scheduling.
        config.timeoutIntervalForRequest = 30.0
        config.timeoutIntervalForResource = 35.0
        config.waitsForConnectivity = false

        let clientID = SettingsStore.loadClientID()
        let clientName = Host.current().localizedName ?? "Link client"
        let body = try? JSONSerialization.data(withJSONObject: ["clientId": clientID, "name": clientName])

        var requestResult: (requestID: String, expiresIn: Int)?
        let requestLock = NSLock()
        let requestDone = DispatchSemaphore(value: 0)
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var post = URLRequest(url: requestURL)
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.httpBody = body
        session.dataTask(with: post) { data, response, _ in
            defer { requestDone.signal() }
            guard let http = response as? HTTPURLResponse, http.statusCode == 202,
                  let data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["requestId"] as? String, !id.isEmpty else { return }
            let expires = (obj["expiresIn"] as? Int) ?? 90
            requestLock.lock()
            requestResult = (id, max(1, min(expires, 90)))
            requestLock.unlock()
        }.resume()
        _ = requestDone.wait(timeout: .now() + 35.0)
        requestLock.lock()
        let pending = requestResult
        requestLock.unlock()
        guard let pending else { return nil }

        out("Waiting for \(clientLabel) to approve this connection...")
        let deadline = Date().addingTimeInterval(TimeInterval(pending.expiresIn))
        while Date() < deadline {
            var statusComponents = URLComponents()
            statusComponents.scheme = scheme
            statusComponents.host = host
            statusComponents.port = port
            statusComponents.path = "/api/connect/status"
            statusComponents.queryItems = [URLQueryItem(name: "request", value: pending.requestID)]
            guard let statusURL = statusComponents.url else { return nil }

            let pollConfig = URLSessionConfiguration.ephemeral
            pollConfig.connectionProxyDictionary = [:]
            pollConfig.timeoutIntervalForRequest = 1.5
            pollConfig.timeoutIntervalForResource = 2.5
            pollConfig.waitsForConnectivity = false
            let pollSession = URLSession(configuration: pollConfig)
            defer { pollSession.invalidateAndCancel() }
            var pollResult: [String: Any]?
            let lock = NSLock()
            let done = DispatchSemaphore(value: 0)
            pollSession.dataTask(with: statusURL) { data, response, _ in
                defer { done.signal() }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                lock.lock()
                pollResult = obj
                lock.unlock()
            }.resume()
            _ = done.wait(timeout: .now() + 2.6)
            lock.lock()
            let state = pollResult
            lock.unlock()
            switch state?["status"] as? String {
            case "approved":
                guard let grant = state?["grant"] as? String, !grant.isEmpty else { return nil }
                var approved = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
                approved?.queryItems = [URLQueryItem(name: "token", value: grant)]
                return approved?.url
            case "denied":
                out("Connection request was denied.")
                return nil
            case "expired", "consumed":
                return nil
            default:
                Thread.sleep(forTimeInterval: 0.4)
            }
        }
        out("Approval request expired.")
        return nil
    }

    /// Only treat an address as usable when its HTTP landing page actually identifies as Link.
    /// A bare TCP connect is insufficient on multi-homed overlay routes that can blackhole port 7444.
    private static func canReach(host: String, port: Int, timeout: TimeInterval = 0.6) -> Bool {
        let urlHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        guard let url = URL(string: "http://\(urlHost):\(port)/") else { return false }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var reachable = false
        let task = session.dataTask(with: url) { data, response, _ in
            let ok = (response as? HTTPURLResponse)?.statusCode == 200
                && data.flatMap { String(data: $0, encoding: .utf8) }?.contains("<title>Link</title>") == true
            lock.lock()
            reachable = ok
            lock.unlock()
            semaphore.signal()
        }
        task.resume()
        _ = semaphore.wait(timeout: .now() + timeout + 0.1)
        task.cancel()
        lock.lock()
        let result = reachable
        lock.unlock()
        return result
    }

    /// Prefer peer addresses in the same subnet as one of this Mac's Direct interfaces
    /// (for example EasyTier 10.0.0.0/24 or ZeroTier 10.10.10.0/24). Other addresses,
    /// including remote LAN ranges reachable only through a third overlay router, are
    /// fallback candidates only when no same-subnet peer address exists at all.
    private static func candidateOrder(
        _ candidates: [String],
        localSubnets: [DirectNetwork.InterfaceSubnet]
    ) -> (preferred: [String], ordered: [String]) {
        var ranked: [(rank: Int, index: Int, address: String)] = []
        for (index, address) in candidates.enumerated() {
            if let rank = localSubnets.firstIndex(where: { $0.contains(address) }) {
                ranked.append((rank, index, address))
            }
        }
        var preferred: [String] = []
        for item in ranked.sorted(by: { $0.rank != $1.rank ? $0.rank < $1.rank : $0.index < $1.index }) {
            if !preferred.contains(item.address) { preferred.append(item.address) }
        }
        return (preferred, preferred.isEmpty ? candidates : preferred)
    }

    @inline(never)
    private static func runStatus() -> Int32 {
        guard let status = fetchStatus() else {
            fputs("Status:   Not running\n", stderr)
            fputs("\nAction required:\n  - Link is not running. Run `lk start`.\n", stderr)
            return 1
        }
        return emitStatus(status)
    }

    @inline(never)
    private static func runWakeClient(args: [String]) -> Int32 {
        if args.contains("--help") || args.contains("-h") {
            puts("Usage: lk wkc <client|mac>")
            return 0
        }
        guard args.count == 1, let rawTarget = args.first, !rawTarget.isEmpty else {
            return failC("Usage: lk wkc <client|mac>")
        }
        let target = rawTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        if let directMAC = WakeOnLAN.normalizeMAC(target) {
            do {
                try WakeOnLAN.sendMagicPacket(mac: directMAC)
                out("Wake packet sent to \(directMAC).")
                return 0
            } catch {
                return fail(error.localizedDescription)
            }
        }

        // Refresh online clients and their LAN wake address, then try cache for an offline machine.
        let online = DirectHostBrowser.discover(timeout: 1.5)
        WakeClientCache.remember(online)
        if let match = online.first(where: {
            ClientIdentity.normalize($0.clientID) == ClientIdentity.normalize(target)
                || $0.name.caseInsensitiveCompare(target) == .orderedSame
                || $0.host.caseInsensitiveCompare(target) == .orderedSame
        }), let mac = match.mac {
            do {
                try WakeOnLAN.sendMagicPacket(mac: mac, broadcast: match.broadcast)
                let label = match.clientID.map { "\($0) \(match.name)" } ?? match.name
                out("Wake packet sent to \(label) (\(mac)).")
                return 0
            } catch {
                return fail(error.localizedDescription)
            }
        }
        if let cached = WakeClientCache.find(target) {
            do {
                try WakeOnLAN.sendMagicPacket(mac: cached.mac, broadcast: cached.broadcast)
                let label = cached.clientID.map { "\($0) \(cached.name)" } ?? cached.name
                out("Wake packet sent to \(label) (\(cached.mac)).")
                return 0
            } catch {
                return fail(error.localizedDescription)
            }
        }
        return fail("Unknown or offline client '\(target)'. Run `lk ls` while it is online first, or pass its MAC address.")
    }

    // MARK: - Helpers

    @inline(never)
    private static func isDirectListening(_ status: NSDictionary) -> Bool {
        let direct = dictVal(status, "direct")
        return boolVal(direct, "enabled") && boolVal(direct, "listening")
            && !strsVal(direct, "urls").isEmpty && rawStr(direct, "error") == nil
    }

    @inline(never)
    private static func emitStatus(_ status: NSDictionary) -> Int32 {
        let screenRecording = boolVal(status, "screenRecording")
        let accessibility = boolVal(status, "accessibility")
        let displays = dictsVal(status, "displays")
        let direct = dictVal(status, "direct")
        let directEnabled = boolVal(direct, "enabled")
        let directURLs = strsVal(direct, "urls")
        let directPort = optInt(direct, "port") ?? Int(DirectNetworkConfig.defaultPort)
        let update = dictVal(status, "update")
        let version = rawStr(update, "current") ?? rawStr(update, "currentVersion")
        var actions: [String] = []
        if !screenRecording {
            actions.append("Enable Screen Recording for Link in System Settings -> Privacy & Security -> Screen Recording.")
        }
        if !accessibility {
            actions.append("Enable Accessibility for Link in System Settings -> Privacy & Security -> Accessibility.")
        }
        let directReady = directEnabled && boolVal(direct, "listening") && !directURLs.isEmpty && direct?["error"] == nil
        if !directReady {
            actions.append(rawStr(direct, "error") ?? "Enable Direct Network in the Link app and check the selected port and network interface.")
        }
        if displays.isEmpty {
            actions.append("No display detected. Connect a display or create a virtual display in the Link app.")
        }

        let ready = actions.isEmpty
        let sessions = dictsVal(status, "sessions")

        outKV("Device:   ", rawStr(status, "name") ?? "Mac")
        if let clientID = rawStr(status, "clientId"), !clientID.isEmpty {
            outKV("Client ID: ", clientID)
        }
        if let version, !version.isEmpty {
            outKV("Version:  ", version)
        }
        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        let osStr = String(osVer.majorVersion) + "." + String(osVer.minorVersion) + "." + String(osVer.patchVersion)
        #if arch(arm64)
        let arch = "arm64"
        #elseif arch(x86_64)
        let arch = "x86_64"
        #else
        let arch = "unknown"
        #endif
        let codecList = strsVal(status, "codecs").joined(separator: ",")
        outKV("Host:     ", "macOS " + osStr + " (" + arch + "), codecs=" + (codecList.isEmpty ? "none" : codecList))
        puts(ready ? "Status:   Ready" : "Status:   Action required")
        if directEnabled {
            printSection("Direct:   enabled (port " + String(directPort) + ")", directURLs)
        } else {
            puts("Direct:   disabled")
        }
        if displays.isEmpty {
            puts("Displays: none")
        } else {
            var lines: [String] = []
            for d in displays { lines.append(formatDisplayLine(d)) }
            printSectionC("Displays:", lines)
        }
        let connections = optInt(status, "connections") ?? 0
        if !sessions.isEmpty {
            var lines: [String] = []
            for s in sessions { lines.append(formatSessionLine(s)) }
            printSectionC("Sessions:", lines)
        } else if connections > 0 {
            outKV("Sessions: ", String(connections))
        } else {
            puts("Sessions: none")
        }
        if let lastErr = str(status, "lastSessionError") {
            outKV("LastError: ", lastErr)
        }
        if let dispErr = str(status, "displayError") {
            outKV("DisplayErr: ", dispErr)
        }
        if !actions.isEmpty { printSectionC("\nAction required:", actions) }
        if !actions.isEmpty {
            puts("\nHelp:     https://github.com/anyoneliush/Link")
        }
        return 0
    }

    @inline(never) private static func parseJSON(_ data: Data?) -> NSDictionary? {
        data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? NSDictionary }
    }
    @inline(never) private static func val(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> Any? {
        dict?[String(cString: key)]
    }
    @inline(never) private static func rawStr(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> String? {
        val(dict, key) as? String
    }
    @inline(never) private static func str(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> String? {
        guard let raw = (val(dict, key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return raw
    }
    @inline(never) private static func boolVal(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> Bool {
        (val(dict, key) as? Bool) == true
    }
    @inline(never) private static func optInt(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> Int? {
        val(dict, key) as? Int
    }
    @inline(never) private static func intVal(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> Int {
        let v = val(dict, key)
        if let i = v as? Int { return i }
        if let d = v as? Double { return Int(d.rounded()) }
        return 0
    }
    @inline(never) private static func dictVal(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> NSDictionary? {
        val(dict, key) as? NSDictionary
    }
    @inline(never) private static func dictsVal(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> [NSDictionary] {
        val(dict, key) as? [NSDictionary] ?? []
    }
    @inline(never) private static func strsVal(_ dict: NSDictionary?, _ key: UnsafePointer<CChar>) -> [String] {
        val(dict, key) as? [String] ?? []
    }
    @inline(never) private static func appendMeta(_ dst: inout String, _ part: String) {
        if !dst.isEmpty { dst += ", " }
        dst += part
    }
    @inline(never) private static func appendMetaC(_ dst: inout String, _ part: UnsafePointer<CChar>) {
        appendMeta(&dst, String(cString: part))
    }
    @inline(never) private static func dims(_ w: Int, _ h: Int) -> String {
        String(w) + "x" + String(h)
    }
    @inline(never) private static func writeLine(_ line: String, _ stream: UnsafeMutablePointer<FILE>) {
        fputs(line, stream)
        fputc(0x0A, stream)
    }
    @inline(never) private static func out(_ line: String) { writeLine(line, stdout) }
    @inline(never) private static func outKV(_ prefix: UnsafePointer<CChar>, _ value: String) {
        fputs(prefix, stdout)
        writeLine(value, stdout)
    }

    @inline(never)
    private static func printSection(_ header: String, _ items: [String], stream: UnsafeMutablePointer<FILE> = stdout) {
        writeLine(header, stream)
        for item in items {
            fputs("  - ", stream)
            writeLine(item, stream)
        }
    }

    @inline(never)
    private static func printSectionC(_ header: UnsafePointer<CChar>, _ items: [String], stream: UnsafeMutablePointer<FILE> = stdout) {
        fputs(header, stream)
        fputc(0x0A, stream)
        for item in items {
            fputs("  - ", stream)
            writeLine(item, stream)
        }
    }

    @inline(never)
    private static func formatDisplayLine(_ display: NSDictionary) -> String {
        let name = str(display, "name") ?? str(display, "id") ?? "Display"
        let width = intVal(display, "width"), height = intVal(display, "height")
        let pixelWidth = intVal(display, "pixelWidth"), pixelHeight = intVal(display, "pixelHeight")
        let hz = intVal(display, "refreshRate")

        var meta = ""
        if width > 0 && height > 0 { appendMeta(&meta, dims(width, height)) }
        if pixelWidth > 0 && pixelHeight > 0 && (pixelWidth != width || pixelHeight != height) {
            appendMeta(&meta, dims(pixelWidth, pixelHeight) + " px")
        }
        if hz > 0 { appendMeta(&meta, String(hz) + "Hz") }
        if boolVal(display, "primary") { appendMetaC(&meta, "primary") }
        if boolVal(display, "isVirtual") { appendMetaC(&meta, "virtual") }
        if boolVal(display, "hdr") { appendMetaC(&meta, "HDR") }
        if let gpu = str(display, "gpu") { appendMeta(&meta, gpu) }
        return meta.isEmpty ? name : name + " (" + meta + ")"
    }

    @inline(never)
    private static func formatSessionLine(_ session: NSDictionary) -> String {
        let width = intVal(session, "width"), height = intVal(session, "height")
        let fps = intVal(session, "fps")
        let isDirect = boolVal(session, "direct")

        var meta = ""
        if width > 0 && height > 0 { appendMeta(&meta, dims(width, height)) }
        if fps > 0 { appendMeta(&meta, String(fps) + "fps") }
        if let enc = str(session, "encoder") ?? str(session, "codec") { appendMeta(&meta, enc) }
        if let path = str(session, "networkPath") { appendMeta(&meta, path) }
        else if isDirect { appendMetaC(&meta, "direct") }
        if let state = str(session, "connectionState") { appendMeta(&meta, state) }
        if let ice = str(session, "iceState"), ice != "connected" { appendMeta(&meta, "ice=" + ice) }
        if session["framesEncoded"] is NSNumber { appendMeta(&meta, "frames=" + String(intVal(session, "framesEncoded"))) }
        if !meta.isEmpty { return meta }
        return str(session, "id") ?? "active"
    }

    private enum LocalRequestResult {
        case response(Int, Data?)
        case notRunning
        case transportError(String)
    }

    @inline(never)
    private static func failRequest(_ result: LocalRequestResult, fallback: UnsafePointer<CChar>) -> Int32 {
        if case .transportError(let msg) = result { return fail(msg) }
        if case .response(_, let data) = result, let err = extractError(data) { return fail(err) }
        return failC(fallback)
    }

    @inline(never)
    private static func fetchStatus() -> NSDictionary? {
        guard case .response(let code, let data) = localRequest(method: "GET", path: "/api/status", body: nil),
              code == 200 else { return nil }
        return parseJSON(data)
    }

    @inline(never)
    private static func localRequest(method: UnsafePointer<CChar>, path: String, body: Data?, timeout: TimeInterval = 5) -> LocalRequestResult {
        guard let url = URL(string: "http://127.0.0.1:17581" + path) else { return .transportError("Invalid local API URL.") }
        let methodStr = String(cString: method)
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.httpMethod = methodStr
        if let localKey = LocalKeyStore.read() {
            req.setValue(localKey, forHTTPHeaderField: LocalKeyStore.headerName)
        }
        if methodStr != "GET" && methodStr != "HEAD" {
            req.setValue("http://127.0.0.1:17581", forHTTPHeaderField: "Origin")
        }
        if let body {
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let sem = DispatchSemaphore(value: 0)
        var result: LocalRequestResult = .transportError("Could not reach local Link host.")
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let http = response as? HTTPURLResponse {
                result = .response(http.statusCode, data)
            } else if let urlErr = error as? URLError, urlErr.code == .cannotConnectToHost {
                result = .notRunning
            } else {
                result = .transportError(error?.localizedDescription ?? "Could not reach local Link host.")
            }
            sem.signal()
        }.resume()
        sem.wait()
        return result
    }

    @inline(never)
    private static func runOpen(_ arguments: [String]) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = arguments
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    }

    @inline(never)
    private static func resolveAppBundleURL() -> URL {
        if let exec = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let bundle = exec.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if bundle.pathExtension == "app" {
                return bundle
            }
        }
        let bundleURL = Bundle.main.bundleURL.resolvingSymlinksInPath()
        if bundleURL.pathExtension == "app" {
            return bundleURL
        }
        let systemApp = URL(fileURLWithPath: "/Applications/Link.app")
        if FileManager.default.fileExists(atPath: systemApp.path) {
            return systemApp
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Link.app")
    }

    @inline(never)
    private static func intFlag(_ flag: UnsafePointer<CChar>, in args: [String]) -> Int? {
        guard let idx = args.firstIndex(of: String(cString: flag)), idx + 1 < args.count else { return nil }
        return Int(args[idx + 1])
    }

    @inline(never)
    private static func extractError(_ data: Data?) -> String? {
        rawStr(parseJSON(data), "error")
    }

    @inline(never)
    private static func fail(_ message: String) -> Int32 {
        fputs("Error: ", stderr)
        writeLine(message, stderr)
        return 1
    }

    @inline(never)
    private static func failC(_ message: UnsafePointer<CChar>) -> Int32 {
        fputs("Error: ", stderr)
        fputs(message, stderr)
        fputc(0x0A, stderr)
        return 1
    }
}
