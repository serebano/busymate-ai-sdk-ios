import XCTest
@testable import BusymateUnread

/// push-state 1.0.0: what the chat is told about push, and the question it asks.
final class BusymatePushTests: XCTestCase {
    func testOnNeedsPermissionAndAToken() {
        XCTAssertTrue(BusymatePushState(granted: true, registered: true).on)
        XCTAssertFalse(BusymatePushState(granted: true, registered: false).on)
        XCTAssertFalse(BusymatePushState(granted: false, registered: true).on)
        XCTAssertFalse(BusymatePushState.off.on)
    }
    func testAuthorizationStatusMapping() {
        // notDetermined, denied, authorized, provisional, ephemeral
        XCTAssertEqual((0...4).map { BusymatePushState.isGranted(authorizationStatusRaw: $0) }, [false, false, true, true, true])
        XCTAssertFalse(BusymatePushState.isGranted(authorizationStatusRaw: 99))
    }
    func testTheChatsQuestionIsRecognised() {
        XCTAssertEqual(BusymateChatMessage.parse(["type": "support.chat.v1.push_request"] as [String: Any]), .pushRequest)
        XCTAssertEqual(BusymateChatMessage.parse(#"{"type":"support.chat.v1.push_request"}"#), .pushRequest)
        XCTAssertNil(BusymateChatMessage.parse(["type": "support.chat.v1.push", "on": true] as [String: Any]), "the answer goes app to page only")
        XCTAssertNil(BusymateChatMessage.parse(["type": "support.chat.v2.push_request"] as [String: Any]))
    }
    func testTheAnswerScriptCarriesOnlyBooleans() {
        let on = BusymatePushWire.script(for: BusymatePushState(granted: true, registered: true))
        XCTAssertEqual(on, "window.postMessage({type:\"support.chat.v1.push\",v:1,granted:true,registered:true,on:true},location.origin);")
        let half = BusymatePushWire.script(for: BusymatePushState(granted: true, registered: false))
        XCTAssertTrue(half.contains("granted:true,registered:false,on:false"))
        XCTAssertTrue(BusymatePushWire.script(for: .off).contains("granted:false,registered:false,on:false"))
    }
}
