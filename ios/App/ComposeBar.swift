import Foundation
import WaypostKit

enum ComposeRules {
    /// Whether the field of the feed is writing to one person, which turns it dashed.
    static func isPrivate(_ draft: String) -> Bool {
        draft.range(of: #"^/msg \S+ "#, options: .regularExpression) != nil
    }
}

/// What the red row above a field says.
enum ComposeProblem: Equatable {
    case unsupported
    case overLimit(Int)
    case tooLong
    /// Too fast, with a countdown running.
    case tooFast
    /// Too fast, and the server did not say how long to wait.
    case tryLater

    /// Nothing while offline, which the field itself already says.
    init?(
        message: OutgoingMessage?, offline: Bool, secondsLeft: Int, rejection: Rejection?, limit: Int
    ) {
        if offline { return nil }
        // Counted like the server does.
        var over = 0
        switch message {
        case .unsupportedCommand:
            self = .unsupported
            return
        case .chat(let text), .msg(_, let text): over = text.utf16.count - limit
        case nil: break
        }
        if over > 0 {
            self = .overLimit(over)
        } else if secondsLeft > 0 {
            self = .tooFast
        } else if rejection == .rateLimited {
            self = .tryLater
        } else if rejection == .tooLong {
            self = .tooLong
        } else {
            return nil
        }
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// Draws again each second while a wait runs, because nothing else announces that time passes.
struct Countdown<Content: View>: View {
    let outbox: Outbox
    @ViewBuilder let content: (Int) -> Content

    var body: some View {
        if let until = outbox.availableAt {
            // `ios/App` has a `TimelineView` of its own.
            SwiftUI.TimelineView(.periodic(from: until.addingTimeInterval(-60), by: 1)) { _ in
                content(outbox.secondsLeft)
            }
        } else {
            content(0)
        }
    }
}

/// The field and send button below the feed, a conversation or a new private message.
struct ComposeBar: View {
    let model: TimelineModel
    /// Whose draft this is.
    let key: DraftKey
    /// What the button would send now.
    let message: OutgoingMessage?
    let isPrivate: Bool
    let placeholder: Text
    let identifier: String
    var focused: FocusState<Bool>.Binding
    let send: () -> Void

    @Environment(\.palette) private var palette

    private var offline: Bool { model.link == .offline }

    private var draft: Binding<String> {
        Binding(
            get: { model.outbox.draft(for: key) },
            set: { model.outbox.setDraft($0, for: key) })
    }

    var body: some View {
        VStack(spacing: 0) {
            problem
            HStack(spacing: Metrics.small) {
                field
                Countdown(outbox: model.outbox) { button(secondsLeft: $0) }
            }
            .padding(.horizontal, Metrics.edge)
            .padding(.top, Metrics.small)
            .padding(.bottom, Metrics.bubblePadding)
            // Only the field: the red row has to grow with the text size.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
        .background(palette.ground.color)
        // A wait ends without anything changing, which would leave the button locked.
        .task(id: model.outbox.availableAt) {
            let seconds = model.outbox.secondsLeft
            guard seconds > 0 else { return }
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { model.outbox.availableAt = nil }
        }
    }

    private var field: some View {
        let words = offline ? Text("Offline") : placeholder
        // The design's placeholder is the text color at 75%, far darker than the system's.
        let faded = (offline ? palette.muted : palette.ink).color.opacity(0.75)
        return HStack(spacing: Metrics.small) {
            if isPrivate && !offline {
                IconView(.message, size: 20, weight: 2.2)
            }
            if offline {
                IconView(.offline, size: 20, weight: 2.2).foregroundStyle(palette.muted)
            }
            TextField(text: draft, prompt: words.foregroundStyle(faded)) { words }
            .focused(focused)
            .submitLabel(.send)
            .onSubmit(send)
            .disabled(offline)
            .accessibilityIdentifier(identifier)
        }
        .padding(.horizontal, Metrics.edge)
        .frame(minHeight: Metrics.field)
        .foregroundStyle(offline ? palette.muted : palette.ink)
        .background((isPrivate && !offline ? palette.surface : palette.chrome).color, in: Capsule())
        .overlay {
            if isPrivate && !offline {
                Capsule().strokeBorder(
                    palette.accentText.color,
                    style: StrokeStyle(lineWidth: Metrics.dashedLine, dash: [6, 4])
                )
                .allowsHitTesting(false)
            }
        }
    }

    private func button(secondsLeft: Int) -> some View {
        let ready = secondsLeft == 0 && message.map(model.canSend) == true
        let fill = ready ? (isPrivate ? palette.pmSend : palette.accent) : palette.chrome
        let ink =
            ready
            ? (isPrivate ? palette.pmSendInk : palette.accentInk)
            : secondsLeft > 0 ? palette.ink : palette.muted
        return Button(action: send) {
            Group {
                if secondsLeft > 0 {
                    Text(verbatim: "\(secondsLeft)").font(.system(.body, design: .rounded, weight: .bold))
                        .monospacedDigit()
                } else if model.sending {
                    Spinner()
                } else {
                    IconView(.send, size: 22, weight: 2.6)
                }
            }
            .foregroundStyle(ink)
            .frame(width: Metrics.field, height: Metrics.field)
            .background(fill.color, in: Circle())
        }
        .buttonStyle(.steady)
        .disabled(!ready)
        .accessibilityLabel(secondsLeft > 0 ? Text("Send in \(secondsLeft) s") : Text("Send"))
    }

    @ViewBuilder private var problem: some View {
        Countdown(outbox: model.outbox) { secondsLeft in
            let problem = ComposeProblem(
                message: message, offline: offline, secondsLeft: secondsLeft,
                rejection: model.outbox.rejection(for: key), limit: TimelineModel.limit)
            if let problem {
                ErrorNotice(text(of: problem))
                    .padding(.horizontal, Metrics.edge)
                    .padding(.top, Metrics.small)
                    .padding(.bottom, Metrics.tight)
            }
        }
    }

    private func text(of problem: ComposeProblem) -> Text {
        switch problem {
        case .unsupported: Text("Only /msg works here")
        case .overLimit(let count): Text("\(count) over the limit")
        case .tooLong: Text("The message is too long")
        case .tooFast: Text("Sending too fast, wait a moment")
        case .tryLater: Text("Too many tries, try again later")
        }
    }
}
#endif
