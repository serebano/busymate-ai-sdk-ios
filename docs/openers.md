# Openers: the assistant speaks first in your app

When a person lands on a screen of your app, the assistant can already have said hello: one to three short bubbles above your chat launcher, a count badge, and quick replies. A tap opens the chat with those messages already in the thread; a tapped reply is the person's first message. You choose per screen what it says in your Console (**Openers**), as fixed text or written by the assistant from your knowledge.

## At a glance

- **You get:** bubbles, quick replies and a badge on your chat button, for the screen the person is on.
- **You do:** openers are on by default; call `setScreen` when a screen appears, and load the chat through `Busymate.shared.chatURL(_:)`.
- **On by default, zero cost when off:** every workspace has openers on in its Console; a workspace with no live opener answers 204 (one small request per screen at most, kept for the launch). With `openers: false` the SDK makes no opener request, runs no timer and keeps no opener state.

```swift
Busymate.shared.configure(.init(assistant: "acme"))   // once, at app start (openers are on by default; `openers: false` opts out)
Busymate.shared.setScreen("Plans")                                    // when a screen appears (onAppear / viewDidAppear)

// SwiftUI: button + badge + follow-up bubble + opener bubbles, bottom trailing
ContentView().busymateLauncher(title: "Acme")

// Load the chat through the SDK so a tapped opener starts the thread:
Busymate.shared.onOpenChat = { [weak self] in
    if let url = Busymate.shared.seededChatURL(chatURL) { self?.webView.load(URLRequest(url: url)) }  // only after a tap on an opener
    self?.presentChat()
}
// First load: webView.load(URLRequest(url: Busymate.shared.chatURL(chatURL)))
```

## How it works

1. `setScreen("Plans")` tells the SDK which screen the person is on. A key is at most 120 characters of letters, digits, space and `_ . / : -`; anything else means "no screen". Calling it again with the same key does nothing.
2. With openers on, the SDK asks the chat origin once per screen and language, with the visitor token the unread feature already keeps: `GET /api/openers/v1?a=<assistant>&p=<screen>&l=<language>&r=<returning 0|1>&s=ios`. `204` means this screen has no opener. Reusable public answers are kept in memory for up to five minutes, bounded to 32 entries and separated by visitor, screen, language and visit count.
3. The opener's trigger runs: `delay` waits that many seconds (0 to 60) on the screen. A phone shows `scroll` and `exit` triggers at once.
4. The caps decide whether it shows (below). When it does, the bubbles slide in one after the other, then the quick replies. The badge shows the number of bubbles.
5. A tap on a bubble or the launcher opens the chat with `opener=<id>.<render>` on its address; a tap on a quick reply adds `reply=<index>`. The chat starts the thread with the opener's messages and the reply as the first message from the person.

Changing screen hides the bubbles of the previous one (no event) and starts over for the new one.

## Caps

Defaults match the Console's, and the SDK keeps them on the device: **one opener per app launch, three per rolling 7 days, and 7 quiet days after the person closes one with ✕**.

```swift
Busymate.shared.configure(.init(assistant: "acme", openers: true,
                                openerLimits: .init(perVisit: 1, perWeek: 3, quietDaysAfterDismiss: 7)))
```

A waiting follow-up wins: while a follow-up is unread (its bubble and badge show), the opener is held back and shows when the follow-up is read, if the caps still allow.

## Built-in bubbles

`BusymateLauncher` / `.busymateLauncher()` already include them. Place them yourself:

```swift
BusymateOpenerBubbles(title: "Acme")      // SwiftUI; draws nothing when there is no opener
BusymateOpenerBubblesView(title: "Acme")  // UIKit
```

- **Tap a bubble:** `Busymate.shared.openChat()` (your `onOpenChat` runs, the opener is seeded into the chat).
- **Tap a quick reply:** `Busymate.shared.tapOpenerReply(index)`: the same, with the reply as the first message.
- **✕:** `Busymate.shared.dismissOpener()` closes the bubbles; **the badge stays until the chat opens** and the quiet days start.
- They use your tint colour, system materials, light and dark, Dynamic Type, Reduce Motion and VoiceOver (every bubble and reply is a button with a hint; "Dismiss" is an action). Replies are 44 pt tall.
- Words: `Busymate.shared.strings.openerTitle`, `.openerHint`, `.openerReplyHint` (and the existing `dismiss`).
- The launcher badge now shows `Busymate.shared.badgeCount`: the unread count, or the opener's bubble count while that is higher.

## Your own UI

```swift
// Swift concurrency
for await opener in Busymate.shared.openers {            // AsyncStream<BusymateOpener?>, current value first; nil = nothing to show
    if let opener { show(opener.messages, replies: opener.quickReplies) } else { hide() }
}
// Combine: Busymate.shared.openerPublisher
// Delegate: func busymateDidUpdateOpener(_ opener: BusymateOpener?)
// SwiftUI: Busymate.shared.opener, Busymate.shared.openerBadge
```

`BusymateOpener`: `id`, `render`, `variantId` (when the workspace compares versions), `messages` (1 to 3), `quickReplies` (0 to 4), `trigger`, `screen`. From your own UI call `Busymate.shared.openChat()` for a bubble, `tapOpenerReply(_:)` for a reply, and `dismissOpener()` for ✕. The SDK reports `shown`, `tapped` and `dismissed` itself; `replied` is credited by the server after an accepted reply, so Console's **Shown** tab and the workspace's learning see your own UI too.

## API

| API | What it does |
|---|---|
| `Configuration(openers:openerLimits:)` | Openers are on by default; `openers: false` opts out. Sets the caps. |
| `Busymate.shared.setScreen(_:)` | The screen the person is on; fetches and schedules its opener. |
| `Busymate.shared.opener`, `.openerBadge`, `.badgeCount` | The opener showing; what it adds to the badge; the badge number. |
| `Busymate.shared.openers`, `.openerPublisher`, `delegate.busymateDidUpdateOpener(_:)` | The same as a stream, a publisher and a delegate call. |
| `Busymate.shared.tapOpenerReply(_:)` | A quick reply was tapped. |
| `Busymate.shared.dismissOpener()` | ✕: close the bubbles, keep the badge. |
| `Busymate.shared.chatURL(_:)` / `seededChatURL(_:)` | The chat address with launch parameters, plus the opener seed after a tap (`seededChatURL` is nil without one). |

## Security and privacy

- Requests go to the chat's own origin over https, with no cookies, an 8 s timeout and redirects refused. They carry the assistant, screen key, language, new/returning, `ios` and the opaque visitor token if the SDK has one. Nothing else leaves the device: no device id, no advertising id.
- The answer is checked: at most 8 KB and valid identifiers. The SDK retains at most 3 messages of 300 characters and 4 replies of 60, removes control characters and rejects invalid required fields.
- Events (`POST /api/openers/v1/event`) are fire and forget, once per presentation, with the opener id, render, variant, screen and event name.
- The caps are kept in `UserDefaults` (timestamps only).
- No new permission, push or background task.

## Check your integration

1. Turn an opener on for a screen in Console (**Openers**; use *testing* mode first).
2. Open that screen: after its delay the bubbles and the badge appear on your launcher.
3. Tap a quick reply: your chat opens with the opener in the thread and the reply as your first message.
4. Relaunch: no second opener within the caps. Tap ✕ instead: the bubbles go, the badge stays, and seven quiet days start.

## Console settings and test mode

The SDK sends named screens as `screen:Plans`; a path such as `/pricing` stays a path. Use the corresponding key in Console targeting. Limits returned by the Console take precedence over SDK defaults, including the per-visit/week caps, quiet period, follow-up priority and small-screen badge-only setting.

Quick replies send a `tapped` event with the reply index. The server records `replied` only after the chat accepts that reply. The selected variant, screen and test marker travel into the seeded chat, keeping Shown and Learning attached to the right opener. Test impressions do not update learning counters.
Use `Configuration(..., openersTesting: true)` to preview a workspace in Testing mode.

Screen transitions include `n`, the number of visits to that screen for this assistant. Repeating the current screen key or refreshing unread does not add a visit; call `setScreen` when navigation changes (including clearing it when leaving a screen). Web counts last for the tab session; native apps persist counts locally. This enables Console rules such as showing on the second visit.

## Private answers and sound

`private: true` and HTTP `private` / `no-store` answers are never kept in the reusable opener cache. Opener message text is never persisted to device/browser storage. Visitor-token changes and sign-out cancel pending text and clear displayed openers, reusable answers and pending seed metadata. Call `Busymate.shared.reset()` when your app signs the user out or changes accounts.

Sound is off by default and enabled only by the Console `sound` setting. The SDK requests a short system UI sound, respecting device audio policy. No new permission is requested.

The native opener stack is bounded to 65% of screen height; the web stack stays inside the available viewport. Longer stacks scroll so all four quick-reply controls remain reachable. Messages support up to 300 characters and replies up to 60.
