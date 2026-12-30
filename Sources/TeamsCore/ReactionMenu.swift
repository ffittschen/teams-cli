import ApplicationServices
import Foundation

/// The call window and Teams process a menu session is pinned to.
struct ReactionMenuTarget {
    let pid: pid_t
    let launched: Date
    let window: AXUIElement
    /// The React button in the bar.
    let opener: AXUIElement
}

/// The menu could not be confirmed closed. `attempted` tells whether the button inside it was pressed.
struct MenuCleanupFailed: Error {
    static let reason = "menu_cleanup_failed"

    let attempted: Bool
}

struct MenuPressFailed: Error {
    let code: Int32
}

/// Opens Teams' React menu, presses one button in it once and closes the menu again.
///
/// Closing is the only place that sends a key: Escape, to the pinned Teams process, right after a read
/// that found the menu open in the pinned window. No other way to close the menu works reliably.
final class ReactionMenu {
    private enum Timing {
        static let attempts = 3
        static let polling: TimeInterval = 0.05
        static let opening: TimeInterval = 1.2
        static let settling: TimeInterval = 0.3
        static let closing: TimeInterval = 0.5
        static let read: TimeInterval = 1
    }

    private let accessibility: any MediaAccessibilityClient
    private let checkFocus: () -> Bool?
    private let wait: (TimeInterval) -> Void
    private let deadline: TimeInterval

    init(accessibility: any MediaAccessibilityClient, checkFocus: @escaping () -> Bool?,
         wait: @escaping (TimeInterval) -> Void, deadline: TimeInterval) {
        self.accessibility = accessibility
        self.checkFocus = checkFocus
        self.wait = wait
        self.deadline = deadline
    }

    /// `validate` returns a rejection reason, or nil to allow the press.
    func press(_ identifier: String, missingReason: String, in target: ReactionMenuTarget,
               validate: (AXUIElement) -> String?) throws {
        try open(target)
        var attempted = false
        var failure: (any Error)?
        do {
            let button = try authorizedButton(identifier, missingReason: missingReason, in: target, validate: validate)
            attempted = true
            let error = accessibility.press(button)
            if error != .success { failure = MenuPressFailed(code: error.rawValue) }
            wait(Timing.settling)
        } catch {
            failure = error
        }
        guard close(target), callControlsReturned(target) else { throw MenuCleanupFailed(attempted: attempted) }
        if let failure { throw failure }
    }

    /// Returns once the menu is open, or may be open and therefore has to be closed.
    private func open(_ target: ReactionMenuTarget) throws {
        for attempt in 1...Timing.attempts {
            let rejection = !processMatches(target) ? "target_changed" :
                accessibility.uptime >= deadline ? "preflight_failed" : nil
            if let rejection {
                // The menu may still open after an earlier press.
                if attempt > 1, !isClosed(target) { return }
                throw MediaPressRejected(reason: rejection)
            }
            // Teams sometimes ignores this press. Repeating it is safe because an open menu is
            // observable; the result code is not evidence either way.
            _ = accessibility.press(target.opener)
            if poll(for: Timing.opening, until: { isOpen(target) }) {
                wait(Timing.settling)
                if !isClosed(target) { return }
            }
        }
        if isClosed(target) { throw MediaPressRejected(reason: "reaction_menu_unavailable") }
        wait(Timing.settling)
    }

    private func authorizedButton(_ identifier: String, missingReason: String, in target: ReactionMenuTarget,
                                  validate: (AXUIElement) -> String?) throws -> AXUIElement {
        var menu: [String: [AXUIElement]]?
        func found() -> Bool {
            if case .open(let buttons) = read(target) { menu = buttons }
            return menu?[identifier]?.count == 1
        }
        if !found() { _ = poll(for: Timing.settling, until: found) }
        guard let menu else { throw MediaPressRejected(reason: "reaction_menu_unavailable") }
        guard let matches = menu[identifier], matches.count == 1 else { throw MediaPressRejected(reason: missingReason) }
        let button = matches[0]
        guard accessibility.canPress(button) else { throw MediaPressRejected(reason: "control_unavailable") }
        if let reason = validate(button) { throw MediaPressRejected(reason: reason) }
        guard processMatches(target) else { throw MediaPressRejected(reason: "target_changed") }
        guard let preserved = checkFocus() else { throw MediaPressRejected(reason: "focus_unavailable") }
        guard preserved else { throw MediaPressRejected(reason: "focus_changed") }
        guard accessibility.uptime < deadline else { throw MediaPressRejected(reason: "preflight_failed") }
        return button
    }

    private func close(_ target: ReactionMenuTarget) -> Bool {
        for _ in 1...Timing.attempts {
            switch read(target) {
            case .closed: return true
            case .unavailable: break
            case .open(let buttons):
                guard processMatches(target) else { return false }
                // Focus a menu button first, so that Teams hands the Escape to the menu.
                if let button = ReactionMenuReader.identifiers.lazy.compactMap({ buttons[$0]?.first }).first,
                   accessibility.focus(button) == .success {
                    _ = accessibility.postEscape(to: target.pid)
                }
            }
            if poll(for: Timing.closing, until: { isClosed(target) }) { return true }
        }
        return isClosed(target)
    }

    /// Lets the next state read find the call. Running out of time is fine, a menu that reopened is not.
    private func callControlsReturned(_ target: ReactionMenuTarget) -> Bool {
        var last = read(target)
        _ = poll(for: Timing.closing, until: {
            if case .closed(callControls: true) = last { return true }
            last = read(target)
            return false
        })
        if case .open = last { return false }
        return true
    }

    /// Waits before each check, so the last check always follows the last wait.
    private func poll(for duration: TimeInterval, until condition: () -> Bool) -> Bool {
        let limit = accessibility.uptime + duration
        repeat {
            wait(Timing.polling)
            if condition() { return true }
        } while accessibility.uptime < limit
        return false
    }

    private func isOpen(_ target: ReactionMenuTarget) -> Bool {
        if case .open = read(target) { return true }
        return false
    }

    private func isClosed(_ target: ReactionMenuTarget) -> Bool {
        if case .closed = read(target) { return true }
        return false
    }

    private func read(_ target: ReactionMenuTarget) -> ReactionMenuRead {
        accessibility.reactionMenu(in: target.window, timeout: Timing.read)
    }

    private func processMatches(_ target: ReactionMenuTarget) -> Bool {
        accessibility.processMatches(pid: target.pid, launched: target.launched)
    }
}
