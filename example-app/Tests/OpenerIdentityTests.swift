#if canImport(BusymateAI)
import XCTest
import SwiftUI
@testable import BusymateAI

private final class IdentityStore: BusymateTokenStoring {
    var value: String?
    func token(for assistant: String) -> String? { value }
    func save(_ token: String, for assistant: String) -> Bool { value = token; return true }
    func delete(for assistant: String) -> Bool { value = nil; return true }
}

private final class DelayedOpenerTransport: URLProtocol {
    static var requests: [DelayedOpenerTransport] = []
    static let lock = NSLock()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.path == "/api/openers/v1" {
            Self.lock.lock(); Self.requests.append(self); Self.lock.unlock()
        } else { respond(status: 204, body: "") }
    }
    override func stopLoading() {} // A late transport callback must still be harmless.
    func respond(status: Int = 200, body: String) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Cache-Control": "private, no-store"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    static func take() -> DelayedOpenerTransport? {
        lock.lock(); defer { lock.unlock() }
        return requests.isEmpty ? nil : requests.removeFirst()
    }
}

@MainActor final class OpenerIdentityTests: XCTestCase {
    func testMaximumOpenerFitsAndScrollsOnPhysicalScreen() async throws {
        let text = String(repeating: "A useful detail about your plan. ", count: 12).prefix(300)
        let reply = String(repeating: "Compare the available plans ", count: 3).prefix(60)
        let opener = BusymateOpener(id: "boundary", render: "fixture", variantId: nil, messages: Array(repeating: String(text), count: 3), quickReplies: Array(repeating: String(reply), count: 4), trigger: .init(), screen: "Plans")
        let controller = UIHostingController(rootView: VStack { Spacer(); BusymateOpenerBubbles(opener: opener).environment(\.dynamicTypeSize, .accessibility1); Text("SDK fixture launcher").padding() }.padding(16))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        controller.view.backgroundColor = UIColor.systemBackground
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        controller.view.layoutIfNeeded()
        func scrolls(_ view: UIView) -> [UIScrollView] { (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls) }
        let scroll = try XCTUnwrap(scrolls(controller.view).max { $0.contentSize.height < $1.contentSize.height })
        let rect = scroll.convert(scroll.bounds, to: controller.view)
        XCTAssertGreaterThanOrEqual(rect.minY, 0)
        XCTAssertLessThanOrEqual(rect.maxY, controller.view.bounds.height)
        XCTAssertLessThanOrEqual(rect.maxX, controller.view.bounds.width)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        let bottom = max(0, scroll.contentSize.height - scroll.bounds.height)
        scroll.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
        XCTAssertEqual(scroll.contentOffset.y, bottom, accuracy: 1)
        let shot = UIGraphicsImageRenderer(bounds: controller.view.bounds).image { _ in controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true) }
        let attachment = XCTAttachment(image: shot); attachment.name = "maximum-opener-native-300x3-60x4"; attachment.lifetime = XCTAttachment.Lifetime.keepAlways; add(attachment)
    }

    func testUIKitWrapperMeasuresBoundedOpenerAfterReveal() async throws {
        let text = String(repeating: "A useful detail about your plan. ", count: 12).prefix(300)
        let opener = BusymateOpener(id: "uikit-boundary", render: "fixture", variantId: nil, messages: Array(repeating: String(text), count: 3), quickReplies: Array(repeating: String(repeating: "Reply ", count: 10), count: 4), trigger: .init(), screen: "Plans")
        let controller = UIViewController()
        controller.view.backgroundColor = UIColor.systemBackground
        let bubbles = BusymateHostedView(AnyView(BusymateOpenerBubbles(opener: opener)))
        bubbles.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(bubbles)
        NSLayoutConstraint.activate([bubbles.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -16), bubbles.bottomAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.bottomAnchor, constant: -64)])
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene); window.rootViewController = controller; window.makeKeyAndVisible()
        defer { window.isHidden = true; previous?.makeKeyAndVisible() }
        try await Task.sleep(nanoseconds: 1_500_000_000)
        controller.view.layoutIfNeeded()
        print("UIKit opener bounds", bubbles.bounds, "natural", bubbles.sizeThatFits(CGSize(width: 328, height: 1000)))
        XCTAssertGreaterThan(bubbles.bounds.height, 100)
        XCTAssertLessThanOrEqual(bubbles.bounds.height, UIScreen.main.bounds.height * 0.65 + 1)
        XCTAssertGreaterThanOrEqual(bubbles.frame.minY, 0)
    }

    func testIdentityChangeRejectsInFlightPrivateResponse() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DelayedOpenerTransport.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let store = IdentityStore()
        let a = "v1.eyJ0IjoiYWNtZSJ9.c2lnbmF0dXJlLXNpZ25hdHVyZQ"
        let b = "v1.eyJ0IjoiYWNtZTIifQ.c2lnbmF0dXJlLXNpZ25hdHVyZQ"
        store.value = a
        let sdk = Busymate(store: store, defaults: defaults, session: session)
        sdk.configure(.init(assistant: "acme", openers: true))
        sdk.setScreen("Plans")
        var old: DelayedOpenerTransport?
        for _ in 0..<100 { if let found = DelayedOpenerTransport.take() { old = found; break }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertNotNil(old)
        sdk.acceptVisitorIdentity(b)
        XCTAssertEqual(store.value, b)
        old?.respond(body: #"{"id":"old","render":"a","private":true,"messages":["Visitor A private text"],"trigger":{"kind":"delay","value":0}}"#)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertNil(sdk.opener)
        XCTAssertEqual(sdk.badgeCount, 0)
        sdk.reset()
    }

    private func openerRequests(_ configuration: Busymate.Configuration) async throws -> Int {
        while DelayedOpenerTransport.take() != nil {}
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DelayedOpenerTransport.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let sdk = Busymate(store: IdentityStore(), defaults: UserDefaults(suiteName: UUID().uuidString)!, session: session)
        sdk.configure(configuration)
        sdk.setScreen("Plans")
        try await Task.sleep(nanoseconds: 300_000_000)
        var count = 0
        while let pending = DelayedOpenerTransport.take() { count += 1; pending.respond(status: 204, body: "") }
        sdk.reset()
        return count
    }

    func testOpenersAreOnByDefault() async throws {
        XCTAssertTrue(Busymate.Configuration(assistant: "acme").openers)
        let requests = try await openerRequests(.init(assistant: "acme"))
        XCTAssertEqual(requests, 1)
    }

    func testOpenersFalseSendsNoRequest() async throws {
        let requests = try await openerRequests(.init(assistant: "acme", openers: false))
        XCTAssertEqual(requests, 0)
    }
}
#endif
