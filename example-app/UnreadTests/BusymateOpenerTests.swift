import XCTest
@testable import BusymateUnread

/// Openers: the server's answer, the two requests, the caps and the seeded chat address (a mocked server: bytes in, bytes out).
final class BusymateOpenerTests: XCTestCase {
    func testPrivateAnswersNeverEnterReusableCache() {
        XCTAssertFalse(BusymateOpenerRequest.cacheable(data: Data("{\"private\":true}".utf8), cacheControl: nil))
        XCTAssertFalse(BusymateOpenerRequest.cacheable(data: Data("{}".utf8), cacheControl: "private, max-age=300"))
        XCTAssertFalse(BusymateOpenerRequest.cacheable(data: Data("{}".utf8), cacheControl: "public, no-store"))
        XCTAssertFalse(BusymateOpenerRequest.cacheable(data: Data("{}".utf8), cacheControl: "private = \"Set-Cookie\""))
        XCTAssertTrue(BusymateOpenerRequest.cacheable(data: Data("{}".utf8), cacheControl: "public, max-age=300"))
    }

    private let token = "v1.eyJ0IjoiYWNtZSJ9.c2lnbmF0dXJlLXNpZ25hdHVyZQ"
    private func body(_ json: String) -> Data { Data(json.utf8) }
    private let good = #"{"id":"op_1","rev":3,"render":"r9","variant_id":"v2","messages":["Hi! 👋 Picking a plan?","Home starts at €14."],"replies":["Compare plans","Talk to a person"],"trigger":{"kind":"delay","value":6}}"#

    // MARK: answer

    func testAnOpenerIsRead() {
        let opener = BusymateOpenerParser.parse(body(good), screen: "Plans")
        XCTAssertEqual(opener?.id, "op_1")
        XCTAssertEqual(opener?.render, "r9")
        XCTAssertEqual(opener?.variantId, "v2")
        XCTAssertEqual(opener?.messages, ["Hi! 👋 Picking a plan?", "Home starts at €14."])
        XCTAssertEqual(opener?.quickReplies, ["Compare plans", "Talk to a person"])
        XCTAssertEqual(opener?.trigger, BusymateOpener.Trigger(kind: .delay, value: 6))
        XCTAssertEqual(opener?.trigger.delaySeconds, 6)
        XCTAssertEqual(opener?.screen, "Plans")
    }
    func testVariantAndRepliesAndTriggerAreOptional() {
        let opener = BusymateOpenerParser.parse(body(#"{"id":"a","render":"b","messages":["Hello"]}"#), screen: "Home")
        XCTAssertNotNil(opener)
        XCTAssertNil(opener?.variantId)
        XCTAssertEqual(opener?.quickReplies, [])
        XCTAssertEqual(opener?.trigger.delaySeconds, 0)
    }
    func testScrollAndExitShowAtOnceOnAPhoneAndDelayIsClamped() {
        let scroll = BusymateOpenerParser.parse(body(#"{"id":"a","render":"b","messages":["Hi"],"trigger":{"kind":"scroll","value":50}}"#), screen: "S")
        XCTAssertEqual(scroll?.trigger.delaySeconds, 0)
        let slow = BusymateOpenerParser.parse(body(#"{"id":"a","render":"b","messages":["Hi"],"trigger":{"kind":"delay","value":900}}"#), screen: "S")
        XCTAssertEqual(slow?.trigger.delaySeconds, 60)
    }
    func testMessagesAndRepliesAreCappedAndCleaned() {
        let json = #"{"id":"a","render":"b","messages":["one","  ","two\u0007x","three","four"],"replies":["a","b","c","d","e",""]}"#
        let opener = BusymateOpenerParser.parse(body(json), screen: "S")
        XCTAssertEqual(opener?.messages, ["one", "two x", "three"])
        XCTAssertEqual(opener?.quickReplies, ["a", "b", "c", "d"])
        let long = String(repeating: "x", count: 600)
        let cut = BusymateOpenerParser.parse(body(#"{"id":"a","render":"b","messages":[""# + long + #""],"replies":[""# + long + #""]}"#), screen: "S")
        XCTAssertEqual(cut?.messages.first?.count, 300)
        XCTAssertEqual(cut?.quickReplies.first?.count, 60)
    }
    func testMalformedAnswersGiveNoOpener() {
        let bad = [
            "", "not json", "[]", #"{}"#,
            #"{"id":"a","render":"b"}"#,
            #"{"id":"a","render":"b","messages":[]}"#,
            #"{"id":"a","render":"b","messages":["  "]}"#,
            #"{"id":"a","render":"b","messages":"hi"}"#,
            #"{"id":"a b","render":"b","messages":["hi"]}"#,
            #"{"id":"a","render":"b/../c","messages":["hi"]}"#,
            #"{"id":"a","render":"b","variant_id":7,"messages":["hi"]}"#,
            #"{"id":"a","render":"b","messages":["hi"],"trigger":{"kind":"later"}}"#,
        ]
        for json in bad { XCTAssertNil(BusymateOpenerParser.parse(body(json), screen: "S"), json) }
        XCTAssertNil(BusymateOpenerParser.parse(body(#"{"id":"a","render":"b","messages":["hi"],"pad":""# + String(repeating: "x", count: 9000) + #""}"#), screen: "S"), "over 8 KB")
    }
    func testStatusCodes() {
        XCTAssertEqual(BusymateOpenerRequest.answer(status: 204, data: Data(), etag: nil, screen: "S"), .none)
        XCTAssertEqual(BusymateOpenerRequest.answer(status: 304, data: Data(), etag: nil, screen: "S"), .unchanged)
        XCTAssertEqual(BusymateOpenerRequest.answer(status: 500, data: body(good), etag: nil, screen: "S"), .failed)
        XCTAssertEqual(BusymateOpenerRequest.answer(status: 200, data: body("{}"), etag: nil, screen: "S"), .failed)
        guard case .opener(let opener, let etag) = BusymateOpenerRequest.answer(status: 200, data: body(good), etag: "\"r9\"", screen: "S") else { return XCTFail() }
        XCTAssertEqual(opener.id, "op_1")
        XCTAssertEqual(etag, "\"r9\"")
    }

    // MARK: requests

    func testGetRequest() throws {
        let request = try XCTUnwrap(BusymateOpenerRequest.get(origin: "https://busymate.ai", assistant: "acme", screen: "Plans", locale: "ro-MD",
                                                              returning: true, token: token, etag: "\"r9\"", sdkVersion: "1.1.0"))
        XCTAssertEqual(request.httpMethod, "GET")
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "busymate.ai")
        XCTAssertEqual(components.path, "/api/openers/v1")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items, ["a": "acme", "p": "screen:Plans", "l": "ro-MD", "r": "1", "s": "ios", "v": token, "n": "1"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Busymate-SDK"), "ios/1.1.0")
        XCTAssertEqual(request.value(forHTTPHeaderField: "If-None-Match"), "\"r9\"")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.timeoutInterval, 8)
    }
    func testGetRequestWithoutTokenOrEtagAndWithAnEncodedScreen() throws {
        let request = try XCTUnwrap(BusymateOpenerRequest.get(origin: "https://busymate.ai", assistant: "acme", screen: " Shop/Cart & more ".replacingOccurrences(of: "&", with: "-"),
                                                              locale: nil, returning: false, token: nil, etag: nil, sdkVersion: "1.1.0"))
        let url = try XCTUnwrap(request.url).absoluteString
        XCTAssertTrue(url.contains("p=screen:Shop/Cart%20-%20more") || url.contains("p=Shop/Cart%20%2D%20more"), url)
        XCTAssertTrue(url.contains("l=en"))
        XCTAssertTrue(url.contains("r=0"))
        XCTAssertFalse(url.contains("v="))
        XCTAssertNil(request.value(forHTTPHeaderField: "If-None-Match"))
    }
    func testNoRequestWithoutAValidScreenAssistantOrOrigin() {
        XCTAssertNil(BusymateOpenerRequest.get(origin: "https://busymate.ai", assistant: "acme", screen: "", locale: nil, returning: false, token: nil, etag: nil, sdkVersion: "1"))
        XCTAssertNil(BusymateOpenerRequest.get(origin: "https://busymate.ai", assistant: "Not A Slug", screen: "S", locale: nil, returning: false, token: nil, etag: nil, sdkVersion: "1"))
        XCTAssertNil(BusymateOpenerRequest.get(origin: "http://busymate.ai", assistant: "acme", screen: "S", locale: nil, returning: false, token: nil, etag: nil, sdkVersion: "1"))
        // A token that is not valid is left out, never sent.
        let request = BusymateOpenerRequest.get(origin: "https://busymate.ai", assistant: "acme", screen: "S", locale: nil, returning: false, token: "bad token", etag: nil, sdkVersion: "1")
        XCTAssertFalse(request?.url?.absoluteString.contains("v=") ?? true)
    }
    func testScreenKeys() {
        XCTAssertEqual(BusymateOpenerRequest.normalizedScreen("  Plans  "), "Plans")
        XCTAssertEqual(BusymateOpenerRequest.normalizedScreen("shop/cart:step-2_a.b"), "shop/cart:step-2_a.b")
        for bad in ["", "   ", "a?b", "a&b", "a#b", "<x>", "é", String(repeating: "a", count: 121)] {
            XCTAssertEqual(BusymateOpenerRequest.normalizedScreen(bad), "", bad)
        }
    }
    func testLocales() {
        XCTAssertEqual(BusymateOpenerRequest.normalizedLocale("ro-MD"), "ro-MD")
        XCTAssertEqual(BusymateOpenerRequest.normalizedLocale("en"), "en")
        XCTAssertEqual(BusymateOpenerRequest.normalizedLocale("zh-Hant-TW"), "zh-Hant-TW")
        XCTAssertEqual(BusymateOpenerRequest.normalizedLocale(nil), "en")
        XCTAssertEqual(BusymateOpenerRequest.normalizedLocale("en&x=1"), "en")
    }

    func testEventRequestCarriesTheVariant() throws {
        let opener = BusymateOpener(id: "op_1", render: "r9", variantId: "v2", messages: ["Hi"], screen: "Plans")
        let request = try XCTUnwrap(BusymateOpenerRequest.event(.replied, opener: opener, origin: "https://busymate.ai", assistant: "acme", token: token, sdkVersion: "1.1.0"))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://busymate.ai/api/openers/v1/event")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "text/plain")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(json["e"] as? String, "tapped")
        XCTAssertEqual(json["i"] as? Int, -1)
        XCTAssertEqual(json["variant_id"] as? String, "v2")
        XCTAssertEqual(json["p"] as? String, "screen:Plans")
    }
    func testEventWithoutVariantOrTokenLeavesThemOut() throws {
        let opener = BusymateOpener(id: "op_1", render: "r9", messages: ["Hi"], screen: "Home")
        let request = try XCTUnwrap(BusymateOpenerRequest.event(.shown, opener: opener, origin: "https://busymate.ai", assistant: "acme", token: nil, sdkVersion: "1.1.0"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertNil(json["variant_id"])
        XCTAssertNil(json["v"])
        XCTAssertEqual(json["e"], "shown")
        for name in ["shown", "tapped", "replied", "dismissed"] { XCTAssertNotNil(BusymateOpenerEvent(rawValue: name)) }
        XCTAssertNil(BusymateOpenerEvent(rawValue: "lead"), "lead is recorded by the server, not the app")
    }

    // MARK: seeding

    func testSeededChatAddress() {
        let opener = BusymateOpener(id: "op_1", render: "r9", messages: ["Hi"], quickReplies: ["A", "B"])
        let base = URL(string: "https://busymate.ai/chat/w/acme?channel=ios&sdkVersion=1.1.0")!
        XCTAssertEqual(BusymateOpenerSeed.chatURL(base, opener: opener, reply: nil).absoluteString,
                       "https://busymate.ai/chat/w/acme?channel=ios&sdkVersion=1.1.0&opener=op_1.r9")
        XCTAssertEqual(BusymateOpenerSeed.chatURL(base, opener: opener, reply: 1).absoluteString,
                       "https://busymate.ai/chat/w/acme?channel=ios&sdkVersion=1.1.0&opener=op_1.r9&reply=1")
        XCTAssertEqual(BusymateOpenerSeed.chatURL(base, opener: opener, reply: 5).absoluteString,
                       "https://busymate.ai/chat/w/acme?channel=ios&sdkVersion=1.1.0&opener=op_1.r9", "an index that is not a reply is left out")
        let again = BusymateOpenerSeed.chatURL(BusymateOpenerSeed.chatURL(base, opener: opener, reply: 0), opener: opener, reply: nil)
        XCTAssertEqual(again.absoluteString.components(separatedBy: "opener=").count, 2, "an earlier seed is replaced")
        XCTAssertFalse(again.absoluteString.contains("reply="))
    }

    // MARK: caps

    func testOnePerVisit() {
        var caps = BusymateOpenerCaps()
        let limits = BusymateOpenerLimits()
        XCTAssertTrue(caps.allows(now: 1000, limits: limits))
        caps.recordShown(now: 1000)
        XCTAssertFalse(caps.allows(now: 1001, limits: limits))
        XCTAssertTrue(caps.allows(now: 1001, limits: BusymateOpenerLimits(perVisit: 2)))
    }
    func testThreePerWeekAcrossLaunches() {
        let limits = BusymateOpenerLimits()
        var stored = BusymateOpenerCaps()
        for day in 0..<3 {
            var launch = BusymateOpenerCaps(stored: stored.stored)   // a new launch: visit count is zero
            XCTAssertTrue(launch.allows(now: Double(day) * 86_400, limits: limits), "day \(day)")
            launch.recordShown(now: Double(day) * 86_400)
            stored = launch
        }
        let fourth = BusymateOpenerCaps(stored: stored.stored)
        XCTAssertFalse(fourth.allows(now: 3 * 86_400, limits: limits))
        XCTAssertTrue(fourth.allows(now: 7 * 86_400 + 1, limits: limits), "the first one is a week old")
    }
    func testQuietAfterDismiss() {
        var caps = BusymateOpenerCaps()
        caps.recordDismissed(now: 0)
        let launch = BusymateOpenerCaps(stored: caps.stored)
        XCTAssertFalse(launch.allows(now: 6 * 86_400, limits: BusymateOpenerLimits()))
        XCTAssertTrue(launch.allows(now: 7 * 86_400, limits: BusymateOpenerLimits()))
        XCTAssertTrue(launch.allows(now: 1, limits: BusymateOpenerLimits(quietDaysAfterDismiss: 0)))
    }
    func testCapsRoundTripAndBadStoredValues() {
        var caps = BusymateOpenerCaps()
        caps.recordShown(now: 5)
        caps.recordDismissed(now: 9)
        let back = BusymateOpenerCaps(stored: caps.stored)
        XCTAssertEqual(back.stored["shown"] as? [Double], [5])
        XCTAssertEqual(back.stored["dismissed"] as? Double, 9)
        XCTAssertTrue(back.hasHistory)
        XCTAssertFalse(BusymateOpenerCaps(stored: "junk").hasHistory)
        XCTAssertFalse(BusymateOpenerCaps(stored: ["shown": ["x"], "dismissed": "y"] as [String: Any]).hasHistory)
        XCTAssertFalse(BusymateOpenerCaps().hasHistory)
    }
    func testLimitsAreNeverNegative() {
        let limits = BusymateOpenerLimits(perVisit: -1, perWeek: -3, quietDaysAfterDismiss: -7)
        XCTAssertEqual(limits, BusymateOpenerLimits(perVisit: 0, perWeek: 0, quietDaysAfterDismiss: 0))
        XCTAssertFalse(BusymateOpenerCaps().allows(now: 0, limits: limits), "perVisit 0 turns openers off")
    }
    func testOpenerValueIsBounded() {
        let opener = BusymateOpener(id: "a", render: "b", messages: ["1", "2", "3", "4"], quickReplies: ["a", "b", "c", "d", "e"])
        XCTAssertEqual(opener.messages.count, 3)
        XCTAssertEqual(opener.quickReplies.count, 4)
        XCTAssertEqual(BusymateOpener.Trigger(kind: .delay, value: 500).value, 60)
        XCTAssertEqual(BusymateOpener.Trigger(kind: .delay, value: -5).value, 0)
    }
    func testConsoleCapsAndTestSeedMetadata() throws {
        let json = #"{"id":"op1","render":"r1","variant_id":"v1","messages":["Hi"],"replies":["Yes"],"trigger":{"kind":"delay","value":0},"caps":{"per_visit":4,"per_week":8,"quiet_days":2,"followups_win":false,"small_screen_badge_only":true},"test":true}"#
        let opener = try XCTUnwrap(BusymateOpenerParser.parse(Data(json.utf8), screen: "Plans & more"))
        XCTAssertEqual(opener.limits, BusymateOpenerLimits(perVisit: 4, perWeek: 8, quietDaysAfterDismiss: 2))
        XCTAssertFalse(opener.followupsWin)
        XCTAssertTrue(opener.smallScreenBadgeOnly)
        let url = BusymateOpenerSeed.chatURL(URL(string: "https://busymate.ai/chat/w/acme?channel=ios")!, opener: opener, reply: 0)
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["opener_page"], "screen:Plans & more")
        XCTAssertEqual(items["opener_variant"], "v1")
        XCTAssertEqual(items["opener_test"], "1")
        let req = try XCTUnwrap(BusymateOpenerRequest.event(.replied, opener: opener, origin: "https://busymate.ai", assistant: "acme", token: nil, sdkVersion: "1.1.0", replyIndex: 0))
        let event = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as? [String: Any])
        XCTAssertEqual(event["e"] as? String, "tapped")
        XCTAssertEqual(event["i"] as? Int, 0)
        XCTAssertEqual(event["x"] as? Int, 1)
    }

    func testHoldoutIsNotVisibleAndHasNoRender() throws {
        let key = "11111111-1111-4111-8111-111111111111.22222222-2222-4222-8222-222222222222"
        let control = try XCTUnwrap(BusymateOpenerRequest.holdout(key, screen: "Plans", testing: true))
        XCTAssertTrue(control.messages.isEmpty)
        let req = try XCTUnwrap(BusymateOpenerRequest.event(.held, opener: control, origin: "https://busymate.ai", assistant: "acme", token: nil, sdkVersion: "1.1.0"))
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(req.httpBody)) as? [String: Any])
        XCTAssertEqual(body["e"] as? String, "held"); XCTAssertNil(body["render"])
        XCTAssertEqual(body["p"] as? String, "screen:Plans")
        XCTAssertNil(BusymateOpenerRequest.holdout("broken", screen: "Plans", testing: false))
    }

}
