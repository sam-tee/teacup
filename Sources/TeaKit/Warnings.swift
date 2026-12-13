import AppKit
@preconcurrency import UserNotifications

/// Conditions the user should know about that aren't config problems: Accessibility missing,
/// and (from step 3) the WM's checks of macOS settings (design 4.10). Shown in `status` and the
/// menu, and posted once as a notification, because the menu bar is hidden on the machine this
/// is built for.
@MainActor
public final class WarningCentre {
    public struct Warning: Hashable, Sendable {
        /// Who raised it, e.g. `teakit` or `wm`.
        public let source: String
        /// Stable within the source, e.g. `accessibility`; setting it again replaces it.
        public let id: String
        public let message: String
    }

    private var warnings: [String: Warning] = [:]
    var onChange: (() -> Void)?

    init() {}

    /// Raises, replaces or (with nil) clears a warning.
    public func set(_ id: String, source: String, _ message: String?) {
        let key = "\(source).\(id)"
        let new = message.map { Warning(source: source, id: id, message: $0) }
        guard warnings[key] != new else { return }
        warnings[key] = new
        if let message { log.warning("\(source, privacy: .public): \(message, privacy: .public)") }
        onChange?()
    }

    public var all: [Warning] { warnings.values.sorted { ($0.source, $0.id) < ($1.source, $1.id) } }
}

/// Posts new warnings and config problems as a user notification, each one at most once per
/// launch. Permission is asked for only when there is something to post, not at launch; if
/// it's refused, `status` and the menu still show everything.
@MainActor
final class Notifier {
    private let appName: String
    private var notified: Set<String> = []
    private var current: [String] = []
    private var armed = false
    private var pending: DispatchWorkItem?

    init(appName: String) { self.appName = appName }

    /// Starts posting after `delay`, so the start-up checks have all reported first and arrive
    /// as one notification rather than several.
    func arm(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                self?.armed = true
                self?.schedule()
            }
        }
    }

    /// The full current list; anything not posted yet this launch will be.
    func update(_ items: [String]) {
        current = items
        schedule()
    }

    private func schedule() {
        guard armed else { return }
        pending?.cancel()
        // Coalesce: a reload and its consequences come in a burst.
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.postNew() } }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func postNew() {
        let new = current.filter { !notified.contains($0) }
        guard !new.isEmpty else { return }
        notified.formUnion(new)
        post(new)
    }

    /// Only from a real app bundle: `UNUserNotificationCenter.current()` raises in a bare
    /// binary (the CLI, the tests).
    private static var canNotify: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private enum Permission { case unasked, asking, granted, refused }
    private var permission = Permission.unasked
    /// Posts waiting for the answer to the permission prompt.
    private var waiting: [[String]] = []

    /// Asks for permission once, at the first post; asking again while the prompt is still
    /// up is refused outright, which would lose that post.
    private func post(_ items: [String]) {
        guard Self.canNotify else { return }
        switch permission {
        case .granted: deliver(items)
        case .refused: return
        case .asking: waiting.append(items)
        case .unasked:
            waiting.append(items)
            permission = .asking
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { granted, error in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self.answered(granted, error) }
                }
            }
        }
    }

    private func answered(_ granted: Bool, _ error: Error?) {
        permission = granted ? .granted : .refused
        if granted {
            for items in waiting { deliver(items) }
        } else {
            log.info("notifications not allowed (\(error.map { String(describing: $0) } ?? "refused", privacy: .public)); problems are in status and the menu")
        }
        waiting = []
    }

    private func deliver(_ items: [String]) {
        let content = UNMutableNotificationContent()
        content.title = items.count == 1 ? "\(appName): 1 problem" : "\(appName): \(items.count) problems"
        let shown = items.prefix(3).joined(separator: "\n")
        content.body = items.count > 3 ? shown + "\n…and \(items.count - 3) more; see status" : shown
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error { log.error("notification failed: \(String(describing: error), privacy: .public)") }
        }
    }
}
