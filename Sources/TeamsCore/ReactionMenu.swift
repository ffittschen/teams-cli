import ApplicationServices
import Foundation

/// The call window and Teams process a menu session is pinned to.
struct ReactionMenuTarget {
    let pid: pid_t
    let launched: Date
    let window: AXUIElement
    /// The React button in the bar.
    let opener: AXUIElement
    /// Text boxes in that window when it was last read.
    var textBoxes: [TextBoxHandle] = []
}

/// The menu could not be confirmed closed. `attempted` tells whether the button inside it was pressed.
struct MenuCleanupFailed: Error {
    static let reason = "menu_cleanup_failed"

    let attempted: Bool
}

struct MenuPressFailed: Error {
    let code: Int32
}

/// Opens Teams' React menu, presses one button in it once, closes the menu again and gives the
/// keyboard focus back to the text box that had it.
///
/// Closing is the only place that sends a key: Escape, to the pinned Teams process, right after a read
/// that found the menu open in the pinned window. Teams hands it to the window that was used last, so
/// the call window is made active inside Teams for it if necessary. No other way to close the menu works reliably.
final class ReactionMenu {
    private enum Timing {
        static let attempts = 3
        static let polling: TimeInterval = 0.05
        static let opening: TimeInterval = 1.2
        static let settling: TimeInterval = 0.3
        static let closing: TimeInterval = 0.5
        /// Bounds the whole cleanup, which runs even when the command deadline has passed.
        static let cleanup: TimeInterval = 6
        static let read: TimeInterval = 1
    }

    private let accessibility: any MediaAccessibilityClient
    private let checkFocus: () -> Bool?
    private let wait: (TimeInterval) -> Void
    private let deadline: TimeInterval
    private let control: MediaControl
    private let cursor: TextCursor
    /// No read starts, and no polling continues, after this time.
    private var limit: TimeInterval
    private var openerPresses = 0
    private var escapes = 0

    init(control: MediaControl, accessibility: any MediaAccessibilityClient, checkFocus: @escaping () -> Bool?,
         wait: @escaping (TimeInterval) -> Void, deadline: TimeInterval) {
        self.control = control
        self.accessibility = accessibility
        cursor = TextCursor(accessibility: accessibility, wait: wait)
        self.checkFocus = checkFocus
        self.wait = wait
        self.deadline = deadline
        limit = deadline
    }

    /// `validate` returns a rejection reason, or nil to allow the press.
    func press(_ identifier: String, missingReason: String, in target: ReactionMenuTarget,
               validate: (AXUIElement) -> String?) throws {
        cursor.remember(target.textBoxes, in: target.window, of: target.pid)
        limit = deadline
        openerPresses = 0
        escapes = 0
        var opened = false
        var attempted = false
        var failure: (any Error)?
        do {
            try open(target)
            opened = true
            let button = try authorizedButton(identifier, missingReason: missingReason, in: target, validate: validate)
            attempted = true
            let error = accessibility.press(button)
            if error != .success { failure = MenuPressFailed(code: error.rawValue) }
            wait(Timing.settling)
        } catch {
            failure = error
        }
        if openerPresses > 0 {
            limit = accessibility.uptime + Timing.cleanup
            guard cleanUp(target, unansweredPresses: opened ? openerPresses - 1 : openerPresses) else {
                // The menu may still be open and needs the focus to be closed.
                throw MenuCleanupFailed(attempted: attempted)
            }
            cursor.restore(control: control)
        }
        if let failure { throw failure }
    }

    /// Returns once the menu is open, or may be open because it can no longer be read.
    private func open(_ target: ReactionMenuTarget) throws {
        for attempt in 1...Timing.attempts {
            guard processMatches(target) else { throw MediaPressRejected(reason: "target_changed") }
            guard accessibility.uptime < deadline else { throw MediaPressRejected(reason: "preflight_failed") }
            // Keys typed while the menu is open would press its buttons.
            guard !isTyping(target) else { throw MediaPressRejected(reason: "typing_in_teams") }
            // Closing the menu would need the window the user is working in to give way.
            guard !accessibility.usesAnotherWindow(than: target.window, in: target.pid) || isBehindAnotherApp(target) else {
                throw MediaPressRejected(reason: "another_teams_window_active")
            }
            // Teams sometimes ignores this press. Repeating it is safe because an open menu is
            // observable; the result code is not evidence either way.
            openerPresses += 1
            _ = accessibility.press(target.opener)
            // There is no further press after the last one, so give a slow menu more time.
            let duration = attempt < Timing.attempts ? Timing.opening : 2 * Timing.opening
            if poll(for: duration, until: { isOpen(target) }) {
                wait(Timing.settling)
                if !isClosed(target) { return }
            }
        }
        throw MediaPressRejected(reason: accessibility.uptime < deadline ? "reaction_menu_unavailable" : "preflight_failed")
    }

    private func authorizedButton(_ identifier: String, missingReason: String, in target: ReactionMenuTarget,
                                  validate: (AXUIElement) -> String?) throws -> AXUIElement {
        var menu: [String: [AXUIElement]]?
        func found() -> Bool {
            if case .open(let buttons) = read(target) { menu = buttons }
            return menu?[identifier]?.count == 1
        }
        if !found() { _ = poll(for: Timing.settling, until: found) }
        guard accessibility.uptime < deadline else { throw MediaPressRejected(reason: "preflight_failed") }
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

    /// Teams may act late on a React press that seemed ignored, which would open the menu again
    /// after it was closed. Keep watching for as many of those as there were presses.
    private func cleanUp(_ target: ReactionMenuTarget, unansweredPresses: Int) -> Bool {
        guard close(target) else { return false }
        for _ in 0..<unansweredPresses {
            guard poll(for: Timing.opening, until: { isOpen(target) }) else { break }
            guard close(target) else { return false }
        }
        return callControlsReturned(target)
    }

    private func close(_ target: ReactionMenuTarget) -> Bool {
        var previousWindow: AXUIElement?
        defer { if let previousWindow { switchBack(to: previousWindow, from: target) } }
        for _ in 1...Timing.attempts {
            switch read(target) {
            case .closed: return true
            case .unavailable: break
            case .open(let buttons):
                guard escapes < Timing.attempts, processMatches(target) else { return false }
                if let previous = switchToCallWindow(target) { previousWindow = previous }
                // Focus a menu button first, so that Teams hands the Escape to the menu.
                if !accessibility.usesAnotherWindow(than: target.window, in: target.pid),
                   let button = ReactionMenuReader.identifiers.lazy.compactMap({ buttons[$0]?.first }).first,
                   accessibility.focus(button) == .success {
                    escapes += 1
                    _ = accessibility.postEscape(to: target.pid)
                }
            }
            if poll(for: Timing.closing, until: { isClosed(target) }) { return true }
        }
        return isClosed(target)
    }

    /// Returns the window to switch back to, or nil if there was no reason or no permission to switch.
    private func switchToCallWindow(_ target: ReactionMenuTarget) -> AXUIElement? {
        guard accessibility.usesAnotherWindow(than: target.window, in: target.pid), isBehindAnotherApp(target),
              let previous = accessibility.activeWindow(in: target.pid) else { return nil }
        _ = accessibility.makeMain(target.window)
        _ = poll(for: Timing.settling, until: { !accessibility.usesAnotherWindow(than: target.window, in: target.pid) })
        return previous
    }

    /// Leaves a third window alone: the user has moved there in the meantime.
    private func switchBack(to window: AXUIElement, from target: ReactionMenuTarget) {
        guard let active = accessibility.activeWindow(in: target.pid), CFEqual(active, target.window) else { return }
        _ = accessibility.makeMain(window)
    }

    private func isBehindAnotherApp(_ target: ReactionMenuTarget) -> Bool {
        accessibility.keyboardFocus(in: target.pid) == .otherApp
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
        let end = min(accessibility.uptime + duration, limit)
        repeat {
            wait(Timing.polling)
            if condition() { return true }
        } while accessibility.uptime < end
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
        let remaining = limit - accessibility.uptime
        guard remaining > 0 else { return .unavailable }
        return accessibility.reactionMenu(in: target.window, timeout: min(Timing.read, remaining))
    }

    private func isTyping(_ target: ReactionMenuTarget) -> Bool {
        let textBoxFocused = target.textBoxes.contains(where: \.isFocused)
        switch accessibility.keyboardFocus(in: target.pid) {
        case .otherApp: return false
        case .textBox: return true
        case .unreadable: return textBoxFocused
        // An ignored press on React has taken the focus away from the text box.
        case .otherElement: return openerPresses > 0 && textBoxFocused
        }
    }

    private func processMatches(_ target: ReactionMenuTarget) -> Bool {
        accessibility.processMatches(pid: target.pid, launched: target.launched)
    }
}
