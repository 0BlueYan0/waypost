import XCTest

@testable import Waypost

final class GameTextTests: XCTestCase {
    private func death(
        _ key: String, _ args: [String], players: Set<String> = ["Sam"], text: String = "server text"
    ) -> String {
        GameText.death(key: key, args: args, text: text, players: players)
    }

    func testDeathIsTranslatedWithItsMob() {
        XCTAssertEqual(death("death.attack.explosion.player", ["Sam", "Creeper"]), "Sam 被苦力怕炸死了")
    }

    func testAPlayerNamedLikeAMobKeepsTheName() {
        XCTAssertEqual(
            death("death.attack.player", ["Sam", "Creeper"], players: ["Sam", "Creeper"]),
            "Sam 被 Creeper 殺死了")
        XCTAssertEqual(death("death.attack.lava", ["Creeper"], players: []), "Creeper 在熔岩裡被燒死了")
    }

    func testArgumentsAreNotAFormatString() {
        XCTAssertEqual(
            death("death.attack.player.item", ["Sam", "Alex", "100%@ %2$s"]),
            "Sam 被 Alex 用 100%@ %2$s 殺死了")
    }

    func testTooFewArgumentsOrAnUnknownKeyShowTheServerText() {
        XCTAssertEqual(death("death.attack.explosion.player", ["Sam"]), "server text")
        XCTAssertEqual(death("death.attack.from_a_mod", ["Sam"]), "server text")
        XCTAssertEqual(GameText.death(key: nil, args: nil, text: "server text", players: []), "server text")
    }

    func testAdvancementTitles() {
        XCTAssertEqual(GameText.advancement(key: "advancements.story.smelt_iron.title", text: "Acquire Hardware"), "鐵器時代")
        XCTAssertEqual(GameText.advancement(key: "advancements.mod.thing.title", text: "Thing"), "Thing")
        XCTAssertEqual(GameText.advancement(key: nil, text: "Plain"), "Plain")
    }

    /// Keys as Minecraft 1.21.1 names them.
    func testKeysThatDoNotFollowTheUsualPattern() {
        XCTAssertEqual(
            death("death.attack.badRespawnPoint.message", ["Sam", "[Link]"]), "Sam 死於 [Link]")
        XCTAssertEqual(
            GameText.advancement(key: "advancements.husbandry.breed_all_animals.title", text: "x"), "成雙成對")
        XCTAssertEqual(
            GameText.advancement(key: "advancements.husbandry.netherite_hoe.title", text: "x"), "認真的農夫")
    }

    func testEveryTemplateHasOnlyNumberedPlaceholders() {
        for (key, template) in GameText.deaths {
            let rest = template.replacingOccurrences(
                of: #"%[1-9]\$s"#, with: "", options: .regularExpression)
            XCTAssertFalse(rest.contains("%"), key)
        }
    }
}
