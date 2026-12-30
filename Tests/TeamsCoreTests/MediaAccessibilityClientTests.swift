import AppKit
import ApplicationServices
import XCTest
@testable import TeamsCore

final class MediaAccessibilityClientTests: XCTestCase {
    func testPressEligibilityRequiresEnabledAttributeBeforeReadingActions() {
        for value: CFTypeRef? in [nil, kCFBooleanFalse, "true" as CFString] {
            let stub = MediaNativeReadStub()
            stub.attribute = (value, .success)
            XCTAssertFalse(stub.client.canPress(stub.element))
            XCTAssertEqual(stub.events, ["timeout", kAXEnabledAttribute])
        }
    }

    func testFailedEnabledReadCannotAuthorizePressEvenWhenItReturnsTrue() {
        let stub = MediaNativeReadStub()
        stub.attribute = (kCFBooleanTrue, .cannotComplete)
        XCTAssertFalse(stub.client.canPress(stub.element))
        XCTAssertEqual(stub.events, ["timeout", kAXEnabledAttribute])
    }

    func testPressEligibilityRejectsMissingMalformedOrUnsupportedActions() {
        for actions: CFArray? in [nil, [] as CFArray, ["AXShowMenu"] as CFArray, [1] as CFArray] {
            let stub = MediaNativeReadStub()
            stub.actions = (actions, .success)
            XCTAssertFalse(stub.client.canPress(stub.element))
            XCTAssertEqual(stub.events, ["timeout", kAXEnabledAttribute, "actions"])
        }
    }

    func testFailedActionReadCannotAuthorizePressEvenWhenPressIsListed() {
        let stub = MediaNativeReadStub()
        stub.actions = ([kAXPressAction] as CFArray, .cannotComplete)
        XCTAssertFalse(stub.client.canPress(stub.element))
    }

    func testEnabledControlWithPressActionIsEligible() {
        let stub = MediaNativeReadStub()
        stub.actions = (["AXShowMenu", kAXPressAction] as CFArray, .success)
        XCTAssertTrue(stub.client.canPress(stub.element))
        XCTAssertEqual(stub.events, ["timeout", kAXEnabledAttribute, "actions"])
    }

    func testAttributeReadSetsTimeoutAndPreservesSuccessfulValue() throws {
        let stub = MediaNativeReadStub()
        let expected = "Mute mic" as CFString
        stub.attribute = (expected, .success)
        let actual = try XCTUnwrap(stub.client.value(stub.element, kAXDescriptionAttribute))
        XCTAssertTrue(CFEqual(actual, expected))
        XCTAssertEqual(stub.events, ["timeout", kAXDescriptionAttribute])
    }

    func testMissingOrFailedAttributeReadReturnsNoValue() {
        for result: (CFTypeRef?, AXError) in [(nil, .success), ("stale" as CFString, .noValue),
                                            (nil, .attributeUnsupported)] {
            let stub = MediaNativeReadStub()
            stub.attribute = result
            XCTAssertNil(stub.client.value(stub.element, kAXDescriptionAttribute))
            XCTAssertEqual(stub.events, ["timeout", kAXDescriptionAttribute])
        }
    }

    func testGenerationRequiresLaunchDateAndPreservesApplicationIdentity() {
        let stub = MediaNativeReadStub()
        let expected = MediaProcessGeneration(pid: stub.application.processIdentifier, launched: stub.expectedLaunch)
        XCTAssertEqual(stub.client.generation(of: stub.application), expected)
        stub.launched = nil
        XCTAssertNil(stub.client.generation(of: stub.application))
        XCTAssertEqual(stub.events, ["launch", "launch"])
    }

    func testMissingProcessStopsBeforeReadingItsProperties() {
        let stub = MediaNativeReadStub()
        stub.exists = false
        XCTAssertFalse(stub.client.processMatches(pid: 123, launched: stub.expectedLaunch))
        XCTAssertEqual(stub.events, ["lookup"])
    }

    func testTerminatedProcessCannotMatchAndDoesNotReadLaunchDate() {
        let stub = MediaNativeReadStub()
        stub.terminated = true
        XCTAssertFalse(stub.client.processMatches(pid: 123, launched: stub.expectedLaunch))
        XCTAssertEqual(stub.events, ["lookup", "terminated"])
    }

    func testReusedOrUnknownProcessGenerationCannotMatch() {
        for launched: Date? in [nil, Date(timeIntervalSince1970: 200)] {
            let stub = MediaNativeReadStub()
            stub.launched = launched
            XCTAssertFalse(stub.client.processMatches(pid: 123, launched: stub.expectedLaunch))
            XCTAssertEqual(stub.events, ["lookup", "terminated", "launch"])
        }
    }

    func testMatchingLiveProcessIsAcceptedAndEachCheckLooksUpProcessAgain() {
        let stub = MediaNativeReadStub()
        let client = stub.client
        XCTAssertTrue(client.processMatches(pid: 123, launched: stub.expectedLaunch))
        stub.launched = stub.expectedLaunch.addingTimeInterval(1)
        XCTAssertFalse(client.processMatches(pid: 123, launched: stub.expectedLaunch))
        XCTAssertEqual(stub.events, ["lookup", "terminated", "launch", "lookup", "terminated", "launch"])
    }

    func testFocusSetsTimeoutAndPassesTheResultOn() {
        for error in [AXError.success, .cannotComplete] {
            let stub = MediaNativeReadStub()
            stub.focusError = error
            XCTAssertEqual(stub.client.focus(stub.element), error)
            XCTAssertEqual(stub.events, ["timeout", "focus"])
        }
    }

    func testKeyboardFocusNeedsTeamsInFront() {
        let element = AXUIElementCreateApplication(77)
        for (frontmost, role, expected) in [
            (456, "AXTextArea", .textBox), (456, "AXTextField", .textBox), (456, "AXComboBox", .textBox),
            (456, "AXButton", .otherElement), (123, "AXTextArea", .otherApp), (nil, "AXTextArea", .otherApp)
        ] as [(pid_t?, String, TeamsKeyboardFocus)] {
            let stub = MediaNativeReadStub()
            stub.frontmost = frontmost
            stub.otherAttributes = [kAXFocusedUIElementAttribute: (element, .success), kAXRoleAttribute: (role as CFString, .success)]
            XCTAssertEqual(stub.client.keyboardFocus(in: 456), expected, role)
        }
    }

    func testMissingFocusedElementOrRoleIsUnreadable() {
        let element = AXUIElementCreateApplication(77)
        let unreadable: [[String: (CFTypeRef?, AXError)]] = [
            [kAXFocusedUIElementAttribute: (nil, .noValue)],
            [kAXFocusedUIElementAttribute: ("text" as CFString, .success)],
            [kAXFocusedUIElementAttribute: (element, .success), kAXRoleAttribute: (nil, .cannotComplete)]
        ]
        for attributes in unreadable {
            let stub = MediaNativeReadStub()
            stub.frontmost = 456
            stub.otherAttributes = attributes
            XCTAssertEqual(stub.client.keyboardFocus(in: 456), .unreadable)
        }
    }

    func testAnotherWindowIsTakenFromTheFocusedOrElseTheMainWindow() {
        let call = AXUIElementCreateApplication(20), other = AXUIElementCreateApplication(21)
        let none: (CFTypeRef?, AXError) = (nil, .noValue)
        for (focused, main, inFront, expected) in [
            ((call, .success), (other, .success), true, false), ((other, .success), (call, .success), true, true),
            (none, (call, .success), false, false), (none, (other, .success), false, true),
            // Without evidence, nothing is focused under the user's typing.
            (none, none, true, true), (none, none, false, false)
        ] as [((CFTypeRef?, AXError), (CFTypeRef?, AXError), Bool, Bool)] {
            let stub = MediaNativeReadStub()
            stub.frontmost = inFront ? 456 : 123
            stub.otherAttributes = [kAXFocusedWindowAttribute: focused, kAXMainWindowAttribute: main]
            XCTAssertEqual(stub.client.usesAnotherWindow(than: call, in: 456), expected)
        }
    }

    func testMakeMainSetsTimeoutAndPassesTheResultOn() {
        for error in [AXError.success, .cannotComplete] {
            let stub = MediaNativeReadStub()
            stub.focusError = error
            XCTAssertEqual(stub.client.makeMain(stub.element), error)
            XCTAssertEqual(stub.events, ["timeout", "main"])
        }
    }

    func testActiveWindowIsTheFocusedOrElseTheMainWindow() {
        let focused = AXUIElementCreateApplication(20), main = AXUIElementCreateApplication(21)
        let none: (CFTypeRef?, AXError) = (nil, .noValue)
        for (first, second, expected) in [((focused, .success), (main, .success), focused), (none, (main, .success), main),
                                          (none, none, nil)]
            as [((CFTypeRef?, AXError), (CFTypeRef?, AXError), AXUIElement?)] {
            let stub = MediaNativeReadStub()
            stub.otherAttributes = [kAXFocusedWindowAttribute: first, kAXMainWindowAttribute: second]
            XCTAssertEqual(stub.client.activeWindow(in: 456), expected)
        }
    }

    func testEscapeIsOneKeyPressForTheGivenProcess() {
        let stub = MediaNativeReadStub()
        XCTAssertTrue(stub.client.postEscape(to: 456))
        XCTAssertEqual(stub.events, ["key 53 down 456", "key 53 up 456"])
    }

    func testFailedKeyDownPostsNoKeyUp() {
        let stub = MediaNativeReadStub()
        stub.canPostKeys = false
        XCTAssertFalse(stub.client.postEscape(to: 456))
        XCTAssertEqual(stub.events, ["key 53 down 456"])
    }
}

/// NSRunningApplication.current is only an identity token; all process properties and AX reads are scripted.
private final class MediaNativeReadStub {
    let element = AXUIElementCreateApplication(10)
    let application = NSRunningApplication.current
    let expectedLaunch = Date(timeIntervalSince1970: 100)
    var exists = true
    var terminated = false
    var launched: Date? = Date(timeIntervalSince1970: 100)
    var attribute: (CFTypeRef?, AXError) = (kCFBooleanTrue, .success)
    var actions: (CFArray?, AXError) = ([kAXPressAction] as CFArray, .success)
    var focusError = AXError.success
    var canPostKeys = true
    var frontmost: pid_t?
    /// Answers for elements other than `element`, by attribute.
    var otherAttributes: [String: (CFTypeRef?, AXError)] = [:]
    private(set) var events: [String] = []

    var client: SystemMediaAccessibilityClient {
        SystemMediaAccessibilityClient(environment: MediaAccessibilityEnvironment(runningApplication: { pid in
            XCTAssertEqual(pid, 123)
            self.events.append("lookup")
            return self.exists ? self.application : nil
        }, frontmostPID: { self.frontmost }, isTerminated: { application in
            XCTAssertTrue(application === self.application)
            self.events.append("terminated")
            return self.terminated
        }, launchDate: { application in
            XCTAssertTrue(application === self.application)
            self.events.append("launch")
            return self.launched
        }, setMessagingTimeout: { element, timeout in
            XCTAssertTrue(CFEqual(element, self.element) || !self.otherAttributes.isEmpty)
            XCTAssertEqual(timeout, 0.25)
            self.events.append("timeout")
        }, copyAttribute: { element, name in
            self.events.append(name)
            if let other = self.otherAttributes[name] { return other }
            XCTAssertTrue(CFEqual(element, self.element))
            return self.attribute
        }, copyActionNames: { element in
            XCTAssertTrue(CFEqual(element, self.element))
            self.events.append("actions")
            return self.actions
        }, setFocused: { element in
            XCTAssertTrue(CFEqual(element, self.element))
            self.events.append("focus")
            return self.focusError
        }, setMain: { element in
            XCTAssertTrue(CFEqual(element, self.element))
            self.events.append("main")
            return self.focusError
        }, postKey: { key, down, pid in
            self.events.append("key \(key) \(down ? "down" : "up") \(pid)")
            return self.canPostKeys
        }))
    }
}
