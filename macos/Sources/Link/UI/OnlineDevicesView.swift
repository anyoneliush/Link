import AppKit

@MainActor
final class OnlineDevicesView: NSView {
    private let titleLabel = HubTheme.makeLabel("", size: 12, weight: .semibold, color: .secondaryLabelColor)
    private let card = HubTheme.makeCard(cornerRadius: 14, hasShadow: true)
    private let listStack = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 8)
    private let emptyLabel = HubTheme.makeLabel("", size: 12.5, color: .secondaryLabelColor, singleLine: false)
    var onConnect: ((HubOnlineDevice) -> Void)?
    var onSelectAddress: ((String, String) -> Void)?
    private var menuDeviceKey: String?
    private var devices: [HubOnlineDevice] = []
    private var connectingKey: String?
    private var error: String?
    var deviceRowCount: Int { devices.count }
    private(set) var firstConnectButtonEnabled = false
    private(set) var firstDisplayedAddress: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        let outer = HubTheme.makeStack([titleLabel, card], orientation: .vertical, alignment: .width, spacing: 8)
        addSubview(outer)
        outer.pinEdges(to: self)
        card.addSubview(listStack)
        listStack.pinEdges(to: card, inset: 12)
        emptyLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 31).isActive = true
    }

    required convenience init?(coder: NSCoder) { fatalError() }

    func update(devices: [HubOnlineDevice], connectingKey: String?, error: String?, lang: AppLanguage) {
        if self.devices == devices, self.connectingKey == connectingKey, self.error == error,
           titleLabel.stringValue == lang.t("devices.title") { return }
        self.devices = devices
        self.connectingKey = connectingKey
        self.error = error
        titleLabel.stringValue = lang.t("devices.title")
        for view in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        firstConnectButtonEnabled = false
        firstDisplayedAddress = nil
        if let error {
            let errorLabel = HubTheme.makeLabel(error, size: 11.5, color: .systemOrange, singleLine: false)
            errorLabel.preferredMaxLayoutWidth = max(180, HubTheme.windowWidth - 92)
            listStack.addArrangedSubview(errorLabel)
        }
        guard !devices.isEmpty else {
            emptyLabel.stringValue = lang.t("devices.looking")
            emptyLabel.textColor = .secondaryLabelColor
            listStack.addArrangedSubview(emptyLabel)
            return
        }
        emptyLabel.removeFromSuperview()
        for (index, device) in devices.enumerated() {
            let dot = HubTheme.makeDot(size: 8, color: .systemGreen)
            let nameLabel = HubTheme.makeLabel(device.host.name, size: 13, weight: .semibold, singleLine: true)
            let address = "\(device.selectedAddress):\(device.host.port(forAddress: device.selectedAddress))"
            if index == 0 { firstDisplayedAddress = address }
            let addressLabel = HubTheme.makeLabel(address, size: 11.5, monospaced: true, color: .secondaryLabelColor, singleLine: true)
            let addressView: NSView
            if device.addressOptions.count > 1 {
                let control = HubActionControl()
                control.tracksHover = true
                control.translatesAutoresizingMaskIntoConstraints = false
                control.customAccessibilityRole = .popUpButton
                control.customAccessibilityLabel = address
                control.toolTip = address
                let chevron = HubTheme.makeSymbolView("chevron.up.down", size: 8, weight: .semibold, tint: .secondaryLabelColor)
                chevron.setContentHuggingPriority(.required, for: .horizontal)
                let addressStack = HubTheme.makeStack([addressLabel, chevron], orientation: .horizontal, alignment: .centerY, spacing: 4)
                control.addSubview(addressStack)
                addressStack.pinEdges(to: control)
                control.onClick = { [weak self] in self?.showAddressMenu(for: device, from: control) }
                addressView = control
            } else {
                addressView = addressLabel
            }
            let labels = HubTheme.makeStack([nameLabel, addressView], orientation: .vertical, alignment: .leading, spacing: 1)
            let button = ModernButton(variant: .secondary, compact: true, title: lang.t("devices.connect"))
            button.configure(title: lang.t("devices.connect"))
            button.isEnabled = connectingKey == nil || connectingKey == device.key
            button.isLoading = connectingKey == device.key
            button.onClick = { [weak self] in self?.onConnect?(device) }
            button.setContentHuggingPriority(.required, for: .horizontal)
            if index == 0 { firstConnectButtonEnabled = button.isEnabled }
            let row = HubTheme.makeStack([dot, labels, HubTheme.makeSpacer(priority: .init(1)), button], orientation: .horizontal, alignment: .centerY, spacing: 8)
            listStack.addArrangedSubview(row)
            if index < devices.count - 1 {
                listStack.addArrangedSubview(HubTheme.makeDivider(alpha: 0.35))
            }
        }
    }

    private func showAddressMenu(for device: HubOnlineDevice, from control: NSView) {
        menuDeviceKey = device.key
        let menu = NSMenu()
        for address in device.addressOptions {
            let item = NSMenuItem(
                title: "\(address):\(device.host.port(forAddress: address))",
                action: #selector(addressMenuItemSelected(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = address
            item.state = address == device.selectedAddress ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: control.bounds.maxY + 4), in: control)
    }

    @objc private func addressMenuItemSelected(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String, let key = menuDeviceKey else { return }
        onSelectAddress?(key, address)
    }
}
