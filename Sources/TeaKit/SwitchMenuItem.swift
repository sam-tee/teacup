import AppKit

/// A menu row with a title on the left and an on/off switch on the right. Modules use it for
/// their switches (the utilities' Caps Lock and reverse scroll, the clipboard's recording).
/// Clicking anywhere on the row flips it; the menu stays open so you see the new state.
@MainActor
public final class SwitchMenuItemView: NSView {
    private let label = NSTextField(labelWithString: "")
    private let shortcut = NSTextField(labelWithString: "")
    private let toggle = NSSwitch()
    private let onToggle: (Bool) -> Void
    private var labelLeading: NSLayoutConstraint!

    /// Where AppKit starts regular item titles (measured on macOS 27): 14pt from the menu's
    /// edge, or 28pt once any item shows a checkmark, which moves every title over. Item
    /// images don't move them.
    public static func titleInset(for menu: NSMenu) -> CGFloat {
        menu.items.contains { $0.view == nil && $0.state != .off } ? 28 : 14
    }

    /// Lines the switch rows' titles up with the regular items. Call once the menu is built.
    public static func alignTitles(in menu: NSMenu) {
        let inset = titleInset(for: menu)
        for case let view as SwitchMenuItemView in menu.items.map(\.view) { view.setTitleInset(inset) }
    }

    public init(title: String, shortcut: String? = nil, isOn: Bool, onToggle: @escaping (Bool) -> Void) {
        self.onToggle = onToggle
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        autoresizingMask = [.width]

        label.stringValue = title
        label.font = .menuFont(ofSize: 0)
        self.shortcut.stringValue = shortcut ?? ""
        self.shortcut.font = .menuFont(ofSize: 0)
        self.shortcut.textColor = .tertiaryLabelColor
        toggle.controlSize = .small
        toggle.state = isOn ? .on : .off
        toggle.target = self
        toggle.action = #selector(switched)

        for v in [label, self.shortcut, toggle] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        labelLeading = label.leadingAnchor.constraint(equalTo: leadingAnchor)
        setTitleInset(14) // until alignTitles
        NSLayoutConstraint.activate([
            labelLeading,
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            self.shortcut.trailingAnchor.constraint(equalTo: toggle.leadingAnchor, constant: -8),
            self.shortcut.centerYAnchor.constraint(equalTo: centerYAnchor),
            self.shortcut.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 12),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            toggle.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Constraints place the label's alignment rect, a couple of points inside its frame;
    /// AppKit's measurements are of title frames.
    private func setTitleInset(_ inset: CGFloat) {
        labelLeading.constant = inset + label.alignmentRectInsets.left
    }

    public var isOn: Bool {
        get { toggle.state == .on }
        set { toggle.state = newValue ? .on : .off }
    }

    @objc private func switched() { onToggle(isOn) }

    override public func mouseUp(with event: NSEvent) {
        // Clicks on the switch itself go to `switched`; this handles the rest of the row.
        isOn.toggle()
        onToggle(isOn)
    }

    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
