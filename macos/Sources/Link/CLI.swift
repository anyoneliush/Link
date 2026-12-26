import AppKit
import Darwin
import Foundation

enum LinkCLI {
    private static let notRunningMsg = "Link is not running. Run `lk start` first."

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

    static func activateExistingIfRunning() {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let existing = NSRunningApplication
            .runningApplications(withBundleIdentifier: "com.anyoneliush.link")
            .contains { $0.processIdentifier != myPID }
        guard existing else { return }
        let status = (try? runOpen(["-a", resolveAppBundleURL().path])) ?? 0
        exit(status)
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
        case "stop":
            code = runStop()
        case "restart":
            code = runRestart()
        case "url":
            code = runURL()
        case "status":
            code = runStatus()
        case "discover":
            code = runDiscover(args: rest)
        case "connect":
            code = runConnect(args: rest)
        case "update":
            code = runUpdate()
        case "display":
            code = runDisplay(args: rest)
        case "direct":
            code = runDirect(args: rest)
        case "wake":
            code = runWake(args: rest)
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
          lk                         Open the Link desktop window
          lk start [--headless]      Launch host in background and wait until ready
          lk stop                    Stop the running Link host
          lk restart                 Stop and relaunch the local Link host
          lk status                  Show host status, URLs, displays, and sessions
          lk discover [--json] [--timeout N]
                                             Discover Link hosts on the local network
          lk connect <name|host|url> [--token CODE] [--port N] [--print]
                                             Open a discovered or specified Link host
          lk url                     Print this device's Direct Network URLs
          lk update                  Check for updates and install if available
          lk display add --width W --height H [--hidpi]
                                             Create a virtual display
          lk display remove          Remove the virtual display
          lk direct on [--port N]    Enable Direct Network (LAN / VPN) listener
          lk direct off              Disable Direct Network listener
          lk direct rotate-token     Generate a new Direct Network access token
          lk wake <mac>              Send a Wake-on-LAN packet to a MAC address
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
            _ = try runOpen(["-g", "-a", appURL.path, "--args", "--headless"])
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
        var stopped = 0
        for app in running where app.processIdentifier != myPID {
            if app.terminate() { stopped += 1 }
        }
        puts(stopped > 0 ? "Stopped Link." : "Link is not running.")
        return 0
    }

    @inline(never)
    private static func runURL() -> Int32 {
        guard let status = fetchStatus() else {
            return fail(notRunningMsg)
        }
        let direct = dictVal(status, "direct")
        let urls = strsVal(direct, "urls")
        guard boolVal(direct, "listening"), !urls.isEmpty else {
            return fail(rawStr(direct, "error") ?? "Direct Network is not ready. Enable it with `lk direct on`.")
        }
        for url in urls { out(url) }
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
    private static func runDiscover(args: [String]) -> Int32 {
        var jsonOutput = false
        var timeout = 2.5
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "--json" {
                jsonOutput = true
            } else if arg == "--timeout" {
                guard index + 1 < args.count, let value = Double(args[index + 1]), value > 0 else {
                    return failC("Usage: lk discover [--json] [--timeout <seconds>]")
                }
                timeout = value
                index += 1
            } else if arg == "--help" || arg == "-h" {
                puts("Usage: lk discover [--json] [--timeout <seconds>]")
                return 0
            } else {
                return fail("Unknown argument: " + arg)
            }
            index += 1
        }
        let hosts = DirectHostBrowser.discover(timeout: timeout)
        if jsonOutput {
            let payload: [[String: Any]] = hosts.map { host in
                var row: [String: Any] = [
                    "name": host.name,
                    "host": host.host,
                    "addresses": host.hosts,
                    "port": host.port,
                    "url": host.displayURL,
                    "service": host.serviceType
                ]
                if !host.os.isEmpty { row["os"] = host.os }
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
            puts("No Link hosts found on the local network.")
            return 0
        }
        puts("NAME\tHOST\tPORT\tURL")
        for host in hosts {
            puts("\(host.name)\t\(host.host)\t\(host.port)\t\(host.displayURL)")
        }
        return 0
    }

    @inline(never)
    private static func runConnect(args: [String]) -> Int32 {
        var target: String?
        var token: String?
        var portOverride: Int?
        var timeout = 2.0
        var printOnly = false
        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--print":
                printOnly = true
            case "--token":
                guard index + 1 < args.count else { return failC("Missing access code after --token.") }
                token = args[index + 1]
                index += 1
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
                puts("Usage: lk connect <name|host|url> [--token <code>] [--port <port>] [--timeout <seconds>] [--print]")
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
            return failC("Usage: lk connect <name|host|url> [--token <code>] [--port <port>] [--print]")
        }

        var resolvedURL: URL?
        if rawTarget.lowercased().hasPrefix("http://") || rawTarget.lowercased().hasPrefix("https://") {
            guard let parsed = URL(string: rawTarget), parsed.host != nil else {
                return fail("Invalid target URL: " + rawTarget)
            }
            resolvedURL = parsed
        } else {
            let discovered = DirectHostBrowser.discover(timeout: timeout)
            if let match = discovered.first(where: { $0.name.caseInsensitiveCompare(rawTarget) == .orderedSame }) {
                let port = portOverride ?? match.port
                let host = match.hosts.first(where: { canReach(host: $0, port: port) }) ?? match.host
                let urlHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
                guard let url = URL(string: "http://\(urlHost):\(port)/") else {
                    return fail("Could not build URL for discovered host \(match.name).")
                }
                resolvedURL = url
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
        guard var url = resolvedURL else { return fail("Could not resolve Link host.") }
        if let token {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return fail("Access code must not be empty.") }
            if DirectNetworkConfig.isShortToken(trimmed) {
                url.appendPathComponent("t")
                url.appendPathComponent(trimmed)
            } else if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var items = components.queryItems ?? []
                items.removeAll { $0.name == "token" }
                items.append(URLQueryItem(name: "token", value: trimmed))
                components.queryItems = items
                guard let withToken = components.url else { return fail("Could not add access code to URL.") }
                url = withToken
            }
        }
        if printOnly {
            out(url.absoluteString)
            return 0
        }
        guard NSWorkspace.shared.open(url) else {
            return fail("Could not open " + url.absoluteString)
        }
        out("Opened " + url.absoluteString)
        return 0
    }

    private static func canReach(host: String, port: Int, timeout: TimeInterval = 0.35) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var resolved: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &resolved) == 0, let first = resolved else { return false }
        defer { freeaddrinfo(resolved) }
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let info = current {
            defer { current = info.pointee.ai_next }
            let fd = Darwin.socket(info.pointee.ai_family, info.pointee.ai_socktype, info.pointee.ai_protocol)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            let flags = fcntl(fd, F_GETFL, 0)
            guard flags >= 0 else { continue }
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            let rc = Darwin.connect(fd, info.pointee.ai_addr, info.pointee.ai_addrlen)
            if rc == 0 { return true }
            guard errno == EINPROGRESS else { continue }
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&descriptor, 1, Int32(max(1, timeout * 1000)))
            guard ready > 0 else { continue }
            var socketError: Int32 = 0
            var errorLength = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &errorLength) == 0, socketError == 0 {
                return true
            }
        }
        return false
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
    private static func runUpdate() -> Int32 {
        switch localRequest(method: "POST", path: "/api/update/check", body: nil, timeout: 15) {
        case .notRunning:
            return fail(notRunningMsg)
        case .transportError(let message):
            return fail(message)
        case .response(let code, let data):
            guard code == 200, let obj = parseJSON(data) else {
                return fail(extractError(data) ?? "Could not check for updates.")
            }
            if (obj["ok"] as? Bool) == false {
                return fail(str(obj, "error") ?? "Could not check for updates.")
            }
            let update = dictVal(obj, "update")
            let current = rawStr(update, "current") ?? ""
            let available = rawStr(update, "available") ?? ""
            let state = rawStr(update, "state") ?? "idle"
            if available.isEmpty || available == current || state == "idle" {
                if current.isEmpty {
                    puts("Up to date.")
                } else {
                    out("Up to date (" + current + ").")
                }
                return 0
            }

            switch localRequest(method: "POST", path: "/api/update/install", body: nil, timeout: 15) {
            case .notRunning:
                return fail(notRunningMsg)
            case .transportError(let message):
                return fail(message)
            case .response(let installCode, let installData):
                guard installCode == 200 else {
                    return fail(extractError(installData) ?? "Could not start update.")
                }
                out("Updating " + current + " -> " + available + "...")
                return 0
            }
        }
    }

    @inline(never)
    private static func runDisplay(args: [String]) -> Int32 {
        guard let action = args.first else {
            return failC("Usage: lk display add --width W --height H [--hidpi] | remove")
        }
        switch action {
        case "add":
            let width = intFlag("--width", in: args) ?? 1920
            let height = intFlag("--height", in: args) ?? 1080
            let hiDPI = args.contains("--hidpi")
            let json = "{\"width\":" + String(width) + ",\"height\":" + String(height)
                + ",\"hiDPI\":" + (hiDPI ? "true" : "false") + "}"
            let result = localRequest(method: "POST", path: "/api/displays", body: Data(json.utf8))
            guard case .response(let code, let data) = result, code == 200,
                  let obj = parseJSON(data) else {
                return failRequest(result, fallback: "Could not create virtual display.")
            }
            let w = optInt(obj, "width") ?? width
            let h = optInt(obj, "height") ?? height
            let pw = optInt(obj, "pixelWidth") ?? w
            let ph = optInt(obj, "pixelHeight") ?? h
            outKV("Display:  ", dims(w, h) + " (" + dims(pw, ph) + " px)")
            return 0

        case "remove":
            var virtualID: String?
            if let status = fetchStatus() {
                for d in dictsVal(status, "displays") where boolVal(d, "isVirtual") {
                    virtualID = rawStr(d, "id")
                    break
                }
            }
            guard let id = virtualID else {
                return failC("No virtual display is active.")
            }
            let result = localRequest(method: "DELETE", path: "/api/displays/" + id, body: nil)
            guard case .response(let code, _) = result, code == 200 else {
                return failRequest(result, fallback: "Could not remove virtual display.")
            }
            puts("Display:  removed")
            return 0

        default:
            return fail("Unknown display subcommand: " + action)
        }
    }

    @inline(never)
    private static func runDirect(args: [String]) -> Int32 {
        guard let action = args.first else {
            return failC("Usage: lk direct on [--port N] | off | rotate-token")
        }
        var setEnabled: Bool?
        var setPort: Int?
        var rotateToken = false
        let json: String
        switch action {
        case "on":
            setEnabled = true
            setPort = intFlag("--port", in: args)
            if let p = setPort {
                json = "{\"enabled\":true,\"port\":" + String(p) + "}"
            } else {
                json = "{\"enabled\":true}"
            }
        case "off":
            setEnabled = false
            json = "{\"enabled\":false}"
        case "rotate-token":
            rotateToken = true
            json = "{\"rotateToken\":true}"
        default:
            return fail("Unknown direct subcommand: " + action)
        }

        let result = localRequest(method: "POST", path: "/api/direct", body: Data(json.utf8), timeout: 10)
        switch result {
        case .notRunning:
            var cfg = SettingsStore.loadDirectNetwork()
            if let enabled = setEnabled { cfg.enabled = enabled }
            if let port = setPort {
                guard DirectNetworkConfig.isValidPort(port) else {
                    return failC("Direct port must be between 1024 and 65535 (excluding 7443 and 17581).")
                }
                cfg.port = UInt16(port)
            }
            if rotateToken || (cfg.enabled && cfg.token.isEmpty) {
                cfg.token = DirectNetworkConfig.generateToken()
            }
            do {
                try SettingsStore.saveDirectNetwork(cfg)
            } catch {
                return fail(error.localizedDescription)
            }
            var urls: [String] = []
            for iface in DirectNetwork.interfaces() {
                urls.append(DirectNetwork.shareURL(ip: iface.address, port: cfg.port, token: cfg.token))
            }
            let state = cfg.enabled ? "enabled" : "disabled"
            outKV("Direct:   ", state + " (port " + String(cfg.port) + "; starts on next `lk start`)")
            if cfg.enabled, !urls.isEmpty { printSectionC("URLs:", urls) }
            return 0
        case .transportError(let message):
            return fail(message)
        case .response(let code, let data):
            guard code == 200, let obj = parseJSON(data) else {
                return fail(extractError(data) ?? "Could not update Direct Network settings.")
            }
            let enabled = boolVal(obj, "enabled")
            let port = optInt(obj, "port") ?? Int(DirectNetworkConfig.defaultPort)
            let state = enabled ? "enabled" : "disabled"
            outKV("Direct:   ", state + " (port " + String(port) + ")")
            let urls = strsVal(obj, "urls")
            if enabled, !urls.isEmpty { printSectionC("URLs:", urls) }
            return 0
        }
    }

    @inline(never)
    private static func runWake(args: [String]) -> Int32 {
        var target: String?
        var broadcastOverride: String?
        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg == "--broadcast" {
                guard i + 1 < args.count else {
                    return failC("Missing IPv4 address after --broadcast.")
                }
                broadcastOverride = args[i + 1]
                i += 2
            } else if arg == "--help" || arg == "-h" {
                puts("Usage: lk wake <mac> [--broadcast <ip>]")
                return 0
            } else if arg.hasPrefix("-") {
                return fail("Unknown flag: " + arg)
            } else if target == nil {
                target = arg
                i += 1
            } else {
                return fail("Unexpected argument: " + arg)
            }
        }
        guard let target, !target.isEmpty else {
            return failC("Usage: lk wake <mac> [--broadcast <ip>]")
        }
        if let broadcastOverride, !WakeOnLAN.isValidBroadcastIPv4(broadcastOverride) {
            return fail("Invalid broadcast IPv4 address: " + broadcastOverride)
        }
        guard let rawMAC = WakeOnLAN.normalizeMAC(target) else {
            return fail("Invalid MAC address. Expected XX:XX:XX:XX:XX:XX.")
        }
        let localName = Host.current().localizedName ?? "this Mac"
        do {
            try WakeOnLAN.sendMagicPacket(mac: rawMAC, broadcast: broadcastOverride)
            out("Wake packet sent via " + localName + " (" + rawMAC + ").")
            return 0
        } catch {
            return fail(error.localizedDescription)
        }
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
        let availableVersion = rawStr(update, "available")

        var actions: [String] = []
        if !screenRecording {
            actions.append("Enable Screen Recording for Link in System Settings -> Privacy & Security -> Screen Recording.")
        }
        if !accessibility {
            actions.append("Enable Accessibility for Link in System Settings -> Privacy & Security -> Accessibility.")
        }
        let directReady = directEnabled && boolVal(direct, "listening") && !directURLs.isEmpty && direct?["error"] == nil
        if !directReady {
            actions.append(rawStr(direct, "error") ?? "Enable Direct Network (`lk direct on`) and check the selected port and network interface.")
        }
        if displays.isEmpty {
            actions.append("No display detected. Run `lk display add --width 1920 --height 1080 --hidpi` to create a virtual display.")
        }

        let ready = actions.isEmpty
        let sessions = dictsVal(status, "sessions")

        outKV("Device:   ", rawStr(status, "name") ?? "Mac")
        if let version, !version.isEmpty {
            if let availableVersion, !availableVersion.isEmpty, availableVersion != version {
                outKV("Version:  ", version + " (" + availableVersion + " available; run `lk update`)")
            } else {
                outKV("Version:  ", version)
            }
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
