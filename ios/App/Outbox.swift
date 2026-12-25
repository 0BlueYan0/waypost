import Foundation
import Observation
import WaypostKit

/// Where a message is typed.
enum DraftKey: Hashable {
    case feed
    case chat(UUID)
    case newMessage
}

/// Why a message became a bubble.
enum Failure: Equatable {
    /// No answer, or none that says what became of it. The server may still have taken it.
    case undelivered
    /// The server would give the same answer again.
    case rejected
    case unknownPlayer
}

/// A message the server did not take. Only kept while the app runs.
struct FailedMessage: Identifiable, Equatable {
    let id = UUID()
    let message: OutgoingMessage
    /// The receiver of a private message, when the name belongs to a known player.
    let peer: UUID?
    /// Where it was typed, which tells a new private message from one typed on the feed.
    let origin: DraftKey
    var failure: Failure
    /// The newest event when it left, which places this one in time without the phone's clock.
    var after: Int64
}

/// Why the text is still in its field although it was sent.
enum Rejection: Equatable {
    case tooLong
    /// Too fast, and the server did not say how long to wait.
    case rateLimited
}

/// What is on its way out to one server. It outlives the screen's model, so that switching servers
/// or pairing again neither loses a text nor lets a message still on its way be sent twice.
@MainActor @Observable
final class Outbox {
    var sending = false
    var failed: [FailedMessage] = []
    /// From when the server takes messages again.
    var availableAt: Date?
    /// Whom the new private message is for, as typed.
    var newRecipient = ""
    /// Events that already took a bubble away, so that none takes a second one.
    var echoed: Set<Int64> = []
    /// How often the server's numbers started over, and the newest one the last time they did.
    private(set) var restarts = 0
    private(set) var restartedAt: Int64 = 0
    private var drafts: [DraftKey: String] = [:]
    private var rejections: [DraftKey: Rejection] = [:]
    let now: () -> Date

    init(now: @escaping () -> Date = { Date() }) {
        self.now = now
    }

    /// The server's numbers went back, so every number remembered here means something else now.
    /// Only an event after `newest` can be the echo of a bubble that is already there.
    func restart(at newest: Int64) {
        restarts += 1
        restartedAt = newest
        echoed = []
        for index in failed.indices { failed[index].after = newest }
    }

    func draft(for key: DraftKey) -> String { drafts[key] ?? "" }

    func setDraft(_ text: String, for key: DraftKey) {
        guard text != draft(for: key) else { return }
        drafts[key] = text
        rejections[key] = nil
    }

    func rejection(for key: DraftKey) -> Rejection? { rejections[key] }

    func reject(_ key: DraftKey, _ rejection: Rejection?) { rejections[key] = rejection }

    /// Whole seconds until sending works again, 0 when it does. Nothing announces the change, so a
    /// screen has to ask again each second.
    var secondsLeft: Int {
        availableAt.map { Self.seconds(until: $0, from: now()) } ?? 0
    }

    /// No server asks for more than a minute, so more than that means the clock was set back.
    static func seconds(until date: Date, from now: Date) -> Int {
        min(60, max(0, Int(date.timeIntervalSince(now).rounded(.up))))
    }
}
