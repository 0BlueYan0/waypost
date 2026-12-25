import Foundation

/// Traditional Chinese for common vanilla deaths and advancements, from
/// `protocol/game-text.zh-Hant.json`. Anything missing is shown in the English the server sent.
enum GameText {
    /// `players` are the names seen in the timeline. An argument that is one of them is never
    /// translated as a mob.
    static func death(key: String?, args: [String]?, text: String, players: Set<String>) -> String {
        guard let key, let template = deaths[key] else { return text }
        let args = (args ?? []).enumerated().map { index, argument in
            index > 0 && !players.contains(argument) ? mobs[argument] ?? argument : argument
        }
        return fill(template, args) ?? text
    }

    static func advancement(key: String?, text: String) -> String {
        key.flatMap { advancements[$0] } ?? text
    }

    /// One pass over the template, so a `%` inside an argument is only text. Returns `nil` when
    /// the template asks for more arguments than there are.
    private static func fill(_ template: String, _ args: [String]) -> String? {
        var result = ""
        var rest = Substring(template)
        while let found = rest.range(of: #"%[1-9]\$s"#, options: .regularExpression) {
            let digit = rest[rest.index(after: found.lowerBound)].wholeNumberValue ?? 0
            guard digit >= 1, digit <= args.count else { return nil }
            // Chinese is written without spaces, unlike the names the templates make room for.
            let argument = args[digit - 1]
            var head = rest[..<found.lowerBound]
            var tail = rest[found.upperBound...]
            if head.last == " ", isChinese(argument.first) { head = head.dropLast() }
            if tail.first == " ", isChinese(argument.last) { tail = tail.dropFirst() }
            result += String(head) + argument
            rest = tail
        }
        return result + String(rest)
    }

    private static func isChinese(_ character: Character?) -> Bool {
        character?.unicodeScalars.first?.properties.isIdeographic ?? false
    }

    /// The tables by translation key, mobs by their English name. The mod reads the same file for
    /// its notifications, so both show the same words.
    struct Tables: Decodable, Sendable {
        var deaths: [String: String] = [:]
        var mobs: [String: String] = [:]
        var advancements: [String: String] = [:]
    }

    /// A table that cannot be read leaves the English of the server, which is better than a crash.
    static func tables(at url: URL?) -> Tables {
        guard let url, let data = try? Data(contentsOf: url),
            let tables = try? JSONDecoder().decode(Tables.self, from: data)
        else { return Tables() }
        return tables
    }

    private static let shared = tables(
        at: Bundle.main.url(forResource: "game-text.zh-Hant", withExtension: "json"))

    static var deaths: [String: String] { shared.deaths }
    static var mobs: [String: String] { shared.mobs }
    static var advancements: [String: String] { shared.advancements }
}
