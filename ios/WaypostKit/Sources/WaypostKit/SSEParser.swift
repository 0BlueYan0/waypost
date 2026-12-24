import Foundation

enum SSEParser {
    /// Each `data:` line is a whole event. `URLSession` drops the blank lines that end an SSE
    /// event, so nothing may depend on them. Returns `nil` for comments and unreadable lines:
    /// failing on one would make every reconnect fail on it again.
    static func parse(_ line: String) -> ReceivedEvent? {
        guard line.hasPrefix("data:") else { return nil }
        // JSON allows the space after the colon and a trailing carriage return.
        return try? JSONDecoder().decode(ReceivedEvent.self, from: Data(line.dropFirst(5).utf8))
    }
}
