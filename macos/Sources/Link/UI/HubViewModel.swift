import AppKit
import ServiceManagement

struct HubOnlineDevice: Equatable {
    let key: String
    let host: DiscoveredLinkHost
    let addressOptions: [String]
    var selectedAddress: String
}

struct HubState: Equatable {
    enum AICopyTarget: Equatable {
        case direct
    }

    let languageCode: String
    let deviceName: String
    let displayError: String?
    let screenRecording: Bool
    let accessibility: Bool
    let launchAtLogin: Bool
    let lockScreenAccess: Bool
    let connections: Int
    let directEnabled: Bool
    let directPort: UInt16
    let directToken: String
    let directInterfaces: [DirectNetworkInterface]
    let directAllInterfaces: [DirectNetworkInterface]
    let directDisabledInterfaces: [String]
    let directPasswordSet: Bool
    let directInterfacePorts: [String: UInt16]
    let selectedDirectAddress: String
    let directError: String?
    let onlineDevices: [HubOnlineDevice]
    let connectingDeviceKey: String?
    let deviceConnectError: String?
    let directCopied: Bool
    let aiCopiedTarget: AICopyTarget?
    let updaterState: AppUpdater.State
    let appVersion: String

    static func activeDirectIP(
        enabled: Bool,
        token: String,
        interfaces: [DirectNetworkInterface],
        selectedAddress: String
    ) -> String? {
        guard enabled, !token.isEmpty else { return nil }
        return interfaces.first(where: { $0.address == selectedAddress })?.address
            ?? interfaces.first?.address
    }

    private var selectedDirectInterface: DirectNetworkInterface? {
        guard directEnabled, !directToken.isEmpty else { return nil }
        return directInterfaces.first(where: { $0.address == selectedDirectAddress }) ?? directInterfaces.first
    }

    var directShareURL: String? {
        selectedDirectInterface.map {
            DirectNetwork.shareURL(ip: $0.address, port: directInterfacePorts[$0.name] ?? directPort, token: directToken)
        }
    }

    var directQRURL: String? {
        selectedDirectInterface.map {
            DirectNetwork.qrURL(ip: $0.address, port: directInterfacePorts[$0.name] ?? directPort, token: directToken)
        }
    }
}

@MainActor
final class HubViewModel {
    private let host: HostController
    let updater: AppUpdater

    struct ServiceHooks {
        var launchAtLoginStatus: @MainActor () -> SMAppService.Status = { SMAppService.mainApp.status }
        var setLaunchAtLogin: @MainActor (Bool) async throws -> Void = { enabled in
            try await LoginItemService.setEnabled(enabled)
        }
        var lockScreenStatus: @MainActor () -> SMAppService.Status = { PrivilegedDaemonService.service.status }
        var setLockScreen: @MainActor (Bool) throws -> Void = { try PrivilegedDaemonService.setEnabled($0) }
        var openLoginItemsSettings: @MainActor () -> Void = { SMAppService.openSystemSettingsLoginItems() }
        var presentError: @MainActor (
            _ tag: String,
            _ title: String,
            _ summary: String,
            _ context: String,
            _ rawError: String,
            _ status: String
        ) -> Void = NonModalAlert.presentError
    }
    var serviceHooks = ServiceHooks()

    var onChange: ((HubState) -> Void)?
    private var batchDepth = 0
    private var pendingChange = false

    var deviceName = "" {
        didSet { if deviceName != oldValue { notifyChange() } }
    }
    var displayError: String? {
        didSet { if displayError != oldValue { notifyChange() } }
    }
    var screenRecording = false {
        didSet { if screenRecording != oldValue { notifyChange() } }
    }
    var accessibility = false {
        didSet { if accessibility != oldValue { notifyChange() } }
    }
    var launchAtLogin = false {
        didSet { if launchAtLogin != oldValue { notifyChange() } }
    }
    var lockScreenAccess = false {
        didSet { if lockScreenAccess != oldValue { notifyChange() } }
    }
    var connections = 0 {
        didSet { if connections != oldValue { notifyChange() } }
    }
    var directEnabled = false {
        didSet { if directEnabled != oldValue { notifyChange() } }
    }
    var directPort: UInt16 = DirectNetworkConfig.defaultPort {
        didSet { if directPort != oldValue { notifyChange() } }
    }
    var directToken = "" {
        didSet { if directToken != oldValue { notifyChange() } }
    }
    var directInterfaces: [DirectNetworkInterface] = [] {
        didSet { if directInterfaces != oldValue { notifyChange() } }
    }
    var directAllInterfaces: [DirectNetworkInterface] = [] {
        didSet { if directAllInterfaces != oldValue { notifyChange() } }
    }
    var directDisabledInterfaces: [String] = [] {
        didSet { if directDisabledInterfaces != oldValue { notifyChange() } }
    }
    var directPasswordSet = false {
        didSet { if directPasswordSet != oldValue { notifyChange() } }
    }
    var onlineDevices: [HubOnlineDevice] = [] {
        didSet { if onlineDevices != oldValue { notifyChange() } }
    }
    var connectingDeviceKey: String? {
        didSet { if connectingDeviceKey != oldValue { notifyChange() } }
    }
    var deviceConnectError: String? {
        didSet { if deviceConnectError != oldValue { notifyChange() } }
    }
    private var devicesDiscoveryInFlight = false
    private var lastDevicesDiscovery = Date.distantPast
    var directInterfacePorts: [String: UInt16] = [:] {
        didSet { if directInterfacePorts != oldValue { notifyChange() } }
    }
    var selectedDirectAddress = "" {
        didSet { if selectedDirectAddress != oldValue { notifyChange() } }
    }
    var directError: String? {
        didSet { if directError != oldValue { notifyChange() } }
    }
    var directCopied = false {
        didSet { if directCopied != oldValue { notifyChange() } }
    }
    var aiCopiedTarget: HubState.AICopyTarget? {
        didSet { if aiCopiedTarget != oldValue { notifyChange() } }
    }

    private var directInFlight = false
    private var desiredDirectEnabled: Bool?
    private var directCopyResetWork: DispatchWorkItem?
    private var aiCopyResetWork: DispatchWorkItem?

    var directShareURL: String? {
        guard let iface = directInterfaces.first(where: { $0.address == selectedDirectAddress }) ?? directInterfaces.first,
              directEnabled, !directToken.isEmpty else { return nil }
        return DirectNetwork.shareURL(ip: iface.address, port: directInterfacePorts[iface.name] ?? directPort, token: directToken)
    }

    var directQRURL: String? {
        guard let iface = directInterfaces.first(where: { $0.address == selectedDirectAddress }) ?? directInterfaces.first,
              directEnabled, !directToken.isEmpty else { return nil }
        return DirectNetwork.qrURL(ip: iface.address, port: directInterfacePorts[iface.name] ?? directPort, token: directToken)
    }

    init(
        host: HostController,
        updater: AppUpdater? = nil,
        initialStatus: PlatformStatusCache.Snapshot? = nil
    ) {
        self.host = host
        self.updater = updater ?? .shared
        refreshLocal(status: initialStatus)
    }

    deinit {
        directCopyResetWork?.cancel()
        aiCopyResetWork?.cancel()
    }

    func makeState() -> HubState {
        HubState(
            languageCode: AppLanguage.shared.resolvedCode,
            deviceName: deviceName,
            displayError: displayError,
            screenRecording: screenRecording,
            accessibility: accessibility,
            launchAtLogin: launchAtLogin,
            lockScreenAccess: lockScreenAccess,
            connections: connections,
            directEnabled: directEnabled,
            directPort: directPort,
            directToken: directToken,
            directInterfaces: directInterfaces,
            directAllInterfaces: directAllInterfaces,
            directDisabledInterfaces: directDisabledInterfaces,
            directPasswordSet: directPasswordSet,
            directInterfacePorts: directInterfacePorts,
            selectedDirectAddress: selectedDirectAddress,
            directError: directError,
            onlineDevices: onlineDevices,
            connectingDeviceKey: connectingDeviceKey,
            deviceConnectError: deviceConnectError,
            directCopied: directCopied,
            aiCopiedTarget: aiCopiedTarget,
            updaterState: updater.state,
            appVersion: updater.currentVersion
        )
    }

    func notifyChange() {
        if batchDepth > 0 {
            pendingChange = true
            return
        }
        onChange?(makeState())
    }

    func performBatch(_ updates: () -> Void) {
        batchDepth += 1
        updates()
        batchDepth -= 1
        if batchDepth == 0 && pendingChange {
            pendingChange = false
            onChange?(makeState())
        }
    }

    func refreshLocal(status: PlatformStatusCache.Snapshot? = nil) {
        performBatch {
            deviceName = Host.current().localizedName ?? "Mac"
            displayError = host.displayError
            if let status {
                screenRecording = status.screenRecording
                accessibility = status.accessibility
                launchAtLogin = status.launchAtLogin
                lockScreenAccess = status.lockScreenAccess
            } else {
                let perms = PlatformPermissions.status()
                screenRecording = perms["screen"] ?? false
                accessibility = perms["control"] ?? false
                launchAtLogin = serviceHooks.launchAtLoginStatus() == .enabled
                lockScreenAccess = serviceHooks.lockScreenStatus() == .enabled
            }
            let prevConnections = connections
            connections = host.media.sessionCount
            if prevConnections == 0 && connections > 0 {
                updater.checkIfStale()
            }
            if !directInFlight {
                directEnabled = host.directConfig.enabled
            }
            directPort = host.directConfig.port
            directToken = host.directConfig.token
            directError = host.directError
            let all = DirectNetwork.interfaces()
            let disabled = Set(host.directConfig.disabledInterfaces)
            let enabled = all.filter { !disabled.contains($0.name) }
            directAllInterfaces = all
            directDisabledInterfaces = host.directConfig.disabledInterfaces
            directInterfaces = enabled
            directPasswordSet = !host.directConfig.password.isEmpty
            directInterfacePorts = host.directConfig.interfacePorts
            if !enabled.contains(where: { $0.address == selectedDirectAddress }) {
                selectedDirectAddress = enabled.first?.address ?? ""
            }
        }
    }

    func setDirectEnabled(_ enabled: Bool) {
        directEnabled = enabled
        desiredDirectEnabled = enabled
        guard !directInFlight else { return }
        directInFlight = true
        drainDirectEnabled()
    }

    private func drainDirectEnabled() {
        guard let target = desiredDirectEnabled else {
            directInFlight = false
            refreshLocal()
            return
        }
        desiredDirectEnabled = nil
        host.updateDirect(enabled: target) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.performBatch {
                    self.directPort = self.host.directConfig.port
                    self.directToken = self.host.directConfig.token
                    self.directError = self.host.directError
                }
            case .failure(let error):
                NSLog("Link Direct Network: %@", error.localizedDescription)
                self.directError = error.localizedDescription
            }
            self.drainDirectEnabled()
        }
    }

    func rotateDirectToken() {
        host.updateDirect(rotateToken: true) { [weak self] result in
            if case .failure(let error) = result {
                NSLog("Link Direct Network: %@", error.localizedDescription)
            }
            self?.refreshLocal()
        }
    }

    func setDirectPort(_ port: UInt16, completion: @escaping @MainActor (String?) -> Void) {
        host.updateDirect(port: port) { [weak self] result in
            self?.refreshLocal()
            switch result {
            case .success: completion(nil)
            case .failure(let error): completion(error.localizedDescription)
            }
        }
    }

    func setDirectInterface(_ name: String, enabled: Bool) {
        var disabled = host.directConfig.disabledInterfaces
        if enabled {
            disabled.removeAll { $0 == name }
        } else if !disabled.contains(name) {
            disabled.append(name)
        }
        host.updateDirect(disabledInterfaces: disabled) { [weak self] result in
            if case .failure(let error) = result {
                NSLog("Link Direct Network: %@", error.localizedDescription)
            }
            self?.refreshLocal()
        }
    }

    func setDirectInterfacePort(_ name: String, port: UInt16) {
        var ports = host.directConfig.interfacePorts
        ports[name] = port
        host.updateDirect(interfacePorts: ports) { [weak self] result in
            if case .failure(let error) = result {
                NSLog("Link Direct Network: %@", error.localizedDescription)
            }
            self?.refreshLocal()
        }
    }

    func setDirectPassword(_ password: String, completion: @escaping @MainActor (String?) -> Void) {
        host.updateDirect(password: password) { [weak self] result in
            self?.refreshLocal()
            switch result {
            case .success: completion(nil)
            case .failure(let error): completion(error.localizedDescription)
            }
        }
    }

    /// Browse for other Link clients without touching the local Direct listener or
    /// permission state. Discovery runs off the main actor so the GUI stays responsive.
    nonisolated static func discoverOnlineDevicesNow() -> [HubOnlineDevice] {
        let myID = ClientIdentity.normalize(SettingsStore.loadClientID())
        return DirectHostBrowser.discover(timeout: 1.0)
            .filter { ClientIdentity.normalize($0.clientID) != myID }
            .map { device -> HubOnlineDevice in
                let options = LinkCLI.connectionAddressCandidates(for: device)
                return HubOnlineDevice(
                    key: device.clientID ?? "\(device.name.lowercased())|\(device.host)",
                    host: device,
                    addressOptions: options,
                    selectedAddress: options.first ?? device.host
                )
            }
    }

    func refreshOnlineDevices(force: Bool = false) {
        let now = Date()
        if devicesDiscoveryInFlight { return }
        if !force, now.timeIntervalSince(lastDevicesDiscovery) < 4 { return }
        devicesDiscoveryInFlight = true
        lastDevicesDiscovery = now
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = HubViewModel.discoverOnlineDevicesNow()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.devicesDiscoveryInFlight = false
                let previous = Dictionary(uniqueKeysWithValues: self.onlineDevices.map { ($0.key, $0.selectedAddress) })
                let merged = found.map { device -> HubOnlineDevice in
                    var next = device
                    if let old = previous[device.key], device.addressOptions.contains(old) {
                        next.selectedAddress = old
                    }
                    return next
                }
                if self.onlineDevices != merged { self.onlineDevices = merged }
            }
        }
    }

    /// Mirrors `lk cc`: resolve the reachable address/port, ask the peer to approve,
    /// then open the grant URL. This is deliberately independent of local permissions.
    func connect(to device: HubOnlineDevice) {
        guard connectingDeviceKey == nil else { return }
        connectingDeviceKey = device.key
        deviceConnectError = nil
        let label = device.host.name
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var approved: URL?
            if let base = LinkCLI.reachableBaseURL(for: device.host, preferredAddress: device.selectedAddress) {
                approved = LinkCLI.requestInteractiveApproval(baseURL: base, clientLabel: label) ?? base
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.connectingDeviceKey = nil
                if let approved {
                    if !NSWorkspace.shared.open(approved) {
                        self.deviceConnectError = AppLanguage.shared.t("devices.connectFailed")
                    }
                } else {
                    self.deviceConnectError = AppLanguage.shared.t("devices.connectFailed")
                }
                self.refreshOnlineDevices(force: true)
            }
        }
    }

    func selectDeviceAddress(_ key: String, _ address: String) {
        guard let index = onlineDevices.firstIndex(where: { $0.key == key }),
              onlineDevices[index].addressOptions.contains(address),
              onlineDevices[index].selectedAddress != address else { return }
        onlineDevices[index].selectedAddress = address
    }

    func copyDirectURL() {
        guard let directShareURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(directShareURL, forType: .string)
        directCopied = true
        directCopyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.directCopied = false
        }
        directCopyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    func copyTroubleshootingForAI() {
        guard let err = directError else { return }
        let status = "enabled=\(directEnabled), port=\(directPort), interfaces=\(directInterfaces.count)"
        AITroubleshoot.copyPrompt(context: "Direct Network (port \(directPort))", error: err, status: status)
        aiCopiedTarget = .direct
        aiCopyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.aiCopiedTarget == .direct else { return }
            self.aiCopiedTarget = nil
        }
        aiCopyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    func requestPermission(_ kind: String) {
        _ = PlatformPermissions.request(kind)
        refreshLocal()
    }

    @MainActor
    private enum ServiceSetting {
        case launchAtLogin
        case remoteUnlock

        var logLabel: String {
            self == .launchAtLogin ? "Link login item" : "Link daemon"
        }
        var alertTag: String {
            self == .launchAtLogin ? "launch-at-login-error" : "remote-unlock-error"
        }
        var alertTitleKey: String {
            self == .launchAtLogin ? "alert.launchAtLoginFailed" : "alert.remoteUnlockFailed"
        }
        var alertSummaryKey: String {
            self == .launchAtLogin ? "alert.launchAtLoginSummary" : "alert.remoteUnlockSummary"
        }
        var aiContext: String {
            self == .launchAtLogin ? "Launch at Login (SMAppService.mainApp)" : "Remote Unlock (SMAppService.daemon)"
        }
        var extraStatus: String {
            self == .launchAtLogin ? "" : ", plist=\(PrivilegedDaemonService.plistName)"
        }
    }

    static func serviceStatusName(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }

    private func handleServiceToggleResult(
        _ setting: ServiceSetting,
        enabled: Bool,
        error: Error?,
        status: SMAppService.Status
    ) {
        let statusName = Self.serviceStatusName(status)
        let inApplications = Bundle.main.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/")
        let diagStatus = "action=\(enabled ? "enable" : "disable"), status=\(statusName), inApplications=\(inApplications)\(setting.extraStatus)"
        let needsApproval = enabled && status == .requiresApproval

        if error != nil || needsApproval {
            if let error {
                NSLog("%@: %@", setting.logLabel, error.localizedDescription)
            }
            if needsApproval {
                serviceHooks.openLoginItemsSettings()
            }
            let rawError: String
            if let error {
                let nsError = error as NSError
                rawError = "\(nsError.domain) (\(nsError.code)): \(error.localizedDescription)"
            } else {
                rawError = "SMAppService requires user approval in System Settings (status=requiresApproval)"
            }
            serviceHooks.presentError(
                setting.alertTag,
                AppLanguage.t(setting.alertTitleKey),
                AppLanguage.t(needsApproval ? "alert.loginItemRequiresApproval" : setting.alertSummaryKey),
                setting.aiContext,
                rawError,
                diagStatus
            )
        }
        refreshLocal()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        Task { [weak self] in
            guard let self else { return }
            var caught: Error?
            do {
                try await self.serviceHooks.setLaunchAtLogin(enabled)
            } catch {
                caught = error
            }
            PlatformStatusCache.shared.invalidate()
            self.handleServiceToggleResult(
                .launchAtLogin,
                enabled: enabled,
                error: caught,
                status: self.serviceHooks.launchAtLoginStatus()
            )
        }
    }

    func setLockScreenAccess(_ enabled: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var caught: Error?
            do {
                try self.serviceHooks.setLockScreen(enabled)
            } catch {
                caught = error
            }
            self.handleServiceToggleResult(
                .remoteUnlock,
                enabled: enabled,
                error: caught,
                status: self.serviceHooks.lockScreenStatus()
            )
        }
    }
}
