import Foundation

/// Traditional Chinese for common vanilla deaths and advancements. Anything missing is shown in
/// the English the server sent.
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

    static let deaths: [String: String] = {
        // `death.attack.*`. A `.player` or `.item` form adds who, or with what.
        let attack: [String: String] = [
            "anvil": "%1$s 被掉下來的鐵砧砸死了",
            "arrow": "%1$s 被 %2$s 射死了",
            "arrow.item": "%1$s 被 %2$s 用 %3$s 射死了",
            "badRespawnPoint.message": "%1$s 死於 %2$s",
            "cactus": "%1$s 被仙人掌刺死了",
            "cactus.player": "%1$s 想逃離 %2$s 時撞上仙人掌",
            "cramming": "%1$s 被擠死了",
            "cramming.player": "%1$s 被 %2$s 擠死了",
            "dragonBreath": "%1$s 被龍息燒死了",
            "dragonBreath.player": "%1$s 被 %2$s 用龍息燒死了",
            "drown": "%1$s 溺死了",
            "drown.player": "%1$s 想逃離 %2$s 時溺死了",
            "dryout": "%1$s 脫水而死",
            "explosion": "%1$s 被炸死了",
            "explosion.player": "%1$s 被 %2$s 炸死了",
            "explosion.player.item": "%1$s 被 %2$s 用 %3$s 炸死了",
            "fall": "%1$s 落地過猛",
            "fall.player": "%1$s 想逃離 %2$s 時摔死了",
            "fallingBlock": "%1$s 被掉下來的方塊壓死了",
            "fallingStalactite": "%1$s 被掉下來的鐘乳石刺死了",
            "fireball": "%1$s 被 %2$s 的火球打死了",
            "fireworks": "%1$s 被煙火炸死了",
            "flyIntoWall": "%1$s 飛行時撞上牆壁",
            "freeze": "%1$s 凍死了",
            "freeze.player": "%1$s 被 %2$s 害得凍死了",
            "generic": "%1$s 死了",
            "genericKill": "%1$s 被殺死了",
            "hotFloor": "%1$s 踩到滾燙的地面",
            "inFire": "%1$s 在火裡被燒死了",
            "inWall": "%1$s 在牆裡窒息了",
            "indirectMagic": "%1$s 被 %2$s 的魔法殺死了",
            "lava": "%1$s 在熔岩裡被燒死了",
            "lava.player": "%1$s 想逃離 %2$s 時掉進熔岩",
            "lightningBolt": "%1$s 被閃電劈死了",
            "magic": "%1$s 被魔法殺死了",
            "mob": "%1$s 被 %2$s 殺死了",
            "mob.item": "%1$s 被 %2$s 用 %3$s 殺死了",
            "onFire": "%1$s 被燒死了",
            "outOfWorld": "%1$s 掉出了世界",
            "outsideBorder": "%1$s 死在世界邊界外",
            "player": "%1$s 被 %2$s 殺死了",
            "player.item": "%1$s 被 %2$s 用 %3$s 殺死了",
            "sonic_boom": "%1$s 被音波轟死了",
            "stalagmite": "%1$s 被石筍刺穿了",
            "starve": "%1$s 餓死了",
            "sting": "%1$s 被 %2$s 螫死了",
            "sweetBerryBush": "%1$s 被甜莓叢刺死了",
            "thorns": "%1$s 想攻擊 %2$s 時被尖刺反傷而死",
            "thrown": "%1$s 被 %2$s 丟出的東西砸死了",
            "trident": "%1$s 被 %2$s 用三叉戟刺死了",
            "wither": "%1$s 凋零而死",
            "witherSkull": "%1$s 被 %2$s 的頭顱打死了",
        ]
        let fell: [String: String] = [
            "accident.generic": "%1$s 從高處摔下來",
            "accident.ladder": "%1$s 從梯子上摔下來",
            "accident.vines": "%1$s 從藤蔓上摔下來",
            "accident.weeping_vines": "%1$s 從垂淚藤上摔下來",
            "accident.twisting_vines": "%1$s 從扭曲藤上摔下來",
            "accident.scaffolding": "%1$s 從鷹架上摔下來",
            "accident.other_climbable": "%1$s 攀爬時摔下來",
            "assist": "%1$s 被 %2$s 害得摔死了",
            "assist.item": "%1$s 被 %2$s 用 %3$s 害得摔死了",
            "finish": "%1$s 摔傷後被 %2$s 殺死了",
            "finish.item": "%1$s 摔傷後被 %2$s 用 %3$s 殺死了",
            "killer": "%1$s 被害得摔死了",
        ]
        var all: [String: String] = [:]
        for (name, template) in attack { all["death.attack.\(name)"] = template }
        for (name, template) in fell { all["death.fell.\(name)"] = template }
        return all
    }()

    static let mobs: [String: String] = [
        "Zombie": "殭屍", "Husk": "屍殼", "Drowned": "沉屍", "Skeleton": "骷髏", "Stray": "流浪者",
        "Creeper": "苦力怕", "Spider": "蜘蛛", "Cave Spider": "洞穴蜘蛛", "Enderman": "終界使者",
        "Witch": "女巫", "Slime": "史萊姆", "Magma Cube": "岩漿立方怪", "Blaze": "烈焰使者",
        "Ghast": "地獄幽靈", "Wither Skeleton": "凋零骷髏", "Piglin": "豬布林", "Piglin Brute": "豬布林蠻兵",
        "Zombified Piglin": "殭屍豬布林", "Hoglin": "豬布獸", "Zoglin": "殭屍豬布獸", "Phantom": "夜魅",
        "Silverfish": "蠹魚", "Endermite": "終界蟎", "Shulker": "界伏蚌", "Guardian": "深海守衛",
        "Elder Guardian": "遠古深海守衛", "Pillager": "掠奪者", "Vindicator": "衛道士",
        "Evoker": "喚魔者", "Vex": "惱鬼", "Ravager": "劫毀獸", "Warden": "伏守者",
        "Ender Dragon": "終界龍", "Wither": "凋零怪", "Iron Golem": "鐵巨人", "Wolf": "狼",
        "Bee": "蜜蜂", "Polar Bear": "北極熊", "Llama": "羊駝", "Goat": "山羊", "Breeze": "旋風使者",
        "Bogged": "沼澤骷髏", "Zombie Villager": "殭屍村民",
    ]

    static let advancements: [String: String] = {
        let groups: [String: [String: String]] = [
            "story": [
                "root": "Minecraft", "mine_stone": "石器時代", "upgrade_tools": "工具升級",
                "smelt_iron": "鐵器時代", "obtain_armor": "穿上盔甲", "lava_bucket": "熱騰騰的一桶",
                "iron_tools": "鐵鎬到手", "deflect_arrow": "擋下這一箭", "form_obsidian": "冰桶挑戰",
                "mine_diamond": "鑽石！", "enter_the_nether": "前往地獄", "shiny_gear": "鑽石護體",
                "enchant_item": "附魔師", "cure_zombie_villager": "妙手回春",
                "follow_ender_eye": "追著眼睛走", "enter_the_end": "抵達終界",
            ],
            "nether": [
                "root": "地獄", "return_to_sender": "原物奉還", "find_bastion": "昔日的榮景",
                "obtain_ancient_debris": "深藏的遺骸", "fast_travel": "地下捷徑",
                "find_fortress": "可怕的要塞", "obtain_crying_obsidian": "誰在切洋蔥",
                "distract_piglin": "金光閃閃", "ride_strider": "會走路的小船",
                "uneasy_alliance": "脆弱的盟友", "loot_bastion": "豬布林的寶藏",
                "use_lodestone": "指引我回家", "netherite_armor": "滿身獄髓",
                "get_wither_skull": "陰森的頭顱", "obtain_blaze_rod": "浴火取棒",
                "charge_respawn_anchor": "九條命", "explore_nether": "踏遍地獄",
                "summon_wither": "召喚凋零", "brew_potion": "釀造坊", "create_beacon": "點亮烽火",
                "all_potions": "藥水大雜燴", "create_full_beacon": "烽火全開", "all_effects": "百味雜陳",
                "ride_strider_in_overworld_lava": "回到熟悉的感覺",
            ],
            "end": [
                "root": "終界", "kill_dragon": "解放終界", "dragon_egg": "下一代",
                "enter_end_gateway": "遠方的入口", "respawn_dragon": "再會一次",
                "dragon_breath": "你該漱口了", "find_end_city": "路的盡頭之城", "elytra": "天空是極限",
                "levitate": "飄上高空",
            ],
            "adventure": [
                "root": "冒險", "kill_a_mob": "怪物獵人", "kill_all_mobs": "怪物全制霸",
                "trade": "成交！", "sleep_in_bed": "甜美的夢", "shoot_arrow": "瞄準目標",
                "hero_of_the_village": "村莊英雄", "voluntary_exile": "自願流亡",
                "totem_of_undying": "死裡逃生", "summon_iron_golem": "雇用保鑣",
                "throw_trident": "用力一擲", "ol_betsy": "老夥伴", "two_birds_one_arrow": "一箭雙鵰",
                "arbalistic": "神弩手", "adventuring_time": "探險時光", "sniper_duel": "狙擊對決",
                "very_very_frightening": "雷霆萬鈞", "whos_the_pillager_now": "誰才是掠奪者",
                "bullseye": "正中紅心",
            ],
            "husbandry": [
                "root": "農牧業", "breed_an_animal": "新生命", "tame_an_animal": "交個朋友",
                "plant_seed": "播種", "fishy_business": "釣魚去", "balanced_diet": "均衡飲食",
                "netherite_hoe": "認真的農夫", "breed_all_animals": "成雙成對",
                "complete_catalogue": "貓咪圖鑑", "tactical_fishing": "水桶戰術",
                "safely_harvest_honey": "安心採蜜", "wax_on": "上蠟", "wax_off": "除蠟",
                "ride_a_boat_with_a_goat": "與羊同舟", "make_a_sign_glow": "發光的告示牌",
                "silk_touch_nest": "連窩搬走", "froglights": "三色蛙光",
                "axolotl_in_a_bucket": "可愛的掠食者",
            ],
        ]
        var all: [String: String] = [:]
        for (group, titles) in groups {
            for (name, title) in titles { all["advancements.\(group).\(name).title"] = title }
        }
        return all
    }()
}
