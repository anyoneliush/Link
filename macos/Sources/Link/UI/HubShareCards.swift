import AppKit
import CoreImage.CIFilterBuiltins
import QuartzCore

// MARK: - QR Code Generator

enum QRCodeImage {
    private static let context = CIContext()

    static func make(from string: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = string.data(using: .utf8)!
        filter.correctionLevel = "L"
        guard let output = filter.outputImage else { return nil }
        let extent = output.extent.integral
        let n = Int(extent.width)
        guard n >= 21, n == Int(extent.height) else { return nil }

        // Render 1-pixel-per-module bitmap (top-down RGBA8) to read module matrix.
        var pixels = [UInt8](repeating: 255, count: n * n * 4)
        context.render(
            output,
            toBitmap: &pixels,
            rowBytes: n * 4,
            bounds: extent,
            format: .RGBA8,
            colorSpace: CGColorSpaceCreateDeviceRGB()
        )

        // Crop CoreImage's outer quiet zone to the active QR module bounds.
        var minX = n, maxX = -1, minY = n, maxY = -1
        for y in 0..<n {
            for x in 0..<n where pixels[(y * n + x) * 4] < 128 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        let q = maxX - minX + 1
        guard q >= 21, q == (maxY - minY + 1) else { return nil }

        let canvasSize: CGFloat = 352 // 4x of 88pt
        let m = canvasSize / CGFloat(q)
        guard let cgCtx = CGContext(
            data: nil,
            width: Int(canvasSize),
            height: Int(canvasSize),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        cgCtx.setAllowsAntialiasing(true)
        cgCtx.setShouldAntialias(true)
        // Finder patterns round the three outer corners; mirror that curvature on
        // the data-only bottom-right corner so the QR badge has a consistent outline.
        let cornerRadius = 2.5 * m
        let outline = CGMutablePath()
        outline.move(to: CGPoint(x: 0, y: 0))
        outline.addLine(to: CGPoint(x: canvasSize - cornerRadius, y: 0))
        outline.addArc(
            center: CGPoint(x: canvasSize - cornerRadius, y: cornerRadius),
            radius: cornerRadius,
            startAngle: -.pi / 2,
            endAngle: 0,
            clockwise: false
        )
        outline.addLine(to: CGPoint(x: canvasSize, y: canvasSize))
        outline.addLine(to: CGPoint(x: 0, y: canvasSize))
        outline.closeSubpath()
        cgCtx.addPath(outline)
        cgCtx.clip()
        // Clear whole modules that would otherwise be sliced by the rounded
        // bottom-right clip, leaving a clean white corner instead of cut fragments.
        let blankCorner = CGRect(x: canvasSize - cornerRadius, y: 0, width: cornerRadius, height: cornerRadius)
        let fg = CGColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 1.0)
        cgCtx.setFillColor(fg)
        cgCtx.setStrokeColor(fg)

        // CIContext.render writes top-down (y=0 is top row).
        // After cropping to [minX...maxX, minY...maxY], the three 7x7 finder patterns
        // sit at top-left (0,0), top-right (q-7,0), and bottom-left (0,q-7).
        func isFinder(_ x: Int, _ y: Int) -> Bool {
            (x < 7 && y < 7) || (x >= q - 7 && y < 7) || (x < 7 && y >= q - 7)
        }

        // Draw non-finder modules cleanly (CGContext is bottom-up, so flip Y).
        let overlap: CGFloat = 0.25
        for y in 0..<q {
            for x in 0..<q {
                if isFinder(x, y) { continue }
                let sx = minX + x
                let sy = minY + y
                if pixels[(sy * n + sx) * 4] < 128 {
                    let rect = CGRect(
                        x: CGFloat(x) * m - overlap * 0.5,
                        y: CGFloat(q - 1 - y) * m - overlap * 0.5,
                        width: m + overlap,
                        height: m + overlap
                    )
                    if rect.intersects(blankCorner) { continue }
                    cgCtx.fill(rect)
                }
            }
        }

        // Draw the three 7x7 finder patterns with only the outer-facing corner rounded.
        enum OuterCorner { case topLeft, topRight, bottomLeft }
        func oneCornerPath(_ r: CGRect, corner: OuterCorner, radius: CGFloat) -> CGPath {
            let p = CGMutablePath()
            let tl: CGFloat = corner == .topLeft ? radius : 0
            let tr: CGFloat = corner == .topRight ? radius : 0
            let bl: CGFloat = corner == .bottomLeft ? radius : 0
            p.move(to: CGPoint(x: r.minX + tl, y: r.maxY))
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: tr)
            p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: 0)
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: bl)
            p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: tl)
            p.closeSubpath()
            return p
        }

        let finders: [(Int, Int, OuterCorner)] = [
            (0, 0, .topLeft),
            (q - 7, 0, .topRight),
            (0, q - 7, .bottomLeft),
        ]
        cgCtx.setLineJoin(.miter)
        for (fx, fy, corner) in finders {
            let bx = CGFloat(fx) * m
            let by = CGFloat(q - fy - 7) * m
            let ringRect = CGRect(x: bx + 0.5 * m, y: by + 0.5 * m, width: 6 * m, height: 6 * m)
            cgCtx.setLineWidth(m)
            cgCtx.addPath(oneCornerPath(ringRect, corner: corner, radius: 2.0 * m))
            cgCtx.strokePath()

            let coreRect = CGRect(x: bx + 2 * m, y: by + 2 * m, width: 3 * m, height: 3 * m)
            cgCtx.addPath(oneCornerPath(coreRect, corner: corner, radius: 1.0 * m))
            cgCtx.fillPath()
        }

        guard let cg = cgCtx.makeImage() else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: canvasSize, height: canvasSize))
    }

    @MainActor
    static func makeCrispView(image: NSImage? = nil) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.translatesAutoresizingMaskIntoConstraints = false
        view.layer?.magnificationFilter = .linear
        view.layer?.minificationFilter = .trilinear
        view.layer?.contentsGravity = .resizeAspect
        setCrispImage(image, on: view)
        return view
    }

    @MainActor
    static func setCrispImage(_ image: NSImage?, on view: NSView) {
        view.layer?.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
}

@MainActor
private struct QRCodeBadge {
    static let badgeSize: CGFloat = 88

    let view = ThemedView()
    private let qrView = QRCodeImage.makeCrispView()
    private var currentURL: String?

    init() {
        view.pinSize(width: Self.badgeSize, height: Self.badgeSize)
        view.layer?.cornerRadius = 8
        view.layer?.cornerCurve = .continuous
        view.addSubview(qrView)
        qrView.pinCenter(in: view)
        let qrWidth = qrView.widthAnchor.constraint(equalToConstant: Self.badgeSize)
        let qrHeight = qrView.heightAnchor.constraint(equalToConstant: Self.badgeSize)
        NSLayoutConstraint.activate([qrWidth, qrHeight])
        view.onAppearance = { container, dark in
            container.layer?.backgroundColor = dark ? NSColor.white.cgColor : nil
            let size: CGFloat = dark ? (Self.badgeSize - 8) : Self.badgeSize
            qrWidth.constant = size
            qrHeight.constant = size
        }
    }

    mutating func update(url: String?) {
        if let url {
            if url != currentURL {
                currentURL = url
                let image = QRCodeImage.make(from: url)
                QRCodeImage.setCrispImage(image, on: qrView)
                view.isHidden = (image == nil)
            }
        } else {
            currentURL = nil
            QRCodeImage.setCrispImage(nil, on: qrView)
            view.isHidden = true
        }
    }
}

@MainActor
private func configureShareCopyButton(_ button: ModernButton, copied: Bool, lang: AppLanguage) {
    button.variant = copied ? .success : .primary
    button.setFlexibleWidth()
    button.configure(
        title: copied ? lang.t("share.copied") : lang.t("share.copyLink"),
        leadingSymbol: copied ? "checkmark" : "link"
    )
}

@MainActor
func configureAICopyButton(_ button: ModernButton, copied: Bool, lang: AppLanguage) {
    button.variant = copied ? .success : .secondary
    button.configure(
        title: copied ? lang.t("ai.copied") : lang.t("ai.copy"),
        leadingSymbol: copied ? "checkmark" : "doc.on.doc"
    )
}

// MARK: - Port Editor Popover

final class PortEditorViewController: NSViewController {
    private let initialPort: UInt16
    private let onApplyPort: (UInt16, @escaping @MainActor (String?) -> Void) -> Void
    private let onDismiss: () -> Void

    private let titleLabel = HubTheme.makeLabel("", size: 12.5, weight: .semibold)
    private let textField = NSTextField()
    private let applyButton = ModernButton(variant: .primary, compact: true)
    private let footnoteLabel = HubTheme.makeLabel("", size: 11, color: .secondaryLabelColor, singleLine: false)
    private var isApplying = false
    private var applyGen: UInt64 = 0

    init(
        initialPort: UInt16,
        onApplyPort: @escaping (UInt16, @escaping @MainActor (String?) -> Void) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.initialPort = initialPort
        self.onApplyPort = onApplyPort
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required convenience init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let lang = AppLanguage.shared
        let container = NSView()
        container.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = lang.t("direct.portTitle")

        textField.translatesAutoresizingMaskIntoConstraints = false
        textField.bezelStyle = .roundedBezel
        textField.font = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
        textField.placeholderString = "7444"
        textField.stringValue = String(initialPort)
        textField.target = self
        textField.action = #selector(submitDraftAction(_:))
        (textField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        textField.pinSize(width: 96)

        applyButton.configure(title: lang.t("direct.portApply"))
        applyButton.onClick = { [weak self] in self?.submitDraft() }

        let inputRow = HubTheme.makeStack([textField, applyButton], orientation: .horizontal, alignment: .centerY, spacing: 8)
        footnoteLabel.stringValue = lang.t("direct.portHint")
        footnoteLabel.preferredMaxLayoutWidth = 196

        let stack = HubTheme.makeStack([titleLabel, inputRow, footnoteLabel], orientation: .vertical, alignment: .leading, spacing: 10)
        container.addSubview(stack)
        container.pinSize(width: 224)
        stack.pinEdges(to: container, inset: 14)

        self.view = container
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        applyGen &+= 1
    }

    func setError(_ message: String?) {
        if let message {
            footnoteLabel.stringValue = message
            footnoteLabel.textColor = .systemOrange
        } else {
            footnoteLabel.stringValue = AppLanguage.shared.t("direct.portHint")
            footnoteLabel.textColor = .secondaryLabelColor
        }
    }

    @objc private func submitDraftAction(_ sender: Any?) {
        submitDraft()
    }

    private func submitDraft() {
        guard !isApplying else { return }
        let lang = AppLanguage.shared
        let trimmed = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let num = Int(trimmed), DirectNetworkConfig.isValidPort(num) else {
            setError(lang.t("direct.portInvalid"))
            return
        }
        isApplying = true
        applyButton.isEnabled = false
        applyGen &+= 1
        let gen = applyGen
        onApplyPort(UInt16(num)) { [weak self] err in
            guard let self else { return }
            self.isApplying = false
            self.applyButton.isEnabled = true
            guard self.applyGen == gen, self.isViewLoaded, self.view.window != nil else { return }
            if let err {
                self.setError(err)
            } else {
                self.setError(nil)
                self.onDismiss()
            }
        }
    }
}

// MARK: - Password Editor Popover

final class PasswordEditorViewController: NSViewController {
    private let hasPassword: Bool
    private let onApplyPassword: (String, @escaping @MainActor (String?) -> Void) -> Void
    private let onDismiss: () -> Void

    private let titleLabel = HubTheme.makeLabel("", size: 12.5, weight: .semibold)
    private let passwordField = NSSecureTextField()
    private let saveButton = ModernButton(variant: .primary, compact: true)
    private let clearButton = ModernButton(variant: .secondary, compact: true)
    private let hintLabel = HubTheme.makeLabel("", size: 11, color: .secondaryLabelColor, singleLine: false)
    private var isApplying = false
    private var applyGen: UInt64 = 0

    init(
        hasPassword: Bool,
        onApplyPassword: @escaping (String, @escaping @MainActor (String?) -> Void) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.hasPassword = hasPassword
        self.onApplyPassword = onApplyPassword
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required convenience init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let lang = AppLanguage.shared
        let container = NSView()
        titleLabel.stringValue = lang.t("direct.passwordTitle")

        passwordField.translatesAutoresizingMaskIntoConstraints = false
        passwordField.bezelStyle = .roundedBezel
        passwordField.placeholderString = lang.t("direct.passwordPlaceholder")
        passwordField.target = self
        passwordField.action = #selector(submitField(_:))
        (passwordField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        passwordField.widthAnchor.constraint(equalToConstant: 220).isActive = true

        hintLabel.stringValue = lang.t("direct.passwordHint")
        hintLabel.preferredMaxLayoutWidth = 250
        saveButton.configure(title: lang.t("direct.portApply"))
        saveButton.onClick = { [weak self] in self?.submitDraft() }
        clearButton.configure(title: lang.t("direct.passwordClear"))
        clearButton.isHidden = !hasPassword
        clearButton.onClick = { [weak self] in self?.submitDraft(forcedValue: "") }

        let actions = HubTheme.makeStack([clearButton, HubTheme.makeSpacer(priority: .init(1)), saveButton], orientation: .horizontal, alignment: .centerY, spacing: 8)
        let stack = HubTheme.makeStack([titleLabel, passwordField, hintLabel, actions], orientation: .vertical, alignment: .leading, spacing: 10)
        container.addSubview(stack)
        container.pinSize(width: 270)
        stack.pinEdges(to: container, inset: 14)
        self.view = container
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        applyGen &+= 1
    }

    @objc private func submitField(_ sender: Any?) {
        submitDraft()
    }

    private func submitDraft(forcedValue: String? = nil) {
        guard !isApplying else { return }
        let rawValue = forcedValue ?? passwordField.stringValue
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard forcedValue != nil || !value.isEmpty else {
            hintLabel.stringValue = AppLanguage.shared.t("direct.passwordPlaceholder")
            hintLabel.textColor = .systemOrange
            return
        }
        isApplying = true
        saveButton.isEnabled = false
        clearButton.isEnabled = false
        applyGen &+= 1
        let gen = applyGen
        onApplyPassword(value) { [weak self] err in
            guard let self else { return }
            self.isApplying = false
            self.saveButton.isEnabled = true
            self.clearButton.isEnabled = true
            guard self.applyGen == gen, self.isViewLoaded, self.view.window != nil else { return }
            if let err {
                self.hintLabel.stringValue = err
                self.hintLabel.textColor = .systemOrange
            } else {
                self.hintLabel.stringValue = AppLanguage.shared.t("direct.passwordHint")
                self.hintLabel.textColor = .secondaryLabelColor
                self.onDismiss()
            }
        }
    }
}

// MARK: - Direct Share Card

final class NetworkSettingsViewController: NSViewController {
    private var interfaces: [DirectNetworkInterface]
    private var disabledNames: Set<String>
    private var port: UInt16
    private var interfacePorts: [String: UInt16]
    private let onToggle: (String, Bool) -> Void
    private let onSetInterfacePort: (String, UInt16) -> Void
    private let onSetPort: (UInt16, @escaping @MainActor (String?) -> Void) -> Void
    private var hasPassword: Bool
    private let onSetPassword: (String, @escaping @MainActor (String?) -> Void) -> Void
    private var lockScreenAccess: Bool
    private var launchAtLogin: Bool
    private let onSetLockScreenAccess: (Bool) -> Void
    private let onSetLaunchAtLogin: (Bool) -> Void
    private let onDismiss: () -> Void
    private let lockScreenSwitch = NSSwitch()
    private let launchAtLoginSwitch = NSSwitch()
    private let networkStack = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 0)
    private let portField = NSTextField()
    private let portApplyButton = ModernButton(variant: .primary, compact: true)
    private let passwordField = NSSecureTextField()
    private let passwordStatusLabel = HubTheme.makeLabel("", size: 11, color: .secondaryLabelColor, singleLine: false)
    private let passwordSaveButton = ModernButton(variant: .primary, compact: true)
    private let passwordClearButton = ModernButton(variant: .secondary, compact: true)
    private let feedbackLabel = HubTheme.makeLabel("", size: 11, color: .systemOrange, singleLine: false)
    private let tabControl = NSSegmentedControl(labels: ["", "", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let pageStack = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 0)
    private var outerStack: NSStackView!
    private var pages: [NSView] = []
    private var switches: [NSSwitch] = []
    private var portApplying = false
    private var passwordApplying = false
    private var portGen: UInt64 = 0
    private var passwordGen: UInt64 = 0

    private let panelWidth: CGFloat = 360
    private let contentWidth: CGFloat = 304
    private let typeColumnWidth: CGFloat = 42
    private let ipColumnWidth: CGFloat = 132
    private let portColumnWidth: CGFloat = 58
    private let statusColumnWidth: CGFloat = 46
    private let columnGap: CGFloat = 8

    init(
        interfaces: [DirectNetworkInterface],
        disabledNames: Set<String>,
        port: UInt16,
        interfacePorts: [String: UInt16],
        hasPassword: Bool,
        lockScreenAccess: Bool,
        launchAtLogin: Bool,
        onToggle: @escaping (String, Bool) -> Void,
        onSetInterfacePort: @escaping (String, UInt16) -> Void,
        onSetPort: @escaping (UInt16, @escaping @MainActor (String?) -> Void) -> Void,
        onSetPassword: @escaping (String, @escaping @MainActor (String?) -> Void) -> Void,
        onSetLockScreenAccess: @escaping (Bool) -> Void,
        onSetLaunchAtLogin: @escaping (Bool) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.interfaces = interfaces
        self.disabledNames = disabledNames
        self.port = port
        self.interfacePorts = interfacePorts
        self.hasPassword = hasPassword
        self.lockScreenAccess = lockScreenAccess
        self.launchAtLogin = launchAtLogin
        self.onToggle = onToggle
        self.onSetInterfacePort = onSetInterfacePort
        self.onSetPort = onSetPort
        self.onSetPassword = onSetPassword
        self.onSetLockScreenAccess = onSetLockScreenAccess
        self.onSetLaunchAtLogin = onSetLaunchAtLogin
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
    }

    required convenience init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let lang = AppLanguage.shared
        let container = NSView()

        // MARK: Basic network configuration
        portField.font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        portField.placeholderString = String(DirectNetworkConfig.defaultPort)
        portField.stringValue = String(port)
        portField.setAccessibilityLabel(lang.t("direct.portTitle"))
        portApplyButton.configure(title: lang.t("direct.portApply"))
        portApplyButton.setStableWidth(forTitles: [lang.t("direct.portApply")])
        portApplyButton.onClick = { [weak self] in self?.applyPort() }
        let portBox = SettingsFieldBox(field: portField)
        portBox.widthAnchor.constraint(equalToConstant: 142).isActive = true
        let portRow = HubTheme.makeStack([portBox, portApplyButton, HubTheme.makeSpacer(priority: .init(1))], orientation: .horizontal, alignment: .centerY, spacing: 8)
        let portGroup = HubTheme.makeStack([HubTheme.makeLabel(lang.t("direct.portTitle"), size: 12, weight: .medium), portRow], orientation: .vertical, alignment: .leading, spacing: 5)

        passwordField.font = NSFont.systemFont(ofSize: 13)
        passwordField.placeholderString = lang.t("direct.passwordPlaceholder")
        passwordField.setAccessibilityLabel(lang.t("direct.passwordTitle"))
        passwordSaveButton.configure(title: lang.t("direct.portApply"))
        passwordSaveButton.setStableWidth(forTitles: [lang.t("direct.portApply")])
        passwordSaveButton.onClick = { [weak self] in self?.applyPassword() }
        passwordClearButton.configure(title: lang.t("direct.passwordClear"))
        passwordClearButton.setStableWidth(forTitles: [lang.t("direct.passwordClear")])
        passwordClearButton.onClick = { [weak self] in self?.clearPassword() }
        let passwordBox = SettingsFieldBox(field: passwordField)
        passwordBox.widthAnchor.constraint(equalToConstant: 142).isActive = true
        let passwordHeader = HubTheme.makeStack([HubTheme.makeLabel(lang.t("direct.passwordTitle"), size: 12, weight: .medium), HubTheme.makeSpacer(priority: .init(1)), passwordStatusLabel], orientation: .horizontal, alignment: .centerY, spacing: 8)
        let passwordRow = HubTheme.makeStack([passwordBox, passwordSaveButton, passwordClearButton, HubTheme.makeSpacer(priority: .init(1))], orientation: .horizontal, alignment: .centerY, spacing: 8)
        let passwordGroup = HubTheme.makeStack([passwordHeader, passwordRow], orientation: .vertical, alignment: .leading, spacing: 5)

        let basicContent = HubTheme.makeStack([portGroup, HubTheme.makeDivider(alpha: 0.3), passwordGroup], orientation: .vertical, alignment: .leading, spacing: 10)
        let basicCard = makeSettingsCard(basicContent)

        // MARK: System features
        func makeServiceRow(_ titleKey: String, helpKey: String?, toggle: NSSwitch, tag: Int) -> NSView {
            let label = HubTheme.makeLabel(lang.t(titleKey), size: 12.5, weight: .medium)
            if let helpKey { label.toolTip = lang.t(helpKey) }
            toggle.controlSize = .small
            toggle.tag = tag
            toggle.target = self
            toggle.action = #selector(serviceSwitchChanged(_:))
            toggle.setContentHuggingPriority(.required, for: .horizontal)
            toggle.widthAnchor.constraint(equalToConstant: 32).isActive = true
            let content = HubTheme.makeStack([label, HubTheme.makeSpacer(priority: .init(1)), toggle], orientation: .horizontal, alignment: .centerY, spacing: 8)
            return makeHoverRow(content, height: 32, leadingInset: 2, trailingInset: 2)
        }
        let lockScreenRow = makeServiceRow("footer.remoteUnlock", helpKey: "footer.remoteUnlockHelp", toggle: lockScreenSwitch, tag: 0)
        let launchAtLoginRow = makeServiceRow("footer.launchAtLogin", helpKey: nil, toggle: launchAtLoginSwitch, tag: 1)
        let systemContent = HubTheme.makeStack([lockScreenRow, HubTheme.makeDivider(alpha: 0.3), launchAtLoginRow], orientation: .vertical, alignment: .width, spacing: 0)
        let systemCard = makeSettingsCard(systemContent)

        // MARK: Network interface table
        let networkCard = makeSettingsCard(networkStack)
        pages = [basicCard, systemCard, networkCard]
        for page in pages { pageStack.addArrangedSubview(page) }
        for (index, page) in pages.enumerated() { page.isHidden = index != 0 }

        tabControl.segmentStyle = .rounded
        tabControl.segmentDistribution = .fillEqually
        tabControl.controlSize = .regular
        tabControl.selectedSegment = 0
        tabControl.target = self
        tabControl.action = #selector(tabChanged(_:))
        tabControl.translatesAutoresizingMaskIntoConstraints = false
        tabControl.heightAnchor.constraint(equalToConstant: 28).isActive = true
        setTabTitles(lang)

        feedbackLabel.preferredMaxLayoutWidth = contentWidth
        let outer = HubTheme.makeStack([tabControl, pageStack, feedbackLabel], orientation: .vertical, alignment: .width, spacing: 12)
        outerStack = outer
        container.addSubview(outer)
        container.pinSize(width: panelWidth)
        outer.pinEdges(to: container, inset: 16)
        self.view = container
        rebuildNetworks()
        updatePasswordControls()
        updateServiceControls()
        feedbackLabel.isHidden = true
        view.layoutSubtreeIfNeeded()
        preferredContentSize = NSSize(width: panelWidth, height: fittedPanelHeight())
    }

    private func setTabTitles(_ lang: AppLanguage) {
        tabControl.setLabel(lang.t("settings.tab.basic"), forSegment: 0)
        tabControl.setLabel(lang.t("settings.tab.system"), forSegment: 1)
        tabControl.setLabel(lang.t("settings.tab.network"), forSegment: 2)
    }

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        showTab(sender.selectedSegment)
    }

    private func showTab(_ index: Int) {
        guard pages.indices.contains(index) else { return }
        for (offset, page) in pages.enumerated() { page.isHidden = offset != index }
        view.layoutSubtreeIfNeeded()
        let height = fittedPanelHeight()
        preferredContentSize = NSSize(width: panelWidth, height: height)
        if let window = view.window {
            window.setContentSize(NSSize(width: panelWidth, height: height))
        }
    }

    private func fittedPanelHeight() -> CGFloat {
        view.layoutSubtreeIfNeeded()
        return ceil(outerStack.fittingSize.height + 32)
    }

    func update(interfaces: [DirectNetworkInterface], disabledNames: Set<String>, port: UInt16, interfacePorts: [String: UInt16], hasPassword: Bool, lockScreenAccess: Bool, launchAtLogin: Bool) {
        self.port = port
        self.interfacePorts = interfacePorts
        self.hasPassword = hasPassword
        self.lockScreenAccess = lockScreenAccess
        self.launchAtLogin = launchAtLogin
        self.interfaces = interfaces
        self.disabledNames = disabledNames
        guard isViewLoaded else { return }
        setTabTitles(AppLanguage.shared)
        if !portApplying { portField.stringValue = String(port) }
        rebuildNetworks()
        updatePasswordControls()
        updateServiceControls()
    }

    private func makeSettingsCard(_ content: NSView) -> ThemedView {
        let card = HubTheme.makeCard(cornerRadius: 12, hasShadow: false)
        card.addSubview(content)
        content.pinEdges(to: card, inset: 12)
        return card
    }

    private func makeHoverRow(_ content: NSView, height: CGFloat, leadingInset: CGFloat, trailingInset: CGFloat) -> SettingsHoverRow {
        let row = SettingsHoverRow(frame: .zero)
        row.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: leadingInset),
            content.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -trailingInset),
            content.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(equalToConstant: height),
        ])
        return row
    }

    private func tableHeaderLabel(_ text: String, width: CGFloat, alignment: NSTextAlignment) -> NSTextField {
        let label = HubTheme.makeLabel(text, size: 10.5, weight: .semibold, color: .tertiaryLabelColor)
        label.alignment = alignment
        label.widthAnchor.constraint(equalToConstant: width).isActive = true
        return label
    }

    private func rebuildNetworks() {
        for view in networkStack.arrangedSubviews {
            networkStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        switches = []
        let lang = AppLanguage.shared

        guard !interfaces.isEmpty else {
            let empty = HubTheme.makeLabel(lang.t("direct.noInterface"), size: 12, color: .secondaryLabelColor, singleLine: false)
            empty.preferredMaxLayoutWidth = contentWidth - 4
            let holder = NSView()
            holder.addSubview(empty)
            NSLayoutConstraint.activate([
                empty.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 2),
                empty.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
                holder.heightAnchor.constraint(equalToConstant: 32),
            ])
            networkStack.addArrangedSubview(holder)
            return
        }

        let typeHeader = tableHeaderLabel(lang.t("settings.type"), width: typeColumnWidth, alignment: .left)
        let ipHeader = tableHeaderLabel(lang.t("settings.ip"), width: ipColumnWidth, alignment: .left)
        let portHeader = tableHeaderLabel(lang.t("settings.port"), width: portColumnWidth, alignment: .center)
        let statusHeader = tableHeaderLabel(lang.t("settings.status"), width: statusColumnWidth, alignment: .center)
        let header = HubTheme.makeStack([typeHeader, ipHeader, portHeader, statusHeader], orientation: .horizontal, alignment: .centerY, spacing: columnGap)
        let headerHolder = NSView()
        headerHolder.addSubview(header)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: headerHolder.leadingAnchor, constant: 2),
            header.centerYAnchor.constraint(equalTo: headerHolder.centerYAnchor),
            headerHolder.heightAnchor.constraint(equalToConstant: 20),
        ])
        networkStack.addArrangedSubview(headerHolder)
        networkStack.addArrangedSubview(HubTheme.makeDivider(alpha: 0.3))

        for (index, iface) in interfaces.enumerated() {
            let kind = DirectNetwork.classify(ip: iface.address, interfaceName: iface.name)
            let typeLabel = HubTheme.makeLabel(kind, size: 11, weight: .semibold, monospaced: true, color: kind == "LAN" ? .controlAccentColor : .secondaryLabelColor)
            typeLabel.widthAnchor.constraint(equalToConstant: typeColumnWidth).isActive = true
            typeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            let ipLabel = HubTheme.makeLabel(iface.address, size: 11.5, weight: .medium, monospaced: true)
            ipLabel.lineBreakMode = .byClipping
            ipLabel.widthAnchor.constraint(equalToConstant: ipColumnWidth).isActive = true
            ipLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

            let field = NSTextField()
            field.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            field.alignment = .center
            field.stringValue = String(interfacePorts[iface.name] ?? port)
            field.placeholderString = String(port)
            field.tag = index
            field.target = self
            field.action = #selector(interfacePortChanged(_:))
            field.cell?.sendsActionOnEndEditing = true
            field.setAccessibilityLabel("\(lang.t("settings.port")) \(iface.address)")
            let fieldBox = SettingsFieldBox(field: field)
            fieldBox.widthAnchor.constraint(equalToConstant: portColumnWidth).isActive = true

            let toggle = NSSwitch()
            toggle.controlSize = .small
            toggle.state = disabledNames.contains(iface.name) ? .off : .on
            toggle.tag = index
            toggle.target = self
            toggle.action = #selector(toggleChanged(_:))
            toggle.setContentHuggingPriority(.required, for: .horizontal)
            toggle.translatesAutoresizingMaskIntoConstraints = false
            toggle.widthAnchor.constraint(equalToConstant: 32).isActive = true
            let statusHolder = NSView()
            statusHolder.translatesAutoresizingMaskIntoConstraints = false
            statusHolder.widthAnchor.constraint(equalToConstant: statusColumnWidth).isActive = true
            statusHolder.addSubview(toggle)
            NSLayoutConstraint.activate([
                toggle.centerXAnchor.constraint(equalTo: statusHolder.centerXAnchor),
                toggle.centerYAnchor.constraint(equalTo: statusHolder.centerYAnchor),
            ])

            let content = HubTheme.makeStack([typeLabel, ipLabel, fieldBox, statusHolder], orientation: .horizontal, alignment: .centerY, spacing: columnGap)
            let row = makeHoverRow(content, height: 32, leadingInset: 2, trailingInset: 0)
            networkStack.addArrangedSubview(row)
            switches.append(toggle)
            if index < interfaces.count - 1 {
                networkStack.addArrangedSubview(HubTheme.makeDivider(alpha: 0.3))
            }
        }
    }

    private func updatePasswordControls() {
        let lang = AppLanguage.shared
        passwordStatusLabel.stringValue = lang.t(hasPassword ? "direct.passwordSet" : "direct.passwordNone")
        passwordClearButton.isHidden = !hasPassword
    }

    private func updateServiceControls() {
        lockScreenSwitch.state = lockScreenAccess ? .on : .off
        launchAtLoginSwitch.state = launchAtLogin ? .on : .off
    }

    @objc private func serviceSwitchChanged(_ sender: NSSwitch) {
        if sender === lockScreenSwitch {
            lockScreenAccess = sender.state == .on
            onSetLockScreenAccess(lockScreenAccess)
        } else if sender === launchAtLoginSwitch {
            launchAtLogin = sender.state == .on
            onSetLaunchAtLogin(launchAtLogin)
        }
    }

    private func showFeedback(_ message: String?) {
        feedbackLabel.stringValue = message ?? ""
        feedbackLabel.isHidden = message == nil
    }

    private func applyPort() {
        guard !portApplying else { return }
        guard let value = Int(portField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
              DirectNetworkConfig.isValidPort(value) else {
            showFeedback(AppLanguage.shared.t("direct.portInvalid"))
            return
        }
        portApplying = true
        portApplyButton.isEnabled = false
        portGen &+= 1
        let gen = portGen
        showFeedback(nil)
        onSetPort(UInt16(value)) { [weak self] err in
            guard let self else { return }
            self.portApplying = false
            self.portApplyButton.isEnabled = true
            guard self.portGen == gen, self.isViewLoaded, self.view.window != nil else { return }
            if let err {
                self.showFeedback(err)
            } else {
                self.port = UInt16(value)
                self.interfacePorts = [:]
                self.rebuildNetworks()
            }
        }
    }

    private func applyPassword() {
        guard !passwordApplying else { return }
        let value = passwordField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            showFeedback(AppLanguage.shared.t("direct.passwordPlaceholder"))
            return
        }
        passwordApplying = true
        passwordSaveButton.isEnabled = false
        passwordClearButton.isEnabled = false
        passwordGen &+= 1
        let gen = passwordGen
        showFeedback(nil)
        onSetPassword(value) { [weak self] err in
            guard let self else { return }
            self.passwordApplying = false
            self.passwordSaveButton.isEnabled = true
            self.passwordClearButton.isEnabled = true
            guard self.passwordGen == gen, self.isViewLoaded, self.view.window != nil else { return }
            if let err {
                self.showFeedback(err)
            } else {
                self.passwordField.stringValue = ""
                self.hasPassword = true
                self.updatePasswordControls()
            }
        }
    }

    private func clearPassword() {
        guard !passwordApplying, hasPassword else { return }
        passwordApplying = true
        passwordSaveButton.isEnabled = false
        passwordClearButton.isEnabled = false
        passwordGen &+= 1
        let gen = passwordGen
        showFeedback(nil)
        onSetPassword("") { [weak self] err in
            guard let self else { return }
            self.passwordApplying = false
            self.passwordSaveButton.isEnabled = true
            self.passwordClearButton.isEnabled = true
            guard self.passwordGen == gen, self.isViewLoaded, self.view.window != nil else { return }
            if let err {
                self.showFeedback(err)
            } else {
                self.hasPassword = false
                self.passwordField.stringValue = ""
                self.updatePasswordControls()
            }
        }
    }

    @objc private func interfacePortChanged(_ sender: NSTextField) {
        guard sender.tag >= 0, sender.tag < interfaces.count else { return }
        let iface = interfaces[sender.tag]
        let value = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = Int(value), DirectNetworkConfig.isValidPort(number) else {
            NSSound.beep()
            sender.stringValue = String(interfacePorts[iface.name] ?? port)
            showFeedback(AppLanguage.shared.t("direct.portInvalid"))
            return
        }
        showFeedback(nil)
        interfacePorts[iface.name] = UInt16(number)
        onSetInterfacePort(iface.name, UInt16(number))
    }

    @objc private func toggleChanged(_ sender: NSSwitch) {
        guard sender.tag >= 0, sender.tag < interfaces.count else { return }
        let iface = interfaces[sender.tag]
        let enabled = sender.state == .on
        let currentlyEnabled = interfaces.filter { !disabledNames.contains($0.name) }.count
        if !enabled && currentlyEnabled <= 1 {
            NSSound.beep()
            sender.state = .on
            return
        }
        if enabled { disabledNames.remove(iface.name) } else { disabledNames.insert(iface.name) }
        onToggle(iface.name, enabled)
    }
}

@MainActor
final class DirectShareCard: NSObject {
    let view = NSView()
    var onToggleEnabled: ((Bool) -> Void)?
    var onSelectAddress: ((String) -> Void)?
    var onToggleInterface: ((String, Bool) -> Void)?
    var onSetInterfacePort: ((String, UInt16) -> Void)?
    var onCopyLink: (() -> Void)?
    var onRotateToken: (() -> Void)?
    var onSetPort: ((UInt16, @escaping @MainActor (String?) -> Void) -> Void)?
    var onSetPassword: ((String, @escaping @MainActor (String?) -> Void) -> Void)?
    var onSetLockScreenAccess: ((Bool) -> Void)?
    var onSetLaunchAtLogin: ((Bool) -> Void)?
    var onCopyErrorForAI: (() -> Void)? {
        get { aiCopyButton.onClick }
        set { aiCopyButton.onClick = newValue }
    }

    private let iconBadge = IconBadge(
        size: 40,
        cornerRadius: 11,
        symbol: "network",
        symbolSize: 18,
        symbolWeight: .medium,
        tone: .accent
    )
    private let titleLabel = HubTheme.makeLabel("", size: 15, weight: .semibold)
    let portPill = HubActionControl()
    private let portLabel = HubTheme.makeLabel("", size: 11, weight: .medium, monospaced: true, color: .secondaryLabelColor)
    private let passwordPill = HubActionControl()
    private let passwordLabel = HubTheme.makeLabel("", size: 11, weight: .medium, color: .secondaryLabelColor)
    private let subtitleLabel = HubTheme.makeLabel("", size: 12.5, color: .secondaryLabelColor)
    private let enableSwitch = NSSwitch()

    private let expandedStack = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 16)
    private let noInterfaceLabel = HubTheme.makeLabel("", size: 12, color: .secondaryLabelColor)
    private let interfacePicker = HubActionControl()
    private let interfaceLabel = HubTheme.makeLabel("", size: 12.5, weight: .medium, monospaced: true)
    private let interfaceChevron = HubTheme.makeSymbolView("chevron.up.down", size: 10, weight: .semibold, tint: .secondaryLabelColor)
    let networkSettingsButton = ModernButton(variant: .icon, compact: false, leadingSymbol: "gearshape")
    private let copyButton = ModernButton(variant: .primary, compact: false)
    private let rotateButton = ModernButton(variant: .icon, compact: false, leadingSymbol: "arrow.clockwise")
    private let aiCopyButton = ModernButton(variant: .secondary, compact: true, title: AppLanguage.shared.t("ai.copy"))
    private let aiRow = HubTheme.makeStack(orientation: .horizontal, alignment: .centerY, spacing: 8)
    private var qrBadge = QRCodeBadge()

    private var currentInterfaces: [DirectNetworkInterface] = []
    private var enabledInterfaceNames: Set<String> = []
    private var selectedInterfaceAddress: String?
    private var currentPort: UInt16 = DirectNetworkConfig.defaultPort
    private var currentInterfacePorts: [String: UInt16] = [:]
    private var portPopover: NSPopover?
    private var passwordPopover: NSPopover?
    private var networkPopover: NSPopover?
    private var hasPassword = false
    private var lockScreenAccess = false
    private var launchAtLogin = false

    override init() {
        super.init()
        view.translatesAutoresizingMaskIntoConstraints = false

        let titleRow = HubTheme.makeStack([titleLabel], orientation: .horizontal, alignment: .centerY, spacing: 6)
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let headerTextStack = HubTheme.makeStack([titleRow, subtitleLabel], orientation: .vertical, alignment: .leading, spacing: 2)

        enableSwitch.controlSize = .small
        enableSwitch.translatesAutoresizingMaskIntoConstraints = false
        enableSwitch.target = self
        enableSwitch.action = #selector(switchToggled(_:))

        let topRow = HubTheme.makeStack([iconBadge.view, headerTextStack, HubTheme.makeSpacer(minWidth: 8), enableSwitch], orientation: .horizontal, alignment: .centerY, spacing: 12)

        interfacePicker.wantsLayer = true
        interfacePicker.translatesAutoresizingMaskIntoConstraints = false
        interfacePicker.tracksHover = true
        interfacePicker.customAccessibilityRole = .popUpButton
        interfacePicker.layer?.cornerRadius = 8
        interfacePicker.layer?.cornerCurve = .continuous
        interfacePicker.layer?.borderWidth = 1
        interfacePicker.focusRingCornerRadius = 8
        interfaceLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        interfaceLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        interfaceChevron.setContentHuggingPriority(.required, for: .horizontal)
        let pickerStack = HubTheme.makeStack(
            [interfaceLabel, HubTheme.makeSpacer(minWidth: 8, priority: .init(1)), interfaceChevron],
            orientation: .horizontal,
            alignment: .centerY,
            spacing: 6
        )
        interfacePicker.addSubview(pickerStack)
        pickerStack.pinEdges(to: interfacePicker, horizontal: 10, vertical: 0)
        interfacePicker.heightAnchor.constraint(equalToConstant: 34).isActive = true
        interfacePicker.onAppearance = { ctrl, dark, hovering in
            guard let layer = ctrl.layer else { return }
            if dark {
                layer.backgroundColor = NSColor.white.withAlphaComponent(hovering ? 0.11 : 0.07).cgColor
                layer.borderColor = NSColor.white.withAlphaComponent(hovering ? 0.22 : 0.14).cgColor
            } else {
                let base = NSColor.controlBackgroundColor
                let bg = hovering ? (base.blended(withFraction: 0.05, of: .labelColor) ?? base) : base
                layer.backgroundColor = bg.cgColor
                layer.borderColor = NSColor.labelColor.withAlphaComponent(hovering ? 0.18 : 0.11).cgColor
            }
            layer.shadowColor = NSColor.black.withAlphaComponent(0.04).cgColor
            layer.shadowRadius = 2
            layer.shadowOffset = CGSize(width: 0, height: -1)
            layer.shadowOpacity = 1
        }
        interfacePicker.onClick = { [weak self] in self?.showInterfaceMenu() }

        copyButton.onClick = { [weak self] in self?.onCopyLink?() }
        copyButton.setContentHuggingPriority(.defaultLow, for: .horizontal)
        rotateButton.customAccessibilityLabel = AppLanguage.shared.t("direct.rotateHelp")
        rotateButton.setContentHuggingPriority(.required, for: .horizontal)
        rotateButton.onClick = { [weak self] in self?.onRotateToken?() }
        networkSettingsButton.toolTip = AppLanguage.shared.t("direct.networksHelp")
        networkSettingsButton.customAccessibilityLabel = AppLanguage.shared.t("direct.networksHelp")
        networkSettingsButton.setContentHuggingPriority(.required, for: .horizontal)
        networkSettingsButton.onClick = { [weak self] in self?.toggleNetworkSettingsPopover() }

        let buttonRow = HubTheme.makeStack([copyButton, rotateButton, networkSettingsButton], orientation: .horizontal, alignment: .centerY, spacing: 8)
        buttonRow.distribution = .fill
        let leftControls = HubTheme.makeStack([noInterfaceLabel, interfacePicker, buttonRow], orientation: .vertical, alignment: .width, spacing: 12)
        leftControls.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let bodyPair = HubTheme.makeStack([leftControls, qrBadge.view], orientation: .horizontal, alignment: .centerY, spacing: 14)
        let bodyRow = HubTheme.makeStack([bodyPair, HubTheme.makeSpacer(priority: .init(1))], orientation: .horizontal, alignment: .centerY, spacing: 0)
        leftControls.widthAnchor.constraint(greaterThanOrEqualToConstant: 198).isActive = true

        expandedStack.addArrangedSubview(HubTheme.makeDivider(alpha: 0.45))
        expandedStack.addArrangedSubview(bodyRow)

        aiRow.addArrangedSubview(aiCopyButton)
        aiRow.addArrangedSubview(HubTheme.makeSpacer(priority: .init(1)))
        aiRow.isHidden = true

        let rootStack = HubTheme.makeStack([topRow, aiRow, expandedStack], orientation: .vertical, alignment: .width, spacing: 12)
        view.addSubview(rootStack)
        rootStack.pinEdges(to: view)
    }

    func update(state: HubState, lang: AppLanguage) {
        titleLabel.stringValue = lang.t("direct.title")
        currentPort = state.directPort
        currentInterfacePorts = state.directInterfacePorts
        portLabel.stringValue = ":\(state.directPort)"
        portPill.customAccessibilityLabel = "\(lang.t("direct.portTitle")) :\(state.directPort)"
        portPill.toolTip = lang.t("direct.portTooltip")
        hasPassword = state.directPasswordSet
        lockScreenAccess = state.lockScreenAccess
        launchAtLogin = state.launchAtLogin
        passwordLabel.stringValue = lang.t(hasPassword ? "direct.passwordSet" : "direct.passwordNone")
        passwordPill.customAccessibilityLabel = passwordLabel.stringValue
        passwordPill.toolTip = lang.t("direct.passwordTitle")
        iconBadge.configure(symbol: "network", tone: state.directEnabled ? .accent : .muted)

        if state.directError != nil {
            subtitleLabel.stringValue = lang.t("ai.directFailed")
            subtitleLabel.textColor = .systemOrange
            subtitleLabel.isHidden = false
            aiRow.isHidden = false
            configureAICopyButton(aiCopyButton, copied: state.aiCopiedTarget == .direct, lang: lang)
        } else {
            aiRow.isHidden = true
            subtitleLabel.isHidden = false
            subtitleLabel.stringValue = lang.t("direct.inactive")
            subtitleLabel.textColor = .secondaryLabelColor
        }

        enableSwitch.state = state.directEnabled ? .on : .off
        expandedStack.isHidden = !state.directEnabled

        if !state.directEnabled {
            networkPopover?.close()
            return
        }

        currentInterfaces = state.directAllInterfaces
        enabledInterfaceNames = Set(state.directInterfaces.map(\.name))
        if let popover = networkPopover, popover.isShown,
           let editor = popover.contentViewController as? NetworkSettingsViewController {
            editor.update(
                interfaces: currentInterfaces,
                disabledNames: Set(currentInterfaces.map(\.name).filter { !enabledInterfaceNames.contains($0) }),
                port: state.directPort,
                interfacePorts: state.directInterfacePorts,
                hasPassword: state.directPasswordSet,
                lockScreenAccess: lockScreenAccess,
                launchAtLogin: launchAtLogin
            )
        }
        if state.directInterfaces.isEmpty {
            noInterfaceLabel.stringValue = lang.t("direct.noInterface")
            noInterfaceLabel.isHidden = false
            interfacePicker.isHidden = true
            selectedInterfaceAddress = nil
        } else {
            noInterfaceLabel.isHidden = true
            interfacePicker.isHidden = false
            if let selected = state.directInterfaces.first(where: { $0.address == state.selectedDirectAddress })
                ?? state.directInterfaces.first {
                selectedInterfaceAddress = selected.address
                interfaceLabel.stringValue = selected.label
                interfacePicker.customAccessibilityLabel = selected.label
                interfacePicker.toolTip = lang.t("direct.networksHelp")
            } else {
                selectedInterfaceAddress = nil
                interfaceLabel.stringValue = lang.t("direct.noInterface")
                interfacePicker.toolTip = lang.t("direct.networksHelp")
            }
            interfaceChevron.isHidden = state.directInterfaces.count <= 1
        }

        let shareURL = state.directShareURL
        configureShareCopyButton(copyButton, copied: state.directCopied, lang: lang)
        copyButton.isEnabled = (shareURL != nil)
        let rotateHelp = lang.t("direct.rotateHelp")
        rotateButton.toolTip = rotateHelp
        rotateButton.customAccessibilityLabel = rotateHelp
        qrBadge.update(url: state.directQRURL)
    }

    @objc private func switchToggled(_ sender: NSSwitch) {
        onToggleEnabled?(sender.state == .on)
    }

    private func showInterfaceMenu() {
        guard currentInterfaces.contains(where: { enabledInterfaceNames.contains($0.name) }) else { return }
        let menu = NSMenu()
        for iface in currentInterfaces {
            guard enabledInterfaceNames.contains(iface.name) else { continue }
            let item = NSMenuItem(title: iface.label, action: #selector(interfaceSelected(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = iface.address
            item.state = iface.address == selectedInterfaceAddress ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: interfacePicker.bounds.maxY + 4), in: interfacePicker)
    }

    @objc private func interfaceSelected(_ sender: NSMenuItem) {
        guard let address = sender.representedObject as? String else { return }
        onSelectAddress?(address)
    }

    func togglePortPopover() {
        if let popover = portPopover, popover.isShown {
            popover.close()
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = PortEditorViewController(
            initialPort: currentPort,
            onApplyPort: { [weak self] port, done in
                guard let self, let handler = self.onSetPort else { done(nil); return }
                handler(port, done)
            },
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.show(relativeTo: portPill.bounds, of: portPill, preferredEdge: .maxY)
        portPopover = popover
    }

    func closePortPopover() {
        portPopover?.close()
    }

    func togglePasswordPopover() {
        if let popover = passwordPopover, popover.isShown {
            popover.close()
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = PasswordEditorViewController(
            hasPassword: hasPassword,
            onApplyPassword: { [weak self] password, done in
                guard let self, let handler = self.onSetPassword else { done(nil); return }
                handler(password, done)
            },
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.show(relativeTo: passwordPill.bounds, of: passwordPill, preferredEdge: .maxY)
        passwordPopover = popover
    }

    func closePasswordPopover() {
        passwordPopover?.close()
    }

    func toggleNetworkSettingsPopover() {
        if let popover = networkPopover, popover.isShown {
            popover.close()
            return
        }
        let popover = NSPopover()
        popover.behavior = .transient
        let disabled = Set(currentInterfaces.map(\.name).filter { !enabledInterfaceNames.contains($0) })
        popover.contentViewController = NetworkSettingsViewController(
            interfaces: currentInterfaces,
            disabledNames: disabled,
            port: currentPort,
            interfacePorts: currentInterfacePorts,
            hasPassword: hasPassword,
            lockScreenAccess: lockScreenAccess,
            launchAtLogin: launchAtLogin,
            onToggle: { [weak self] name, enabled in self?.onToggleInterface?(name, enabled) },
            onSetInterfacePort: { [weak self] name, port in self?.onSetInterfacePort?(name, port) },
            onSetPort: { [weak self] port, done in
                guard let self, let handler = self.onSetPort else { done(nil); return }
                handler(port, done)
            },
            onSetPassword: { [weak self] password, done in
                guard let self, let handler = self.onSetPassword else { done(nil); return }
                handler(password, done)
            },
            onSetLockScreenAccess: { [weak self] enabled in self?.onSetLockScreenAccess?(enabled) },
            onSetLaunchAtLogin: { [weak self] enabled in self?.onSetLaunchAtLogin?(enabled) },
            onDismiss: { [weak popover] in popover?.close() }
        )
        popover.show(relativeTo: networkSettingsButton.bounds, of: networkSettingsButton, preferredEdge: .maxY)
        networkPopover = popover
    }

    func closeNetworkSettingsPopover() {
        networkPopover?.close()
    }
}
