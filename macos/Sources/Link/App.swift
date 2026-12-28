import AppKit
import Carbon
import Network
import UserNotifications

@main
@MainActor
enum LinkApp {
    static func main() {
        if CommandLine.arguments.contains("--daemon") {
            PrivilegedInputDaemon.run()
        }
        if LinkCLI.shouldHandle(CommandLine.arguments) {
            LinkCLI.run(CommandLine.arguments)
        }
        if CommandLine.arguments.count == 1 {
            LinkCLI.exitIfAlreadyRunning()
        }
        PlatformStatusCache.shared.invalidate()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

extension AppDelegate {
    static let connectNotificationCategory = "LINK_CONNECT"
    static let approveAction = "LINK_APPROVE"
    static let denyAction = "LINK_DENY"

    static func registerConnectNotificationCategory() {
        let approve = UNNotificationAction(identifier: approveAction, title: "同意", options: [])
        let deny = UNNotificationAction(identifier: denyAction, title: "拒绝", options: [])
        let category = UNNotificationCategory(
            identifier: connectNotificationCategory,
            actions: [deny, approve],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func requestNotificationPermissionIfNeeded() {
        Task { [weak self] in
            guard self != nil else { return }
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
        }
    }

    func presentConnectNotification(_ info: DirectConnectRequest) async -> Bool {
        let center = UNUserNotificationCenter.current()
        var settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            settings = await center.notificationSettings()
        }
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return false
        }
        let content = UNMutableNotificationContent()
        content.title = "Link 连接请求"
        let idSuffix = info.clientID.map { " (\($0))" } ?? ""
        content.body = "\(info.clientName)\(idSuffix) 请求连接"
        content.sound = .default
        content.categoryIdentifier = Self.connectNotificationCategory
        content.userInfo = ["requestId": info.id]
        let request = UNNotificationRequest(identifier: "link-connect-\(info.id)", content: content, trigger: nil)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let action = response.actionIdentifier
        let requestID = response.notification.request.content.userInfo["requestId"] as? String
        let broker = directApprovals
        Task {
            if let requestID {
                if action == "LINK_APPROVE" {
                    _ = await broker.approve(requestID)
                } else if action == "LINK_DENY" {
                    _ = await broker.deny(requestID)
                }
            }
            completionHandler()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private let host = HostController()
    private let updater: AppUpdater
    let directApprovals = DirectApprovalBroker()
    var statusItem: NSStatusItem!

    init(updater: AppUpdater? = nil) {
        self.updater = updater ?? .shared
        super.init()
    }
    private var server: HostHTTPServer!
    private var startupError: String?

    static func makeMainMenu(target: AnyObject? = nil) -> NSMenu {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        let quitItem = NSMenuItem(
            title: AppLanguage.t("menu.quit"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = .command
        quitItem.target = target ?? NSApplication.shared
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        return mainMenu
    }

    static func installMainMenu(on app: NSApplication, target: AnyObject? = nil) {
        app.mainMenu = makeMainMenu(target: target ?? app)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.installMainMenu(on: NSApp)
        LinkCLI.installOrUpdateWrapperIfNeeded()
        UNUserNotificationCenter.current().delegate = self
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(handleShowWindowRequest(_:)),
            name: Notification.Name("com.anyoneliush.link.showWindow"),
            object: nil
        )
        #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
        let uiTestMode = UITestHarness.isEnabled(CommandLine.arguments)
        let serverPort: UInt16 = uiTestMode ? 0 : DirectNetworkConfig.localAPIPort
        let localKeyURL: URL? = uiTestMode ? nil : LocalKeyStore.defaultURL
        #else
        let serverPort: UInt16 = DirectNetworkConfig.localAPIPort
        let localKeyURL: URL? = LocalKeyStore.defaultURL
        #endif
        let headlessLaunch = CommandLine.arguments.contains("--headless")
        #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
        let interactiveApprovals = !headlessLaunch && !uiTestMode
        #else
        let interactiveApprovals = !headlessLaunch
        #endif
        if interactiveApprovals {
            Self.registerConnectNotificationCategory()
            requestNotificationPermissionIfNeeded()
            Task { [weak self] in
                guard let self else { return }
                await self.directApprovals.setNotifier { [weak self] info in
                    guard let self else { return false }
                    return await self.presentConnectNotification(info)
                }
            }
        }
        let loginLaunch = headlessLaunch || NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == AEKeyword(keyAELaunchedAsLogInItem)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = Self.makeStatusBarIcon()
        statusItem.button?.toolTip = "Link"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        let resources = Bundle.main.resourceURL!.appendingPathComponent("Web")
        let transfer = host.transfer
        server = HostHTTPServer(
            webRoot: resources,
            port: serverPort,
            handler: { [host] request in
                await host.handle(request)
            },
            createUpload: { filename, destination, relativePath, transferId, isDirectory, destinationPath in
                try await HTTPFileIO.run {
                    try transfer.createUploadFileWithLease(
                        filename: filename,
                        destination: destination,
                        relativePath: relativePath,
                        transferId: transferId,
                        isDirectory: isDirectory,
                        destinationPath: destinationPath
                    )
                }
            },
            downloadLookup: { [host] token in
                await MainActor.run {
                    guard let entry = host.transfer.download(for: token) else { return nil }
                    return (entry.url, entry.name)
                }
            },
            localKeyURL: localKeyURL,
            directApprovalBroker: directApprovals,
            onDirectTokenRotated: { [host] next in
                try await MainActor.run { try host.adoptRotatedDirectToken(next) }
            }
        )
        host.onDirectConfigChanged = { [server] config, done in
            guard let server else { done(nil); return }
            Task {
                do {
                    try await server.configureDirect(config)
                    await MainActor.run { done(nil) }
                } catch {
                    await MainActor.run { done(error) }
                }
            }
        }
        host.onDirectTokenAdopted = { [weak self] in
            self?.mainWindow?.model.refreshLocal()
        }
        Task {
            do { try await server.run() }
            catch {
                startupError = error.localizedDescription
                NSLog("Link HTTP: %@", error.localizedDescription)
            }
        }
        let presentation = Task { @MainActor [weak self] in
            guard let self else { return }
            let status = await PlatformStatusCache.shared.snapshot()
            if !loginLaunch {
                #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
                let initialDevices = uiTestMode ? [] : await Self.preloadOnlineDevices()
                #else
                let initialDevices = await Self.preloadOnlineDevices()
                #endif
                self.showMainWindow(refreshPeers: false, initialStatus: status, initialDevices: initialDevices)
            }
            #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
            if uiTestMode { return }
            #endif
            LoginItemService.configureIfNeeded { [weak self] in
                self?.mainWindow?.model.refreshLocal()
            }
        }
        #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
        if uiTestMode {
            Task { @MainActor [weak self] in
                await presentation.value
                guard let self else { return }
                do { try await self.server.waitUntilListening() }
                catch {
                    fputs("[ui-test] server failed\n", stderr)
                    exit(1)
                }
                RunLoop.main.perform(inModes: [.default]) {
                    MainActor.assumeIsolated {
                        UITestHarness.run(delegate: self, args: CommandLine.arguments)
                    }
                }
            }
            return
        }
        #endif
        Task { [weak self] in
            await presentation.value
            guard let self else { return }
            do {
                try await self.server.waitUntilListening()
                if self.host.directConfig.enabled {
                    self.host.updateDirect(enabled: true) { [weak self] result in
                        if case .failure(let error) = result {
                            NSLog("Link Direct Network: %@", error.localizedDescription)
                        } else {
                            self?.mainWindow?.model.refreshLocal()
                        }
                    }
                }
                Task { [weak self] in
                    guard let self else { return }
                    do { try await self.host.displays.restoreVirtual() }
                    catch { self.host.displayError = error.localizedDescription }
                    self.mainWindow?.model.refreshLocal()
                }
                self.updater.startAutomaticChecks()
            } catch {
                self.startupError = error.localizedDescription
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
        if UITestHarness.isEnabled(CommandLine.arguments) { return }
        #endif
        guard !CommandLine.arguments.contains("--headless") else { return }
        requestNotificationPermissionIfNeeded()
    }

    var mainWindow: MainWindowController?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let active = host.directConfig.enabled && host.directError == nil
        let title = startupError ?? (active
            ? AppLanguage.t("menu.connected", ["count": "\(host.media.sessionCount)"])
            : AppLanguage.t("menu.local"))
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        let updateTitle: String?
        if AppUpdater.temporarilyDisabled {
            updateTitle = nil
        } else {
            switch updater.state {
            case .available(let release):
                updateTitle = AppLanguage.t("menu.updateAvailable", ["version": release.version])
            case .downloading(let version, let progress):
                updateTitle = AppLanguage.t("update.downloading", ["version": version, "pct": "\(Int(progress * 100))"])
            case .verifying:
                updateTitle = AppLanguage.t("update.verifying")
            case .installing:
                updateTitle = AppLanguage.t("update.installing")
            case .idle, .checking, .error:
                updateTitle = nil
            }
        }
        if let updateTitle {
            menu.addItem(withTitle: updateTitle, action: #selector(checkForUpdates), keyEquivalent: "").target = self
        }
        menu.addItem(withTitle: AppLanguage.t("menu.open"), action: #selector(openMainWindow), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: AppLanguage.t("menu.trayQuit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func checkForUpdates() {
        showMainWindow(refreshPeers: false)
        switch updater.state {
        case .available(let release):
            updater.presentAvailableUpdate(release)
        case .idle, .error:
            updater.checkForUpdates(manual: true)
        case .checking, .downloading, .verifying, .installing:
            break
        }
    }

    @objc func openMainWindow() {
        showMainWindow(refreshPeers: true)
    }

    @objc nonisolated private func handleShowWindowRequest(_ notification: Notification) {
        Task { @MainActor [weak self] in
            self?.openMainWindow()
        }
    }

    private static func preloadOnlineDevices() async -> [HubOnlineDevice] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: HubViewModel.discoverOnlineDevicesNow())
            }
        }
    }

    func showMainWindow(
        refreshPeers: Bool,
        initialStatus: PlatformStatusCache.Snapshot? = nil,
        initialDevices: [HubOnlineDevice]? = nil
    ) {
        if mainWindow == nil {
            guard let initialDevices else {
                Task { @MainActor [weak self] in
                    let devices = await Self.preloadOnlineDevices()
                    guard let self, self.mainWindow == nil else { return }
                    self.showMainWindow(
                        refreshPeers: refreshPeers,
                        initialStatus: initialStatus,
                        initialDevices: devices
                    )
                }
                return
            }
            let model = HubViewModel(host: host, updater: updater, initialStatus: initialStatus)
            model.onlineDevices = initialDevices
            mainWindow = MainWindowController(model: model)
        }
        mainWindow?.show(refreshPeers: refreshPeers)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return false
    }

    private static func makeStatusBarIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            NSColor.black.setFill()
            NSColor.black.setStroke()
            // Map official Link icon geometry (combined bbox x:245.2..799, y:294.4..785)
            // cleanly into an 18x18pt monochrome menu bar template icon.
            let scale: CGFloat = 16.0 / 554.0
            let tx: CGFloat = 1.0 - 245.2 * scale
            let ty: CGFloat = (18.0 - 491.0 * scale) * 0.5 - 294.4 * scale

            // Open screen bezel
            ctx.saveGState()
            ctx.translateBy(x: tx, y: ty)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: 40.96, y: 39.56)
            ctx.scaleBy(x: 0.92, y: 0.92)
            let bezel = CGMutablePath()
            bezel.move(to: CGPoint(x: 326, y: 277))
            bezel.addLine(to: CGPoint(x: 698, y: 277))
            bezel.addCurve(to: CGPoint(x: 802, y: 380), control1: CGPoint(x: 766, y: 277), control2: CGPoint(x: 802, y: 312))
            bezel.addLine(to: CGPoint(x: 802, y: 564.2))
            bezel.addCurve(to: CGPoint(x: 777, y: 589.14), control1: CGPoint(x: 802, y: 582.8), control2: CGPoint(x: 792.2, y: 594.6))
            bezel.addCurve(to: CGPoint(x: 754, y: 562.2), control1: CGPoint(x: 761.7, y: 583.65), control2: CGPoint(x: 754, y: 578.8))
            bezel.addLine(to: CGPoint(x: 754, y: 382))
            bezel.addCurve(to: CGPoint(x: 697, y: 325), control1: CGPoint(x: 754, y: 347), control2: CGPoint(x: 733, y: 325))
            bezel.addLine(to: CGPoint(x: 327, y: 325))
            bezel.addCurve(to: CGPoint(x: 270, y: 382), control1: CGPoint(x: 291, y: 325), control2: CGPoint(x: 270, y: 347))
            bezel.addLine(to: CGPoint(x: 270, y: 607))
            bezel.addCurve(to: CGPoint(x: 327, y: 664), control1: CGPoint(x: 270, y: 642), control2: CGPoint(x: 291, y: 664))
            bezel.addLine(to: CGPoint(x: 534.8, y: 664))
            bezel.addCurve(to: CGPoint(x: 557.6, y: 687), control1: CGPoint(x: 547.5, y: 664), control2: CGPoint(x: 553.4, y: 671.9))
            bezel.addCurve(to: CGPoint(x: 536.6, y: 712), control1: CGPoint(x: 561.7, y: 701.75), control2: CGPoint(x: 552.7, y: 712))
            bezel.addLine(to: CGPoint(x: 326, y: 712))
            bezel.addCurve(to: CGPoint(x: 222, y: 607), control1: CGPoint(x: 255, y: 712), control2: CGPoint(x: 222, y: 678))
            bezel.addLine(to: CGPoint(x: 222, y: 382))
            bezel.addCurve(to: CGPoint(x: 326, y: 277), control1: CGPoint(x: 222, y: 312), control2: CGPoint(x: 256, y: 277))
            bezel.closeSubpath()
            ctx.addPath(bezel)
            ctx.fillPath()

            // Minimalist smiling face inside screen
            ctx.setLineCap(.round)
            let eyes = CGMutablePath()
            eyes.move(to: CGPoint(x: 374, y: 474))
            eyes.addLine(to: CGPoint(x: 374, y: 482))
            eyes.move(to: CGPoint(x: 634, y: 474))
            eyes.addLine(to: CGPoint(x: 634, y: 482))
            ctx.setLineWidth(38)
            ctx.addPath(eyes)
            ctx.strokePath()

            let smile = CGMutablePath()
            smile.move(to: CGPoint(x: 468, y: 506))
            smile.addQuadCurve(to: CGPoint(x: 540, y: 506), control: CGPoint(x: 504, y: 548))
            ctx.setLineWidth(28)
            ctx.addPath(smile)
            ctx.strokePath()
            ctx.restoreGState()

            // Angled pointer
            ctx.saveGState()
            ctx.translateBy(x: tx, y: ty)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: 10, y: 9)
            let pointer = CGMutablePath()
            pointer.move(to: CGPoint(x: 566, y: 580))
            pointer.addCurve(to: CGPoint(x: 588, y: 559), control1: CGPoint(x: 559, y: 559), control2: CGPoint(x: 569, y: 552))
            pointer.addLine(to: CGPoint(x: 772, y: 625))
            pointer.addCurve(to: CGPoint(x: 772, y: 656), control1: CGPoint(x: 793, y: 632), control2: CGPoint(x: 789, y: 652))
            pointer.addLine(to: CGPoint(x: 723, y: 669))
            pointer.addLine(to: CGPoint(x: 766, y: 718))
            pointer.addCurve(to: CGPoint(x: 762, y: 766), control1: CGPoint(x: 781, y: 735), control2: CGPoint(x: 779, y: 753))
            pointer.addCurve(to: CGPoint(x: 715, y: 763), control1: CGPoint(x: 747, y: 778), control2: CGPoint(x: 726, y: 776))
            pointer.addLine(to: CGPoint(x: 666, y: 706))
            pointer.addLine(to: CGPoint(x: 642, y: 747))
            pointer.addCurve(to: CGPoint(x: 612, y: 745), control1: CGPoint(x: 633, y: 763), control2: CGPoint(x: 617, y: 761))
            pointer.closeSubpath()
            ctx.addPath(pointer)
            ctx.fillPath()
            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Link"
        return image
    }
}
