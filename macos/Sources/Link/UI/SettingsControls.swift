import AppKit

/// Borderless text field wrapped in a small visual container with a focus ring.
final class SettingsFieldBox: NSView {
    let field: NSTextField
    private var focused = false

    init(field: NSTextField) {
        self.field = field
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 28),
        ])
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(beginEditing(_:)), name: NSControl.textDidBeginEditingNotification, object: field)
        center.addObserver(self, selector: #selector(endEditing(_:)), name: NSControl.textDidEndEditingNotification, object: field)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearance()
    }

    @objc private func beginEditing(_ notification: Notification) {
        focused = true
        updateAppearance()
    }

    @objc private func endEditing(_ notification: Notification) {
        focused = false
        updateAppearance()
    }

    private func updateAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = HubTheme.isDark(effectiveAppearance)
            let fill: NSColor
            let border: NSColor
            if dark {
                fill = NSColor.white.withAlphaComponent(focused ? 0.12 : 0.075)
                border = focused
                    ? NSColor.controlAccentColor.withAlphaComponent(0.9)
                    : NSColor.white.withAlphaComponent(0.14)
            } else {
                fill = focused
                    ? NSColor.controlBackgroundColor.blended(withFraction: 0.04, of: .labelColor) ?? .controlBackgroundColor
                    : NSColor.controlBackgroundColor
                border = focused
                    ? NSColor.controlAccentColor.withAlphaComponent(0.9)
                    : NSColor.labelColor.withAlphaComponent(0.12)
            }
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = border.cgColor
        }
    }
}

/// Lightweight hover background for a table row.
final class SettingsHoverRow: NSView {
    private var trackingArea: NSTrackingArea?
    private var hovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateHover()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateHover()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateHover()
    }

    private func updateHover() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = HubTheme.isDark(effectiveAppearance)
            let color = dark
                ? NSColor.white.withAlphaComponent(0.055)
                : NSColor.labelColor.withAlphaComponent(0.04)
            layer?.backgroundColor = hovered ? color.cgColor : NSColor.clear.cgColor
        }
    }
}
