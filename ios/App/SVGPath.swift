import Foundation

/// Reads the `d` strings of the design: M L H V C S A Z in both cases.
enum SVGPath {
    /// Everything is absolute, and arcs are already cubic curves.
    enum Command: Equatable {
        case move(CGPoint)
        case line(CGPoint)
        case curve(to: CGPoint, CGPoint, CGPoint)
        case close
    }

    /// Nil when the string is not a path this reader knows.
    static func commands(_ d: String) -> [Command]? {
        var reader = Reader(bytes: Array(d.utf8))
        var result: [Command] = []
        var current = CGPoint.zero
        var start = CGPoint.zero
        var letter: Character?
        // The second control point of the curve just before, which S mirrors.
        var lastControl: CGPoint?

        while !reader.atEnd {
            if let next = reader.letter() {
                letter = next
            } else if letter == nil || letter == "Z" || letter == "z" {
                return nil
            }
            guard let command = letter else { return nil }
            if result.isEmpty && command != "M" && command != "m" { return nil }
            let relative = command.isLowercase
            let origin = relative ? current : .zero
            func point() -> CGPoint? {
                guard let x = reader.number(), let y = reader.number() else { return nil }
                return CGPoint(x: origin.x + x, y: origin.y + y)
            }
            var control: CGPoint?

            switch command.uppercased() {
            case "M":
                guard let end = point() else { return nil }
                result.append(.move(end))
                current = end
                start = end
                // More pairs after a move are lines.
                letter = relative ? "l" : "L"
            case "L":
                guard let end = point() else { return nil }
                result.append(.line(end))
                current = end
            case "H":
                guard let x = reader.number() else { return nil }
                current.x = origin.x + x
                result.append(.line(current))
            case "V":
                guard let y = reader.number() else { return nil }
                current.y = origin.y + y
                result.append(.line(current))
            case "C":
                guard let first = point(), let second = point(), let end = point() else { return nil }
                result.append(.curve(to: end, first, second))
                current = end
                control = second
            case "S":
                guard let second = point(), let end = point() else { return nil }
                let first = lastControl.map {
                    CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y)
                }
                result.append(.curve(to: end, first ?? current, second))
                current = end
                control = second
            case "A":
                guard let rx = reader.number(), let ry = reader.number(), let angle = reader.number(),
                    let large = reader.flag(), let sweep = reader.flag(), let end = point()
                else { return nil }
                result += arc(
                    from: current, to: end, radii: (rx, ry), degrees: angle, large: large, sweep: sweep)
                current = end
            case "Z":
                result.append(.close)
                current = start
            default:
                return nil
            }
            lastControl = control
            reader.skipSeparators()
        }
        return result
    }

    /// The conversion of the SVG specification, appendix B.2, then one cubic per quarter turn.
    private static func arc(
        from a: CGPoint, to b: CGPoint, radii: (Double, Double), degrees: Double, large: Bool, sweep: Bool
    ) -> [Command] {
        if a == b { return [] }
        var rx = abs(radii.0), ry = abs(radii.1)
        if rx == 0 || ry == 0 { return [.line(b)] }
        let phi = degrees * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let halfX = Double(a.x - b.x) / 2, halfY = Double(a.y - b.y) / 2
        let x = cosPhi * halfX + sinPhi * halfY
        let y = -sinPhi * halfX + cosPhi * halfY
        let oversize = x * x / (rx * rx) + y * y / (ry * ry)
        if oversize > 1 {
            rx *= oversize.squareRoot()
            ry *= oversize.squareRoot()
        }
        let denominator = rx * rx * y * y + ry * ry * x * x
        let factor =
            (large == sweep ? -1.0 : 1.0) * max(0, (rx * rx * ry * ry - denominator) / denominator).squareRoot()
        let cx = factor * rx * y / ry
        let cy = -factor * ry * x / rx
        let centerX = cosPhi * cx - sinPhi * cy + Double(a.x + b.x) / 2
        let centerY = sinPhi * cx + cosPhi * cy + Double(a.y + b.y) / 2

        let begin = atan2((y - cy) / ry, (x - cx) / rx)
        var turn = atan2((-y - cy) / ry, (-x - cx) / rx) - begin
        if sweep && turn < 0 { turn += 2 * .pi }
        if !sweep && turn > 0 { turn -= 2 * .pi }

        let pieces = max(1, Int((abs(turn) / (.pi / 2) - 1e-9).rounded(.up)))
        let step = turn / Double(pieces)
        let handle = 4.0 / 3 * tan(step / 4)
        func onEllipse(_ u: Double, _ v: Double) -> CGPoint {
            CGPoint(
                x: centerX + cosPhi * rx * u - sinPhi * ry * v,
                y: centerY + sinPhi * rx * u + cosPhi * ry * v)
        }
        return (0..<pieces).map { index in
            let t1 = begin + Double(index) * step, t2 = t1 + step
            let first = onEllipse(cos(t1) - handle * sin(t1), sin(t1) + handle * cos(t1))
            let second = onEllipse(cos(t2) + handle * sin(t2), sin(t2) - handle * cos(t2))
            // The last piece ends exactly where the string says.
            let end = index == pieces - 1 ? b : onEllipse(cos(t2), sin(t2))
            return .curve(to: end, first, second)
        }
    }

    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        var atEnd: Bool { index >= bytes.count }

        private func byte(_ offset: Int = 0) -> Character? {
            index + offset < bytes.count ? Character(UnicodeScalar(bytes[index + offset])) : nil
        }

        mutating func skipSeparators() {
            while let next = byte(), next == "," || next.isWhitespace { index += 1 }
        }

        mutating func letter() -> Character? {
            skipSeparators()
            // "e" only appears inside numbers.
            guard let next = byte(), next.isLetter else { return nil }
            index += 1
            return next
        }

        /// Numbers may touch: "-3-2.1" is two of them, and so is "1.5.9".
        mutating func number() -> Double? {
            skipSeparators()
            var text = ""
            func take() {
                text.append(byte()!)
                index += 1
            }
            func digits() {
                while byte()?.isWholeNumber == true { take() }
            }
            if byte() == "-" || byte() == "+" { take() }
            digits()
            if byte() == "." {
                take()
                digits()
            }
            if byte() == "e" || byte() == "E" {
                take()
                if byte() == "-" || byte() == "+" { take() }
                digits()
            }
            return Double(text)
        }

        /// The flags of an arc are one digit and need no separator.
        mutating func flag() -> Bool? {
            skipSeparators()
            guard let next = byte(), next == "0" || next == "1" else { return nil }
            index += 1
            return next == "1"
        }
    }
}

#if canImport(SwiftUI)
import SwiftUI

extension Path {
    /// Empty when the string cannot be read; the tests read every string the app uses.
    init(svg d: String) {
        self.init()
        for command in SVGPath.commands(d) ?? [] {
            switch command {
            case .move(let point): move(to: point)
            case .line(let point): addLine(to: point)
            case .curve(let end, let first, let second): addCurve(to: end, control1: first, control2: second)
            case .close: closeSubpath()
            }
        }
    }
}
#endif
