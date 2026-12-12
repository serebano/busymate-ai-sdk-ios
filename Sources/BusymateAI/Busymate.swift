import Combine
import OSLog
import UIKit
import AudioToolbox
import UserNotifications
import WebKit

// Busymate AI — unread follow-ups in YOUR app (unread 1.0.0).
//
// The chat page and the app talk over one channel:
//
//   page → app   window.webkit.messageHandlers.busymate.postMessage(obj)
//                  support.chat.v1.unread   {n, t, at}   unread count, first sentence, time
//                  support.chat.v1.identity {v}          opaque visitor token (kept in the Keychain)
//   page → app                support.chat.v1.push_request  {}               "is push on?" (BusymatePush.swift)
//   app → page   support.chat.v1.open                    "show the conversation" (launcher or bubble tapped)
//   app → page   support.chat.v1.push    {v, granted, registered, on}   the answer; set `pushRegistered` when you hold a token
//
// Only frames on Busymate's chat origins for your assistant (plus the exact https origins you list)
// are heard; every message is schema-checked and unknown types are dropped. With the token the SDK
// also asks `POST /api/chat/unread` on configure and whenever the app comes to the foreground, so
// your launcher shows the badge and the follow-up bubble while the chat is closed.
//
// Use:
//
//   Busymate.shared.configure(.init(assistant: "acme"))          // app start: restores the badge
//   Busymate.shared.attach(to: webView)                           // before the chat's first load
//   Busymate.shared.onOpenChat = { [weak self] in self?.presentChat() }
//   // then show BusymateLauncher() (SwiftUI) / BusymateLauncherView() (UIKit), or draw your own from
//   // Busymate.shared.unread (AsyncStream), .unreadPublisher (Combine) or the delegate.

/// Hear about unread changes and launcher taps without Combine or async code. Called on the main thread.
@MainActor
public protocol BusymateDelegate: AnyObject {
    /// The unread value changed (main thread). `unread.count == 0` clears the badge.
    func busymateDidUpdateUnread(_ unread: BusymateUnread)
    /// The person tapped the launcher or the bubble: present your chat screen.
    func busymateDidRequestChat()
    /// The opener to show changed (main thread): an opener appeared for the screen, or it went away (`nil`).
    /// Only called when openers are on (`Configuration.openers`).
    func busymateDidUpdateOpener(_ opener: BusymateOpener?)
}

public extension BusymateDelegate {
    func busymateDidRequestChat() {}
    func busymateDidUpdateOpener(_ opener: BusymateOpener?) {}
}

/// The words the built-in launcher and bubble show and speak. Replace them with your localized ones.
public struct BusymateStrings {
    /// The launcher's VoiceOver name.
    public var launcher = "Chat"
    /// The launcher's VoiceOver value for a count, e.g. "2 unread messages".
    public var unreadCount: (Int) -> String = { $0 == 1 ? "1 unread message" : "\($0) unread messages" }
    /// The small heading of the follow-up bubble.
    public var teaserTitle = "New message"
    /// Shown when the server sent no preview text.
    public var teaserFallback = "You have a new message"
    /// VoiceOver hint of the bubble.
    public var teaserHint = "Opens the chat"
    /// VoiceOver name of the bubble's close control.
    public var dismiss = "Dismiss"
    /// The small heading above the opener bubbles when you pass no title.
    public var openerTitle = "Assistant"
    /// VoiceOver hint of an opener bubble.
    public var openerHint = "Opens the chat"
    /// VoiceOver hint of a quick reply.
    public var openerReplyHint = "Sends this reply in the chat"
    public init() {}
}

@available(iOS 15.0, *)
@MainActor
public final class Busymate: NSObject, ObservableObject {
    public static let shared = Busymate()
    /// The script message handler's name: `window.webkit.messageHandlers.busymate`.
    public static let handlerName = "busymate"

    public struct Configuration {
        /// Your assistant slug (`acme` in `https://busymate.ai/chat/w/acme`).
        public let assistant: String
        /// The chat address your app loads. Its origin also answers the unread question.
        public let chatURL: URL
        /// Extra exact https origins that may talk to the app (your mapped support host). No wildcards.
        public let origins: [String]
        /// Show openers (the assistant speaking first, per screen). On by default (every workspace has openers on
        /// in its Console; a workspace without a live opener answers 204 and nothing shows). Pass `openers: false` to opt out:
        /// the SDK then makes no opener request, runs no timer and keeps no opener state.
        public let openers: Bool
        /// See Testing-mode openers; all resulting events remain test traffic.
        public let openersTesting: Bool
        /// How often openers may show. The defaults match the Console's.
        public let openerLimits: BusymateOpenerLimits

        public init(assistant: String, chatURL: URL? = nil, origins: [String] = [], openers: Bool = true,
                    openerLimits: BusymateOpenerLimits = BusymateOpenerLimits(), openersTesting: Bool = false) {
            self.openers = openers
            self.openersTesting = openersTesting
            self.openerLimits = openerLimits
            self.assistant = assistant
            self.chatURL = chatURL ?? URL(string: "https://busymate.ai/chat/w/\(assistant)")
                ?? URL(string: "https://busymate.ai")!
            self.origins = origins
        }
    }

    /// The latest unread value. SwiftUI views observing `Busymate.shared` redraw when it changes.
    @Published public private(set) var currentUnread = BusymateUnread.none
    /// The message the follow-up bubble shows, or nil (nothing unread, or the person dismissed it).
    @Published public private(set) var teaser: BusymateUnread?
    /// The opener whose bubbles are showing, or nil (openers off, none for this screen, held back by the caps or a waiting follow-up).
    @Published public private(set) var opener: BusymateOpener?
    /// The count an opener adds to the launcher badge. It stays after the bubbles are closed, until the chat opens.
    @Published public private(set) var openerBadge = 0

    /// What the launcher badge shows: the unread count, or the opener's message count while that is higher.
    public var badgeCount: Int { max(currentUnread.count, openerBadge) }

    public weak var delegate: BusymateDelegate?
    /// Called when the person taps the launcher or the bubble: present your chat screen here.
    public var onOpenChat: (() -> Void)?
    public var strings = BusymateStrings()
    /// Set `true` once your app holds a push token for THIS visitor and has given it to your backend / Busymate; `false` on
    /// sign-out or when the token is removed. The chat then uses push instead of asking for an email while a person is
    /// being fetched (needs notification permission too). The token itself never reaches the chat.
    public var pushRegistered = false {
        didSet { if pushRegistered != oldValue { sendPushState(onlyIfChanged: true) } }
    }
    private var lastPushSent: BusymatePushState?

    private var configuration: Configuration?
    private var allowedOrigins: Set<String> = []
    private var apiOrigin = "https://busymate.ai"
    private var state = BusymateUnreadState()
    private var store: BusymateTokenStoring = BusymateKeychainTokenStore()
    private var defaults = UserDefaults.standard
    private var continuations: [UUID: AsyncStream<BusymateUnread>.Continuation] = [:]
    private var observers: [NSObjectProtocol] = []
    private var refreshTask: Task<Void, Never>?
    // Openers: all of this stays empty when `Configuration.openers` is false (opt-out).
    private var openersOn = false
    private var openerLimits = BusymateOpenerLimits()
    private var openerCaps = BusymateOpenerCaps()
    private var screen = ""
    private var heldOpener: BusymateOpener?
    private var openerCache: [String: BusymateOpener?] = [:]
    private var openerCacheAt: [String: TimeInterval] = [:]
    private var openerTask: Task<Void, Never>?
    private var openerTimer: Task<Void, Never>?
    private var heldControl: BusymateOpener?
    private var pendingSeed: (opener: BusymateOpener, reply: Int?)?
    private var openerContinuations: [UUID: AsyncStream<BusymateOpener?>.Continuation] = [:]
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 10
        return URLSession(configuration: config, delegate: BusymateNoRedirects(), delegateQueue: nil)
    }()

    private weak var webView: WKWebView?
    private var lastFrame: WKFrameInfo?
    private var loadingObservation: NSKeyValueObservation?
    /// The current chat document has sent a valid message (its listener for `open` is installed).
    private var pageIsListening = false
    private var pendingOpen = false

    private override init() { super.init() }

    // Internal dependency injection keeps identity/transport race tests off real credentials.
    init(store: BusymateTokenStoring, defaults: UserDefaults, session: URLSession) {
        super.init()
        self.store = store
        self.defaults = defaults
        self.session = session
    }

    func acceptVisitorIdentity(_ token: String) {
        guard let configuration, BusymateChatMessage.isValidToken(token), store.token(for: configuration.assistant) != token else { return }
        resetOpeners()
        store.save(token, for: configuration.assistant)
    }

    // MARK: Set-up

    /// Call once at app start (and again when the assistant changes). Restores the badge from the
    /// server when a visitor token is stored, and keeps it fresh on every return to the foreground.
    public func configure(_ configuration: Configuration) {
        guard BusymateChatMessage.isValidAssistant(configuration.assistant),
              let origin = BusymateOrigins.origin(of: configuration.chatURL) else {
            Logger(subsystem: "ai.busymate.sdk", category: "unread").fault(
                "Busymate.configure: the assistant slug or chat URL is not valid; unread is off.")
            return
        }
        let changed = self.configuration?.assistant != configuration.assistant
        let openerSettingsChanged = self.configuration?.openersTesting != configuration.openersTesting || self.configuration?.chatURL != configuration.chatURL || self.configuration?.origins != configuration.origins || self.configuration?.openerLimits != configuration.openerLimits
        self.configuration = configuration
        apiOrigin = origin
        allowedOrigins = BusymateOrigins.allowed(
            assistant: configuration.assistant, chatURL: configuration.chatURL, extra: configuration.origins)
        if changed {
            state = BusymateUnreadState(dismissedKey: defaults.string(forKey: dismissedDefaultsKey))
            publish(force: true)
            resetOpeners()
        }
        if !changed && openerSettingsChanged { resetOpeners() }
        configureOpeners(configuration)
        if observers.isEmpty {
            for name in [UIApplication.willEnterForegroundNotification, UIScene.willEnterForegroundNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    Task { @MainActor in self?.refreshUnread(); self?.sendPushState(onlyIfChanged: true) }
                })
            }
        }
        refreshUnread()
    }

    /// Install the channel on the chat's web view BEFORE its first load. Safe to call again for a new web view.
    public func attach(to webView: WKWebView) {
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: .page)
        controller.add(BusymateWeakMessageHandler(self), contentWorld: .page, name: Self.handlerName)
        self.webView = webView
        lastFrame = nil
        pageIsListening = false
        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] _, change in
            guard change.newValue == true else { return }
            Task { @MainActor in self?.pageIsListening = false; self?.lastFrame = nil; self?.lastPushSent = nil }
        }
    }

    /// Remove the channel (when you dispose the web view).
    public func detach(from webView: WKWebView) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: Self.handlerName, contentWorld: .page)
        guard self.webView === webView else { return }
        loadingObservation = nil
        self.webView = nil
        lastFrame = nil
        pageIsListening = false
    }

    // MARK: Observing

    /// Every unread value, starting with the current one: `for await unread in Busymate.shared.unread { … }`.
    public var unread: AsyncStream<BusymateUnread> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.yield(currentUnread)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.continuations[id] = nil }
            }
        }
    }

    /// The same values for Combine (the current one first, on the main thread).
    public var unreadPublisher: AnyPublisher<BusymateUnread, Never> {
        $currentUnread.removeDuplicates().eraseToAnyPublisher()
    }

    // MARK: Actions

    /// Ask the server what is unread (needs the stored visitor token; does nothing without one).
    /// Runs by itself on `configure` and on every return to the foreground.
    public func refreshUnread() {
        guard refreshTask == nil, let configuration,
              let token = store.token(for: configuration.assistant),
              let request = BusymateUnreadRequest.make(origin: apiOrigin, assistant: configuration.assistant,
                                                       token: token, sdkVersion: BusymateLaunch.sdkVersion) else { return }
        let assistant = configuration.assistant
        let session = self.session
        refreshTask = Task { [weak self] in
            let result = try? await session.data(for: request)
            guard let self else { return }
            self.refreshTask = nil
            guard let (data, response) = result, let http = response as? HTTPURLResponse,
                  self.configuration?.assistant == assistant,
                  let answer = BusymateUnreadRequest.answer(status: http.statusCode, data: data) else { return }
            self.apply(answer)
        }
    }

    /// `Busymate.refreshUnread()`: the same as `Busymate.shared.refreshUnread()`.
    public static func refreshUnread() { shared.refreshUnread() }

    /// The launcher or the bubble was tapped (call it from your own launcher UI too): asks your app to
    /// present the chat (`onOpenChat`, delegate) and tells the chat page to show the conversation.
    public func openChat() {
        if let opener { consumeOpener(opener, reply: nil, event: .tapped) }
        performOpen()
    }

    private func performOpen() {
        openerBadge = 0
        if state.teaser != nil {
            // The bubble has done its job; the badge stays until the chat reports the message seen.
            state.dismissTeaser()
            persistDismissed()
            teaser = nil
        }
        pendingOpen = true
        onOpenChat?()
        delegate?.busymateDidRequestChat()
        flushOpen()
    }

    /// Tell the SDK the chat screen was closed: it asks the server again, so the badge is right.
    public func chatDidClose() {
        pendingOpen = false
        pendingSeed = nil
        refreshUnread()
    }

    /// Close the follow-up bubble. The message stays unread: the badge keeps its count, and the
    /// bubble returns only for a newer message.
    public func dismissTeaser() {
        state.dismissTeaser()
        persistDismissed()
        teaser = state.teaser
    }

    /// Forget this person (your sign-out): deletes the visitor token and clears the badge.
    public func reset() {
        if let configuration {
            store.delete(for: configuration.assistant)
            defaults.removeObject(forKey: openerCapsKey)
        }
        resetOpeners()
        openerCaps = BusymateOpenerCaps()
        refreshTask?.cancel()
        refreshTask = nil
        apply(.none)
    }

    // MARK: Openers

    /// Tell the SDK which screen the person is on (`Busymate.shared.setScreen("Plans")`). With openers on it asks the
    /// server for that screen's opener and shows it when its trigger fires. Call it from `viewDidAppear` / `onAppear`.
    /// With openers off it does nothing. A key is at most 120 characters of letters, digits, space and `_ . / : -`.
    public func setScreen(_ key: String) {
        let next = BusymateOpenerRequest.normalizedScreen(key)
        guard next != screen else { return }
        screen = next
        guard openersOn else { return }
        if !next.isEmpty { defaults.set(min(1000000, defaults.integer(forKey: openerVisitsKey) + 1), forKey: openerVisitsKey) }
        openerTask?.cancel()
        openerTimer?.cancel()
        heldOpener = nil
        if opener != nil || openerBadge != 0 {
            opener = nil
            openerBadge = 0
            publishOpener()
        }
        loadOpener()
    }

    /// `Busymate.setScreen(_:)`: the same as `Busymate.shared.setScreen(_:)`.
    public static func setScreen(_ key: String) { shared.setScreen(key) }

    /// Every opener to show, starting with the current one (nil = none): `for await opener in Busymate.shared.openers { … }`.
    public var openers: AsyncStream<BusymateOpener?> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            openerContinuations[id] = continuation
            continuation.yield(opener)
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor in self?.openerContinuations[id] = nil }
            }
        }
    }

    /// The same values for Combine (the current one first, on the main thread).
    public var openerPublisher: AnyPublisher<BusymateOpener?, Never> {
        $opener.removeDuplicates().eraseToAnyPublisher()
    }

    /// A quick reply was tapped: opens the chat with the opener in the thread and this reply as the first message.
    public func tapOpenerReply(_ index: Int) {
        guard let opener, index >= 0, index < opener.quickReplies.count else { return openChat() }
        consumeOpener(opener, reply: index, event: .replied)
        performOpen()
    }

    /// The bubbles' ✕: hides them for good on this screen. The badge stays until the chat opens, and the
    /// workspace's quiet days apply before another opener shows.
    public func dismissOpener() {
        guard let current = opener else { return }
        sendOpenerEvent(.dismissed, current)
        openerCaps.recordDismissed(now: Date().timeIntervalSince1970)
        persistOpenerCaps()
        heldOpener = nil
        opener = nil
        publishOpener()
    }

    /// The chat address to load: launch parameters, plus `opener=<id>.<render>` (and `reply=<index>`) when an opener
    /// was just tapped, so the thread starts with it. Use it in place of `BusymateLaunch.chatURL(_:)`.
    public func chatURL(_ base: URL) -> URL { seededChatURL(base) ?? BusymateLaunch.chatURL(base) }

    /// The seeded chat address when an opener (or reply) was just tapped, else nil. Use it from `onOpenChat` when your chat
    /// web view is already loaded: `if let url = Busymate.shared.seededChatURL(base) { webView.load(URLRequest(url: url)) }`.
    public func seededChatURL(_ base: URL) -> URL? {
        guard let seed = pendingSeed else {
            guard let control = heldControl, let variant = control.variantId,
                  var url = URLComponents(url: BusymateLaunch.chatURL(base), resolvingAgainstBaseURL: false) else { return nil }
            heldControl = nil
            var items = (url.queryItems ?? []).filter { !["opener_held", "opener_page", "opener_test"].contains($0.name) }
            items.append(URLQueryItem(name: "opener_held", value: control.id + "." + variant))
            items.append(URLQueryItem(name: "opener_page", value: BusymateOpenerRequest.pageKey(control.screen)))
            if control.isTest { items.append(URLQueryItem(name: "opener_test", value: "1")) }
            url.queryItems = items
            return url.url
        }
        pendingSeed = nil
        return BusymateOpenerSeed.chatURL(BusymateLaunch.chatURL(base), opener: seed.opener, reply: seed.reply)
    }

    private var openerVisitsKey: String { "ai.busymate.sdk.opener.visits." + (configuration?.assistant ?? "") + ":" + BusymateOpenerRequest.pageKey(screen) }

    private var openerCapsKey: String { "ai.busymate.sdk.opener.caps." + (configuration?.assistant ?? "") }

    private func persistOpenerCaps() {
        guard configuration != nil else { return }
        defaults.set(openerCaps.stored, forKey: openerCapsKey)
    }

    private func configureOpeners(_ configuration: Configuration) {
        guard configuration.openers else {
            if openersOn { resetOpeners() }
            openersOn = false
            return
        }
        openersOn = true
        openerLimits = configuration.openerLimits
        openerCaps = BusymateOpenerCaps(stored: defaults.object(forKey: openerCapsKey))
        if !screen.isEmpty, opener == nil, openerTask == nil, openerTimer == nil { loadOpener() }
    }

    /// Cancel everything and forget the opener (assistant changed, openers turned off, sign-out).
    private func resetOpeners() {
        openerTask?.cancel(); openerTask = nil
        openerTimer?.cancel(); openerTimer = nil
        heldOpener = nil
        openerCache = [:]
        openerCacheAt = [:]
        pendingSeed = nil
        heldControl = nil
        if opener != nil || openerBadge != 0 {
            opener = nil
            openerBadge = 0
            publishOpener()
        }
    }

    private func loadOpener() {
        guard openersOn, !screen.isEmpty, let configuration else { return }
        let now = Date().timeIntervalSince1970
        let locale = BusymateOpenerRequest.normalizedLocale(Locale.preferredLanguages.first)
        let visits = max(1, defaults.integer(forKey: openerVisitsKey))
        let token = store.token(for: configuration.assistant)
        let key = screen + "|" + locale + "|" + String(visits) + "|" + (token ?? "")
        let screen = self.screen
        if let cached = openerCache[key], now - (openerCacheAt[key] ?? 0) < 300 {
            if let cached { holdOpener(cached) }
            return
        }
        if openerCache.count >= 32 { openerCache.removeAll(); openerCacheAt.removeAll() }
        guard let request = BusymateOpenerRequest.get(
            origin: apiOrigin, assistant: configuration.assistant, screen: screen, locale: locale,
            returning: token != nil || openerCaps.hasHistory, token: token, etag: nil, sdkVersion: BusymateLaunch.sdkVersion, testing: configuration.openersTesting, visits: visits) else { return }
        let session = self.session
        let assistant = configuration.assistant
        openerTask = Task { [weak self] in
            let result = try? await session.data(for: request)
            guard let self, !Task.isCancelled else { return }
            self.openerTask = nil
            guard self.openersOn, self.screen == screen, self.configuration?.assistant == assistant, self.store.token(for: assistant) == token,
                  let (data, response) = result, let http = response as? HTTPURLResponse else { return }
            let cacheable = BusymateOpenerRequest.cacheable(data: data, cacheControl: http.value(forHTTPHeaderField: "Cache-Control"))
            switch BusymateOpenerRequest.answer(status: http.statusCode, data: data,
                                                etag: http.value(forHTTPHeaderField: "ETag"), screen: screen) {
            case .opener(let found, _):
                if cacheable {
                    self.openerCache[key] = .some(found)
                    self.openerCacheAt[key] = Date().timeIntervalSince1970
                }
                self.holdOpener(found)
            case .none:
                if let control = BusymateOpenerRequest.holdout(http.value(forHTTPHeaderField: "x-opener-holdout"), screen: screen, testing: configuration.openersTesting) {
                    self.heldControl = control
                    self.sendOpenerEvent(.held, control)
                }
                if cacheable {
                    self.openerCache[key] = .some(nil)
                    self.openerCacheAt[key] = Date().timeIntervalSince1970
                }
            case .unchanged, .failed:
                break
            }
        }
    }

    private func holdOpener(_ found: BusymateOpener) {
        heldOpener = found
        scheduleOpener()
    }

    /// Wait for the trigger, then show the held opener when the caps and a waiting follow-up allow.
    private func scheduleOpener() {
        guard let held = heldOpener, opener == nil else { return }
        openerTimer?.cancel()
        let delay = held.trigger.delaySeconds
        openerTimer = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
            guard let self, !Task.isCancelled else { return }
            self.openerTimer = nil
            self.presentOpener(held)
        }
    }

    private func presentOpener(_ held: BusymateOpener) {
        guard openersOn, screen == held.screen, opener == nil else { return }
        // A follow-up that waits wins: keep the opener, show it when that is read.
        guard !held.followupsWin || state.unread.count == 0 else { return }
        let now = Date().timeIntervalSince1970
        guard openerCaps.allows(now: now, limits: held.limits ?? openerLimits) else { heldOpener = nil; return }
        openerCaps.recordShown(now: now)
        persistOpenerCaps()
        heldOpener = nil
        opener = held
        if held.sound { AudioServicesPlaySystemSound(1104) } // system UI sound; respects the device silent/volume policy
        openerBadge = held.messages.count
        sendOpenerEvent(.shown, held)
        publishOpener()
    }

    /// A follow-up arrived (bubbles give way) or was read (a held opener may show).
    private func followUpChanged() {
        guard openersOn else { return }
        if state.unread.count > 0 {
            if opener?.followupsWin == true { opener = nil; openerBadge = 0; publishOpener() }
        } else if heldOpener != nil, opener == nil {
            scheduleOpener()
        }
    }

    /// The person tapped the bubbles or a reply: report it, remember the opener for the chat address, retire it.
    private func consumeOpener(_ current: BusymateOpener, reply: Int?, event: BusymateOpenerEvent) {
        sendOpenerEvent(event, current, replyIndex: reply)
        pendingSeed = (current, reply)
        heldOpener = nil
        opener = nil
        publishOpener()
    }

    private func publishOpener() {
        delegate?.busymateDidUpdateOpener(opener)
        for continuation in openerContinuations.values { continuation.yield(opener) }
    }

    /// Fire and forget: no retry, no cookies, the answer is ignored.
    private func sendOpenerEvent(_ event: BusymateOpenerEvent, _ current: BusymateOpener, replyIndex: Int? = nil) {
        guard let configuration,
              let request = BusymateOpenerRequest.event(event, opener: current, origin: apiOrigin, assistant: configuration.assistant,
                                                        token: store.token(for: configuration.assistant),
                                                        sdkVersion: BusymateLaunch.sdkVersion, replyIndex: replyIndex) else { return }
        let session = self.session
        Task.detached { _ = try? await session.data(for: request) }
    }

    // MARK: The channel

    fileprivate func receive(_ message: WKScriptMessage) {
        let security = message.frameInfo.securityOrigin
        guard let configuration,
              let origin = BusymateOrigins.origin(scheme: security.protocol, host: security.host, port: security.port),
              allowedOrigins.contains(origin),
              let parsed = BusymateChatMessage.parse(message.body) else { return }
        if message.webView === webView {
            lastFrame = message.frameInfo
            pageIsListening = true
        }
        switch parsed {
        case .identity(let token):
            acceptVisitorIdentity(token)
        case .unread(let value):
            apply(value)
        case .pushRequest:
            sendPushState(onlyIfChanged: false)
        }
        flushOpen()
    }

    /// Send `support.chat.v1.open` once the chat document can hear it.
    private func flushOpen() {
        guard pendingOpen, pageIsListening, let webView, !webView.isLoading,
              let url = webView.url, let origin = BusymateOrigins.origin(of: url) else { return }
        if let frame = lastFrame {
            pendingOpen = false
            webView.evaluateJavaScript(BusymateChatMessage.openScript, in: frame, in: .page, completionHandler: nil)
        } else if allowedOrigins.contains(origin) {
            pendingOpen = false
            webView.evaluateJavaScript(BusymateChatMessage.openScript, in: nil, in: .page, completionHandler: nil)
        }
    }

    /// Tell the chat whether push is on. Reads the OS switch (never prompts); sends only to a chat that has spoken.
    /// `onlyIfChanged` skips an unchanged answer (a foreground return); a chat's own question is always answered.
    private func sendPushState(onlyIfChanged: Bool) {
        guard pageIsListening, webView != nil else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let granted = BusymatePushState.isGranted(authorizationStatusRaw: settings.authorizationStatus.rawValue)
            Task { @MainActor in self?.deliverPush(granted: granted, onlyIfChanged: onlyIfChanged) }
        }
    }

    private func deliverPush(granted: Bool, onlyIfChanged: Bool) {
        let state = BusymatePushState(granted: granted, registered: pushRegistered)
        guard let webView, pageIsListening, !(onlyIfChanged && state == lastPushSent) else { return }
        lastPushSent = state
        webView.evaluateJavaScript(BusymatePushWire.script(for: state), in: lastFrame, in: .page, completionHandler: nil)
    }

    private func apply(_ value: BusymateUnread) {
        guard state.apply(value) else { return }
        persistDismissed()
        publish(force: false)
        followUpChanged()
    }

    private func publish(force: Bool) {
        let value = state.unread
        if teaser != state.teaser { teaser = state.teaser }
        guard force || value != currentUnread else { return }
        currentUnread = value
        delegate?.busymateDidUpdateUnread(value)
        for continuation in continuations.values { continuation.yield(value) }
    }

    private var dismissedDefaultsKey: String { "ai.busymate.sdk.teaser.dismissed." + (configuration?.assistant ?? "") }

    private func persistDismissed() {
        guard configuration != nil else { return }
        if let key = state.dismissedKey { defaults.set(key, forKey: dismissedDefaultsKey) } else { defaults.removeObject(forKey: dismissedDefaultsKey) }
    }
}

/// Holds `Busymate` weakly so the content controller never keeps it (or a web view) alive.
@available(iOS 15.0, *)
@MainActor
private final class BusymateWeakMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var owner: Busymate?
    init(_ owner: Busymate) { self.owner = owner }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        owner?.receive(message)
    }
}

/// The visitor token goes only to the origin it was asked of: a redirect is refused.
private final class BusymateNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
