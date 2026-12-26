import Foundation
import Testing
import WaypostKit

struct BarkAddressTests {
    /// What `makeExampleText` in `HomeViewModel.swift` of Bark writes, and the "Copy Address and
    /// Key" of its menu.
    private func copied(_ server: String, _ key: String) -> [String: String] {
        [
            "get": "curl -X GET '\(server)/\(key)/title/body?group=example&ttl=600'",
            "post": """
            curl -X POST \(server)/\(key) \\
              -d "title=title" \\
              -d "body=body" \\
              -d "group=example" \\
              -d "ttl=600"
            """,
            "json": """
            curl -X POST \(server)/push \\
              -H "Content-Type: application/json" \\
              -d '{
                "device_key": "\(key)",
                "title": "title",
                "body": "body",
                "group": "example",
                "ttl": 600
              }'
            """,
            "menu": "\(server)/\(key)",
        ]
    }

    @Test func everythingBarkCopiesHasItsAddress() {
        for server in [
            "https://api.day.app", "https://bark.example:8443", "https://[2606:4700::1111]",
        ] {
            for key in ["AbCdEf123456", "a_b-C9"] {
                for (kind, text) in copied(server, key) {
                    #expect(BarkAddress.find(in: text) == "\(server)/\(key)", "\(kind)")
                    let windows = text.replacingOccurrences(of: "\n", with: "\r\n")
                    #expect(BarkAddress.find(in: windows) == "\(server)/\(key)", "\(kind)")
                }
            }
        }
    }

    @Test func moreAroundTheAddressIsLeftOut() {
        let address = "https://api.day.app/AbCdEf123456"
        for text in [
            " \n\(address)/ \n", "\(address)/推送內容 範例", "\(address)?sound=a", "\(address)#x",
            "HTTPS://api.day.app/AbCdEf123456", "Bark：\(address)", "\"\(address)\"",
            "\(address) https://b.example/other1", "\(address)?icon=https://b.example/other1",
        ] {
            #expect(BarkAddress.find(in: text) == address, "\(text)")
        }
    }

    @Test func otherTextsHaveNoAddress() {
        for text in [
            "", "AbCdEf123456", "api.day.app/AbCdEf123456", "http://api.day.app/AbCdEf123456",
            "https://api.day.app", "https://api.day.app/", "https:///AbCdEf123456",
            "https://api .day.app/AbCdEf123456", "https://user@api.day.app/AbCdEf123456",
            "xhttps://api.day.app/AbCdEf123456", "https://api.day.app/推送",
            "https://api.day.app?x=/AbCdEf123456", "https://api.day.app/AbC%20dEf",
            // The first address is what was copied, not one in what follows it.
            "http://bark.lan/AbCdEf123456/t?icon=https://b.example/assets/a.jpg",
            "https://api.day.app/推送?url=https://b.example/other1",
            // Without the key the address is that of everybody.
            "https://api.day.app/push", "curl -X POST https://api.day.app/push -d '{\"title\": \"a\"}'",
        ] {
            #expect(BarkAddress.find(in: text) == nil, "\(text)")
        }
    }

    @Test func barkWithoutAKeyHasNoAddress() {
        for (kind, text) in copied("https://api.day.app", "YOUR_KEY") {
            #expect(BarkAddress.find(in: text) == nil, "\(kind)")
        }
    }
}
