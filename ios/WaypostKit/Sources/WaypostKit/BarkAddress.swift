import Foundation

/// The address a phone has at Bark, out of whatever Bark has copied.
public enum BarkAddress {
    /// `https://host/key`, from an address with more behind the key or from one of the commands
    /// on the home page of Bark. `nil` if there is none.
    public static func find(in text: String) -> String? {
        // Only the first address counts. A later one can be that of a picture.
        guard let first = text.firstMatch(of: #/(?:^|[^A-Za-z0-9])([Hh][Tt][Tt][Pp][Ss]?:\/\/)/#) else {
            return nil
        }
        let address = #/[Hh][Tt][Tt][Pp][Ss]://([^\s/?#@'"\\]+)/([A-Za-z0-9_\-]+)(?=$|[\s/?#'"\\])/#
        guard let found = text[first.1.startIndex...].prefixMatch(of: address) else { return nil }
        var key = found.2
        // The example with JSON names the key apart from the address.
        if key == "push" {
            guard let named = text.firstMatch(of: #/"device_key"\s*:\s*"([A-Za-z0-9_\-]+)"/#)
            else { return nil }
            key = named.1
        }
        // What Bark writes before it has a key.
        return key == "YOUR_KEY" ? nil : "https://\(found.1)/\(key)"
    }
}
