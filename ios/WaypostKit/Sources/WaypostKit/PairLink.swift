import Foundation

/// The link in the pairing QR code, `waypost://pair?u=<public address>&c=<code>`. Anyone can make
/// such a link, so everything in it is checked.
public enum PairLink {
    /// The characters a pairing code is made of.
    public static let alphabet = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")

    public static func parse(_ url: URL) -> (base: URL, code: String)? {
        guard let link = URLComponents(url: url, resolvingAgainstBaseURL: false),
            link.scheme?.lowercased() == "waypost", link.host == "pair",
            let address = link.queryItems?.first(where: { $0.name == "u" })?.value,
            let typed = link.queryItems?.first(where: { $0.name == "c" })?.value,
            let base = httpsAddress(address), let code = code(typed)
        else { return nil }
        return (base, code)
    }

    /// A user name in an address can make it look like another host, as can an encoded slash or
    /// at sign inside the host. A query or fragment would be lost when request paths are added.
    private static func httpsAddress(_ address: String) -> URL? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
            let host = parts.host, !host.isEmpty, !hasEncodedHost(address),
            parts.user == nil, parts.password == nil,
            parts.query == nil, parts.fragment == nil
        else { return nil }
        return URL(string: address)
    }

    /// Looks at the address as written. `percentEncodedHost` also contains `%` for every
    /// international domain.
    private static func hasEncodedHost(_ address: String) -> Bool {
        guard let scheme = address.range(of: "://") else { return true }
        return address[scheme.upperBound...].unicodeScalars
            .prefix { !"/?#".unicodeScalars.contains($0) }
            .contains("%")
    }

    private static func code(_ typed: String) -> String? {
        let characters = typed.filter { $0 != " " && $0 != "-" }
        // Checked before upper-casing, which turns some other letters into ASCII ones.
        guard characters.allSatisfy(\.isASCII) else { return nil }
        let code = characters.uppercased()
        return code.count == 8 && code.allSatisfy(alphabet.contains) ? code : nil
    }
}
