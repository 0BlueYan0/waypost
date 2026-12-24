import SwiftUI
import WaypostKit

struct ComposeBar: View {
    @Bindable var model: TimelineModel
    var focused: FocusState<Bool>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            problem
            HStack(spacing: 8) {
                TextField("Message…", text: $model.draft)
                    .textFieldStyle(.roundedBorder)
                    .focused(focused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .accessibilityIdentifier("compose")
                Button(action: send) {
                    if model.sending {
                        ProgressView()
                    } else {
                        Image(systemName: "arrow.up.circle.fill").font(.title)
                    }
                }
                .disabled(!model.canSend)
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        // A wait ends without anything changing, which would leave the button locked.
        .task(id: model.outbox.availableAt) {
            let seconds = model.outbox.secondsLeft
            guard seconds > 0 else { return }
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { model.outbox.availableAt = nil }
        }
    }

    @ViewBuilder private var problem: some View {
        Group {
            if model.unsupported {
                Label("Only /msg works here", systemImage: "exclamationmark.circle")
            } else if model.overLimit > 0 {
                Label("\(model.overLimit) over the limit", systemImage: "exclamationmark.circle")
            } else if model.outbox.secondsLeft > 0 || model.outbox.rejection(for: .feed) == .rateLimited {
                Label("Sending too fast", systemImage: "hourglass")
            } else if model.outbox.rejection(for: .feed) == .tooLong {
                Label("The message is too long", systemImage: "exclamationmark.circle")
            } else if let failed = model.outbox.failed.last {
                // There are no bubbles for failed messages yet: a tap brings the text back.
                Button {
                    model.edit(failed.id, in: .feed)
                } label: {
                    if failed.failure == .unknownPlayer, case .msg(let name, _) = failed.message {
                        Label("No player named \(name)", systemImage: "person.fill.questionmark")
                    } else {
                        Label("Not sent", systemImage: "exclamationmark.circle")
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .font(.footnote)
        .foregroundStyle(.red)
    }

    private func send() {
        Task { await model.send() }
    }
}
