import Foundation

// Busymate AI — openers (openers 1.0.0): the pure half.
//
// An opener is the assistant speaking first: one to three short messages above your chat launcher,
// quick replies and a count badge, chosen for the screen the person is on. A tap opens the chat with
// those messages already in the thread. This file holds everything that needs no UI: the value, the
// checks the server's answer must pass, the requests, the caps and the seeded chat address.
// Foundation only, so the same bytes are unit-tested on the host.
//
// Wire (contract: busymate-ai-project .coordination/plans/openers/PLAN.md):
//   GET  /api/openers/v1?a=<assistant>&p=<screen>&l=<locale>&r=<0|1>&s=ios[&v=<visitor token>]
//        200 {id, rev, render, variant_id?, messages[1…3], replies[0…4], trigger:{kind,value}} | 204 | 304
//   POST /api/openers/v1/event  {a, id, render, variant_id?, v?, s, p, e}   e = shown|tapped|replied|dismissed
//   chat address: …?opener=<id>.<render>[&reply=<index>]

/// One opener chosen for a screen.
public struct BusymateOpener: Equatable, Sendable {
    public struct Trigger: Equatable, Sendable {
        public enum Kind: String, Sendable { case delay, scroll, exit }
        public let kind: Kind
        /// Seconds for `delay` (0 to 60); the meaning of `scroll` / `exit` is a web matter, a phone shows those at once.
        public let value: Int
        public init(kind: Kind = .delay, value: Int = 0) {
            self.kind = kind
            self.value = min(60, max(0, value))
        }
        /// Seconds the SDK waits on the screen before it shows the opener (0 for anything but `delay`).
        public var delaySeconds: Int { kind == .delay ? value : 0 }
    }

    /// The opener's id.
    public let id: String
    /// The cached rendering of it for this screen and language (what the chat seeds the thread with).
    public let render: String
    /// The variant being tried, when the workspace compares several. Sent back with every event.
    public let variantId: String?
    /// The one to three messages, oldest first.
    public let messages: [String]
    /// Up to four suggested replies. May be empty.
    public let quickReplies: [String]
    public let trigger: Trigger
    /// The screen key this opener was chosen for.
    public let screen: String
    public let limits: BusymateOpenerLimits?
    public let followupsWin: Bool
    public let smallScreenBadgeOnly: Bool
    public let isTest: Bool
    public let sound: Bool

    public init(id: String, render: String, variantId: String? = nil, messages: [String], quickReplies: [String] = [],
                trigger: Trigger = Trigger(), screen: String = "", limits: BusymateOpenerLimits? = nil,
                followupsWin: Bool = true, smallScreenBadgeOnly: Bool = false, isTest: Bool = false, sound: Bool = false) {
        self.id = id
        self.render = render
        self.variantId = variantId
        self.messages = Array(messages.prefix(BusymateOpenerBounds.maxMessages))
        self.quickReplies = Array(quickReplies.prefix(BusymateOpenerBounds.maxReplies))
        self.trigger = trigger
        self.screen = screen
        self.limits = limits
        self.followupsWin = followupsWin
        self.smallScreenBadgeOnly = smallScreenBadgeOnly
        self.isTest = isTest
        self.sound = sound
    }
}

/// What the person did with an opener. The raw value is the wire name.
enum BusymateOpenerEvent: String {
    case shown, tapped, replied, dismissed, held
}

enum BusymateOpenerBounds {
    static let maxMessages = 3
    static let maxReplies = 4
    static let maxMessageLength = 300
    static let maxReplyLength = 60
    static let maxScreenLength = 120
    static let maxBytes = 8192
    static let timeout: TimeInterval = 8
}

/// The server's answer, checked.
enum BusymateOpenerParser {
    static func isValidID(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil
    }

    /// The opener in a 200 body, or nil when anything is off. Never throws; never keeps the body.
    static func parse(_ data: Data, screen: String) -> BusymateOpener? {
        guard data.count <= BusymateOpenerBounds.maxBytes,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["id"] as? String, isValidID(id),
              let render = object["render"] as? String, isValidID(render) else { return nil }
        var variant: String?
        if let value = object["variant_id"], !(value is NSNull) {
            guard let text = value as? String, isValidID(text) else { return nil }
            variant = text
        }
        guard let rawMessages = object["messages"] as? [Any] else { return nil }
        let messages = clean(rawMessages, maxCount: BusymateOpenerBounds.maxMessages, maxLength: BusymateOpenerBounds.maxMessageLength)
        guard !messages.isEmpty else { return nil }
        let replies = clean((object["replies"] as? [Any]) ?? [], maxCount: BusymateOpenerBounds.maxReplies,
                            maxLength: BusymateOpenerBounds.maxReplyLength)
        var trigger = BusymateOpener.Trigger()
        if let raw = object["trigger"] as? [String: Any] {
            guard let kind = (raw["kind"] as? String).flatMap(BusymateOpener.Trigger.Kind.init(rawValue:)) else { return nil }
            var seconds = 0
            if let number = raw["value"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
                seconds = Int(max(0, min(60, number.doubleValue.rounded())))
            }
            trigger = BusymateOpener.Trigger(kind: kind, value: seconds)
        }
        let caps = object["caps"] as? [String: Any]
        func count(_ key: String, _ fallback: Int) -> Int {
            guard let n = caps?[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue.isFinite, n.doubleValue >= 0 else { return fallback }
            return Int(min(100000, n.doubleValue))
        }
        let limits = caps.map { _ in BusymateOpenerLimits(perVisit: count("per_visit", 1), perWeek: count("per_week", 3),
                                                         quietDaysAfterDismiss: count("quiet_days", 7)) }
        return BusymateOpener(id: id, render: render, variantId: variant, messages: messages, quickReplies: replies,
                              trigger: trigger, screen: screen, limits: limits, followupsWin: caps?["followups_win"] as? Bool ?? true,
                              smallScreenBadgeOnly: caps?["small_screen_badge_only"] as? Bool ?? false, isTest: object["test"] as? Bool ?? false, sound: caps?["sound"] as? Bool ?? false)
    }

    /// Strings only, control characters gone, trimmed, empty ones dropped, long ones cut.
    private static func clean(_ values: [Any], maxCount: Int, maxLength: Int) -> [String] {
        var out: [String] = []
        for value in values.prefix(maxCount * 2) {
            guard let text = value as? String else { continue }
            let flat = String(text.prefix(maxLength * 2).unicodeScalars.map { scalar -> Character in
                CharacterSet.controlCharacters.contains(scalar) || (scalar.value < 0x20 && scalar != "\n") ? " " : Character(scalar)
            }).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !flat.isEmpty else { continue }
            out.append(flat.count > maxLength ? String(flat.prefix(maxLength)) : flat)
            if out.count == maxCount { break }
        }
        return out
    }
}

/// The two requests. No cookies, no cache, no redirect (the visitor token goes only to the origin asked).
enum BusymateOpenerRequest {
    /// A screen key as the server and Console know it: at most 120 characters of `A-Z a-z 0-9 space _ . / : -`, trimmed.
    /// Anything else gives "" (no opener).
    static func pageKey(_ screen: String) -> String { screen.hasPrefix("/") || screen.hasPrefix("screen:") ? screen : "screen:" + screen }

    static func normalizedScreen(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= BusymateOpenerBounds.maxScreenLength,
              trimmed.range(of: #"^[A-Za-z0-9 _./:-]+$"#, options: .regularExpression) != nil else { return "" }
        return trimmed
    }

    /// A BCP 47 tag ("en", "ro-MD"); anything else gives "en".
    static func normalizedLocale(_ raw: String?) -> String {
        guard let raw, raw.range(of: #"^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$"#, options: .regularExpression) != nil else { return "en" }
        return raw
    }

    static func get(origin: String, assistant: String, screen: String, locale: String?, returning: Bool, token: String?,
                    etag: String?, sdkVersion: String, testing: Bool = false, visits: Int = 1) -> URLRequest? {
        let page = normalizedScreen(screen)
        guard !page.isEmpty, let base = BusymateOrigins.normalized(origin), BusymateChatMessage.isValidAssistant(assistant),
              var components = URLComponents(string: base + "/api/openers/v1") else { return nil }
        var items = [URLQueryItem(name: "a", value: assistant), URLQueryItem(name: "p", value: pageKey(page)),
                     URLQueryItem(name: "l", value: normalizedLocale(locale)), URLQueryItem(name: "r", value: returning ? "1" : "0"),
                     URLQueryItem(name: "s", value: "ios"), URLQueryItem(name: "n", value: String(max(1, min(1000000, visits))))]
        if let token, BusymateChatMessage.isValidToken(token) { items.append(URLQueryItem(name: "v", value: token)) }
        if testing { items.append(URLQueryItem(name: "x", value: "1")) }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: BusymateOpenerBounds.timeout)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue("ios/" + sdkVersion, forHTTPHeaderField: "X-Busymate-SDK")
        if let etag, etag.utf8.count <= 256, !etag.contains("\n") { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        return request
    }

    static func event(_ event: BusymateOpenerEvent, opener: BusymateOpener, origin: String, assistant: String, token: String?,
                      sdkVersion: String, replyIndex: Int? = nil) -> URLRequest? {
        guard let base = BusymateOrigins.normalized(origin), BusymateChatMessage.isValidAssistant(assistant),
              let url = URL(string: base + "/api/openers/v1/event") else { return nil }
        var body: [String: Any] = ["a": assistant, "id": opener.id, "render": opener.render, "s": "ios", "p": pageKey(opener.screen),
                                   "e": event == .replied ? "tapped" : event.rawValue]
        if event == .held { body.removeValue(forKey: "render") }
        if event == .tapped || event == .replied { body["i"] = replyIndex ?? -1 }
        if opener.isTest { body["x"] = 1 }
        if let variant = opener.variantId { body["variant_id"] = variant }
        if let token, BusymateChatMessage.isValidToken(token) { body["v"] = token }
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: BusymateOpenerBounds.timeout)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("ios/" + sdkVersion, forHTTPHeaderField: "X-Busymate-SDK")
        request.httpBody = data
        return request
    }

    /// 200 with a body = an opener; 204 / 304 / anything else is decided by the caller.
    enum Answer: Equatable {
        case opener(BusymateOpener, etag: String?)
        case none
        case unchanged
        case failed
    }

    static func holdout(_ value: String?, screen: String, testing: Bool) -> BusymateOpener? {
        guard let value else { return nil }
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil, UUID(uuidString: String(parts[1])) != nil else { return nil }
        return BusymateOpener(id: String(parts[0]), render: "", variantId: String(parts[1]), messages: [], quickReplies: [], trigger: .init(kind: .delay, value: 0), screen: screen, isTest: testing)
    }

    static func cacheable(data: Data, cacheControl: String?) -> Bool {
        let directives = (cacheControl ?? "").lowercased().split(separator: ",").map { ($0.split(separator: "=").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces) }
        if directives.contains("private") || directives.contains("no-store") { return false }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return body?["private"] as? Bool != true
    }

    static func answer(status: Int, data: Data, etag: String?, screen: String) -> Answer {
        switch status {
        case 204: return .none
        case 304: return .unchanged
        case 200:
            guard let opener = BusymateOpenerParser.parse(data, screen: screen) else { return .failed }
            return .opener(opener, etag: etag)
        default: return .failed
        }
    }
}

/// The chat address that opens with the opener already in the thread.
enum BusymateOpenerSeed {
    /// `base` with `opener=<id>.<render>` (and `reply=<index>` for a tapped quick reply). Earlier seed items are replaced.
    static func chatURL(_ base: URL, opener: BusymateOpener, reply: Int?) -> URL {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        var items = (components.percentEncodedQueryItems ?? []).filter { !["opener", "reply", "opener_variant", "opener_page", "opener_test"].contains($0.name) }
        items.append(URLQueryItem(name: "opener", value: "\(opener.id).\(opener.render)"))
        if let reply, reply >= 0, reply < opener.quickReplies.count { items.append(URLQueryItem(name: "reply", value: String(reply))) }
        if let variant = opener.variantId { items.append(URLQueryItem(name: "opener_variant", value: variant)) }
        // Existing values remain encoded; new screen values must be encoded before joining them.
        var page = URLComponents(); page.queryItems = [URLQueryItem(name: "opener_page", value: BusymateOpenerRequest.pageKey(opener.screen))]
        if !opener.screen.isEmpty { items += page.percentEncodedQueryItems ?? [] }
        if opener.isTest { items.append(URLQueryItem(name: "opener_test", value: "1")) }
        components.percentEncodedQueryItems = items
        return components.url ?? base
    }
}

/// How often openers may show (set it on `Busymate.Configuration`). The defaults are the Console's defaults.
public struct BusymateOpenerLimits: Equatable, Sendable {
    /// Openers per app launch.
    public var perVisit: Int
    /// Openers in any rolling 7 days.
    public var perWeek: Int
    /// Days of quiet after the person closes one.
    public var quietDaysAfterDismiss: Int
    public init(perVisit: Int = 1, perWeek: Int = 3, quietDaysAfterDismiss: Int = 7) {
        self.perVisit = max(0, perVisit)
        self.perWeek = max(0, perWeek)
        self.quietDaysAfterDismiss = max(0, quietDaysAfterDismiss)
    }
}

/// How often an opener may show. Counted when the bubbles are drawn; kept on the device.
struct BusymateOpenerCaps: Equatable {
    private(set) var shown: [TimeInterval] = []
    private(set) var dismissedAt: TimeInterval?
    private(set) var visitCount = 0

    static let week: TimeInterval = 7 * 86_400

    /// Has anything been shown here before? (a returning visitor)
    var hasHistory: Bool { !shown.isEmpty || dismissedAt != nil }

    func allows(now: TimeInterval, limits: BusymateOpenerLimits) -> Bool {
        if visitCount >= limits.perVisit { return false }
        if shown.filter({ now - $0 < Self.week }).count >= limits.perWeek { return false }
        if let dismissedAt, now - dismissedAt < TimeInterval(limits.quietDaysAfterDismiss) * 86_400 { return false }
        return true
    }

    mutating func recordShown(now: TimeInterval) {
        visitCount += 1
        shown = shown.filter { now - $0 < Self.week } + [now]
    }

    mutating func recordDismissed(now: TimeInterval) { dismissedAt = now }

    /// What is saved (the visit count is not: a new launch is a new visit).
    var stored: [String: Any] {
        var out: [String: Any] = ["shown": shown]
        if let dismissedAt { out["dismissed"] = dismissedAt }
        return out
    }

    init() {}

    init(stored: Any?) {
        guard let object = stored as? [String: Any] else { return }
        shown = ((object["shown"] as? [Double]) ?? []).filter { $0.isFinite }.suffix(32).map { $0 }
        if let value = object["dismissed"] as? Double, value.isFinite { dismissedAt = value }
    }
}
