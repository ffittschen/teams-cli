import AppKit
import ApplicationServices

/// Native calls used by press eligibility, process identity checks and closing the React menu.
struct MediaAccessibilityEnvironment {
    let runningApplication: (pid_t) -> NSRunningApplication?
    let frontmostPID: () -> pid_t?
    let isTerminated: (NSRunningApplication) -> Bool
    let launchDate: (NSRunningApplication) -> Date?
    let setMessagingTimeout: (AXUIElement, Float) -> Void
    let copyAttribute: (AXUIElement, String) -> (CFTypeRef?, AXError)
    let copyActionNames: (AXUIElement) -> (CFArray?, AXError)
    let setFocused: (AXUIElement) -> AXError
    let setMain: (AXUIElement) -> AXError
    /// Key code, down or up, receiving process. Returns false if the event could not be created.
    let postKey: (CGKeyCode, Bool, pid_t) -> Bool

    static var live: Self {
        Self(runningApplication: { NSRunningApplication(processIdentifier: $0) },
             frontmostPID: { NSWorkspace.shared.frontmostApplication?.processIdentifier },
             isTerminated: { $0.isTerminated }, launchDate: { $0.launchDate },
             setMessagingTimeout: { element, timeout in
            AXUIElementSetMessagingTimeout(element, timeout)
        }, copyAttribute: { element, name in
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
            return (value, error)
        }, copyActionNames: { element in
            var actions: CFArray?
            let error = AXUIElementCopyActionNames(element, &actions)
            return (actions, error)
        }, setFocused: { element in
            AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }, setMain: { window in
            AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        }, postKey: { key, down, pid in
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { return false }
            // Modifiers the user holds for another app must not turn this into a shortcut.
            event.flags = []
            event.postToPid(pid)
            return true
        })
    }
}
