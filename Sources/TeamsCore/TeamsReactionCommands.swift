import ApplicationServices
import Foundation

/// Serializes with the other action commands and sends one reaction to the one non-held call.
public enum TeamsReactionCommands {
    public static func send(_ kind: ReactionKind) throws -> ReactionResult {
        try send(kind, environment: .live)
    }

    static func send<Focus: MediaCommandFocus>(
        _ kind: ReactionKind, environment: MediaActionEnvironment<Focus>
    ) throws -> ReactionResult {
        try TeamsMediaCommandSupport.perform({ focus in
            try ReactionSender(accessibility: environment.makeAccessibility(), checkFocus: focus.preserved,
                               wait: environment.wait).send(kind)
        }, environment: environment.lifecycle, onFinalizationFailure: { result, reason, focus in
            // An open menu hides the call controls until the user closes it, so it stays the reported problem.
            ReactionResult(state: .unknown,
                           reason: result.reason == MenuCleanupFailed.reason ? MenuCleanupFailed.reason : reason,
                           actionAttempted: result.actionAttempted, focusUnchanged: focus,
                           windows: result.windows, excludedWindows: result.excludedWindows, success: false)
        })
    }
}

private struct ReactionSender {
    private let accessibility: any MediaAccessibilityClient
    private let checkFocus: () -> Bool?
    private let deadline: TimeInterval
    private let menu: ReactionMenu
    private let cursor: TextCursor

    init(accessibility: any MediaAccessibilityClient, checkFocus: @escaping () -> Bool?,
         wait: @escaping (TimeInterval) -> Void) {
        self.accessibility = accessibility
        self.checkFocus = checkFocus
        deadline = accessibility.uptime + 8
        menu = ReactionMenu(accessibility: accessibility, checkFocus: checkFocus, wait: wait, deadline: deadline)
        cursor = TextCursor(accessibility: accessibility, wait: wait)
    }

    func send(_ kind: ReactionKind) throws -> ReactionResult {
        let snapshot = try accessibility.read(control: .reaction, timeout: 1.5)
        let selection = CallWindowSelection(snapshot.windows)

        func result(_ state: ReactionState, _ reason: String?, attempted: Bool = false) -> ReactionResult {
            ReactionResult(state: state, reason: reason, actionAttempted: attempted, focusUnchanged: checkFocus(),
                           windows: selection.active.map(\.index), excludedWindows: selection.excludedWindows,
                           success: state == .pressed)
        }

        if let reason = selection.failureReason(complete: snapshot.complete) {
            return result(reason == "multiple_call_windows" ? .ambiguous : .unknown, reason)
        }
        guard let handles = snapshot.handles[selection.active[0].index], handles.hangups.count == 1,
              let process = accessibility.generation(of: handles.application) else {
            return result(.unknown, "control_unavailable")
        }
        do {
            let bar = handles.reactions[kind.identifier] ?? []
            if bar.count == 1 {
                try pressInBar(bar[0], handles: handles, process: process)
            } else {
                try pressInMenu(kind, handles: handles, process: process)
            }
        } catch let rejection as MediaPressRejected {
            cursor.restore(control: .reaction)
            return result(.unknown, rejection.reason)
        } catch let failure as MenuCleanupFailed {
            return result(.unknown, MenuCleanupFailed.reason, attempted: failure.attempted)
        } catch {
            cursor.restore(control: .reaction)
            return result(.unknown, "action_outcome_unknown", attempted: true)
        }
        cursor.restore(control: .reaction)
        // The final focus check of the shared lifecycle rejects a change during or after the press.
        return result(.pressed, nil, attempted: true)
    }

    private func pressInBar(_ button: AXUIElement, handles: CallWindowHandles, process: MediaProcessGeneration) throws {
        guard accessibility.canPress(button) else { throw MediaPressRejected(reason: "control_unavailable") }
        try authorize(process)
        cursor.remember(handles.textBoxes, in: handles.window)
        let error = accessibility.press(button)
        cursor.refocus()
        guard error == .success else { throw MenuPressFailed(code: error.rawValue) }
    }

    private func pressInMenu(_ kind: ReactionKind, handles: CallWindowHandles, process: MediaProcessGeneration) throws {
        guard handles.reactionMenus.count == 1 else { throw MediaPressRejected(reason: "reaction_unavailable") }
        let opener = handles.reactionMenus[0]
        guard accessibility.canPress(opener) else { throw MediaPressRejected(reason: "control_unavailable") }
        try authorize(process)
        cursor.remember(handles.textBoxes, in: handles.window)
        try menu.press(kind.identifier, missingReason: "reaction_unavailable",
                       in: ReactionMenuTarget(pid: process.pid, launched: process.launched, window: handles.window,
                                              opener: opener,
                                              textBoxFocused: handles.textBoxes.contains(where: \.isFocused))) { _ in nil }
    }

    private func authorize(_ process: MediaProcessGeneration) throws {
        guard accessibility.processMatches(pid: process.pid, launched: process.launched) else {
            throw MediaPressRejected(reason: "target_changed")
        }
        guard let preserved = checkFocus() else { throw MediaPressRejected(reason: "focus_unavailable") }
        guard preserved else { throw MediaPressRejected(reason: "focus_changed") }
        guard accessibility.uptime < deadline else { throw MediaPressRejected(reason: "preflight_failed") }
    }
}
