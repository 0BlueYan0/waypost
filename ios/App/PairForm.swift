import Foundation
import Observation
import WaypostKit

/// What the pairing form starts with.
struct PairPrefill: Identifiable {
    let id = UUID()
    var address = ""
    var code = ""
}

/// What a text from the clipboard, the code field or the camera is.
enum PairText {
    case link(base: URL, code: String)
    /// Meant as a pairing link, but refused. It holds no code worth taking either.
    case brokenLink
    case other
}

enum PairInput {
    static let codeLength = 8

    /// Typed values go through `PairLink`, so there is one set of rules.
    static func parse(address: String, code: String) -> (base: URL, code: String)? {
        var address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !address.contains("://") { address = "https://" + address }
        var link = URLComponents()
        link.scheme = "waypost"
        link.host = "pair"
        link.queryItems = [URLQueryItem(name: "u", value: address), URLQueryItem(name: "c", value: code)]
        return link.url.flatMap(PairLink.parse)
    }

    /// What can be in the code cells: no character a code never has, and no more than fit.
    static func clean(_ typed: String) -> String {
        // ASCII first: upper-casing turns some other letters into ASCII ones.
        let kept = typed.filter(\.isASCII).uppercased().filter(PairLink.alphabet.contains)
        return String(kept.prefix(codeLength))
    }

    /// The only place that tells a link from other text. It compares bytes: comparing characters
    /// takes some other letters for ASCII ones, and a combining mark hides the colon before it.
    /// With `alone` the link has to be the whole text.
    static func read(_ text: String, alone: Bool = false) -> PairText {
        let bytes = Array(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let lowercased = bytes.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
        guard let start = lowercased.firstRange(of: Array("waypost:".utf8))?.lowerBound,
            start == 0 || !alone
        else { return .other }
        let link = String(decoding: bytes[start...], as: UTF8.self)
        guard let (base, code) = URL(string: link).flatMap(PairLink.parse) else { return .brokenLink }
        return .link(base: base, code: code)
    }

    /// The address a request would go to, however much of the code is typed.
    static func base(of address: String) -> URL? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        // A space inside would be encoded into a host that only fails later.
        guard !address.contains(where: \.isWhitespace) else { return nil }
        let base = parse(address: address, code: "22222222")?.base
        // As the design has it: a public address has a dot. Without this a missing slash in
        // `https:/a.example` would be sent to a host called `https`.
        let labels = base?.host?.split(separator: ".", omittingEmptySubsequences: false) ?? []
        return labels.count > 1 && !labels.contains("") ? base : nil
    }

    /// What is wrong with the two fields, the address first.
    static func problem(address: String, code: String) -> PairFailure? {
        if address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http://") {
            return .needsHTTPS
        }
        if base(of: address) == nil { return .badAddress }
        return code.count < codeLength ? .codeLength : nil
    }
}

enum PairFailure: Equatable {
    case codeExpired, codeLength, badAddress, needsHTTPS
    /// The server says how long to wait.
    case paused
    /// It does not say.
    case tooManyTries
    case notAllowed, unreachable

    init(_ error: any Error) {
        self =
            switch error as? APIError {
            case .codeExpired: .codeExpired
            case .rateLimited(let seconds): seconds == nil ? .tooManyTries : .paused
            case .notAllowed: .notAllowed
            default: .unreachable
            }
    }

    var marksAddress: Bool { self == .badAddress || self == .needsHTTPS }

    /// A wrong code is red all over, a short one where characters are missing.
    func marksCell(_ index: Int, typed: Int) -> Bool {
        self == .codeExpired || (self == .codeLength && index >= typed)
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension PairFailure {
    var message: LocalizedStringKey {
        switch self {
        case .codeExpired: "The pairing code no longer works"
        case .codeLength: "The pairing code has 8 characters"
        case .badAddress: "The address is not valid"
        case .needsHTTPS: "The address has to start with https"
        case .paused: "The server paused pairing, wait a moment"
        case .tooManyTries: "Too many tries, try again later"
        case .notAllowed: "This server does not allow you to use it"
        case .unreachable: "Cannot reach the server"
        }
    }
}
#endif

enum PairPage {
    case scan, code
}

enum CameraState: Equatable {
    /// The permission has not been answered yet.
    case asking
    case ready
    case denied
    /// No scanner on this device, such as the simulator. That is not a refusal.
    case unsupported

    init(supported: Bool, permission: Bool?, available: Bool) {
        self =
            if !supported { .unsupported }
            else if let permission { permission && available ? .ready : .denied }
            else { .asking }
    }
}

/// The state of the pairing screen and everything that decides what it may do.
@MainActor @Observable
final class PairForm {
    /// What is filled in, and what comes back after closing the form during a wait.
    private struct Content: Equatable {
        var address: String
        var code: String
        /// The address of the last QR code, the only one the scan page waits for.
        var scannedBase: URL?
    }

    private(set) var page: PairPage
    /// Only `change` sets it.
    private var content: Content
    var address: String { content.address }
    var code: String { content.code }
    private(set) var busy = false
    /// Whole seconds until this address can be tried again. `refresh` counts it down.
    private(set) var secondsLeft = 0
    /// Grows with every refusal, so the same one said twice is announced twice.
    private(set) var alerts = 0
    private var failure: PairFailure?
    /// SwiftUI also makes forms that it never shows. Those must not touch `held`.
    private var onScreen = false
    private var sending: Task<Void, Never>?

    private let store: ServerStore
    private let deviceName: String
    private let sleep: @MainActor (Int) async -> Void
    private let memory: Memory
    /// Which `store.pairing` this form was opened for.
    private let opened: UUID?

    /// What the forms of one store leave for the next. Kept by store, because the forms of
    /// another know nothing of its waits and would drop the content.
    @MainActor
    private final class Memory {
        /// The content of the form whose server is being waited for. Closing the form must not
        /// lose it, and it is only ever held in memory, until the wait ends: the code is a
        /// secret. Only `keep` fills it.
        var held: Content?
        /// Drops `held` when the wait is over, with or without a form to notice.
        var forgetting: (seconds: Int, task: Task<Void, Never>)?

        private weak var store: ServerStore?
        private static var all: [Memory] = []

        private init(_ store: ServerStore) { self.store = store }

        static func of(_ store: ServerStore) -> Memory {
            all.removeAll { $0.store == nil }
            if let known = all.first(where: { $0.store === store }) { return known }
            let new = Memory(store)
            all.append(new)
            return new
        }
    }

    /// `sleep` takes seconds. The tests give one that they end themselves.
    init(
        store: ServerStore, prefill: PairPrefill, deviceName: String,
        sleep: @escaping @MainActor (Int) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.sleep = sleep
        memory = Memory.of(store)
        self.store = store
        self.deviceName = Self.shortened(deviceName)
        opened = store.pairing?.id
        var content = Content(address: prefill.address, code: PairInput.clean(prefill.code))
        page = !content.address.isEmpty && !content.code.isEmpty ? .code : .scan
        // Pairing again prefills the address only, and the code typed for it comes back too.
        if content.code.isEmpty, let held = memory.held, Self.wait(for: held, in: store) > 0,
            content.address.isEmpty || Self.server(of: content) == Self.server(of: held)
        {
            content.code = held.code
            content.scannedBase = held.scannedBase
            if content.address.isEmpty { content.address = held.address }
        }
        self.content = content
        refresh()
    }

    /// The server takes 64 UTF-16 units, and half a character must not be one of them.
    private static func shortened(_ name: String) -> String {
        var units = 0
        return String(name.prefix { character in
            units += character.utf16.count
            return units <= 64
        })
    }

    /// The server as the store counts waits, however the address is written.
    private static func server(of content: Content) -> String? {
        PairInput.base(of: content.address).map(ServerStore.key)
    }

    private static func wait(for content: Content, in store: ServerStore) -> Int {
        PairInput.base(of: content.address).map(store.pairSecondsLeft) ?? 0
    }

    /// The row under the fields.
    var shown: PairFailure? { secondsLeft > 0 ? .paused : failure }

    var canPair: Bool {
        !busy && secondsLeft == 0 && !code.isEmpty
            && !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the camera looks for codes. After a failure it waits to be asked, or the code
    /// still in front of it would be sent over and over.
    var cameraScans: Bool { page == .scan && !showsScanAction }

    /// Another link has taken over, though this screen may still be up.
    private var replaced: Bool { store.pairing?.id != opened }

    var showsScanAction: Bool { busy || shown != nil }

    func isCellRed(_ index: Int) -> Bool {
        shown?.marksCell(index, typed: code.count) ?? false
    }

    /// Runs after every change and four times a second.
    func refresh() {
        keep()
        let base = page == .scan ? content.scannedBase : PairInput.base(of: address)
        let left = base.map(store.pairSecondsLeft) ?? 0
        // Setting it redraws the screen, even to the same number.
        if left != secondsLeft { secondsLeft = left }
        // The scan page stays stopped after the count: the same code may still be in view, so
        // only "Scan again" starts it.
        if page == .scan, left > 0, failure != .paused { failure = .paused }
    }

    /// The only place that fills `held`. It asks the store and not what happened before, so it
    /// makes no difference how the content or the wait came to be.
    private func keep() {
        if let held = memory.held, Self.wait(for: held, in: store) == 0 { memory.held = nil }
        let seconds = Self.wait(for: content, in: store)
        guard onScreen, !replaced, seconds > 0 else { return }
        if memory.held == nil || memory.forgetting?.seconds != seconds {
            memory.forgetting?.task.cancel()
            let task = Task { [sleep, memory] in
                await sleep(seconds)
                // A newer wait has its own task.
                if !Task.isCancelled { memory.held = nil }
            }
            memory.forgetting = (seconds, task)
        }
        memory.held = content
    }

    /// The only place that changes the content.
    private func change(address: String? = nil, code: String? = nil, scannedBase: URL? = nil) {
        var new = content
        if let address { new.address = address }
        if let code { new.code = PairInput.clean(code) }
        if let scannedBase { new.scannedBase = scannedBase }
        guard !busy, new != content else { return }
        content = new
        failure = nil
        refresh()
    }

    func show(_ page: PairPage) {
        guard !busy, page != self.page else { return }
        self.page = page
        failure = nil
        refresh()
    }

    func edit(address: String) {
        change(address: address)
    }

    /// What the code field holds, which can be a whole link pasted into it.
    func type(code: String) {
        switch PairInput.read(code) {
        case .link(let base, let code): change(address: base.absoluteString, code: code)
        case .brokenLink: break
        case .other: change(code: code)
        }
    }

    /// The same as typing, but a text without a single usable character does not empty the field.
    func paste(_ text: String?) {
        guard let text, !PairInput.clean(text).isEmpty else { return }
        type(code: text)
    }

    func scanAgain() {
        failure = nil
        refresh()
    }

    func open() {
        onScreen = true
        refresh()
    }

    /// The screen went away: whatever is being sent is given up.
    func close() {
        onScreen = false
        sending?.cancel()
    }

    /// The close button. The screen is gone only after its animation, too late to cancel.
    func dismiss() {
        close()
        store.pairing = nil
    }

    /// A QR code the camera read. Scanning is the whole confirmation, so it is sent at once.
    func scanned(_ text: String) async {
        // As nothing is asked, a code that other cameras show as something else must not count.
        guard cameraScans, case .link(let base, let code) = PairInput.read(text, alone: true)
        else { return }
        change(address: base.absoluteString, code: code, scannedBase: base)
        await submit()
    }

    /// Returns when the request is over. The request has a task of its own, so that `close`
    /// reaches it whether a press or the camera started it.
    func submit() async {
        refresh()
        guard onScreen, !busy, !replaced else { return }
        guard secondsLeft == 0 else {
            alerts += 1
            return
        }
        failure = PairInput.problem(address: address, code: code)
        guard failure == nil, let link = PairInput.parse(address: address, code: code) else {
            failure = failure ?? .badAddress
            alerts += 1
            return
        }
        // Before the first suspension, so a second press finds it set.
        busy = true
        let request = Task { await send(to: link.base, code: link.code) }
        sending = request
        await request.value
    }

    private func send(to base: URL, code: String) async {
        defer { busy = false }
        do {
            try await store.pair(base: base, code: code, deviceName: deviceName)
            memory.held = nil
        } catch {
            // Given up by the close button or by another link: there is nothing to say.
            guard !Task.isCancelled, !replaced else { return }
            let reason = PairFailure(error)
            // The store knows about a pause, and `refresh` asks it.
            if reason != .paused { failure = reason }
            refresh()
            alerts += 1
        }
    }
}
