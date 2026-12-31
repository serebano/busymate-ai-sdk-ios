# Busymate AI SDK for iOS — 1.2.0

## What it is for

This repository is for developers of **iPhone and iPad apps**. With it, your app shows your Busymate AI assistant's chat inside its own window. People ask in your app; the assistant answers from what you gave it about your business, and your team can take over the conversation. If your users sign in to your app, the chat can know who they are.

You need a Busymate AI workspace. [Try it with your website address](https://busymate.ai/try?utm_source=github&utm_medium=readme&utm_campaign=busymate-ai-sdk-ios), without signing up.

## What is in it

Official independent iOS source package for Busymate AI hosted chat. Install once in your app; hosted chat receives web updates independently.

## Install with Swift Package Manager

In Xcode, File → Add Package Dependencies, use:

`https://github.com/serebano/busymate-ai-sdk-ios.git`

Choose **Exact Version 1.2.0** and add the `BusymateAI` product to your app target. Requires iOS 15+ and Swift tools 5.9+ (Swift 5 language mode). In a package manifest:

```swift
.package(url: "https://github.com/serebano/busymate-ai-sdk-ios.git", exact: "1.2.0")
// In your target's dependencies:
.product(name: "BusymateAI", package: "busymate-ai-sdk-ios")
```

`import BusymateAI`. Use `BusymateBridge` (identity wire v2, immutable build 2.0.0) plus `BusymateMicrophone` (adapter 1.0.1). Existing v1 integrations can retain `BusymateAIWebViewBridge`; do not install both identity handlers on the same chat.

## Integrate

The [combined UIKit example](Examples/ChatViewController.swift) compiles against the package and injects your current-account reader and authenticated-backend mint function. It installs both bridges before loading the tenant's actual HTTPS chat URL, forwards WebKit media permission and handles renderer termination. Add [NSMicrophoneUsageDescription and NSCameraUsageDescription](Examples/Info.plist) to your app target and localize them. The chat's attach (+) button opens WebKit's own menu (Photo Library, Take Photo, Choose Files) with no delegate code; **without NSCameraUsageDescription iOS terminates your app when the user picks Take Photo** ([attachments](docs/configuration.md#attachments-the--button)).

1. Read [identity and authentication](docs/identity.md).
2. Configure the [complete SDK reference](docs/configuration.md).
3. Follow [microphone and voice integration](docs/microphone.md).
4. Add `NSCameraUsageDescription` for the chat's attach menu ([attachments](docs/configuration.md#attachments-the--button)).
5. Show [unread follow-ups in your app](docs/unread.md): a badge on your launcher and a message bubble, also while the chat is closed.
6. Let the assistant speak first on a screen with [openers](docs/openers.md): bubbles, quick replies and a badge on your launcher (on by default; `openers: false` opts out).
7. Load the chat through `BusymateLaunch.chatURL(_:)` so the workspace sees your SDK version and app id ([launch parameters](docs/configuration.md#launch-parameters)).
8. Validate on physical iOS devices using the acceptance checklist; no OS prompt should occur merely on opening chat.

When the user taps microphone or voice, chat asks the native adapter; iOS permission is requested then. Only an OS grant plus an allowed-origin WebKit media grant permits recording. Denial offers Retry; revoked permission is rechecked; cancelled chat cannot start capture after a late reply.

## Unread follow-ups: badge and bubble in your app

The chat page and your app talk over one channel (`window.webkit.messageHandlers.busymate`): the page reports what is unread (`support.chat.v1.unread`) and hands the app an opaque visitor token (`support.chat.v1.identity`, kept in the Keychain); the app asks the page to show the conversation (`support.chat.v1.open`). With the token the SDK also asks the server on start and on every return to the foreground, so the badge works while the chat is closed.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/follow-ups-dark.svg">
  <img src="docs/img/follow-ups-light.svg" width="660" height="290" alt="Three steps. 1: attach(to: webView), the chat button shows a count badge from unread. 2: BusymateTeaserBubble shows the message while the chat is closed. 3: a tap calls openChat() and the chat opens at the message. The ✕ calls dismissTeaser(): the bubble closes, the badge stays.">
</picture>

```swift
Busymate.shared.configure(.init(assistant: "acme"))                 // once, at app start
Busymate.shared.attach(to: webView)                                 // (1) before the chat's first load
Busymate.shared.onOpenChat = { [weak self] in self?.presentChat() } // (3) a tap shows your chat screen

// SwiftUI: (1) button with badge + (2) bubble, bottom trailing
ContentView().busymateLauncher(title: "Acme support")

// UIKit: the same two parts in one view
view.addSubview(BusymateLauncherView(title: "Acme support"))

// Your own UI: Busymate.shared.unread (1), .teaser (2), openChat() (3), dismissTeaser() (✕)
```

| API | |
|---|---|
| `Busymate.shared.unread` / `.unreadPublisher` | `AsyncStream` / Combine publisher of `BusymateUnread { count, preview, at }`. |
| `BusymateDelegate.busymateDidUpdateUnread(_:)` | The same as a delegate call. |
| `Busymate.refreshUnread()` | Asks `POST /api/chat/unread`; automatic on configure and on app foreground. |
| `BusymateLauncherButton`, `BusymateTeaserBubble`, `BusymateLauncher` | SwiftUI launcher with count badge, follow-up bubble (✕ leaves the message unread), both. UIKit: `BusymateLauncherButtonView`, `BusymateTeaserBubbleView`, `BusymateLauncherView`. |
| `Busymate.shared.openChat()`, `dismissTeaser()`, `chatDidClose()`, `reset()` | For your own launcher UI and lifecycle. |

Only Busymate's chat origins for your assistant (plus exact origins you list) are heard, every message is schema-checked, unknown types are dropped, and the token is never logged. Full guide: [docs/unread.md](docs/unread.md).

## Run the example app

Open `example-app/BusymateSDKExample.xcodeproj`, select `BusymateSDKExample` and an iOS Simulator/device, and run. It consumes this actual SDK as a local Swift package. See the [full demo guide](example-app/README.md) for Settings, real guest chat, identity backend integration, microphone enable/disable, callbacks, lifecycle and device acceptance checks. Build with `bash example-app/scripts/build.sh`; test with `bash example-app/scripts/test-config.sh`.

The default guest chat is `https://busymate.ai/chat/w/demos?channel=ios`. Your workspace owns hosted voice/history/knowledge/tools/handoff availability; native configuration does not fabricate backend capabilities or authenticate merely from an account ID.

## Download the adapter

`BusymateMicrophone.swift` (microphone adapter 1.0.1, wire 1) and `BusymateFiles.swift` (files check 1.0.0; the microphone adapter calls it) ship in this SDK and are attached to every GitHub release, with `SHA256SUMS`:

- Latest release: https://github.com/serebano/busymate-ai-sdk-ios/releases/latest/download/BusymateMicrophone.swift
- Pinned, SDK 1.2.0: https://github.com/serebano/busymate-ai-sdk-ios/releases/download/1.2.0/BusymateMicrophone.swift and https://github.com/serebano/busymate-ai-sdk-ios/releases/download/1.2.0/BusymateFiles.swift
- Checksums: https://github.com/serebano/busymate-ai-sdk-ios/releases/download/1.2.0/SHA256SUMS (`shasum -a 256 -c SHA256SUMS --ignore-missing`)

This repository and its releases are the only source of the adapter. busymate.ai no longer publishes adapter copies; its legacy `https://busymate.ai/sdk/microphone/1.0.0/` files stay frozen for existing integrations.

## Versions and ownership

Platform distribution 1.2.0 is distinct from identity wire 2/build 2.0.0, microphone wire 1/adapter 1.0.1, files check 1.0.0, launch 1.0.0 and unread 1.0.0. [Release manifest](release-manifest.json) pins unchanged source hashes. This repository is canonical for iOS SDK releases. Official rendered developer documentation is hosted on [busymate.ai](https://busymate.ai/docs/guides/mobile-in-app-support?utm_source=github&utm_medium=readme&utm_campaign=busymate-ai-sdk-ios). Frozen web/shared contracts remain owned by the hosted product; do not modify old native source bytes.

Run `bash scripts/check-ios.sh` on an Xcode-equipped macOS host. This builds the package for iOS Simulator and typechecks the consumer sample. It does not certify physical OS permission dialogs, app-store publication or your backend integration. See [changelog](CHANGELOG.md) and [v2 wire contract](CONTRACT-v2.md).

## Release process

Every release attaches each `adapterAssets` file from [release-manifest.json](release-manifest.json) under its basename (`BusymateMicrophone.swift`) plus `SHA256SUMS` covering every attached asset. `python3 scripts/verify-release.py` checks the manifest version, the pinned source hashes and the adapter asset list.

Openers integration details: [screen targeting, Testing previews, caps, sound and private-answer handling](docs/openers.md). Use `setScreen("Plans")` for Console target `screen:Plans`; clear the screen when leaving it.

## Part of Busymate AI

[Busymate AI](https://busymate.ai?utm_source=github&utm_medium=readme&utm_campaign=busymate-ai-sdk-ios) gives a business its own AI assistant. It answers customers on the website, in messaging apps, by email and inside the business's own apps, and hands over to a person when one is needed. The product itself is closed source; these are its public repositories:

- **Start here:** [busymate-ai](https://github.com/serebano/busymate-ai), with what the product is, issues and discussions
- **SDKs:** [Web](https://github.com/serebano/busymate-ai-sdk-web) · **iOS** (this one) · [Android](https://github.com/serebano/busymate-ai-sdk-android) · [macOS](https://github.com/serebano/busymate-ai-sdk-macos) · [Windows](https://github.com/serebano/busymate-ai-sdk-windows) · [Linux](https://github.com/serebano/busymate-ai-sdk-linux) · [Electron](https://github.com/serebano/busymate-ai-sdk-electron) · [Tauri](https://github.com/serebano/busymate-ai-sdk-tauri) · [Verify](https://github.com/serebano/busymate-ai-sdk-verify)
- **Plugins for AI apps:** [Claude](https://github.com/serebano/busymate-ai-plugin-anthropic) · [ChatGPT and Codex](https://github.com/serebano/busymate-ai-plugin-openai)
- **Integrations and apps:** [Shopify app](https://github.com/serebano/busymate-ai-connector-shopify) · [Desktop app downloads](https://github.com/serebano/busymate-ai-desktop)

[Documentation](https://busymate.ai/docs?utm_source=github&utm_medium=readme&utm_campaign=busymate-ai-sdk-ios) · [SDK overview](https://busymate.ai/docs/guides/sdks?utm_source=github&utm_medium=readme&utm_campaign=busymate-ai-sdk-ios) · [Report a problem](https://github.com/serebano/busymate-ai/issues/new/choose)

## License

[MIT](LICENSE)
