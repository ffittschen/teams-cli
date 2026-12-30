import ApplicationServices
import XCTest
@testable import TeamsCore

final class ReactionMenuReaderTests: XCTestCase {
    func testButtonsInsideApplicationDialogAreAnOpenMenu() throws {
        let stub = AccessibilityReaderStub()
        let like = stub.button("like-button"), heart = stub.button("heart-button"), hand = stub.button("raisehands-button")
        let window = stub.window([dialog(stub, [stub.node("AXToolbar", children: [like, stub.node(children: [heart]), hand,
                                                                                stub.button("other-button")])])])
        let buttons = try XCTUnwrap(opened(read(stub, window)))
        XCTAssertEqual(buttons, ["like-button": [like], "heart-button": [heart], "raisehands-button": [hand]])
    }

    func testDuplicateMenuButtonsAreAllReported() throws {
        let stub = AccessibilityReaderStub()
        let first = stub.button("like-button"), second = stub.button("like-button")
        let window = stub.window([dialog(stub, [first, second])])
        XCTAssertEqual(try XCTUnwrap(opened(read(stub, window))), ["like-button": [first, second]])
    }

    func testReactionInTheBarIsNotAnOpenMenu() {
        let stub = AccessibilityReaderStub()
        let window = stub.window([stub.button("like-button"), stub.button("raisehands-button"), stub.button("hangup-button")])
        XCTAssertEqual(closedCallControls(read(stub, window)), true)
    }

    func testOtherDialogIsNotAnOpenMenu() {
        let stub = AccessibilityReaderStub()
        let window = stub.window([dialog(stub, [stub.button("invite-button")])])
        XCTAssertEqual(closedCallControls(read(stub, window)), false)
    }

    func testClosedMenuReportsWhetherCallControlsAreVisible() {
        for (role, expected) in [("AXButton", true), ("AXPopUpButton", true), ("AXStaticText", false)] {
            let stub = AccessibilityReaderStub()
            let window = stub.window([stub.node(role, attributes: ["AXDOMIdentifier": "hangup-button"])])
            XCTAssertEqual(closedCallControls(read(stub, window)), expected, role)
        }
    }

    func testFailedOrTimedOutReadIsUnavailable() {
        for failure in ["role", "children", "identifier", "timeout", "missing role"] {
            let stub = AccessibilityReaderStub()
            let button = stub.button("like-button")
            let group = dialog(stub, [button])
            let window = stub.window([group])
            switch failure {
            case "role": stub.values[group]?[kAXRoleAttribute] = readerAXError(.cannotComplete)
            case "children": stub.values[group]?[kAXChildrenAttribute] = readerAXError(.cannotComplete)
            case "identifier": stub.values[button]?["AXDOMIdentifier"] = readerAXError(.cannotComplete)
            case "missing role": stub.values[group]?[kAXRoleAttribute] = ""
            default: stub.onBatchRead = { [unowned stub] _, _ in stub.now += 0.6 }
            }
            guard case .unavailable = read(stub, window) else {
                XCTFail("Expected unavailable: \(failure)")
                continue
            }
        }
    }

    func testOnlyThePinnedWindowIsRead() {
        let stub = AccessibilityReaderStub()
        stub.window([dialog(stub, [stub.button("like-button")])])
        let pinned = stub.window([stub.button("hangup-button")])
        XCTAssertEqual(closedCallControls(read(stub, pinned)), true)
        XCTAssertTrue(stub.singleReads.isEmpty)
    }

    private func dialog(_ stub: AccessibilityReaderStub, _ children: [AXUIElement]) -> AXUIElement {
        stub.node(attributes: [kAXSubroleAttribute: "AXApplicationDialog"], children: children)
    }

    private func read(_ stub: AccessibilityReaderStub, _ window: AXUIElement) -> ReactionMenuRead {
        ReactionMenuReader(environment: stub.environment).read(window: window, timeout: 1)
    }

    private func opened(_ read: ReactionMenuRead) -> [String: [AXUIElement]]? {
        if case .open(let buttons) = read { return buttons }
        return nil
    }

    private func closedCallControls(_ read: ReactionMenuRead) -> Bool? {
        if case .closed(let callControls) = read { return callControls }
        return nil
    }
}
