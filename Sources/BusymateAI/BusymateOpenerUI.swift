import SwiftUI
import UIKit

// Busymate AI — the built-in opener bubbles (openers 1.0.0).
//
// SwiftUI: `BusymateOpenerBubbles` (also part of `BusymateLauncher`, which draws it above the launcher button).
// UIKit:   `BusymateOpenerBubblesView`.
//
// One to three message bubbles slide in one after the other, then the quick replies as capsule buttons, with a
// ✕ that closes them. They follow the system the way the follow-up bubble does: tint colour, materials, light and
// dark, Dynamic Type, Reduce Motion, VoiceOver. They draw nothing while there is no opener to show.
// Prefer your own UI? Draw it from `Busymate.shared.openers` and call `tapOpenerReply(_:)` / `openChat()`.

/// The opener's messages as bubbles with its quick replies. Tap a bubble: the chat opens with the opener in the thread.
/// Tap a reply: the same, and the reply is the first message. ✕ closes the bubbles (the badge stays).
@available(iOS 15.0, *)
public struct BusymateOpenerBubbles: View {
    @ObservedObject private var busymate = Busymate.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var revealed = 0
    @State private var contentHeight: CGFloat = 1

    private let title: String?
    private let maxWidth: CGFloat
    private let fixed: BusymateOpener?
    private let onOpen: (() -> Void)?

    /// - Parameters:
    ///   - title: the small heading (your assistant's name); nil uses `Busymate.shared.strings.openerTitle`.
    ///   - maxWidth: the bubbles never grow wider than this.
    ///   - opener: a fixed opener to show (previews, your own source); nil follows `Busymate.shared.opener`.
    ///   - onOpen: replaces the default tap on a bubble (`Busymate.shared.openChat()`).
    public init(title: String? = nil, maxWidth: CGFloat = 320, opener: BusymateOpener? = nil, onOpen: (() -> Void)? = nil) {
        self.title = title
        self.maxWidth = maxWidth
        self.fixed = opener
        self.onOpen = onOpen
    }

    public var body: some View {
        let current = fixed ?? busymate.opener
        Group {
            if let current, !current.smallScreenBadgeOnly || UIDevice.current.userInterfaceIdiom == .pad {
                ScrollView(.vertical) {
                    stack(current)
                        .padding(4)
                        .background(GeometryReader { proxy in Color.clear.preference(key: BusymateOpenerHeight.self, value: proxy.size.height) })
                }
                    .modifier(BusymateUnclippedScroll())
                    .id(current.id)
                    .frame(maxWidth: maxWidth + 8)
                    .frame(height: min(contentHeight, UIScreen.main.bounds.height * 0.65))
                    .onPreferenceChange(BusymateOpenerHeight.self) { contentHeight = max(1, $0) }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity))
                    .onAppear { reveal(current) }
            }
        }
        .animation(current == nil ? nil : (reduceMotion ? .easeInOut(duration: 0.15) : .spring(response: 0.36, dampingFraction: 0.8)), value: current)
        .onChange(of: current?.id) { _ in
            revealed = 0
            if let current { reveal(current) }
        }
    }

    /// Show the bubbles one after the other (all at once with Reduce Motion), then the quick replies.
    private func reveal(_ opener: BusymateOpener) {
        guard revealed == 0 else { return }
        if reduceMotion { revealed = opener.messages.count + 1; return }
        for index in 0...opener.messages.count {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.32 * Double(index)) {
                withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { revealed = max(revealed, index + 1) }
            }
        }
    }

    private func open() { if let onOpen { onOpen() } else { busymate.openChat() } }
    private func dismiss() { busymate.dismissOpener() }

    private func stack(_ opener: BusymateOpener) -> some View {
        let strings = busymate.strings
        let heading = title ?? strings.openerTitle
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return VStack(alignment: .trailing, spacing: 8) {
            ForEach(Array(opener.messages.enumerated()), id: \.offset) { index, message in
                if revealed > index {
                    ZStack(alignment: .topTrailing) {
                        Button(action: open) {
                            VStack(alignment: .leading, spacing: 2) {
                                if index == 0 {
                                    Text(heading)
                                        .font(.footnote.weight(.semibold))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                                Text(message)
                                    .font(.subheadline)
                                    .foregroundColor(.primary)
                                    .lineLimit(typeSize.isAccessibilitySize ? 8 : 5)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.leading, 14)
                            .padding(.vertical, 11)
                            .padding(.trailing, index == 0 ? 44 : 14)
                            .frame(maxWidth: maxWidth, alignment: .leading)
                            .background(shape.fill(.regularMaterial))
                            .contentShape(shape)
                        }
                        .buttonStyle(BusymatePressStyle(scale: 0.98))
                        .accessibilityLabel(index == 0 ? "\(heading): \(message)" : message)
                        .accessibilityHint(strings.openerHint)
                        .accessibilityAction(named: Text(strings.dismiss), dismiss)
                        if index == 0 {
                            Button(action: dismiss) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.secondary)
                                    .frame(width: 24, height: 24)
                                    .background(Circle().fill(Color(.tertiarySystemFill)))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(BusymatePressStyle(scale: 0.9))
                            .accessibilityLabel(strings.dismiss)
                        }
                    }
                    .modifier(BusymateBubbleElevation(shape: shape))
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            if revealed > opener.messages.count, !opener.quickReplies.isEmpty {
                replies(opener)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: maxWidth, alignment: .trailing)
    }

    private func replies(_ opener: BusymateOpener) -> some View {
        BusymateFlowLayout(spacing: 8) {
            ForEach(Array(opener.quickReplies.enumerated()), id: \.offset) { index, reply in
                Button {
                    if fixed == nil { busymate.tapOpenerReply(index) } else { open() }
                } label: {
                    Text(reply)
                        .font(.subheadline.weight(.medium))
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.systemBackground)))
                        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.accentColor.opacity(0.5), lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .modifier(BusymateBubbleElevation(shape: RoundedRectangle(cornerRadius: 22, style: .continuous), ring: false))
                }
                .buttonStyle(BusymatePressStyle(scale: 0.96))
                .accessibilityHint(busymate.strings.openerReplyHint)
            }
        }
    }
}

/// Wraps its children onto new lines, trailing-aligned, like chips.
@available(iOS 16.0, *)
private struct BusymateWrapLayout: Layout {
    var spacing: CGFloat
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? 320, subviews: subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }
    private func arrange(width: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var rows: [[(Int, CGSize)]] = [[]]
        var x: CGFloat = 0
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width { rows.append([]); x = 0 }
            rows[rows.count - 1].append((index, size))
            x += size.width + spacing
        }
        var frames = [CGRect](repeating: .zero, count: subviews.count)
        var y: CGFloat = 0
        var maxWidth: CGFloat = 0
        for row in rows where !row.isEmpty {
            let rowWidth = row.reduce(0) { $0 + $1.1.width } + spacing * CGFloat(row.count - 1)
            var originX = max(0, width - rowWidth)
            let height = row.map { $0.1.height }.max() ?? 0
            for (index, size) in row {
                frames[index] = CGRect(x: originX, y: y, width: size.width, height: size.height)
                originX += size.width + spacing
            }
            maxWidth = max(maxWidth, rowWidth)
            y += height + spacing
        }
        return (frames, CGSize(width: min(width, maxWidth), height: max(0, y - spacing)))
    }
}

/// iOS 16+: wrapped chips. iOS 15: one trailing-aligned column (the Layout protocol starts in iOS 16).
@available(iOS 15.0, *)
private struct BusymateFlowLayout<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content
    init(spacing: CGFloat, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }
    var body: some View {
        if #available(iOS 16.0, *) {
            BusymateWrapLayout(spacing: spacing) { content() }
        } else {
            VStack(alignment: .trailing, spacing: spacing) { content() }
        }
    }
}

/// UIKit: the opener bubbles. Its intrinsic size is zero while there is nothing to show.
@available(iOS 15.0, *)
public final class BusymateOpenerBubblesView: BusymateHostedView {
    public init(title: String? = nil, maxWidth: CGFloat = 320, onOpen: (() -> Void)? = nil) {
        super.init(AnyView(BusymateOpenerBubbles(title: title, maxWidth: maxWidth, onOpen: onOpen)))
    }
}

struct BusymateOpenerHeight: PreferenceKey {
    static var defaultValue: CGFloat = 1
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
