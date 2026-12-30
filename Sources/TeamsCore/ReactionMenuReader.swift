import ApplicationServices
import Foundation

enum ReactionMenuRead {
    /// Known buttons inside the open menu, by identifier.
    case open([String: [AXUIElement]])
    /// An open menu hides the call controls, so their return confirms that Teams finished closing it.
    case closed(callControls: Bool)
    /// The read was incomplete: neither open nor closed is confirmed.
    case unavailable
}

/// Looks for Teams' React menu inside one pinned window. Never presses, focuses or sends anything.
struct ReactionMenuReader {
    static let identifiers = ["like-button", "heart-button", "applause-button", "laugh-button", "surprised-button",
                              "raisehands-button"]
    private static let maxNodes = 12_000
    private static let maxDepth = 80

    let environment: AccessibilityReaderEnvironment

    func read(window: AXUIElement, timeout: TimeInterval) -> ReactionMenuRead {
        let deadline = environment.uptime() + timeout
        var buttons: [String: [AXUIElement]] = [:]
        var callControls = false
        var scheduled: Set<AXUIElement> = [window]
        var queue: [(element: AXUIElement, depth: Int, inDialog: Bool)] = [(window, 0, false)]
        var cursor = 0
        while cursor < queue.count {
            guard environment.uptime() < deadline else { return .unavailable }
            let (node, depth, parentInDialog) = queue[cursor]
            cursor += 1
            environment.setMessagingTimeout(node, 0.25)
            let fields = environment.attributes(node, [kAXRoleAttribute, kAXChildrenAttribute, kAXSubroleAttribute])
            guard !fields.failed, let role = fields.values[0] as? String, !role.isEmpty else { return .unavailable }
            // The same buttons can sit in the bar. Only those inside the menu's dialog mean it is open.
            let inDialog = parentInDialog || fields.values[2] as? String == "AXApplicationDialog"
            if role == "AXButton" || role == "AXPopUpButton" {
                let identity = environment.attributes(node, ["AXDOMIdentifier", kAXIdentifierAttribute])
                guard !identity.failed else { return .unavailable }
                let identifiers = identity.values.compactMap { $0 as? String }
                if identifiers.contains(where: { HangupControl.matches(role: role, identifier: $0) }) { callControls = true }
                if inDialog, role == "AXButton", let identifier = identifiers.first(where: Self.identifiers.contains) {
                    buttons[identifier, default: []].append(node)
                }
            }
            let children = fields.values[1] as? [AXUIElement] ?? []
            guard children.isEmpty || depth < Self.maxDepth else { return .unavailable }
            for child in children where scheduled.insert(child).inserted {
                guard scheduled.count <= Self.maxNodes else { return .unavailable }
                queue.append((child, depth + 1, inDialog))
            }
        }
        // Reads are synchronous and can return after the deadline.
        guard environment.uptime() < deadline else { return .unavailable }
        return buttons.isEmpty ? .closed(callControls: callControls) : .open(buttons)
    }
}
