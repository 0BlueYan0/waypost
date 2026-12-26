import Foundation
import WaypostKit
import XCTest

@testable import Waypost

final class DrawingTests: XCTestCase {
    // MARK: - SVG paths

    private func commands(_ d: String, file: StaticString = #filePath, line: UInt = #line) throws -> [SVGPath.Command] {
        try XCTUnwrap(SVGPath.commands(d), "\(d) did not parse", file: file, line: line)
    }

    /// Curves are sampled, so arcs can be compared by what they cover.
    private func bounds(_ d: String, file: StaticString = #filePath, line: UInt = #line) throws -> [Double] {
        var points: [CGPoint] = []
        var current = CGPoint.zero
        for command in try commands(d, file: file, line: line) {
            switch command {
            case .move(let p), .line(let p):
                points.append(p)
                current = p
            case .curve(let end, let c1, let c2):
                for step in 0...64 {
                    let t = Double(step) / 64, u = 1 - t
                    let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, e = t * t * t
                    points.append(
                        CGPoint(
                            x: a * current.x + b * c1.x + c * c2.x + e * end.x,
                            y: a * current.y + b * c1.y + c * c2.y + e * end.y))
                }
                current = end
            case .close:
                break
            }
        }
        let xs = points.map { Double($0.x) }, ys = points.map { Double($0.y) }
        return [xs.min() ?? .nan, ys.min() ?? .nan, xs.max() ?? .nan, ys.max() ?? .nan]
    }

    private func assertBounds(
        _ d: String, _ expected: [Double], file: StaticString = #filePath, line: UInt = #line
    ) throws {
        for (value, want) in zip(try bounds(d, file: file, line: line), expected) {
            XCTAssertEqual(value, want, accuracy: 0.02, d, file: file, line: line)
        }
    }

    private func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    func testMoveAndLineInBothCases() throws {
        XCTAssertEqual(try commands("M1 2L3 4l1 1"), [.move(p(1, 2)), .line(p(3, 4)), .line(p(4, 5))])
        XCTAssertEqual(try commands("m1 2 3 4"), [.move(p(1, 2)), .line(p(4, 6))])
        XCTAssertEqual(try commands("M1 2 3 4"), [.move(p(1, 2)), .line(p(3, 4))])
    }

    func testHorizontalAndVertical() throws {
        XCTAssertEqual(
            try commands("M1 2H5h1V8v-2"),
            [.move(p(1, 2)), .line(p(5, 2)), .line(p(6, 2)), .line(p(6, 8)), .line(p(6, 6))])
    }

    func testCurveAndSmoothCurve() throws {
        XCTAssertEqual(
            try commands("M0 0C1 2 3 4 5 6S9 10 11 12"),
            [.move(p(0, 0)), .curve(to: p(5, 6), p(1, 2), p(3, 4)), .curve(to: p(11, 12), p(7, 8), p(9, 10))])
        XCTAssertEqual(
            try commands("M10 10c1 2 3 4 5 6s4 4 6 6"),
            [
                .move(p(10, 10)), .curve(to: p(15, 16), p(11, 12), p(13, 14)),
                .curve(to: p(21, 22), p(17, 18), p(19, 20)),
            ])
        // Without a curve before it, the first control point is the current point.
        XCTAssertEqual(try commands("M1 1S3 3 5 5"), [.move(p(1, 1)), .curve(to: p(5, 5), p(1, 1), p(3, 3))])
    }

    func testSmoothCurveOnlyMirrorsACurve() throws {
        // After a C the control point is mirrored, after a line it is forgotten.
        XCTAssertEqual(
            try commands("M0 0C1 2 3 4 5 6L7 8S9 10 11 12"),
            [
                .move(p(0, 0)), .curve(to: p(5, 6), p(1, 2), p(3, 4)), .line(p(7, 8)),
                .curve(to: p(11, 12), p(7, 8), p(9, 10)),
            ])
    }

    func testCloseReturnsToTheStartOfTheSubpath() throws {
        XCTAssertEqual(
            try commands("M2 3h4v4zl1 1Z"),
            [.move(p(2, 3)), .line(p(6, 3)), .line(p(6, 7)), .close, .line(p(3, 4)), .close])
    }

    func testArcsCoverTheRightArea() throws {
        // A full circle of radius 9 around (12, 12), as the design writes it.
        try assertBounds("M12 3a9 9 0 1 0 0 18a9 9 0 0 0 0-18z", [3, 3, 21, 21])
        // The sweep flag picks the side of the chord.
        try assertBounds("M0 10A10 10 0 0 1 20 10", [0, 0, 20, 10])
        try assertBounds("M0 10A10 10 0 0 0 20 10", [0, 10, 20, 20])
        // Flags may be written without separators.
        try assertBounds("M0 10a10 10 0 0120 0", [0, 0, 20, 10])
        // Radii too small for the chord are scaled up.
        try assertBounds("M0 10a1 1 0 0 1 20 0", [0, 0, 20, 10])
        // A zero radius is a straight line.
        XCTAssertEqual(try commands("M0 0A0 5 0 0 1 4 4"), [.move(p(0, 0)), .line(p(4, 4))])
        XCTAssertEqual(try commands("M1 1A5 5 0 0 1 1 1"), [.move(p(1, 1))])
    }

    func testNumbersWrittenTogether() throws {
        XCTAssertEqual(try commands("M1.500.9L-3-2.100"), [.move(p(1.5, 0.9)), .line(p(-3, -2.1))])
        XCTAssertEqual(try commands("M.5,.5 1e1-1"), [.move(p(0.5, 0.5)), .line(p(10, -1))])
    }

    func testBrokenStringsDoNotParse() {
        for d in ["L1 1", "M1", "M1 1X", "M1 1a1 1 0 2 0 1 1", "M1 1z2"] {
            XCTAssertNil(SVGPath.commands(d), d)
        }
    }

    // MARK: - Icons

    func testEveryIconStaysInsideItsBox() throws {
        XCTAssertEqual(Icon.allCases.count, 57)
        for icon in Icon.allCases {
            let box = try bounds(icon.path)
            XCTAssertGreaterThanOrEqual(box[0], 0, "\(icon)")
            XCTAssertGreaterThanOrEqual(box[1], 0, "\(icon)")
            XCTAssertLessThanOrEqual(box[2], 24, "\(icon)")
            XCTAssertLessThanOrEqual(box[3], 24, "\(icon)")
        }
    }

    func testPathsFromTheSceneParse() throws {
        // Copied from the markup of the design: the rooms, the map and the plant.
        for d in [
            "M107 300c40-30 70-10 96-22s50-10 80 4v50a6 6 0 0 1-6 6H113a6 6 0 0 1-6-6z",
            "M196 262L262 250L330 372L264 384zM270 249L336 237L404 359L338 371z",
            "M36 486C10 474 8 440 14 420c16 8 26 30 22 66zM36 486c-4-34 4-62 18-78 12 22 8 56-18 78z",
            "M-5 96C30 84 44 108 78 100S122 62 152 66s34-20 53-22V145H-5z",
            "M18 22c16-14 44-10 50 8s-10 34-30 32S4 36 18 22z",
            "M96 24a13 13 0 0 1 13 13c0 9-13 22-13 22S83 46 83 37a13 13 0 0 1 13-13z",
            "M245 180l3.500 3.500l6-7",
        ] {
            XCTAssertNotNil(SVGPath.commands(d), d)
        }
    }

    // MARK: - Colors

    private func assertColors(
        _ palette: Palette, _ expected: [(String, KeyPath<Palette, Paint>, UInt32)],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for (name, path, rgb) in expected {
            XCTAssertEqual(palette[keyPath: path], Paint(rgb), name, file: file, line: line)
        }
    }

    /// Name, light and dark, copied from the tables of the design's spec page.
    private var specColors: [(String, KeyPath<Palette, Paint>, UInt32, UInt32)] {
        [
            ("ground", \.ground, 0xFBFBFE, 0x12131C), ("surface", \.surface, 0xFFFFFF, 0x191B28),
            ("chrome", \.chrome, 0xECEDF6, 0x282B3B), ("pill", \.pill, 0xEFF0F7, 0x232635),
            ("pop", \.pop, 0xFFFFFF, 0x242736), ("bar", \.bar, 0xFFFFFF, 0x1E202D),
            ("line", \.line, 0xDFE1EC, 0x383C50), ("ink", \.ink, 0x1A1C2B, 0xF1F2FA),
            ("muted", \.muted, 0x5F6478, 0xA4A9BE),
            ("accent", \.accent, 0x3F4FD0, 0x5566E8), ("accentInk", \.accentInk, 0xFFFFFF, 0xFFFFFF),
            ("accentText", \.accentText, 0x3F4FD0, 0xA3AEFF), ("pmSend", \.pmSend, 0x3F4FD0, 0xA3AEFF),
            ("pmSendInk", \.pmSendInk, 0xFFFFFF, 0x12131C), ("tabOn", \.tabOn, 0xE4E7FB, 0x343A5E),
            ("tabInk", \.tabInk, 0x3343BD, 0xD3D9FF), ("live", \.live, 0x1F7F4E, 0x5ACB90),
            ("new", \.new, 0xB8322F, 0xFF938C), ("danger", \.danger, 0xB8322F, 0xF0807A),
            ("dangerBg", \.dangerBg, 0xFBE3E1, 0x4A2226), ("badge", \.badge, 0xC2312E, 0xC2312E),
            ("join", \.join, 0x1F7F4E, 0x5ACB90), ("joinInk", \.joinInk, 0xFFFFFF, 0x0C1D14),
            ("leave", \.leave, 0x6B7085, 0x9095AA), ("leaveInk", \.leaveInk, 0xFFFFFF, 0x12131C),
            ("ach", \.ach, 0xFFC533, 0xFFC533), ("achInk", \.achInk, 0x3A2700, 0x3A2700),
            ("quest", \.quest, 0x23855A, 0x23855A), ("questInk", \.questInk, 0xFFFFFF, 0xFFFFFF),
            ("death", \.death, 0xB8322F, 0xF0807A), ("deathInk", \.deathInk, 0xFFFFFF, 0x2A0807),
            ("start", \.start, 0x1F7F4E, 0x5ACB90), ("startInk", \.startInk, 0xFFFFFF, 0x0C1D14),
            ("stop", \.stop, 0x3A3D4D, 0xC6CADB), ("stopInk", \.stopInk, 0xFFFFFF, 0x12131C),
            ("wall", \.wall, 0xE3E7FB, 0x1D2040), ("wallL", \.wallL, 0xFBE6DC, 0x33212A),
            ("wallR", \.wallR, 0xDDF0E4, 0x1B2F2A), ("wall2", \.wall2, 0xCDD3F3, 0x2B2F58),
            ("floor", \.floor, 0xEBCDB2, 0x3B2A2A), ("rug", \.rug, 0xF7E3D2, 0x4C3734),
            ("wood", \.wood, 0xA9714A, 0x6E4A35), ("wood2", \.wood2, 0x8A5636, 0x543626),
            ("cork", \.cork, 0xF2C28E, 0x9A6C42), ("sofa", \.sofa, 0xD9683A, 0xA84C28),
            ("sofa2", \.sofa2, 0xB9512A, 0x863A1E), ("tv", \.tv, 0x1A1C2B, 0x07080F),
            ("screen", \.screen, 0x3F4FD0, 0x4353CC), ("shade", \.shade, 0xFFC533, 0xFFD466),
            ("pole", \.pole, 0x5F6478, 0x8A8FA8), ("plant", \.plant, 0x3C9A64, 0x2F7A50),
            ("pot", \.pot, 0xFFFFFF, 0xC6CADB), ("paper", \.paper, 0xFFFFFF, 0xF1F2FA),
            ("paperInk", \.paperInk, 0x3F4FD0, 0x3F4FD0), ("pinBg", \.pinBg, 0xFFFFFF, 0xF1F2FA),
            ("pinInk", \.pinInk, 0x1A1C2B, 0x1A1C2B), ("land", \.land, 0xBFE6C8, 0x2C5C40),
            ("hill", \.hill, 0x8FCB9F, 0x3F7D58), ("water", \.water, 0x9CC8F5, 0x2F5388),
            ("road", \.road, 0xFFFFFF, 0xC9E6D3), ("node", \.node, 0xFFFFFF, 0xFFF3D0),
            ("nodeLine", \.nodeLine, 0x8A5A00, 0x6B4700), ("done", \.done, 0x1F7F4E, 0x1F7F4E),
            ("note1", \.note1, 0xFFFFFF, 0xF3EBDD), ("note2", \.note2, 0xFFD466, 0xF0C452),
            ("note3", \.note3, 0xBFE6C8, 0x9CCFAB), ("noteInk", \.noteInk, 0x4A3220, 0x3A2718),
            ("mapEdge", \.mapEdge, 0xFFFFFF, 0x6F7592), ("mapLoad", \.mapLoad, 0xDDE1F0, 0x232635),
            ("markBg", \.markBg, 0x1A1C2B, 0x1A1C2B), ("markInk", \.markInk, 0xFFFFFF, 0xFFFFFF),
            ("switchOff", \.switchOff, 0xC3C7D8, 0x4A4F66), ("knob", \.knob, 0xFFFFFF, 0xFFFFFF),
            ("sun", \.sun, 0xFFD466, 0xF0B62E), ("sunInk", \.sunInk, 0x3A2700, 0x2B1D00),
            ("string", \.string, 0xB8322F, 0xF0807A),
            ("questEdge", \.questEdge, 0x4A3220, 0x1C120A),
            ("questLock", \.questLock, 0xE3C7A8, 0x7C5836),
            ("questHalf", \.questHalf, 0xFFFFFF, 0xF3EBDD),
        ]
    }

    private var lightsOutColors: [(String, KeyPath<Palette, Paint>, UInt32, UInt32)] {
        [
            ("wall", \.wall, 0x5B669C, 0x0F1233), ("wallL", \.wallL, 0x646588, 0x1A1222),
            ("wallR", \.wallR, 0x586A8D, 0x0E1A22), ("wall2", \.wall2, 0x525D97, 0x161A46),
            ("floor", \.floor, 0x5E5A6E, 0x1E1822), ("rug", \.rug, 0x636482, 0x261F2A),
            ("wood", \.wood, 0x44322E, 0x37292A), ("wood2", \.wood2, 0x372621, 0x2A1E1E),
            ("cork", \.cork, 0x615558, 0x4D3C35), ("sofa", \.sofa, 0x572E24, 0x542B20),
            ("sofa2", \.sofa2, 0x4A241A, 0x432018), ("plant", \.plant, 0x18443E, 0x184440),
            ("pot", \.pot, 0x66709E, 0x6371AF), ("pole", \.pole, 0x262C4A, 0x455086),
            ("land", \.land, 0x4C657C, 0x163433), ("hill", \.hill, 0x395963, 0x204646),
            ("water", \.water, 0x3E5898, 0x182E6D), ("road", \.road, 0x66709E, 0x6581A9),
            ("note1", \.note1, 0x66709E, 0x7A84B1), ("note2", \.note2, 0x665D3F, 0x786E42),
            ("note3", \.note3, 0x4C657C, 0x4E7489), ("noteInk", \.noteInk, 0x1E1614, 0x1D1613),
            ("done", \.done, 0x0C3830, 0x10473E), ("badge", \.badge, 0x4E161D, 0x611B25),
            ("ink", \.ink, 0xFFFFFF, 0xFFFFFF), ("tv", \.tv, 0x11131F, 0x04050A),
            ("screen", \.screen, 0x1C2140, 0x10132B), ("shade", \.shade, 0x77748F, 0x4A4657),
            ("moon", \.moon, 0xF1F2FA, 0xF1F2FA), ("paper", \.paper, 0x9AA4D8, 0x7E88C4),
            ("paperInk", \.paperInk, 0x1B2260, 0x141A4A), ("pinBg", \.pinBg, 0xF1F3FF, 0xD3D8F2),
        ]
    }

    func testEveryColorOfTheSpec() {
        assertColors(Palette.value(dark: false, lightsOut: false), specColors.map { ($0.0, $0.1, $0.2) })
        assertColors(Palette.value(dark: true, lightsOut: false), specColors.map { ($0.0, $0.1, $0.3) })
        assertColors(Palette.value(dark: false, lightsOut: true), lightsOutColors.map { ($0.0, $0.1, $0.2) })
        assertColors(Palette.value(dark: true, lightsOut: true), lightsOutColors.map { ($0.0, $0.1, $0.3) })
    }

    func testTheSeeThroughColors() {
        let light = Palette.value(dark: false, lightsOut: false), dark = Palette.value(dark: true, lightsOut: false)
        XCTAssertEqual(light.glow, Paint(0xFFD566, alpha: 0))
        XCTAssertEqual(dark.glow, Paint(0xFFCD60, alpha: 0.55))
        XCTAssertEqual(light.dim, Paint(0x000000, alpha: 0.42))
        XCTAssertEqual(dark.dim, Paint(0x000000, alpha: 0.55))
        XCTAssertEqual(light.moonlight.alpha, 0)
        XCTAssertEqual(light.moon, light.shade)
        let lightOut = Palette.value(dark: false, lightsOut: true), darkOut = Palette.value(dark: true, lightsOut: true)
        XCTAssertEqual(lightOut.moonlight, Paint(0xDCE4FF, alpha: 0.16))
        XCTAssertEqual(darkOut.moonlight, Paint(0xA3AEFF, alpha: 0.10))
        XCTAssertEqual(lightOut.glow.alpha, 0)
        XCTAssertEqual(darkOut.glow.alpha, 0)
    }

    /// Lights-out only touches the colors of its own table.
    func testEveryOtherColorStaysWhenTheLightsGoOut() {
        let changing = Set(lightsOutColors.map(\.0))
        for dark in [false, true] {
            let on = Palette.value(dark: dark, lightsOut: false), off = Palette.value(dark: dark, lightsOut: true)
            for (name, path, _, _) in specColors where !changing.contains(name) {
                XCTAssertEqual(off[keyPath: path], on[keyPath: path], name)
            }
            XCTAssertEqual(off.dim, on.dim)
        }
    }

    // MARK: - Avatars

    private let me = Fixtures.player("00000000-0000-0000-0000-000000000009", "Me")

    private func player(lastByte: Int) -> Player {
        Fixtures.player(String(format: "00000000-0000-0000-0000-0000000000%02x", lastByte), "P\(lastByte)")
    }

    func testAvatarColorsFollowTheBytesOfTheUUID() {
        let palette = Palette.value(dark: false, lightsOut: false)
        XCTAssertEqual(palette.avatar(for: player(lastByte: 16), me: me).fill, Paint(0x2867CF))
        XCTAssertEqual(palette.avatar(for: player(lastByte: 17), me: me).fill, Paint(0xBF4A17))
        XCTAssertEqual(palette.avatar(for: player(lastByte: 18), me: me).fill, Paint(0x1F7F4E))
        let all = (0..<8).map { palette.avatar(for: player(lastByte: $0 + 16), me: me).fill }
        XCTAssertEqual(Set(all.map(\.rgb)).count, 8)
    }

    func testAvatarBubblesFollowTheScheme() {
        let light = Palette.value(dark: false, lightsOut: false), dark = Palette.value(dark: true, lightsOut: false)
        for (byte, pale, deep) in [(16, 0xDCE8FF, 0x243C6E), (17, 0xFFE3D3, 0x5E3724), (18, 0xD9F2E1, 0x214A35)] {
            XCTAssertEqual(light.avatar(for: player(lastByte: byte), me: me).bubble, Paint(UInt32(pale)))
            XCTAssertEqual(dark.avatar(for: player(lastByte: byte), me: me).bubble, Paint(UInt32(deep)))
        }
    }

    func testMyAvatarIsThePrimaryColor() {
        let light = Palette.value(dark: false, lightsOut: false).avatar(for: me, me: me)
        XCTAssertEqual(light.fill, Paint(0x3F4FD0))
        XCTAssertEqual(light.bubble, Paint(0xE4E7FB))
        XCTAssertEqual(Palette.value(dark: true, lightsOut: false).avatar(for: me, me: me).bubble, Paint(0x343A5E))
    }

    func testEveryAvatarColorTakesWhiteText() {
        func channel(_ byte: UInt32) -> Double {
            let value = Double(byte) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        let palette = Palette.value(dark: false, lightsOut: false)
        for byte in 16..<24 {
            let rgb = palette.avatar(for: player(lastByte: byte), me: me).fill.rgb
            let luminance =
                0.2126 * channel(rgb >> 16 & 0xFF) + 0.7152 * channel(rgb >> 8 & 0xFF) + 0.0722 * channel(rgb & 0xFF)
            XCTAssertGreaterThanOrEqual(1.05 / (luminance + 0.05), 4.5, String(rgb, radix: 16))
        }
    }

    func testLightsOutDimsAvatarsAndTheTelevisionIcon() {
        // #2867CF and #DCE8FF times 0.40, 0.44, 0.62.
        let light = Palette.value(dark: false, lightsOut: true).avatar(for: player(lastByte: 16), me: me)
        XCTAssertEqual(light.fill, Paint(0x102D80))
        XCTAssertEqual(light.bubble, Paint(0x58669E))
        // #2867CF and #243C6E times 0.50, 0.56, 0.80.
        let dark = Palette.value(dark: true, lightsOut: true).avatar(for: player(lastByte: 16), me: me)
        XCTAssertEqual(dark.fill, Paint(0x143AA6))
        XCTAssertEqual(dark.bubble, Paint(0x122258))

        let lit = Palette.value(dark: false, lightsOut: false).eventColors(.advancement)
        XCTAssertEqual(lit.fill, Paint(0xFFC533))
        XCTAssertEqual(lit.ink, Paint(0x3A2700))
        let out = Palette.value(dark: false, lightsOut: true).eventColors(.advancement)
        XCTAssertEqual(out.fill, Paint(0x665720))
        XCTAssertEqual(out.ink, Paint(0xC9CFEE))
    }

    // MARK: - Layout

    func testTheRoomKeepsItsShape() {
        XCTAssertEqual(RoomLayout.scale(for: CGSize(width: 390, height: 844)), 1, accuracy: 0.0001)
        XCTAssertEqual(RoomLayout.scale(for: CGSize(width: 375, height: 667)), 667.0 / 844, accuracy: 0.0001)
        XCTAssertEqual(RoomLayout.scale(for: CGSize(width: 430, height: 1000)), 430.0 / 390, accuracy: 0.0001)
        XCTAssertEqual(RoomLayout.origin(for: CGSize(width: 490, height: 844)), CGPoint(x: 50, y: 0))
        XCTAssertEqual(RoomLayout.origin(for: CGSize(width: 390, height: 944)), CGPoint(x: 0, y: 50))
    }

    func testALabelThatWouldLeaveTheScreenMovesLeft() {
        // The mailbox is centred at 340, so 100 points of label just fit.
        XCTAssertEqual(RoomLayout.labelShift(center: 340, width: 80), 0)
        XCTAssertEqual(RoomLayout.labelShift(center: 340, width: 100), 0)
        XCTAssertEqual(RoomLayout.labelShift(center: 340, width: 130), -15)
        XCTAssertEqual(RoomLayout.labelShift(center: 103, width: 130), 0)
    }

    /// The offline capsule of a header is larger than the label of a thing in the room.
    func testPillSizes() {
        XCTAssertEqual(
            PillSize.room,
            PillSize(spacing: 5, minHeight: 0, vertical: 5, leading: 9, trailing: 12, corner: 22, icon: 19))
        XCTAssertEqual(
            PillSize.header,
            PillSize(spacing: 8, minHeight: 36, vertical: 8, leading: 12, trailing: 12, corner: 18, icon: 20))
    }

    func testBadgeStopsAtNinetyNine() {
        XCTAssertEqual(BadgeText.of(1), "1")
        XCTAssertEqual(BadgeText.of(99), "99")
        XCTAssertEqual(BadgeText.of(100), "99+")
    }

    // MARK: - Strings

    func testTheStringsOfTheNewDesign() throws {
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "App/Localizable.xcstrings")
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as? [String: Any])
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        let expected = [
            "Home": "首頁", "Activity": "動態", "Messages": "私訊", "Map": "地圖", "Quests": "任務",
            "Online %lld": "在線 %lld", "%lld players online": "%lld 人在線", "Me": "你",
            "Join a server": "加入伺服器", "Remove server": "移除伺服器", "Switch server": "切換伺服器",
            "All": "全部", "Advancements and quests": "成就與任務", "Joins and leaves": "上線與下線",
            "Server": "伺服器", "Send a message": "傳訊息", "Message %@": "私訊%@", "New message": "新私訊",
            "Player name": "玩家名稱", "Reached the goal": "達成成就", "Completed the quest": "完成任務",
            "No activity yet": "還沒有動態", "Nothing here": "沒有動態", "Try again": "再傳一次",
            "Try again in %lld s": "%lld秒後再傳", "Edit": "修改", "Player not found": "找不到這個玩家",
            "Sending too fast, wait a moment": "訊息傳太快，請稍等",
            "Too many tries, try again later": "試太多次，請稍後再試", "Pair again to continue": "需要重新配對",
            "Pair again": "重新配對", "You cannot use this server": "不能使用這個伺服器",
            "Choose another server": "換一個伺服器", "Not open yet": "還沒開放", "Scan": "掃描", "Enter": "輸入",
            "Paste": "貼上", "Pairing": "配對中", "Scan again": "再掃一次", "Pair in %lld s": "%lld秒後再試",
            "The camera is not available": "不能使用相機", "Enter it by hand": "手動輸入",
            "The pairing code no longer works": "配對碼已失效",
            "The pairing code has 8 characters": "配對碼要有8碼", "The address is not valid": "網址格式不對",
            "The address has to start with https": "網址要用https開頭",
            "The server paused pairing, wait a moment": "伺服器暫停配對，請稍等",
            "This server does not allow you to use it": "這個伺服器不允許你使用",
            "Room on the left": "左邊的房間", "Room on the right": "右邊的房間", "Back": "返回",
            "Only you two can see this": "只有你們看得到",
            // Two interpolations look up "%@ %@"; the order lives in the values.
            "Private message, %@ to %@": "私訊，%1$@傳給%2$@", "Reply": "回覆",
            // The map, the notifications and the demo.
            "Loading the map": "載入地圖",
            "Change map": "換地圖",
            "All players": "全部玩家",
            "Go to yourself": "回到自己",
            "Nobody is online": "沒有人在線",
            "This server has no map": "這個伺服器沒有地圖",
            "Retry": "再試一次",
            "Close the list of maps": "關閉地圖清單",
            "Close the list of players": "關閉玩家清單",
            "Players": "玩家",
            "Find %@": "找%@",
            "Follow %@": "跟著%@",
            "Stop following %@": "不要再跟著%@",
            "Follow": "跟著",
            "Following": "正在跟著",
            "No map": "沒有地圖",
            "%@ is not on the map": "地圖上找不到%@",
            "Overworld": "主世界",
            "The Nether": "地獄",
            "The End": "終界",
            "Notifications": "通知",
            "Close the menu": "關閉選單",
            "Close the list": "關閉名單",
            "Install Bark": "安裝Bark",
            "Copy the address in Bark": "在Bark複製網址",
            "Open Bark": "打開Bark",
            "Paste the address": "貼上網址",
            "Address of Bark": "Bark的網址",
            "Send a test notification": "送一則測試通知",
            "Sending": "正在送出",
            "Sent. Did it arrive?": "已送出，收到了嗎",
            "It arrived": "收到了",
            "Send again": "再送一次",
            "The address of Bark is not right": "Bark的網址不對",
            "The test could not be sent": "測試送不出去",
            "The address of Bark no longer works": "Bark的網址失效了",
            "Send another test": "再送一次測試",
            "Sent": "已送出",
            "Change the address": "換網址",
            "Turn off notifications": "關閉通知",
            "Turn off notifications for %@": "關閉%@的通知",
            "Mentions of you": "有人提到我",
            "Followed players join": "關注的玩家上線",
            "Followed players": "關注的玩家",
            "Choose players": "挑選玩家",
            "Done": "完成",
            "Online": "在線",
            "Seen recently": "最近出現",
            "The change was not saved": "沒有存成功",
            "Demo": "示範",
            "Leave the demo": "離開示範",
            "Look at the demo first": "先看看示範",
            "Demo server": "示範伺服器",
            "Demo island": "示範島",
            "Change chapter": "換章節",
            "Getting started": "起步",
            "Machines": "機器",
            "Journeys": "遠行",
            "Crafting table": "工作台",
            "Iron age": "鐵器時代",
            "First machine": "第一台機器",
            "Automatic furnace": "自動熔爐",
            "Storage system": "儲存系統",
            "Jetpack": "噴射背包",
            "Generator": "發電機",
            "Cables": "電線",
            "Crusher": "粉碎機",
            "Alloy furnace": "合金爐",
            "Diamond drill": "鑽石鑽頭",
            "Solar panel": "太陽能板",
            "Nether portal": "地獄門",
            "Blaze rod": "烈焰桿",
            "Eye of Ender": "終界之眼",
            "Ender Dragon": "終界龍",
            "Elytra": "鞘翅",
            "Shulker box": "界伏盒",
            "Wait, I am picking up my things": "等我撿東西",
            "Are you coming online?": "你要上線嗎",
        ]
        for (key, chinese) in expected {
            let languages = strings[key]?["localizations"] as? [String: [String: Any]]
            let value = (languages?["zh-Hant"]?["stringUnit"] as? [String: String])?["value"]
            XCTAssertEqual(value, chinese, key)
            XCTAssertNotNil(languages?["en"], key)
        }
    }

    // MARK: - The wrapping rows of the feed

    private func item(_ width: CGFloat, _ height: CGFloat = 20, baseline: CGFloat? = nil) -> Wrap.Item {
        Wrap.Item(size: CGSize(width: width, height: height), baseline: baseline)
    }

    func testWhatFitsStaysOnOneLineAndTheRowHugsIt() {
        let row = Wrap.arrange([item(30, 24), item(60), item(40)], width: 300, spacing: 6, placement: .centered)
        XCTAssertEqual(row.size, CGSize(width: 142, height: 24))
        XCTAssertEqual(row.frames.map(\.minX), [0, 36, 102])
        XCTAssertEqual(row.frames.map(\.minY), [0, 2, 2])
    }

    /// Like the design, a row that wraps takes the whole width and centers each line in it.
    func testOnlyWhatDoesNotFitMovesToTheNextLine() {
        let row = Wrap.arrange([item(30, 24), item(80), item(40)], width: 120, spacing: 6, placement: .centered)
        XCTAssertEqual(row.size, CGSize(width: 120, height: 44))
        XCTAssertEqual(row.frames.map(\.minX), [2, 38, 40])
        XCTAssertEqual(row.frames.map(\.minY), [0, 2, 24])
    }

    func testAnExactFitDoesNotWrap() {
        let row = Wrap.arrange([item(100), item(40)], width: 146, spacing: 6, placement: .centered)
        XCTAssertEqual(row.size, CGSize(width: 146, height: 20))
    }

    func testTheTimeOfANameRowStaysAtTheRight() {
        let items = [item(40), item(80), item(50)]
        let one = Wrap.arrange(items, width: 300, spacing: 6, placement: .lastTrailing)
        XCTAssertEqual(one.size, CGSize(width: 300, height: 20))
        XCTAssertEqual(one.frames.map(\.minX), [0, 46, 250])
        let two = Wrap.arrange(items, width: 150, spacing: 6, placement: .lastTrailing)
        XCTAssertEqual(two.size, CGSize(width: 150, height: 40))
        XCTAssertEqual(two.frames.map(\.minX), [0, 46, 100])
        XCTAssertEqual(two.frames.map(\.minY), [0, 0, 20])
    }

    func testTheTextsOfANameRowShareABaseline() {
        let row = Wrap.arrange(
            [item(40, 20, baseline: 15), item(40, 16, baseline: 12)],
            width: 300, spacing: 6, placement: .lastTrailing)
        XCTAssertEqual(row.size.height, 20)
        XCTAssertEqual(row.frames.map(\.minY), [0, 3])
    }

    func testWithoutAWidthNothingWrapsOrIsPushedAway() {
        let row = Wrap.arrange([item(40), item(50)], width: .infinity, spacing: 6, placement: .lastTrailing)
        XCTAssertEqual(row.size, CGSize(width: 96, height: 20))
        XCTAssertEqual(row.frames.map(\.minX), [0, 46])
    }

    /// The private card without a time: nothing is pushed to the right.
    func testAWrappingRowCanStartEveryLineAtTheLeft() {
        let row = Wrap.arrange([item(100), item(40), item(60)], width: 150, spacing: 6, placement: .leading)
        XCTAssertEqual(row.size, CGSize(width: 150, height: 40))
        XCTAssertEqual(row.frames.map(\.minX), [0, 106, 0])
        XCTAssertEqual(row.frames.map(\.minY), [0, 0, 20])
    }

    /// The private card keeps its gap between the lines too.
    func testLinesCanBeSpacedApart() {
        let row = Wrap.arrange(
            [item(100), item(60)], width: 150, spacing: 6, lineSpacing: 7, placement: .leading)
        XCTAssertEqual(row.size, CGSize(width: 150, height: 47))
        XCTAssertEqual(row.frames.map(\.minY), [0, 27])
    }

    func testWithoutBaselinesTheItemsOfALineAreCentered() {
        let row = Wrap.arrange([item(20, 20), item(40, 16)], width: 100, spacing: 6, placement: .lastTrailing)
        XCTAssertEqual(row.frames.map(\.minY), [0, 2])
    }
}
