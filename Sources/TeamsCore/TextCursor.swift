import ApplicationServices
import Foundation

/// A text box in a Teams window, such as the one of the meeting chat. Its text is never read.
struct TextBoxHandle {
    static let roles: Set<String> = ["AXTextArea", "AXTextField"]

    let element: AXUIElement
    let identifier: String
    let isFocused: Bool
}

/// Gives the keyboard focus inside Teams back to the text box that had it before a press.
///
/// Every press moves it to the pressed button or the page, where the next keys the user types would
/// press buttons. Nothing is focused unless a text box in the call window had the focus, and nothing
/// once the user has moved to another text box or another Teams window.
final class TextCursor {
    private enum Timing {
        static let attempts = 3
        static let interval: TimeInterval = 0.1
        static let read: TimeInterval = 0.5
    }

    private let accessibility: any MediaAccessibilityClient
    private let wait: (TimeInterval) -> Void
    /// Cleared once the text box has the focus again, so that the user can move on.
    private var origin: (pid: pid_t, window: AXUIElement, box: TextBoxHandle)?

    init(accessibility: any MediaAccessibilityClient, wait: @escaping (TimeInterval) -> Void = { _ in }) {
        self.accessibility = accessibility
        self.wait = wait
    }

    /// Call with the last read before a press.
    func remember(_ textBoxes: [TextBoxHandle], in window: AXUIElement, of pid: pid_t) {
        let focused = textBoxes.filter(\.isFocused)
        origin = focused.count == 1 ? (pid, window, focused[0]) : nil
    }

    /// Right after pressing a button in the bar. Teams handles both requests in order, so this needs no wait.
    func refocus() {
        guard let origin else { return }
        focus(origin.box.element)
    }

    /// Corrects the focus from a later read. Returns true once a text box has it, or if none had it before.
    @discardableResult
    func check(_ snapshot: TeamsSnapshot) -> Bool {
        guard let origin else { return true }
        guard let handles = snapshot.handles.values.first(where: { CFEqual($0.window, origin.window) }) else { return false }
        // If this is another text box, the user moved there.
        if handles.textBoxes.contains(where: \.isFocused) {
            self.origin = nil
            return true
        }
        // Teams replaces the elements while the React menu is open.
        let matches = handles.textBoxes.filter {
            CFEqual($0.element, origin.box.element) ||
                (!$0.identifier.isEmpty && $0.identifier == origin.box.identifier)
        }
        guard matches.count == 1 else { return false }
        focus(matches[0].element)
        return false
    }

    /// Text meant for a chat in another Teams window must never end up in the meeting chat.
    private func focus(_ element: AXUIElement) {
        guard let origin, !accessibility.usesAnotherWindow(than: origin.window, in: origin.pid) else { return }
        _ = accessibility.focus(element)
    }

    /// Reads the window again to find the text box and to confirm its focus. Best effort.
    func restore(control: MediaControl) {
        guard origin != nil else { return }
        for attempt in 1...Timing.attempts {
            if attempt > 1 { wait(Timing.interval) }
            if let snapshot = try? accessibility.read(control: control, timeout: Timing.read), check(snapshot) { return }
        }
    }
}
