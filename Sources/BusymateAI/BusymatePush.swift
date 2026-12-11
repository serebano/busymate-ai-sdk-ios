import Foundation

// Busymate AI — "is push on for this person?" (push-state 1.0.0): the pure half.
//
// While a hand-off waits for a teammate the chat offers to email the answer. When this app can push
// the answer instead, the chat hides the email field and uses push. So the chat asks the app one
// question over the existing `busymate` channel and the app answers with two booleans:
//
//   page → app   support.chat.v1.push_request   {}                          "is push on?"
//   app → page   support.chat.v1.push           {v:1, granted, registered, on}
//
// `granted`    the OS lets this app show notifications (`UNUserNotificationCenter`; asking never prompts).
// `registered` your app set `Busymate.shared.pushRegistered = true`: it holds a push token for THIS visitor
//              and has handed it to your backend / Busymate. The token itself never reaches the chat.
// `on`         granted && registered. The chat reads only this.
//
// Sent: when the chat asks (every chat load asks once), when the app returns to the foreground and the
// answer changed (the person may have flipped the OS switch in Settings), and when your app changes
// `pushRegistered`. No timer, no polling, no request to the server, no permission prompt.
// Foundation only, so the same bytes are unit-tested on the host.

/// What the chat is told about push. Booleans only.
public struct BusymatePushState: Equatable, Sendable {
    public let granted: Bool
    public let registered: Bool
    public init(granted: Bool, registered: Bool) { self.granted = granted; self.registered = registered }

    /// Push can carry the answer: the OS allows it and the app holds a token for this visitor.
    public var on: Bool { granted && registered }

    /// Not on: no permission, no token.
    public static let off = BusymatePushState(granted: false, registered: false)

    /// `UNAuthorizationStatus` raw values: 0 notDetermined, 1 denied, 2 authorized, 3 provisional, 4 ephemeral.
    /// Authorized, provisional and ephemeral can show a notification; the rest cannot.
    public static func isGranted(authorizationStatusRaw raw: Int) -> Bool { raw == 2 || raw == 3 || raw == 4 }
}

enum BusymatePushWire {
    static let requestType = "support.chat.v1.push_request"
    static let stateType = "support.chat.v1.push"
    static let version = 1

    /// The script the app runs in the chat frame. Only booleans are spliced in; no host or page text ever is.
    static func script(for state: BusymatePushState) -> String {
        "window.postMessage({type:\"\(stateType)\",v:\(version),granted:\(state.granted),registered:\(state.registered),on:\(state.on)},location.origin);"
    }
}
