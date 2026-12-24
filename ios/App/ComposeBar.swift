import SwiftUI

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
    }

    @ViewBuilder private var problem: some View {
        Group {
            if model.unsupported {
                Label("Only /msg works here", systemImage: "exclamationmark.circle")
            } else if model.overLimit > 0 {
                Label("\(model.overLimit) over the limit", systemImage: "exclamationmark.circle")
            } else if let error = model.sendError {
                switch error {
                case .unknownPlayer(let name):
                    Label("No player named \(name)", systemImage: "person.fill.questionmark")
                case .tooLong:
                    Label("The message is too long", systemImage: "exclamationmark.circle")
                case .rateLimited:
                    Label("Sending too fast", systemImage: "hourglass")
                case .failed:
                    Label("Not sent", systemImage: "exclamationmark.circle")
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(.red)
    }

    private func send() {
        Task { await model.send() }
    }
}
