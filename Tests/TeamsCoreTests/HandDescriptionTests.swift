import Accessibility
import XCTest
@testable import TeamsCore

final class HandDescriptionTests: XCTestCase {
    func testRecognizedDescriptionsSupplyState() {
        let cases: [(ControlSnapshot, HandState)] = [
            (bar("Raise your hand. Has context menu"), .lowered),
            (bar("Lower your hand. Has context menu"), .raised),
            (react("React or raise your hand. Your hand is not raised. Has context menu"), .lowered),
            (react("React or lower your hand. Your hand is raised. Has context menu"), .raised),
            (bar("  RAISE  your hand "), .lowered)
        ]
        for (control, expected) in cases {
            XCTAssertEqual(HandDescription.state(of: control), expected, control.customContent ?? "")
        }
    }

    func testUnrecognizedDescriptionsSupplyNoState() {
        for text in ["Hand heben", "", "Your hand is raised by Example", "Raise your hand now", nil] {
            XCTAssertNil(HandDescription.state(of: bar(text)), text ?? "nil")
            XCTAssertNil(HandDescription.state(of: react(text)), text ?? "nil")
        }
        XCTAssertNil(HandDescription.state(of: react("Your hand is raised. Your hand is not raised")))
        XCTAssertNil(HandDescription.state(of: bar("Has context menu. Raise your hand")))
    }

    func testStateRequiresTheExactControl() {
        let text = "Lower your hand. Your hand is raised"
        for control in [ControlSnapshot(role: "AXButton", identifier: "participant-raisehands-button", label: "Raise", customContent: text),
                        ControlSnapshot(role: "AXStaticText", identifier: "raisehands-button", label: "Raise", customContent: text),
                        ControlSnapshot(role: "AXButton", identifier: "reaction-menu-button", label: "React", customContent: text)] {
            XCTAssertNil(HandDescription.state(of: control))
            XCTAssertFalse(HandDescription.offersHand(control))
        }
    }

    func testReactButtonOffersHandUnlessItsDescriptionOmitsIt() {
        XCTAssertNil(HandDescription.state(of: react("Send a reaction. Has context menu")))
        XCTAssertFalse(HandDescription.offersHand(react("Send a reaction. Has context menu")))
        XCTAssertTrue(HandDescription.offersHand(react("React or raise your hand. Your hand is not raised. Has context menu")))
        XCTAssertTrue(HandDescription.offersHand(react(nil)))
        XCTAssertFalse(HandDescription.offersHand(bar("Raise your hand")))
    }

    func testTextDecodesTheArchivedDescription() throws {
        let content = [AXCustomContent(label: "other", value: "Other text"),
                       AXCustomContent(label: "description", value: "Raise your hand. Has context menu")]
        let data = try NSKeyedArchiver.archivedData(withRootObject: content, requiringSecureCoding: true)
        XCTAssertEqual(HandDescription.text(from: data), "Raise your hand. Has context menu")
        XCTAssertEqual(HandDescription.text(from: data as CFData), "Raise your hand. Has context menu")
    }

    func testTextRejectsAnythingElse() throws {
        let unlabelled = try NSKeyedArchiver.archivedData(
            withRootObject: [AXCustomContent(label: "other", value: "Raise your hand")], requiringSecureCoding: true)
        let values: [Any?] = [nil, "Raise your hand", Data("garbage".utf8), Data(), unlabelled]
        for value in values {
            XCTAssertNil(HandDescription.text(from: value))
        }
    }

    private func bar(_ text: String?) -> ControlSnapshot {
        ControlSnapshot(role: "AXButton", identifier: "raisehands-button", label: "Raise", customContent: text)
    }

    private func react(_ text: String?) -> ControlSnapshot {
        ControlSnapshot(role: "AXPopUpButton", identifier: "reaction-menu-button", label: "React", customContent: text)
    }
}
