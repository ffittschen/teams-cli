import AppKit
import ApplicationServices

struct MediaProcessGeneration: Equatable {
    let pid: pid_t
    let launched: Date
}

/// Where the user's typing goes.
enum TeamsKeyboardFocus {
    case otherApp
    case textBox
    case otherElement
    /// Teams is in front, but does not tell which element has the focus.
    case unreadable
}

/// Native operations used by media discovery and dispatch. Injectable so their
/// ordering and preflight lifetime can be tested without accessing Teams.
protocol MediaAccessibilityClient {
    var uptime: TimeInterval { get }
    func read(control: MediaControl, timeout: TimeInterval) throws -> TeamsSnapshot
    func generation(of application: NSRunningApplication) -> MediaProcessGeneration?
    func processMatches(pid: pid_t, launched: Date) -> Bool
    func canPress(_ element: AXUIElement) -> Bool
    func value(_ element: AXUIElement, _ name: String) -> CFTypeRef?
    func press(_ element: AXUIElement) -> AXError
    func reactionMenu(in window: AXUIElement, timeout: TimeInterval) -> ReactionMenuRead
    /// Moves Teams' own keyboard focus. Never activates Teams.
    func focus(_ element: AXUIElement) -> AXError
    func keyboardFocus(in pid: pid_t) -> TeamsKeyboardFocus
    /// The window of this process that the user used last. It receives keys posted to the process.
    func activeWindow(in pid: pid_t) -> AXUIElement?
    /// Whether the user last used another window of this process.
    func usesAnotherWindow(than window: AXUIElement, in pid: pid_t) -> Bool
    /// Makes a window the active one of its process. Never activates the process.
    func makeMain(_ window: AXUIElement) -> AXError
    /// Posts one Escape to this process only. Returns false if the event could not be created.
    func postEscape(to pid: pid_t) -> Bool
}

struct SystemMediaAccessibilityClient: MediaAccessibilityClient {
    private let reader: TeamsAccessibilityReader
    private let environment: MediaAccessibilityEnvironment

    init(environment: MediaAccessibilityEnvironment = .live, timings: CommandTimings? = nil) {
        reader = TeamsAccessibilityReader(environment: .live, timings: timings)
        self.environment = environment
    }

    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func read(control: MediaControl, timeout: TimeInterval) throws -> TeamsSnapshot {
        try reader.read(control: control, timeout: timeout)
    }

    func generation(of application: NSRunningApplication) -> MediaProcessGeneration? {
        guard let launched = environment.launchDate(application) else { return nil }
        return MediaProcessGeneration(pid: application.processIdentifier, launched: launched)
    }

    func processMatches(pid: pid_t, launched: Date) -> Bool {
        guard let application = environment.runningApplication(pid) else { return false }
        return !environment.isTerminated(application) && environment.launchDate(application) == launched
    }

    func canPress(_ element: AXUIElement) -> Bool {
        guard value(element, kAXEnabledAttribute) as? Bool == true else { return false }
        let (actions, error) = environment.copyActionNames(element)
        return error == .success &&
            (actions as? [String] ?? []).contains(kAXPressAction)
    }

    func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        environment.setMessagingTimeout(element, 0.25)
        let (result, error) = environment.copyAttribute(element, name)
        return error == .success ? result : nil
    }

    func press(_ element: AXUIElement) -> AXError {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }

    func reactionMenu(in window: AXUIElement, timeout: TimeInterval) -> ReactionMenuRead {
        ReactionMenuReader(environment: .live).read(window: window, timeout: timeout)
    }

    func focus(_ element: AXUIElement) -> AXError {
        environment.setMessagingTimeout(element, 0.25)
        return environment.setFocused(element)
    }

    func keyboardFocus(in pid: pid_t) -> TeamsKeyboardFocus {
        guard environment.frontmostPID() == pid else { return .otherApp }
        guard let focused = element(kAXFocusedUIElementAttribute, of: pid),
              let role = value(focused, kAXRoleAttribute) as? String else { return .unreadable }
        return role == "AXComboBox" || TextBoxHandle.roles.contains(role) ? .textBox : .otherElement
    }

    func activeWindow(in pid: pid_t) -> AXUIElement? {
        element(kAXFocusedWindowAttribute, of: pid) ?? element(kAXMainWindowAttribute, of: pid)
    }

    func makeMain(_ window: AXUIElement) -> AXError {
        environment.setMessagingTimeout(window, 0.25)
        return environment.setMain(window)
    }

    func usesAnotherWindow(than window: AXUIElement, in pid: pid_t) -> Bool {
        guard let used = activeWindow(in: pid) else { return environment.frontmostPID() == pid }
        return !CFEqual(used, window)
    }

    private func element(_ name: String, of pid: pid_t) -> AXUIElement? {
        guard let value = value(AXUIElementCreateApplication(pid), name),
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    func postEscape(to pid: pid_t) -> Bool {
        let escape: CGKeyCode = 53
        return environment.postKey(escape, true, pid) && environment.postKey(escape, false, pid)
    }
}
