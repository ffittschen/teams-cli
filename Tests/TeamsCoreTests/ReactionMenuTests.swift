import AppKit
import ApplicationServices
import XCTest
@testable import TeamsCore

final class ReactionMenuTests: XCTestCase {
    func testOpensPressesOnceAndCloses() throws {
        let client = MenuClient()
        try press(client)
        XCTAssertEqual(client.menu.openerPresses.count, 1)
        XCTAssertEqual(client.menu.pressed, [client.menu.button("heart-button")])
        XCTAssertEqual(client.menu.focused, [client.menu.button("like-button")])
        XCTAssertEqual(client.menu.escapes, [123])
        XCTAssertFalse(client.menu.isOpen)
    }

    func testSettlesBeforeAndAfterThePress() throws {
        let client = MenuClient()
        var openedAt: TimeInterval?, pressedAt: TimeInterval?
        client.menu.onOpen = { openedAt = client.uptime }
        client.menu.onButtonPress = { _ in pressedAt = client.uptime }
        client.onEscape = { XCTAssertGreaterThanOrEqual(client.uptime - pressedAt!, 0.299) }
        try press(client)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(pressedAt) - XCTUnwrap(openedAt), 0.299)
        XCTAssertEqual(client.menu.escapes.count, 1)
    }

    func testOpensOnSecondPress() throws {
        let client = MenuClient()
        client.menu.opensOnPress = 2
        try press(client)
        XCTAssertEqual(client.menu.openerPresses.count, 2)
        XCTAssertGreaterThanOrEqual(client.menu.openerPresses[1] - client.menu.openerPresses[0], 1.199)
        XCTAssertEqual(client.menu.pressed.count, 1)
        XCTAssertEqual(client.menu.escapes.count, 1)
    }

    func testFailedOpenerPressCountsAsAttemptButTheReadDecides() throws {
        let client = MenuClient()
        client.openerError = .cannotComplete
        try press(client)
        XCTAssertEqual(client.menu.openerPresses.count, 1)
        XCTAssertEqual(client.menu.pressed.count, 1)
    }

    func testTypingIsRefusedBeforeEachReactPress() {
        for presses in 0...1 {
            let client = MenuClient()
            client.menu.opensOnPress = nil
            client.keyboardFocus = { $0.menu.openerPresses.count == presses ? .textBox : .otherElement }
            assertRejected("typing_in_teams") { try press(client) }
            XCTAssertEqual(client.menu.openerPresses.count, presses)
            XCTAssertTrue(client.menu.pressed.isEmpty)
        }
    }

    func testTypingNeedsATextBoxUnlessAPressTookItsFocus() throws {
        // Focus before the first React press, focus after it, text box in the call window, expected React presses.
        let cases: [(TeamsKeyboardFocus, TeamsKeyboardFocus, Bool, Int)] = [
            (.otherElement, .otherElement, false, 3), (.unreadable, .unreadable, false, 3), (.unreadable, .unreadable, true, 0),
            (.otherElement, .otherElement, true, 1), (.otherApp, .otherApp, true, 3), (.otherApp, .otherElement, true, 1),
            (.otherApp, .otherElement, false, 3)
        ]
        for (before, after, textBoxFocused, presses) in cases {
            let client = MenuClient()
            client.menu.opensOnPress = nil
            client.keyboardFocus = { $0.menu.openerPresses.isEmpty ? before : after }
            client.givesFocusBack = textBoxFocused && presses > 0
            assertRejected(presses == 3 ? "reaction_menu_unavailable" : "typing_in_teams") {
                try press(client, textBoxes: [TextBoxHandle(element: element(80), identifier: "", isFocused: textBoxFocused)])
            }
            XCTAssertEqual(client.menu.openerPresses.count, presses, "\(before) \(after) \(textBoxFocused)")
        }
    }

    func testSwitchesToTheCallWindowForTheEscapeAndBack() throws {
        let client = MenuClient()
        client.active = element(20)
        client.menu.onOpen = { XCTAssertTrue(client.madeMain.isEmpty) }
        try press(client)
        XCTAssertFalse(client.menu.isOpen)
        XCTAssertEqual(client.madeMain, [element(10), element(20)])
        XCTAssertEqual(client.menu.escapes.count, 1)
        XCTAssertEqual(client.misdirectedEscapes, 0)
    }

    func testNoSwitchWhenTheCallWindowWasUsedLast() throws {
        let client = MenuClient()
        try press(client)
        XCTAssertTrue(client.madeMain.isEmpty)
    }

    func testSwitchesBackWhenTheMenuStaysOpen() {
        let client = MenuClient()
        client.active = element(20)
        client.menu.closesOnEscape = nil
        assertCleanupFailed(attempted: true) { try press(client) }
        XCTAssertEqual(client.madeMain, [element(10), element(20)])
        XCTAssertEqual(client.menu.escapes.count, 3)
    }

    func testFailedSwitchSendsNoEscape() {
        let client = MenuClient()
        client.active = element(20)
        client.canSwitch = false
        assertCleanupFailed(attempted: true) { try press(client) }
        XCTAssertTrue(client.menu.escapes.isEmpty)
        XCTAssertEqual(client.misdirectedEscapes, 0)
        XCTAssertEqual(client.active, element(20))
    }

    func testDoesNotSwitchBackOverAThirdWindow() throws {
        let client = MenuClient()
        client.active = element(20)
        client.menu.onEscape = { [unowned client] in client.active = AXUIElementCreateApplication(30) }
        try press(client)
        XCTAssertEqual(client.madeMain, [element(10)])
        XCTAssertEqual(client.active, element(30))
    }

    func testAnotherActiveTeamsWindowInFrontIsRefusedBeforeEachReactPress() {
        for focus in [TeamsKeyboardFocus.otherElement, .unreadable] {
            for presses in 0...1 {
                let client = MenuClient()
                client.menu.opensOnPress = nil
                client.active = element(20)
                client.keyboardFocus = { $0.menu.openerPresses.count == presses ? focus : .otherApp }
                assertRejected("another_teams_window_active") { try press(client) }
                XCTAssertEqual(client.menu.openerPresses.count, presses)
                XCTAssertTrue(client.madeMain.isEmpty)
            }
        }
    }

    func testTypingInAnotherTeamsWindowIsReportedAsTyping() {
        let client = MenuClient()
        client.active = element(20)
        client.keyboardFocus = { _ in .textBox }
        assertRejected("typing_in_teams") { try press(client) }
    }

    func testUserWhoMovedToAnotherTeamsWindowKeepsItWhileTheMenuIsOpen() {
        let client = MenuClient()
        client.menu.onButtonPress = { [unowned client] _ in
            client.active = AXUIElementCreateApplication(20)
            client.keyboardFocus = { _ in .textBox }
        }
        assertCleanupFailed(attempted: true) { try press(client) }
        XCTAssertTrue(client.madeMain.isEmpty)
        XCTAssertTrue(client.menu.escapes.isEmpty)
        XCTAssertEqual(client.misdirectedEscapes, 0)
    }

    func testMenuThatNeverOpensIsRejected() {
        let client = MenuClient()
        client.menu.opensOnPress = nil
        assertRejected("reaction_menu_unavailable") { try press(client) }
        XCTAssertEqual(client.menu.openerPresses.count, 3)
        XCTAssertTrue(client.menu.pressed.isEmpty)
        XCTAssertTrue(client.menu.escapes.isEmpty)
    }

    func testMenuThatOpensAfterTheLastWaitIsStillClosed() throws {
        let client = MenuClient()
        client.readDuration = 0.1
        client.menu.opensOnPress = 3
        client.menu.openDelay = 1.15
        try press(client, deadline: 100)
        XCTAssertEqual(client.menu.openerPresses.count, 3)
        XCTAssertEqual(client.menu.pressed.count, 1)
        XCTAssertEqual(client.menu.escapes.count, 1)
        XCTAssertFalse(client.menu.isOpen)
    }

    func testSlowOpeningAfterTheLastPressIsStillUsedAndClosed() throws {
        let client = MenuClient()
        client.menu.opensOnPress = 3
        client.menu.openDelay = 1.8
        try press(client)
        XCTAssertEqual(client.menu.pressed.count, 1)
        XCTAssertEqual(client.menu.escapes.count, 1)
        XCTAssertFalse(client.menu.isOpen)
    }

    func testDelayedEarlierPressesCannotLeaveTheMenuOpen() throws {
        for delay in [1.25, 1.5, 2, 2.3, 2.5] {
            let client = MenuClient()
            client.menu.toggleDelay = delay
            XCTAssertNoThrow(try press(client, deadline: 100), "\(delay)")
            client.uptime += 10
            XCTAssertFalse(client.menu.isOpen, "\(delay)")
            XCTAssertEqual(client.menu.pressed.count, 1, "\(delay)")
            XCTAssertLessThanOrEqual(client.menu.escapes.count, 3, "\(delay)")
        }
    }

    func testMenuThatOpensAfterTheDeadlineIsClosedWithoutPressing() {
        let client = MenuClient()
        client.menu.openDelay = 1.5
        assertRejected("preflight_failed") { try press(client, deadline: 1.1) }
        XCTAssertEqual(client.menu.openerPresses.count, 1)
        XCTAssertTrue(client.menu.pressed.isEmpty)
        XCTAssertEqual(client.menu.escapes.count, 1)
        XCTAssertFalse(client.menu.isOpen)
    }

    func testSinglePressNeedsNoExtraWatching() throws {
        let client = MenuClient()
        try press(client)
        XCTAssertLessThan(client.uptime, 1)
    }

    /// The Stream Deck plugin kills a command after 20 s, which would skip every cleanup.
    func testStalledTeamsCannotHoldTheCommandPastItsLimit() {
        for stallAfterPress in [false, true] {
            let client = MenuClient()
            client.uptime = 7.5
            client.menu.closesOnEscape = nil
            client.menu.override = { menu in
                guard stallAfterPress ? !menu.pressed.isEmpty : !menu.openerPresses.isEmpty else { return nil }
                client.readDuration = 5
                return stallAfterPress ? .open(menu.buttons) : .unavailable
            }
            assertCleanupFailed(attempted: stallAfterPress) { try press(client) }
            XCTAssertLessThanOrEqual(client.uptime, 14.5)
        }
    }

    func testMenuThatClosesWhileSettlingIsOpenedAgain() throws {
        let client = MenuClient()
        var reads = 0
        client.menu.override = { menu in
            guard menu.openerPresses.count == 1, menu.isOpen else { return nil }
            reads += 1
            return reads == 1 ? nil : .closed(callControls: true)
        }
        try press(client)
        XCTAssertEqual(client.menu.openerPresses.count, 2)
        XCTAssertEqual(client.menu.pressed.count, 1)
    }

    func testMissingButtonIsRejectedAfterCleanup() {
        for duplicate in [false, true] {
            let client = MenuClient()
            client.menu.buttons["heart-button"] = duplicate ? [element(60), element(61)] : nil
            assertRejected("reaction_unavailable") { try press(client) }
            XCTAssertTrue(client.menu.pressed.isEmpty)
            XCTAssertEqual(client.menu.escapes.count, 1)
        }
    }

    func testDisabledButtonIsRejectedAfterCleanup() {
        let client = MenuClient()
        client.ready = false
        assertRejected("control_unavailable") { try press(client) }
        XCTAssertTrue(client.menu.pressed.isEmpty)
        XCTAssertEqual(client.menu.escapes.count, 1)
    }

    func testValidationReasonIsRejectedAfterCleanup() {
        let client = MenuClient()
        assertRejected("hand_state_changed") {
            try press(client, validate: {
                XCTAssertEqual($0, client.menu.button("heart-button"))
                return "hand_state_changed"
            })
        }
        XCTAssertTrue(client.menu.pressed.isEmpty)
        XCTAssertEqual(client.menu.escapes.count, 1)
    }

    func testFocusChangeBeforePressIsRejectedAfterCleanup() {
        for (focus, reason) in [(false, "focus_changed"), (nil, "focus_unavailable")] as [(Bool?, String)] {
            let client = MenuClient()
            client.focus = focus
            assertRejected(reason) { try press(client) }
            XCTAssertTrue(client.menu.pressed.isEmpty)
            XCTAssertEqual(client.menu.escapes.count, 1)
        }
    }

    func testPressErrorStillClosesMenu() {
        let client = MenuClient()
        client.pressError = .cannotComplete
        XCTAssertThrowsError(try press(client)) {
            XCTAssertEqual(($0 as? MenuPressFailed)?.code, AXError.cannotComplete.rawValue)
        }
        XCTAssertEqual(client.menu.pressed.count, 1)
        XCTAssertEqual(client.menu.escapes.count, 1)
        XCTAssertFalse(client.menu.isOpen)
    }

    func testEscapeIsRetriedWhileMenuStaysOpen() throws {
        let client = MenuClient()
        client.menu.closesOnEscape = 3
        try press(client)
        XCTAssertEqual(client.menu.escapes, [123, 123, 123])
        XCTAssertEqual(client.menu.pressed.count, 1)
    }

    func testMenuThatStaysOpenReportsCleanupFailure() {
        for attempted in [true, false] {
            let client = MenuClient()
            client.menu.closesOnEscape = nil
            if !attempted { client.menu.buttons["heart-button"] = nil }
            assertCleanupFailed(attempted: attempted) { try press(client) }
            XCTAssertEqual(client.menu.escapes.count, 3)
        }
    }

    func testMenuClosedByTeamsNeedsNoEscape() throws {
        let client = MenuClient()
        client.menu.closesOnButtonPress = true
        try press(client)
        XCTAssertEqual(client.menu.pressed.count, 1)
        XCTAssertTrue(client.menu.escapes.isEmpty)
        XCTAssertTrue(client.menu.focused.isEmpty)
    }

    func testUnconfirmedMenuNeverGetsEscape() {
        let client = MenuClient()
        client.menu.override = { $0.pressed.isEmpty ? nil : .unavailable }
        assertCleanupFailed(attempted: true) { try press(client) }
        XCTAssertTrue(client.menu.escapes.isEmpty)
    }

    func testMenuThatCannotBeReadAfterOpeningIsReported() {
        let client = MenuClient()
        client.menu.override = { $0.openerPresses.isEmpty ? nil : .unavailable }
        assertCleanupFailed(attempted: false) { try press(client) }
        XCTAssertTrue(client.menu.pressed.isEmpty)
        XCTAssertTrue(client.menu.escapes.isEmpty)
    }

    func testReplacedProcessNeverGetsEscape() {
        let client = MenuClient()
        client.menu.onButtonPress = { _ in client.sameProcess = false }
        assertCleanupFailed(attempted: true) { try press(client) }
        XCTAssertTrue(client.menu.escapes.isEmpty)
        XCTAssertTrue(client.menu.focused.isEmpty)
    }

    func testProcessReplacedJustBeforeThePressIsNotPressed() {
        let client = MenuClient()
        assertCleanupFailed(attempted: false) {
            try press(client, validate: { _ in
                client.sameProcess = false
                return nil
            })
        }
        XCTAssertTrue(client.menu.pressed.isEmpty)
        XCTAssertTrue(client.menu.escapes.isEmpty)
    }

    func testReplacedProcessBeforeOpeningIsRejected() {
        let client = MenuClient()
        client.sameProcess = false
        assertRejected("target_changed") { try press(client) }
        XCTAssertTrue(client.menu.openerPresses.isEmpty)
    }

    func testFailedFocusNeverPostsEscape() {
        let client = MenuClient()
        client.focusError = .cannotComplete
        assertCleanupFailed(attempted: true) { try press(client) }
        XCTAssertTrue(client.menu.escapes.isEmpty)
    }

    func testEscapeWithoutLikeFocusesFirstMenuButton() throws {
        let client = MenuClient()
        client.menu.buttons["like-button"] = nil
        try press(client)
        XCTAssertEqual(client.menu.focused, [client.menu.button("heart-button")])
        XCTAssertEqual(client.menu.escapes.count, 1)
    }

    func testExpiredDeadlineStillClosesOpenMenu() {
        let client = MenuClient()
        client.menu.onOpen = { client.uptime += 20 }
        assertRejected("preflight_failed") { try press(client) }
        XCTAssertTrue(client.menu.pressed.isEmpty)
        XCTAssertEqual(client.menu.escapes.count, 1)
        XCTAssertFalse(client.menu.isOpen)
    }

    func testExpiredDeadlineBeforeOpeningPressesNothing() {
        let client = MenuClient()
        assertRejected("preflight_failed") { try press(client, deadline: 0) }
        XCTAssertTrue(client.menu.openerPresses.isEmpty)
    }

    func testWaitsForCallControlsAfterClosing() throws {
        for controlsReturn in [true, false] {
            let client = MenuClient()
            var closedReads = 0
            client.menu.override = { menu in
                guard !menu.escapes.isEmpty else { return nil }
                closedReads += 1
                return .closed(callControls: controlsReturn && closedReads == 4)
            }
            try press(client)
            if controlsReturn { XCTAssertEqual(closedReads, 4) }
        }
    }

    func testMenuThatReopensWhileWaitingForCallControlsIsReported() {
        let client = MenuClient()
        var closedReads = 0
        client.menu.override = { menu in
            guard !menu.escapes.isEmpty else { return nil }
            closedReads += 1
            return closedReads == 1 ? .closed(callControls: false) : .open(menu.buttons)
        }
        assertCleanupFailed(attempted: true) { try press(client) }
    }

    private func element(_ id: pid_t) -> AXUIElement { AXUIElementCreateApplication(id) }

    private func press(_ client: MenuClient, deadline: TimeInterval = 8, textBoxes: [TextBoxHandle] = [],
                       validate: (AXUIElement) -> String? = { _ in nil }) throws {
        let menu = ReactionMenu(control: .hand, accessibility: client, checkFocus: { client.focus },
                                wait: { client.uptime += $0 }, deadline: deadline)
        let target = ReactionMenuTarget(pid: 123, launched: MenuClient.launched, window: element(10), opener: client.menu.opener,
                                        textBoxes: textBoxes)
        try menu.press("heart-button", missingReason: "reaction_unavailable", in: target, validate: validate)
    }

    private func assertRejected(_ reason: String, file: StaticString = #filePath, line: UInt = #line,
                                _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertEqual(($0 as? MediaPressRejected)?.reason, reason, "\($0)", file: file, line: line)
        }
    }

    private func assertCleanupFailed(attempted: Bool, file: StaticString = #filePath, line: UInt = #line,
                                     _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), file: file, line: line) {
            XCTAssertEqual(($0 as? MenuCleanupFailed)?.attempted, attempted, "\($0)", file: file, line: line)
        }
    }
}

private final class MenuClient: MediaAccessibilityClient {
    static let launched = Date(timeIntervalSince1970: 1)
    let menu = ReactionMenuSimulation()
    var uptime: TimeInterval = 0
    var readDuration: TimeInterval = 0
    var ready = true
    var sameProcess = true
    var focus: Bool? = true
    var openerError = AXError.success
    var pressError = AXError.success
    var focusError = AXError.success
    var onEscape: (() -> Void)?
    /// The Teams window used last: 10 is the call window.
    var active = AXUIElementCreateApplication(10)
    var canSwitch = true
    private(set) var madeMain: [AXUIElement] = []
    private(set) var misdirectedEscapes = 0
    /// A text box had the focus, so the session looks for it once the menu is closed.
    var givesFocusBack = false
    var keyboardFocus: (MenuClient) -> TeamsKeyboardFocus = { _ in .otherApp }

    init() { menu.now = { [unowned self] in uptime } }

    func read(control: MediaControl, timeout: TimeInterval) throws -> TeamsSnapshot {
        XCTAssertTrue(givesFocusBack, "The menu session never scans for calls")
        throw TeamsReadError.notRunning
    }

    func generation(of application: NSRunningApplication) -> MediaProcessGeneration? { nil }
    func processMatches(pid: pid_t, launched: Date) -> Bool { sameProcess && pid == 123 && launched == Self.launched }
    func canPress(_ element: AXUIElement) -> Bool { ready }
    func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? { nil }

    func press(_ element: AXUIElement) -> AXError {
        XCTAssertTrue(menu.press(element))
        return CFEqual(element, menu.opener) ? openerError : pressError
    }

    func reactionMenu(in window: AXUIElement, timeout: TimeInterval) -> ReactionMenuRead {
        XCTAssertEqual(window, AXUIElementCreateApplication(10))
        let result = menu.read()
        uptime += min(readDuration, timeout)
        return result
    }

    func focus(_ element: AXUIElement) -> AXError {
        guard focusError == .success else { return focusError }
        return menu.focus(element)
    }

    func keyboardFocus(in pid: pid_t) -> TeamsKeyboardFocus {
        XCTAssertEqual(pid, 123)
        return keyboardFocus(self)
    }

    func activeWindow(in pid: pid_t) -> AXUIElement? { active }
    func usesAnotherWindow(than window: AXUIElement, in pid: pid_t) -> Bool { !CFEqual(active, window) }

    func makeMain(_ window: AXUIElement) -> AXError {
        madeMain.append(window)
        guard canSwitch else { return .cannotComplete }
        active = window
        return .success
    }

    func postEscape(to pid: pid_t) -> Bool {
        onEscape?()
        guard CFEqual(active, AXUIElementCreateApplication(10)) else {
            misdirectedEscapes += 1
            return true
        }
        return menu.postEscape(to: pid)
    }
}
