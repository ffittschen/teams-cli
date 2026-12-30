import AppKit
import ApplicationServices

struct MediaSelection<State> {
    let state: State
    let window: Int
}

struct NativeMediaObservation<Assessment> {
    let assessment: Assessment
    let targetID: String?
    let canPress: Bool
}

private struct MediaTargetHandle {
    let id: String
    let pid: pid_t
    let launched: Date
    let window: AXUIElement
    var button: AXUIElement
    var hangup: AXUIElement
    var ownVideo: AXUIElement?
    var textBoxes: [TextBoxHandle] = []
    /// The hand sits inside the React menu, and `button` is the React button that opens it.
    var isInMenu = false
    /// Teams rebuilds the bar after the menu was open. From then on the process and window identify the call.
    var menuWasOpened = false

    func matches(_ handles: CallWindowHandles, generation: MediaProcessGeneration, control: MediaControl) -> Bool {
        let buttons = handles.buttons(for: control)
        return generation.pid == pid && generation.launched == launched &&
            buttons.count == 1 && handles.hangups.count == 1 &&
            CFEqual(window, handles.window) &&
            (menuWasOpened || (CFEqual(button, buttons[0]) && CFEqual(hangup, handles.hangups[0])))
    }
}

private enum AccessibilityActionError: Error {
    case timedOut
    case pressFailed(Int32)
}

/// Reads the live button identity and label again just before dispatch.
enum MediaButtonSnapshot {
    static func read(control: MediaControl, value: (String) -> Any?) -> ControlSnapshot {
        let identifiers = ["AXDOMIdentifier", kAXIdentifierAttribute].compactMap { value($0) as? String }
        let labels = [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute].compactMap { value($0) as? String }
        return ControlSnapshot(role: value(kAXRoleAttribute) as? String ?? "",
                               identifier: control.identifiers.first(where: identifiers.contains) ?? "",
                               label: labels.first(where: { !$0.isEmpty }) ?? "",
                               customContent: control == .hand ? HandDescription.text(from: value(HandDescription.attribute)) : nil)
    }
}

/// AX mechanics shared by microphone, camera and hand; each supplies its own classifier.
final class NativeMediaBackend<Assessment, State: Equatable> {
    private let accessibility: any MediaAccessibilityClient
    private let control: MediaControl
    private let checkFocus: () -> Bool?
    private let classify: ([WindowSnapshot], Bool) -> Assessment
    private let select: (Assessment) -> MediaSelection<State>?
    private let stateChangedReason: String
    private let timings: CommandTimings?
    private let pressThroughMenu: ((ReactionMenuTarget, State) throws -> Void)?
    private let cursor: TextCursor
    private let deadline: TimeInterval
    private var target: MediaTargetHandle?
    /// Only the latest successful sample can authorize one dispatch attempt.
    /// Every new sample invalidates it before reading, including failed reads.
    private var preflight: NativeMediaObservation<Assessment>?

    init(control: MediaControl, accessibility: any MediaAccessibilityClient,
         checkFocus: @escaping () -> Bool?, stateChangedReason: String,
         classify: @escaping ([WindowSnapshot], Bool) -> Assessment,
         timings: CommandTimings? = nil, cursor: TextCursor? = nil,
         pressThroughMenu: ((ReactionMenuTarget, State) throws -> Void)? = nil,
         select: @escaping (Assessment) -> MediaSelection<State>?) {
        self.timings = timings
        self.accessibility = accessibility
        self.control = control
        self.checkFocus = checkFocus
        self.classify = classify
        self.select = select
        self.stateChangedReason = stateChangedReason
        self.pressThroughMenu = pressThroughMenu
        self.cursor = cursor ?? TextCursor(accessibility: accessibility)
        deadline = accessibility.uptime + 8
    }

    var verificationTimeRemaining: TimeInterval { max(0, deadline - accessibility.uptime) }

    func sample() throws -> NativeMediaObservation<Assessment> {
        preflight = nil
        let remaining = deadline - accessibility.uptime
        guard remaining > 0 else { throw AccessibilityActionError.timedOut }
        let snapshot = try timings.measure("accessibility_read") {
            let snapshot = try accessibility.read(control: control, timeout: min(1.5, remaining))
            timings?.detail("complete", String(snapshot.complete))
            return snapshot
        }
        // Does nothing before the press.
        cursor.check(snapshot)
        let assessment = classify(snapshot.windows, snapshot.complete)
        guard let selected = select(assessment),
              let handles = snapshot.handles[selected.window],
              handles.buttons(for: control).count == 1, handles.hangups.count == 1,
              let generation = accessibility.generation(of: handles.application) else {
            return NativeMediaObservation(assessment: assessment, targetID: nil, canPress: false)
        }
        let button = handles.buttons(for: control)[0]
        if target?.matches(handles, generation: generation, control: control) == true {
            target?.button = button
            target?.hangup = handles.hangups[0]
        } else {
            target = MediaTargetHandle(id: UUID().uuidString, pid: generation.pid,
                                       launched: generation.launched, window: handles.window,
                                       button: button, hangup: handles.hangups[0])
        }
        target?.textBoxes = handles.textBoxes
        target?.isInMenu = control == .hand && handles.hands.isEmpty
        // Self-video tiles can rerender independently of the call/control identity.
        // Retain the current scan's handle for a fresh state read immediately before pressing.
        target?.ownVideo = control == .hand && handles.ownVideos.count == 1 ? handles.ownVideos[0] : nil
        // A temporarily disabled camera retains its identity while Teams starts it.
        let observation = NativeMediaObservation(assessment: assessment, targetID: target?.id,
                                                 canPress: accessibility.canPress(button))
        preflight = observation
        return observation
    }

    func press(targetID: String, expectedState: State) throws {
        let target = try timings.measure("dispatch_validation") {
            // The controller has just rescanned eligibility, hold exclusions and identity.
            // Consume that evidence once instead of repeating the full tree traversal.
            // Direct state, process, readiness and focus checks below remain fresh.
            let prepared = preflight
            preflight = nil
            guard let fresh = prepared else { throw MediaPressRejected(reason: "preflight_failed") }
            guard fresh.targetID == targetID, let target,
                  accessibility.processMatches(pid: target.pid, launched: target.launched) else {
                throw MediaPressRejected(reason: "target_changed")
            }
            guard select(fresh.assessment)?.state == expectedState else {
                throw MediaPressRejected(reason: stateChangedReason)
            }
            guard fresh.canPress else { throw MediaPressRejected(reason: "control_unavailable") }

            let button = MediaButtonSnapshot.read(control: control) { accessibility.value(target.button, $0) }
            // The consumed full scan established call eligibility. This synthetic hangup
            // permits the classifier to validate the freshly read button and state indicator.
            var controls = [
                button, ControlSnapshot(role: "AXButton", identifier: "hangup-button", label: "")
            ]
            if control == .hand, let ownVideo = target.ownVideo {
                controls.append(OwnVideoHandIndicator.read { accessibility.value(ownVideo, $0) })
            }
            let check = classify([WindowSnapshot(index: 1, controls: controls)], true)
            guard select(check)?.state == expectedState else {
                throw MediaPressRejected(reason: stateChangedReason)
            }
            guard accessibility.processMatches(pid: target.pid, launched: target.launched) else {
                throw MediaPressRejected(reason: "target_changed")
            }
            guard accessibility.canPress(target.button) else { throw MediaPressRejected(reason: "control_unavailable") }
            guard let preserved = timings.measure("focus_check", checkFocus) else {
                throw MediaPressRejected(reason: "focus_unavailable")
            }
            guard preserved else { throw MediaPressRejected(reason: "focus_changed") }
            guard accessibility.uptime < deadline else {
                throw MediaPressRejected(reason: "preflight_failed")
            }
            return target
        }
        if target.isInMenu {
            // Pressing the React button only opens the menu, so it never stands in for the hand.
            guard let pressThroughMenu else { throw MediaPressRejected(reason: "control_unavailable") }
            self.target?.menuWasOpened = true
            cursor.remember(target.textBoxes, in: target.window)
            do {
                try pressThroughMenu(ReactionMenuTarget(pid: target.pid, launched: target.launched, window: target.window,
                                                        opener: target.button,
                                                        textBoxFocused: target.textBoxes.contains(where: \.isFocused)),
                                     expectedState)
            } catch let failure as MenuCleanupFailed {
                // The menu may still be open and needs the focus to be closed.
                throw failure
            } catch {
                cursor.restore(control: control)
                throw error
            }
            cursor.restore(control: control)
            return
        }
        cursor.remember(target.textBoxes, in: target.window)
        let error = timings.measure("ax_press") { accessibility.press(target.button) }
        cursor.refocus()
        guard error == .success else { throw AccessibilityActionError.pressFailed(error.rawValue) }
    }

    func focusPreserved() -> Bool? { checkFocus() }
}
