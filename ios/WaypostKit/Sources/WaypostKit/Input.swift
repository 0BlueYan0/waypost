import Foundation

/// What the text in the compose field asks for.
public enum OutgoingMessage: Equatable, Sendable {
    case chat(String)
    case msg(to: String, text: String)
    /// A command the app cannot run. It must not be sent as chat.
    case unsupportedCommand

    /// Returns `nil` while there is nothing to send yet.
    public static func parse(_ input: String) -> OutgoingMessage? {
        // Pasted text may start with a byte order mark, which would hide a command.
        let visible = input.unicodeScalars.drop {
            $0 == "\u{FEFF}" || CharacterSet.whitespacesAndNewlines.contains($0)
        }
        var trimmed = String(String.UnicodeScalarView(visible))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // Scalars, not characters: a mark after the slash must not turn a command into chat.
        guard let first = trimmed.unicodeScalars.first else { return nil }
        guard first == "/" || first == "\u{FF0F}" else { return .chat(trimmed) }
        // Chinese keyboards type the full-width slash.
        trimmed.unicodeScalars.replaceSubrange(
            trimmed.unicodeScalars.startIndex...trimmed.unicodeScalars.startIndex,
            with: CollectionOfOne("/"))

        let (command, arguments) = splitFirstWord(trimmed)
        // Case matters, as it does in Minecraft.
        guard ["/msg", "/tell", "/w"].contains(command) else { return .unsupportedCommand }
        let (name, text) = splitFirstWord(arguments)
        return name.isEmpty || text.isEmpty ? nil : .msg(to: name, text: text)
    }

    private static func splitFirstWord(_ text: String) -> (String, String) {
        let word = text.prefix { !$0.isWhitespace }
        let rest = text[word.endIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (String(word), rest)
    }
}
