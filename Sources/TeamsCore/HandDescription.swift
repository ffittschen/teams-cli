import Accessibility
import Foundation

/// Reads the hand state from the description Teams attaches to its hand and React buttons.
/// The button labels never change, so they cannot supply it.
enum HandDescription {
    static let attribute = "AXCustomContent"
    static let menuIdentifier = "reaction-menu-button"

    static func text(from value: Any?) -> String? {
        guard let data = value as? Data else { return nil }
        let classes: [AnyClass] = [NSArray.self, AXCustomContent.self, NSString.self, NSAttributedString.self]
        let content = try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data)
        return (content as? [Any])?.lazy.compactMap { $0 as? AXCustomContent }
            .first(where: { $0.label == "description" })?.value
    }

    /// Only complete, recognized sentences count. Anything else leaves the state unknown.
    static func state(of control: ControlSnapshot) -> HandState? {
        guard let text = control.customContent else { return nil }
        let sentences = text.lowercased().split(separator: ".").map {
            $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        if isHandButton(control) {
            switch sentences.first {
            case "raise your hand": return .lowered
            case "lower your hand": return .raised
            default: return nil
            }
        }
        guard isReactButton(control) else { return nil }
        switch (sentences.contains("your hand is raised"), sentences.contains("your hand is not raised")) {
        case (true, false): return .raised
        case (false, true): return .lowered
        default: return nil
        }
    }

    static func isHandButton(_ control: ControlSnapshot) -> Bool {
        control.role == "AXButton" && control.identifier == MediaControl.hand.rawValue
    }

    /// The React menu contains the hand unless the button's description leaves it out.
    static func offersHand(_ control: ControlSnapshot) -> Bool {
        guard isReactButton(control) else { return false }
        return control.customContent?.lowercased().contains("hand") ?? true
    }

    private static func isReactButton(_ control: ControlSnapshot) -> Bool {
        control.role == "AXPopUpButton" && control.identifier == menuIdentifier
    }
}
