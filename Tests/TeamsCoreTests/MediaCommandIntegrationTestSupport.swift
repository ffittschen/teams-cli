import AppKit
import ApplicationServices
import XCTest
@testable import TeamsCore

enum CommandUnderTest: CaseIterable {
    case microphone, camera, hand

    var control: MediaControl {
        switch self {
        case .microphone: return .microphone
        case .camera: return .camera
        case .hand: return .hand
        }
    }

    var button: AXUIElement {
        switch self {
        case .microphone: return AXUIElementCreateApplication(11)
        case .camera: return AXUIElementCreateApplication(13)
        case .hand: return AXUIElementCreateApplication(14)
        }
    }

    var changedReason: String {
        switch self {
        case .microphone: return "microphone_state_changed"
        case .camera: return "camera_state_changed"
        case .hand: return "hand_state_changed"
        }
    }

    func state(active: Bool) -> String {
        switch self {
        case .microphone: return active ? "unmuted" : "muted"
        case .camera: return active ? "on" : "off"
        case .hand: return active ? "raised" : "lowered"
        }
    }

    /// A nil target invokes toggle. Concrete types keep every production adapter in the path.
    func run(_ harness: MediaCommandHarness, target: Bool? = nil, timings: CommandTimings? = nil) throws -> CommandTestResult {
        let environment = harness.environment
        switch self {
        case .microphone:
            let result: MicrophoneActionResult
            if let target {
                result = try TeamsMicrophoneCommands.set(target ? .unmuted : .muted, environment: environment)
            } else {
                result = try TeamsMicrophoneCommands.toggle(environment: environment, timings: timings)
            }
            return CommandTestResult(state: result.state.rawValue, reason: result.reason, changed: result.changed,
                                     attempted: result.actionAttempted, focus: result.focusUnchanged,
                                     indices: result.windows.map(\.window), states: result.windows.map { $0.state.rawValue },
                                     excluded: result.excludedWindows, success: result.success)
        case .camera:
            let result: CameraActionResult
            if let target {
                result = try TeamsCameraCommands.set(target ? .on : .off, environment: environment)
            } else {
                result = try TeamsCameraCommands.toggle(environment: environment, timings: timings)
            }
            return CommandTestResult(state: result.state.rawValue, reason: result.reason, changed: result.changed,
                                     attempted: result.actionAttempted, focus: result.focusUnchanged,
                                     indices: result.windows.map(\.window), states: result.windows.map { $0.state.rawValue },
                                     excluded: result.excludedWindows, success: result.success)
        case .hand:
            let result: HandActionResult
            if let target {
                result = try TeamsHandCommands.set(target ? .raised : .lowered, environment: environment)
            } else {
                result = try TeamsHandCommands.toggle(environment: environment)
            }
            return CommandTestResult(state: result.state.rawValue, reason: result.reason, changed: result.changed,
                                     attempted: result.actionAttempted, focus: result.focusUnchanged,
                                     indices: result.windows.map(\.window), states: result.windows.map { $0.state.rawValue },
                                     excluded: result.excludedWindows, success: result.success)
        }
    }
}

struct CommandTestResult {
    let state: String
    let reason: String?
    let changed: Bool?
    let attempted: Bool
    let focus: Bool?
    let indices: [Int]
    let states: [String]
    let excluded: [ExcludedWindow]
    let success: Bool
}

/// Native elements are identity tokens; no attribute read or press reaches another process.
struct CommandFrame {
    var snapshot: TeamsSnapshot
    var values: [AXUIElement: [String: String]]
    /// Accessibility descriptions, archived like Teams' when read.
    var descriptions: [AXUIElement: String] = [:]
    var ready: Bool

    /// The hand sits inside the closed React menu: no hand button and no own video.
    static func handInMenu(active: Bool, window: pid_t = 10, opener: pid_t = 16, hangup: pid_t = 12) -> Self {
        var frame = CommandFrame(active: active, window: window)
        let element = AXUIElementCreateApplication(opener), leaveElement = AXUIElementCreateApplication(hangup)
        let text = HandDescriptionText.menu(raised: active)
        let react = ControlSnapshot(role: "AXPopUpButton", identifier: "reaction-menu-button", label: "React", customContent: text)
        let leave = ControlSnapshot(role: "AXButton", identifier: "hangup-button", label: "Leave")
        frame.snapshot = TeamsSnapshot(windows: [WindowSnapshot(index: 7, controls: [react, leave])], complete: true,
                                       focusUnchanged: true, handles: [7: CallWindowHandles(
                                        application: .current, window: AXUIElementCreateApplication(window),
                                        hangups: [leaveElement], reactionMenus: [element])])
        frame.values = [element: ["AXRole": react.role, "AXDOMIdentifier": react.identifier, "AXDescription": react.label]]
        frame.descriptions = [element: text]
        return frame
    }

    init(active: Bool, index: Int = 7, window: pid_t = 10, complete: Bool = true, ready: Bool = true) {
        let mic = ControlSnapshot(role: "AXButton", identifier: "microphone-button", label: active ? "Mute mic" : "Unmute mic")
        let camera = ControlSnapshot(role: "AXButton", identifier: "video-button", label: active ? "Turn camera off" : "Turn camera on")
        let hand = ControlSnapshot(role: "AXButton", identifier: "raisehands-button", label: "Raise your hand")
        let hangup = ControlSnapshot(role: "AXButton", identifier: "hangup-button", label: "Leave")
        let marker = active ? ", Hand raised position 1" : ""
        let ownVideo = ControlSnapshot(role: "AXImage", identifier: "",
                                       label: "Myself video, Test User, Video is off\(marker), Has context menu")
        let handles = CallWindowHandles(application: .current, window: AXUIElementCreateApplication(window),
                                        microphones: [AXUIElementCreateApplication(11)], cameras: [AXUIElementCreateApplication(13)],
                                        hangups: [AXUIElementCreateApplication(12)], hands: [AXUIElementCreateApplication(14)],
                                        ownVideos: [AXUIElementCreateApplication(15)])
        snapshot = TeamsSnapshot(windows: [
            WindowSnapshot(index: index, controls: [mic, camera, hand, hangup, ownVideo]),
            WindowSnapshot(index: 12, controls: [hangup, ControlSnapshot(role: "AXButton", identifier: "resume-button", label: "Resume")])
        ], complete: complete, focusUnchanged: true, handles: [index: handles])
        values = [:]
        for (element, control) in [(handles.microphones[0], mic), (handles.cameras[0], camera),
                                    (handles.hands[0], hand), (handles.hangups[0], hangup), (handles.ownVideos[0], ownVideo)] {
            values[element] = ["AXRole": control.role, "AXDOMIdentifier": control.identifier, "AXDescription": control.label]
        }
        self.ready = ready
    }
}

/// The text box of the meeting chat. Like in Teams, every press takes the focus away from it, and
/// opening the React menu replaces its element.
struct ChatBoxSimulation {
    var element = AXUIElementCreateApplication(80)
    var identifier = "new-message-1"
    var isFocused = true
    /// How many times Teams takes the focus away again after it was given back.
    var losesFocusAgain = 0
}

final class CommandAccessibilityStub: MediaAccessibilityClient {
    var chat: ChatBoxSimulation?
    /// Another text box in the same window.
    var searchBoxFocused: Bool?
    var keyboardFocus = TeamsKeyboardFocus.otherApp
    var usesAnotherWindow = false
    var frames: [CommandFrame]
    var uptime: TimeInterval = 100
    var readErrors: [Int: TeamsReadError] = [:]
    var directValues: [AXUIElement: [String: String]] = [:]
    var directDescriptions: [AXUIElement: String] = [:]
    var pressError = AXError.success
    var sameProcess = true
    var record: (String) -> Void = { _ in }
    var onRead: (() -> Void)?
    var onValueRead: (() -> Void)?
    var onPress: (() -> Void)?
    let menu = ReactionMenuSimulation()
    private var current: CommandFrame
    private(set) var reads: [(control: MediaControl, timeout: TimeInterval)] = []
    private(set) var pressed: [AXUIElement] = []
    private(set) var directReads: [AXUIElement] = []
    private(set) var readsAtPress = 0

    init(_ frames: [CommandFrame]) {
        precondition(!frames.isEmpty)
        self.frames = frames
        current = frames[0]
        menu.now = { [unowned self] in uptime }
    }

    func read(control: MediaControl, timeout: TimeInterval) throws -> TeamsSnapshot {
        reads.append((control, timeout))
        record("sample")
        onRead?()
        if let error = readErrors[reads.count] { throw error }
        current = frames[min(reads.count - 1, frames.count - 1)]
        var snapshot = current.snapshot
        for index in snapshot.handles.keys {
            snapshot.handles[index]?.textBoxes = textBoxes
        }
        return snapshot
    }

    private var textBoxes: [TextBoxHandle] {
        var boxes: [TextBoxHandle] = []
        if let chat { boxes.append(TextBoxHandle(element: chat.element, identifier: chat.identifier, isFocused: chat.isFocused)) }
        if let searchBoxFocused {
            boxes.append(TextBoxHandle(element: AXUIElementCreateApplication(90), identifier: "search", isFocused: searchBoxFocused))
        }
        return boxes
    }

    func generation(of application: NSRunningApplication) -> MediaProcessGeneration? {
        MediaProcessGeneration(pid: 123, launched: Date(timeIntervalSince1970: 1))
    }

    func processMatches(pid: pid_t, launched: Date) -> Bool {
        sameProcess && pid == 123 && launched == Date(timeIntervalSince1970: 1)
    }

    func canPress(_ element: AXUIElement) -> Bool { current.ready }

    func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        directReads.append(element)
        onValueRead?()
        if name == HandDescription.attribute {
            return (directDescriptions[element] ?? current.descriptions[element]).map { HandDescriptionText.archived($0) as CFData }
        }
        return (directValues[element]?[name] ?? current.values[element]?[name]).map { $0 as CFString }
    }

    func reactionMenu(in window: AXUIElement, timeout: TimeInterval) -> ReactionMenuRead { menu.read() }
    func focus(_ element: AXUIElement) -> AXError {
        guard pid(of: element) >= 80 else { return menu.focus(element) }
        record("chat focus")
        guard let chat, CFEqual(element, chat.element) else { return .invalidUIElement }
        if chat.losesFocusAgain > 0 {
            self.chat?.losesFocusAgain -= 1
        } else {
            self.chat?.isFocused = true
        }
        return .success
    }

    private func pid(of element: AXUIElement) -> pid_t {
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        return pid
    }

    func keyboardFocus(in pid: pid_t) -> TeamsKeyboardFocus { keyboardFocus }

    func activeWindow(in pid: pid_t) -> AXUIElement? { AXUIElementCreateApplication(usesAnotherWindow ? 20 : 10) }

    func makeMain(_ window: AXUIElement) -> AXError {
        usesAnotherWindow = !CFEqual(window, AXUIElementCreateApplication(10))
        return .success
    }

    func usesAnotherWindow(than window: AXUIElement, in pid: pid_t) -> Bool {
        XCTAssertEqual(pid, 123)
        XCTAssertEqual(window, AXUIElementCreateApplication(10))
        return usesAnotherWindow
    }

    func postEscape(to pid: pid_t) -> Bool {
        record("escape")
        return menu.postEscape(to: pid)
    }

    func press(_ element: AXUIElement) -> AXError {
        record("press")
        chat?.isFocused = false
        if menu.press(element) {
            if CFEqual(element, menu.opener) { chat?.element = AXUIElementCreateApplication(81) }
            return pressError
        }
        pressed.append(element)
        readsAtPress = reads.count
        onPress?()
        return pressError
    }
}

final class MediaCommandHarness {
    var menu: ReactionMenuSimulation { accessibility.menu }

    /// Describes the hand button that becomes readable once the menu is open.
    func setHandInOpenMenu(raised: Bool) {
        let hand = menu.button("raisehands-button")
        accessibility.directValues[hand] = ["AXRole": "AXButton", "AXDOMIdentifier": "raisehands-button", "AXDescription": "Raise"]
        accessibility.directDescriptions[hand] = HandDescriptionText.bar(raised: raised)
    }

    let lifecycle: CommandLifecycleHarness
    let accessibility: CommandAccessibilityStub
    private(set) var waits = 0
    private(set) var waitDurations: [TimeInterval] = []
    var onWait: ((TimeInterval) -> Void)?

    init(_ frames: [CommandFrame]) throws {
        lifecycle = try CommandLifecycleHarness()
        accessibility = CommandAccessibilityStub(frames)
        accessibility.record = { [weak lifecycle] in lifecycle?.events.append($0) }
    }

    var environment: MediaActionEnvironment<LifecycleFocus> {
        MediaActionEnvironment(lifecycle: lifecycle.environment, makeAccessibility: {
            self.lifecycle.events.append("backend")
            return self.accessibility
        }, wait: { duration in
            self.lifecycle.events.append("wait")
            self.waits += 1
            self.waitDurations.append(duration)
            self.accessibility.uptime += duration
            self.onWait?(duration)
        })
    }

    func assertFinalized(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lifecycle.client.writes, [true, false], file: file, line: line)
        XCTAssertEqual(Array(lifecycle.events.suffix(5)), ["read", "write false", "verify false", "focus.read", "focus.stop"],
                       file: file, line: line)
        XCTAssertEqual(lifecycle.events.filter { $0 == "focus.stop" }.count, 1, file: file, line: line)
        lifecycle.assertUnlocked(file: file, line: line)
    }
}
