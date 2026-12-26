import Foundation
import WaypostKit

/// A color of the design, kept as numbers so lights-out can dim it and tests can compare it.
struct Paint: Hashable, Sendable {
    let rgb: UInt32
    let alpha: Double

    init(_ rgb: UInt32, alpha: Double = 1) {
        self.rgb = rgb
        self.alpha = alpha
    }

    /// Each of red, green and blue times its own factor.
    func scaled(_ factors: (Double, Double, Double)) -> Paint {
        func channel(_ shift: UInt32, _ factor: Double) -> UInt32 {
            UInt32((Double(rgb >> shift & 0xFF) * factor).rounded()) << shift
        }
        return Paint(channel(16, factors.0) | channel(8, factors.1) | channel(0, factors.2), alpha: alpha)
    }
}

/// Every color of the spec page. Lights-out only changes the room, the people and the pins, so
/// views outside the room keep the palette of the normal state.
struct Palette: Hashable, Sendable {
    let dark: Bool
    let lightsOut: Bool

    let ground, surface, chrome, pill, pop, bar, line, ink, muted: Paint
    let accent, accentInk, accentText, pmSend, pmSendInk, tabOn, tabInk, live: Paint
    let new, danger, dangerBg, badge: Paint
    let join, joinInk, leave, leaveInk, ach, achInk, quest, questInk: Paint
    let death, deathInk, start, startInk, stop, stopInk: Paint
    let wall, wallL, wallR, wall2, floor, rug, wood, wood2, cork, sofa, sofa2: Paint
    let tv, screen, shade, pole, plant, pot, paper, paperInk, pinBg, pinInk: Paint
    let land, hill, water, road, node, nodeLine, done, note1, note2, note3, noteInk: Paint
    let glow, dim, moonlight, moon: Paint
    let mapEdge, mapLoad, markBg, markInk, switchOff, knob, sun, sunInk, string: Paint
    let questEdge, questLock, questHalf: Paint

    static func value(dark: Bool, lightsOut: Bool) -> Palette {
        Palette(dark: dark, lightsOut: lightsOut)
    }

    private init(dark: Bool, lightsOut: Bool) {
        self.dark = dark
        self.lightsOut = lightsOut
        func pick(_ light: UInt32, _ night: UInt32) -> Paint { Paint(dark ? night : light) }
        /// A color that is different again when the lights are out.
        func room(_ light: UInt32, _ night: UInt32, _ offLight: UInt32, _ offNight: UInt32) -> Paint {
            lightsOut ? pick(offLight, offNight) : pick(light, night)
        }

        ground = pick(0xFBFBFE, 0x12131C)
        surface = pick(0xFFFFFF, 0x191B28)
        chrome = pick(0xECEDF6, 0x282B3B)
        pill = pick(0xEFF0F7, 0x232635)
        pop = pick(0xFFFFFF, 0x242736)
        bar = pick(0xFFFFFF, 0x1E202D)
        line = pick(0xDFE1EC, 0x383C50)
        ink = room(0x1A1C2B, 0xF1F2FA, 0xFFFFFF, 0xFFFFFF)
        muted = pick(0x5F6478, 0xA4A9BE)
        accent = pick(0x3F4FD0, 0x5566E8)
        accentInk = pick(0xFFFFFF, 0xFFFFFF)
        accentText = pick(0x3F4FD0, 0xA3AEFF)
        pmSend = pick(0x3F4FD0, 0xA3AEFF)
        pmSendInk = pick(0xFFFFFF, 0x12131C)
        tabOn = pick(0xE4E7FB, 0x343A5E)
        tabInk = pick(0x3343BD, 0xD3D9FF)
        live = pick(0x1F7F4E, 0x5ACB90)
        new = pick(0xB8322F, 0xFF938C)
        danger = pick(0xB8322F, 0xF0807A)
        dangerBg = pick(0xFBE3E1, 0x4A2226)
        badge = room(0xC2312E, 0xC2312E, 0x4E161D, 0x611B25)

        join = pick(0x1F7F4E, 0x5ACB90)
        joinInk = pick(0xFFFFFF, 0x0C1D14)
        leave = pick(0x6B7085, 0x9095AA)
        leaveInk = pick(0xFFFFFF, 0x12131C)
        ach = pick(0xFFC533, 0xFFC533)
        achInk = pick(0x3A2700, 0x3A2700)
        quest = pick(0x23855A, 0x23855A)
        questInk = pick(0xFFFFFF, 0xFFFFFF)
        death = pick(0xB8322F, 0xF0807A)
        deathInk = pick(0xFFFFFF, 0x2A0807)
        start = pick(0x1F7F4E, 0x5ACB90)
        startInk = pick(0xFFFFFF, 0x0C1D14)
        stop = pick(0x3A3D4D, 0xC6CADB)
        stopInk = pick(0xFFFFFF, 0x12131C)

        wall = room(0xE3E7FB, 0x1D2040, 0x5B669C, 0x0F1233)
        wallL = room(0xFBE6DC, 0x33212A, 0x646588, 0x1A1222)
        wallR = room(0xDDF0E4, 0x1B2F2A, 0x586A8D, 0x0E1A22)
        wall2 = room(0xCDD3F3, 0x2B2F58, 0x525D97, 0x161A46)
        floor = room(0xEBCDB2, 0x3B2A2A, 0x5E5A6E, 0x1E1822)
        rug = room(0xF7E3D2, 0x4C3734, 0x636482, 0x261F2A)
        wood = room(0xA9714A, 0x6E4A35, 0x44322E, 0x37292A)
        wood2 = room(0x8A5636, 0x543626, 0x372621, 0x2A1E1E)
        cork = room(0xF2C28E, 0x9A6C42, 0x615558, 0x4D3C35)
        sofa = room(0xD9683A, 0xA84C28, 0x572E24, 0x542B20)
        sofa2 = room(0xB9512A, 0x863A1E, 0x4A241A, 0x432018)
        tv = room(0x1A1C2B, 0x07080F, 0x11131F, 0x04050A)
        screen = room(0x3F4FD0, 0x4353CC, 0x1C2140, 0x10132B)
        shade = room(0xFFC533, 0xFFD466, 0x77748F, 0x4A4657)
        pole = room(0x5F6478, 0x8A8FA8, 0x262C4A, 0x455086)
        plant = room(0x3C9A64, 0x2F7A50, 0x18443E, 0x184440)
        pot = room(0xFFFFFF, 0xC6CADB, 0x66709E, 0x6371AF)
        paper = room(0xFFFFFF, 0xF1F2FA, 0x9AA4D8, 0x7E88C4)
        paperInk = room(0x3F4FD0, 0x3F4FD0, 0x1B2260, 0x141A4A)
        pinBg = room(0xFFFFFF, 0xF1F2FA, 0xF1F3FF, 0xD3D8F2)
        pinInk = pick(0x1A1C2B, 0x1A1C2B)
        land = room(0xBFE6C8, 0x2C5C40, 0x4C657C, 0x163433)
        hill = room(0x8FCB9F, 0x3F7D58, 0x395963, 0x204646)
        water = room(0x9CC8F5, 0x2F5388, 0x3E5898, 0x182E6D)
        road = room(0xFFFFFF, 0xC9E6D3, 0x66709E, 0x6581A9)
        node = pick(0xFFFFFF, 0xFFF3D0)
        nodeLine = pick(0x8A5A00, 0x6B4700)
        done = room(0x1F7F4E, 0x1F7F4E, 0x0C3830, 0x10473E)
        note1 = room(0xFFFFFF, 0xF3EBDD, 0x66709E, 0x7A84B1)
        note2 = room(0xFFD466, 0xF0C452, 0x665D3F, 0x786E42)
        note3 = room(0xBFE6C8, 0x9CCFAB, 0x4C657C, 0x4E7489)
        noteInk = room(0x4A3220, 0x3A2718, 0x1E1614, 0x1D1613)

        mapEdge = pick(0xFFFFFF, 0x6F7592)
        mapLoad = pick(0xDDE1F0, 0x232635)
        markBg = pick(0x1A1C2B, 0x1A1C2B)
        markInk = pick(0xFFFFFF, 0xFFFFFF)
        switchOff = pick(0xC3C7D8, 0x4A4F66)
        knob = pick(0xFFFFFF, 0xFFFFFF)
        sun = pick(0xFFD466, 0xF0B62E)
        sunInk = pick(0x3A2700, 0x2B1D00)
        string = pick(0xB8322F, 0xF0807A)
        questEdge = pick(0x4A3220, 0x1C120A)
        questLock = pick(0xE3C7A8, 0x7C5836)
        questHalf = pick(0xFFFFFF, 0xF3EBDD)

        // Out, the lamp has no halo and the moon shines in instead.
        glow =
            lightsOut
            ? Paint(0xFFCD60, alpha: 0)
            : dark ? Paint(0xFFCD60, alpha: 0.55) : Paint(0xFFD566, alpha: 0)
        dim = Paint(0x000000, alpha: dark ? 0.55 : 0.42)
        moonlight =
            !lightsOut
            ? Paint(0xFFFFFF, alpha: 0)
            : dark ? Paint(0xA3AEFF, alpha: 0.10) : Paint(0xDCE4FF, alpha: 0.16)
        // By day the circle in the window is the sun, painted like the lamp.
        moon = lightsOut ? Paint(0xF1F2FA) : shade
    }

    /// A color of the game, readable on the sheet.
    func gameText(_ color: GameColor) -> Paint {
        let (light, night): (UInt32, UInt32) =
            switch color {
            case .black: (0x1A1C2B, 0xC9CDDE)
            case .darkBlue: (0x1F2FA8, 0x93A2FF)
            case .darkGreen: (0x1B6B33, 0x5FD083)
            case .darkAqua: (0x0B6A72, 0x4FC6D0)
            case .darkRed: (0xA3201C, 0xFF8F88)
            case .darkPurple: (0x7E2A97, 0xDD9BF0)
            case .gold: (0x8A5200, 0xFFB74A)
            case .gray: (0x5F6478, 0xB4B8CA)
            case .darkGray: (0x474B5C, 0x9CA1B8)
            case .blue: (0x3F4FD0, 0xA3AEFF)
            case .green: (0x1F7F3E, 0x7BE59A)
            case .aqua: (0x0A7285, 0x7CE3F0)
            case .red: (0xC2312E, 0xFF9A94)
            case .lightPurple: (0xB0309A, 0xFFA3EC)
            case .yellow: (0x7A6000, 0xFFE07A)
            case .white: (0x1A1C2B, 0xF1F2FA)
            }
        return Paint(dark ? night : light)
    }

    /// The factors of the spec page for people and the icon on the television.
    private func lit(_ paint: Paint) -> Paint {
        guard lightsOut else { return paint }
        return paint.scaled(dark ? (0.50, 0.56, 0.80) : (0.40, 0.44, 0.62))
    }

    func eventColors(_ type: EventType) -> (fill: Paint, ink: Paint) {
        let colors: (fill: Paint, ink: Paint) =
            switch type {
            case .join: (join, joinInk)
            case .leave: (leave, leaveInk)
            case .death: (death, deathInk)
            case .advancement: (ach, achInk)
            case .quest: (quest, questInk)
            case .serverStart: (start, startInk)
            case .serverStop: (stop, stopInk)
            case .chat, .msg: (surface, ink)
            }
        return lightsOut ? (lit(colors.fill), Paint(0xC9CFEE)) : colors
    }

    /// The circle and the bubble of one person.
    func avatar(for player: Player, me: Player) -> (fill: Paint, bubble: Paint) {
        let choice: (UInt32, UInt32, UInt32)
        if player.uuid == me.uuid {
            choice = (0x3F4FD0, 0xE4E7FB, 0x343A5E)
        } else {
            // Not `hashValue`: it differs on every launch.
            let sum = withUnsafeBytes(of: player.uuid.uuid) { $0.reduce(0) { $0 + Int($1) } }
            choice = Self.people[sum % Self.people.count]
        }
        return (lit(Paint(choice.0)), lit(Paint(dark ? choice.2 : choice.1)))
    }

    /// Circle, light bubble, dark bubble. The first three are the design's Alex, Sam and Kai; the
    /// others follow the same pattern and keep white text readable.
    private static let people: [(UInt32, UInt32, UInt32)] = [
        (0x2867CF, 0xDCE8FF, 0x243C6E),
        (0xBF4A17, 0xFFE3D3, 0x5E3724),
        (0x1F7F4E, 0xD9F2E1, 0x214A35),
        (0x7A3FC0, 0xEDE3FB, 0x43285E),
        (0x0E7480, 0xD6F0F3, 0x17404A),
        (0xB0306F, 0xFBE0EE, 0x55233D),
        (0x8A5A00, 0xF8EBC9, 0x4A3712),
        (0x4E6A1F, 0xE8F1D2, 0x33401A),
    ]
}

/// Spacing, corners and sizes of the spec page.
enum Metrics {
    static let tight: CGFloat = 4
    static let small: CGFloat = 8
    static let bubblePadding: CGFloat = 12
    static let edge: CGFloat = 16
    static let section: CGFloat = 24

    static let bubbleTail: CGFloat = 8
    static let codeCell: CGFloat = 12
    static let menuRow: CGFloat = 16
    static let bubble: CGFloat = 24
    static let sheet: CGFloat = 32

    static let minTap: CGFloat = 44
    static let field: CGFloat = 48
    static let primaryButton: CGFloat = 52
    static let tabButton: CGFloat = 52
    static let avatarCorner: CGFloat = 0.4
    static let dashedLine: CGFloat = 2.5
}

#if canImport(SwiftUI)
import SwiftUI

extension Paint: ShapeStyle {
    var color: Color {
        Color(
            .sRGB, red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255, opacity: alpha)
    }

    func resolve(in environment: EnvironmentValues) -> Color { color }
}

extension Palette {
    static func current(_ scheme: ColorScheme, lightsOut: Bool) -> Palette {
        value(dark: scheme == .dark, lightsOut: lightsOut)
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.value(dark: false, lightsOut: false)
}

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

extension View {
    /// Gives everything below the palette of the system's light or dark setting.
    func schemePalette(lightsOut: Bool = false) -> some View {
        modifier(SchemePalette(lightsOut: lightsOut))
    }
}

private struct SchemePalette: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let lightsOut: Bool

    func body(content: Content) -> some View {
        content.environment(\.palette, .current(scheme, lightsOut: lightsOut))
    }
}
#endif
