#if canImport(BusymateAI)
import XCTest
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
}
#endif
