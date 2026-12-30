import ApplicationServices
import Foundation
@testable import TeamsCore

/// Scripted React menu. Elements are identity tokens; nothing reaches Teams and no event is posted.
final class ReactionMenuSimulation {
    static let identifiers = ["like-button", "heart-button", "applause-button", "laugh-button", "surprised-button",
                              "raisehands-button"]

    let opener = AXUIElementCreateApplication(16)
    /// Which React press opens the menu; nil never opens it.
    var opensOnPress: Int? = 1
    var openDelay: TimeInterval = 0
    /// Which Escape closes the menu; nil never closes it.
    var closesOnEscape: Int? = 1
    var closesOnButtonPress = false
    var buttons: [String: [AXUIElement]]
    var override: ((ReactionMenuSimulation) -> ReactionMenuRead?)?
    var onButtonPress: ((AXUIElement) -> Void)?
    var onOpen: (() -> Void)?
    var now: () -> TimeInterval = { 0 }
    private(set) var openerPresses: [TimeInterval] = []
    private(set) var pressed: [AXUIElement] = []
    private(set) var focused: [AXUIElement] = []
    private(set) var escapes: [pid_t] = []
    private var opensAt: TimeInterval?
    private var open = false

    init() {
        buttons = Dictionary(uniqueKeysWithValues: Self.identifiers.enumerated().map { index, identifier in
            (identifier, [AXUIElementCreateApplication(pid_t(40 + index))])
        })
    }

    var isOpen: Bool {
        if let opensAt, now() >= opensAt {
            self.opensAt = nil
            open = true
            onOpen?()
        }
        return open
    }

    func button(_ identifier: String) -> AXUIElement { buttons[identifier]![0] }

    /// Returns false for elements outside the menu simulation.
    func press(_ element: AXUIElement) -> Bool {
        if CFEqual(element, opener) {
            openerPresses.append(now())
            if openerPresses.count == opensOnPress { opensAt = now() + openDelay }
            return true
        }
        guard buttons.values.contains(where: { $0.contains(where: { CFEqual($0, element) }) }) else { return false }
        pressed.append(element)
        if closesOnButtonPress { open = false }
        onButtonPress?(element)
        return true
    }

    func read() -> ReactionMenuRead {
        if let result = override?(self) { return result }
        return isOpen ? .open(buttons) : .closed(callControls: true)
    }

    func focus(_ element: AXUIElement) -> AXError {
        focused.append(element)
        return .success
    }

    func postEscape(to pid: pid_t) -> Bool {
        escapes.append(pid)
        if escapes.count == closesOnEscape { open = false }
        return true
    }
}
