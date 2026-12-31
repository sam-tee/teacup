import AppKit
import TeaUtilsCore

/// Borderless panel that can take keyboard focus without activating the app,
/// so the app you were in stays frontmost.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Maccy-style history popup, centred on the screen you're working on: type to filter,
/// ↑/↓ to move, ⏎ / click / ⌘1–9 to put the item on top of the clipboard (⇧⏎ / ⇧-click
/// also paste it), ⌥⌫ delete, ⌘P pin, esc to close. Long items get a full preview alongside.
@MainActor
final class HistoryPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private let history: ClipboardHistory
    private var panel: KeyablePanel?
    private let search = NSSearchField()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private let footer = NSTextField(labelWithString: "")
    private var filtered: [ClipItem] = []
    private var keyMonitor: Any?
    private var thumbnails: [Int: NSImage] = [:]
    private var appIcons: [String: NSImage] = [:]
    private var preview: PreviewPanel?

    private let width: CGFloat = 460
    private let rowHeight: CGFloat = 26
    private let imageRowHeight: CGFloat = 56
    private let maxListHeight: CGFloat = 420

    init(history: ClipboardHistory) {
        self.history = history
        super.init()
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle() { isVisible ? close() : show() }

    func show() {
        // Pick the screen before we take focus, while the frontmost app is still yours.
        let screen = Self.focusedScreen()
        let panel = self.panel ?? build()
        self.panel = panel
        search.stringValue = ""
        refilter(keepSelection: false)
        position(panel, on: screen)
        panel.makeKeyAndOrderFront(nil)
        updatePreview()
        panel.makeFirstResponder(search)
        installMonitor()
    }

    func close() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        hidePreview()
        panel?.orderOut(nil)
    }

    /// Called when history changes while the panel is open.
    func reload() {
        guard isVisible else { return }
        let live = Set(history.items.map(\.id))
        thumbnails = thumbnails.filter { live.contains($0.key) }
        refilter(keepSelection: true)
    }

    // MARK: Building

    private func build() -> KeyablePanel {
        let panel = KeyablePanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 300),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // isFloatingPanel resets the level to .floating, so set it first.
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.delegate = self

        let bg = NSVisualEffectView()
        bg.material = .menu
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 10
        bg.layer?.masksToBounds = true
        panel.contentView = bg

        search.placeholderString = "Search clipboard history"
        search.delegate = self
        search.focusRingType = .none
        search.sendsSearchStringImmediately = true
        search.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: .init("item"))
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.refusesFirstResponder = true

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor
        footer.stringValue = "⏎ copy   ⇧⏎ paste   ⌘1–9 quick   ⌥⌫ delete   ⌘P pin   esc close"
        footer.translatesAutoresizingMaskIntoConstraints = false

        for v in [search, scroll, footer] { bg.addSubview(v) }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: bg.topAnchor, constant: 10),
            search.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            scroll.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 6),
            scroll.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -6),
            footer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            footer.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: bg.trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -8),
        ])
        return panel
    }

    /// Tallest the panel can get; used so it stays put while the filter changes its height.
    private var maxPanelHeight: CGFloat {
        10 + search.fittingSize.height + 8 + maxListHeight + 6 + footer.fittingSize.height + 8
    }

    private func position(_ panel: KeyablePanel, on screen: NSScreen?) {
        guard let vf = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let top = min(vf.midY + maxPanelHeight / 2, vf.maxY - 4)
        var frame = panel.frame
        frame.origin = NSPoint(x: (vf.midX - width / 2).rounded(), y: (top - frame.height).rounded())
        panel.setFrame(frame, display: false)
    }

    /// The screen holding the frontmost app's front window, else the one under the mouse.
    static func focusedScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        let fallback = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              let primary = NSScreen.screens.first,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
              as? [[String: Any]]
        else { return fallback }
        // Window bounds (unlike titles) need no Screen Recording permission. Front-to-back order.
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let cg = CGRect(dictionaryRepresentation: dict), cg.width > 50, cg.height > 50
            else { continue }
            let rect = NSRect(x: cg.minX, y: primary.frame.maxY - cg.maxY, width: cg.width, height: cg.height)
            let best = NSScreen.screens.max { a, b in
                area(a.frame.intersection(rect)) < area(b.frame.intersection(rect))
            }
            if let best, area(best.frame.intersection(rect)) > 0 { return best }
        }
        return fallback
    }

    private static func area(_ r: NSRect) -> CGFloat { r.isNull ? 0 : r.width * r.height }

    private func resize() {
        guard let panel else { return }
        var listHeight: CGFloat = 0
        for item in filtered {
            listHeight += height(for: item) + table.intercellSpacing.height
            if listHeight > maxListHeight { break }
        }
        listHeight = max(min(listHeight, maxListHeight), rowHeight)
        let total = 10 + search.fittingSize.height + 8 + listHeight + 6 + footer.fittingSize.height + 8
        var frame = panel.frame
        let top = frame.maxY
        frame.size = NSSize(width: width, height: total)
        frame.origin.y = top - total
        panel.setFrame(frame, display: true)
        layoutPreview()
    }

    // MARK: Filtering

    private func refilter(keepSelection: Bool) {
        // Read before `reloadData`, which drops a selection past the new end.
        let selectedRow = table.selectedRow
        let selectedID = keepSelection && selectedRow >= 0 && selectedRow < filtered.count
            ? filtered[selectedRow].id : nil
        // Fuzzy mode ranks by match quality, so after typing the best match is row 0.
        filtered = SearchQuery(search.stringValue, mode: history.searchMode).filter(history.items, text: \.searchText)
        table.reloadData()
        resize()
        var row = 0
        if let selectedID, let idx = filtered.firstIndex(where: { $0.id == selectedID }) { row = idx }
        else if keepSelection { row = min(max(selectedRow, 0), max(filtered.count - 1, 0)) }
        if !filtered.isEmpty {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    func controlTextDidChange(_ obj: Notification) { refilter(keepSelection: false) }

    // MARK: Keyboard

    private func installMonitor() {
        guard keyMonitor == nil else { return }
        // Local monitors run on the main thread.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let event = event
            nonisolated(unsafe) var result: NSEvent? = event
            MainActor.assumeIsolated { result = self?.handleKey(event) ?? event }
            return result
        }
    }

    private func handleKey(_ e: NSEvent) -> NSEvent? {
        guard let panel, panel.isKeyWindow else { return e }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch Int(e.keyCode) {
        case 53: close(); return nil // esc
        case 125: move(1); return nil // ↓
        case 126: move(-1); return nil // ↑
        case 36 where mods.isEmpty || mods == .shift, 76 where mods.isEmpty || mods == .shift: // return / enter; ⇧ also pastes
            choose(table.selectedRow, paste: mods == .shift); return nil
        case 51 where mods == .option: deleteSelected(); return nil // ⌥⌫
        // ⌘P, not ⌥P: ⌥P is a character (π), and it could reach the search field.
        case 35 where mods == .command: togglePinSelected(); return nil // ⌘P
        default:
            // No ⇧⌘N paste variant: ⇧⌘3/4/5 are the system screenshot shortcuts.
            if mods == .command, let n = Self.digitKeys[Int(e.keyCode)] {
                choose(n - 1)
                return nil
            }
            return e
        }
    }

    private static let digitKeys: [Int: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    private func move(_ delta: Int) {
        guard !filtered.isEmpty else { return }
        let row = min(max(table.selectedRow + delta, 0), filtered.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    private func choose(_ row: Int, paste: Bool = false) {
        guard row >= 0, row < filtered.count else { return }
        let id = filtered[row].id
        close()
        guard history.select(id), paste else { return }
        if !Paster.paste() { Toast.show("Copied. Allow \(Paster.appName) in Accessibility settings to paste.") }
    }

    @objc private func rowClicked() {
        let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
        choose(table.clickedRow, paste: shift)
    }

    private func deleteSelected() {
        let row = table.selectedRow
        guard row >= 0, row < filtered.count else { return }
        history.delete(filtered[row].id) // triggers reload() via onChange
    }

    private func togglePinSelected() {
        let row = table.selectedRow
        guard row >= 0, row < filtered.count else { return }
        history.setPinned(filtered[row].id, !filtered[row].pinned)
    }

    func windowDidResignKey(_ notification: Notification) { close() }

    // MARK: Preview

    func tableViewSelectionDidChange(_ notification: Notification) { updatePreview() }

    /// Items whose row can't show them in full.
    private func wantsPreview(_ item: ClipItem) -> Bool {
        switch item.kind {
        case .image: return true
        case .files: return item.title.count > 55
        case .text, .other:
            guard let t = item.text else { return item.title.count > 55 }
            return t.count > 55 || t.contains(where: \.isNewline)
        }
    }

    private func updatePreview() {
        guard let panel, panel.isVisible, table.selectedRow >= 0, table.selectedRow < filtered.count,
              wantsPreview(filtered[table.selectedRow])
        else { return hidePreview() }
        let item = filtered[table.selectedRow]
        let preview = self.preview ?? PreviewPanel()
        self.preview = preview
        var meta: [String] = []
        if let app = item.appName { meta.append(app) }
        meta.append(item.lastCopied.formatted(date: .abbreviated, time: .shortened))
        if item.copies > 1 { meta.append("copied \(item.copies)×") }
        if item.kind == .image, let data = history.imageData(item), let img = NSImage(data: data) {
            if let rep = img.representations.first { meta.append("\(rep.pixelsWide)×\(rep.pixelsHigh)") }
            preview.show(image: img, meta: meta.joined(separator: " · "))
        } else {
            let full = history.fullText(item) ?? item.text ?? item.title
            let lines = full.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count
            meta.append("\(full.count) chars" + (lines > 1 ? ", \(lines) lines" : ""))
            preview.show(text: String(full.prefix(200_000)), meta: meta.joined(separator: " · "))
        }
        if preview.parent == nil { panel.addChildWindow(preview, ordered: .above) }
        layoutPreview()
        preview.orderFront(nil)
    }

    private func layoutPreview() {
        guard let panel, let preview, preview.parent != nil else { return }
        let pf = panel.frame
        let w = PreviewPanel.width, gap: CGFloat = 8
        let vf = panel.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? pf
        // Fixed height, top-aligned with the list, so a short (filtered) list still gets a full preview.
        let h = min(maxPanelHeight, vf.height - 8)
        let y = max(pf.maxY - h, vf.minY + 4)
        // Right of the list if it fits, else left, else as far right as the screen allows.
        let x: CGFloat
        if pf.maxX + gap + w <= vf.maxX - 4 { x = pf.maxX + gap }
        else if pf.minX - gap - w >= vf.minX + 4 { x = pf.minX - gap - w }
        else { x = vf.maxX - 4 - w }
        preview.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
    }

    private func hidePreview() {
        guard let preview else { return }
        preview.parent?.removeChildWindow(preview)
        preview.orderOut(nil)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }

    private func height(for item: ClipItem) -> CGFloat { item.kind == .image ? imageRowHeight : rowHeight }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { height(for: filtered[row]) }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = filtered[row]
        let cell = (tableView.makeView(withIdentifier: ItemCell.identifier, owner: nil) as? ItemCell) ?? ItemCell()
        let shortcut = row < 9 ? "⌘\(row + 1)" : ""
        cell.configure(title: item.title, icon: icon(for: item), isImage: item.kind == .image,
                       pinned: item.pinned, shortcut: shortcut)
        // Long items get the side preview instead of a tooltip.
        cell.toolTip = wantsPreview(item) ? nil : tooltip(for: item)
        return cell
    }

    private func tooltip(for item: ClipItem) -> String {
        var s = item.kind == .text ? String((item.text ?? item.title).prefix(1500)) : item.title
        var meta: [String] = []
        if let app = item.appName { meta.append(app) }
        meta.append(item.lastCopied.formatted(date: .abbreviated, time: .shortened))
        if item.copies > 1 { meta.append("copied \(item.copies)×") }
        s += "\n\n" + meta.joined(separator: " · ")
        return s
    }

    private func icon(for item: ClipItem) -> NSImage? {
        if item.kind == .image {
            if let t = thumbnails[item.id] { return t }
            if let data = history.imageData(item), let img = NSImage(data: data) {
                thumbnails[item.id] = img
                return img
            }
        }
        if let bundle = item.app {
            if let cached = appIcons[bundle] { return cached }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
                let img = NSWorkspace.shared.icon(forFile: url.path)
                appIcons[bundle] = img
                return img
            }
        }
        switch item.kind {
        case .files: return NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
        case .image: return NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        default: return NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
        }
    }
}

private final class ItemCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ClipItemCell")

    private let iconView = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let accessory = NSTextField(labelWithString: "")
    private var iconWidth: NSLayoutConstraint!

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        iconView.imageScaling = .scaleProportionallyUpOrDown
        titleField.lineBreakMode = .byTruncatingTail
        titleField.font = .systemFont(ofSize: 13)
        titleField.cell?.usesSingleLineMode = true
        accessory.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        accessory.textColor = .tertiaryLabelColor
        accessory.alignment = .right
        for v in [iconView, titleField, accessory] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        accessory.setContentCompressionResistancePriority(.required, for: .horizontal)
        iconWidth = iconView.widthAnchor.constraint(equalToConstant: 16)
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconWidth,
            iconView.heightAnchor.constraint(equalTo: iconView.widthAnchor),
            titleField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
            titleField.centerYAnchor.constraint(equalTo: centerYAnchor),
            accessory.leadingAnchor.constraint(greaterThanOrEqualTo: titleField.trailingAnchor, constant: 8),
            accessory.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            accessory.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, icon: NSImage?, isImage: Bool, pinned: Bool, shortcut: String) {
        titleField.stringValue = title
        iconView.image = icon
        iconWidth.constant = isImage ? 48 : 16
        accessory.stringValue = (pinned ? "📌 " : "") + shortcut
    }
}

/// Read-only side panel showing a long item in full. Never takes key focus, so the
/// history panel (which closes when it loses key) stays open; it still scrolls.
private final class PreviewPanel: NSPanel {
    static let width: CGFloat = 420

    private let scroll = NSTextView.scrollableTextView()
    private var textView: NSTextView { scroll.documentView as! NSTextView }
    private let imageView = NSImageView()
    private let meta = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .popUpMenu
        hidesOnDeactivate = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let bg = NSVisualEffectView()
        bg.material = .menu
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 10
        bg.layer?.masksToBounds = true
        contentView = bg

        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 4, height: 4)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true

        imageView.imageScaling = .scaleProportionallyDown
        imageView.imageAlignment = .alignCenter
        // An image view's intrinsic size is the image's, and at the default priorities Auto
        // Layout grows the panel to fit it, past the edge of the screen for a screenshot. The
        // panel's frame decides; the image scales down into it.
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            imageView.setContentCompressionResistancePriority(.init(1), for: axis)
            imageView.setContentHuggingPriority(.init(1), for: axis)
        }

        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor
        meta.lineBreakMode = .byTruncatingTail

        for v in [scroll, imageView, meta] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            bg.addSubview(v)
        }
        for v in [scroll, imageView] as [NSView] {
            NSLayoutConstraint.activate([
                v.topAnchor.constraint(equalTo: bg.topAnchor, constant: 10),
                v.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 8),
                v.trailingAnchor.constraint(equalTo: bg.trailingAnchor, constant: -8),
                v.bottomAnchor.constraint(equalTo: meta.topAnchor, constant: -6),
            ])
        }
        NSLayoutConstraint.activate([
            meta.leadingAnchor.constraint(equalTo: bg.leadingAnchor, constant: 12),
            meta.trailingAnchor.constraint(lessThanOrEqualTo: bg.trailingAnchor, constant: -12),
            meta.bottomAnchor.constraint(equalTo: bg.bottomAnchor, constant: -8),
        ])
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(text: String, meta: String) {
        scroll.isHidden = false
        imageView.isHidden = true
        imageView.image = nil
        textView.string = text
        textView.scrollToBeginningOfDocument(nil)
        self.meta.stringValue = meta
    }

    func show(image: NSImage, meta: String) {
        scroll.isHidden = true
        imageView.isHidden = false
        imageView.image = image
        textView.string = ""
        self.meta.stringValue = meta
    }
}
