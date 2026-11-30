// SVG path data, read into absolute moves, lines, cubic and quadratic curves.
//
// Every command of SVG 1.1's path grammar, absolute and relative: M L H V C S
// Q T A Z. Arcs become cubic curves (at most a quarter turn each), so whoever
// draws the result needs only those four segments; the shorthand curves (S, T)
// become their full forms with the control point reflected. Numbers are read
// as SVG writes them when it is being brief — `.63.63` is two numbers,
// `1-2` is two, an arc's flags may be run together (`0 011 0`).

import Foundation

public enum SVGPathSegment: Equatable, Sendable {
    case move(Double, Double)
    case line(Double, Double)
    case quad(Double, Double, Double, Double)
    case cubic(Double, Double, Double, Double, Double, Double)
    case close
}

public struct SVGPathError: Error, Equatable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
}

public enum SVGPath {
    public static func parse(_ data: String) throws -> [SVGPathSegment] {
        var scanner = Scanner(Array(data.utf8))
        var out: [SVGPathSegment] = []
        var current = (x: 0.0, y: 0.0)
        var start = (x: 0.0, y: 0.0)
        // The previous segment's second control point, for S and T.
        var lastCubic: (Double, Double)?
        var lastQuad: (Double, Double)?
        var command: UInt8?

        while true {
            scanner.skipSeparators()
            guard let next = scanner.peek() else { break }
            if Scanner.isCommand(next) {
                command = next
                scanner.index += 1
            } else if command == nil {
                throw SVGPathError(message: "expected a command at \(scanner.index)")
            }
            guard let op = command else { break }
            let relative = op >= UInt8(ascii: "a")
            let dx = relative ? current.x : 0, dy = relative ? current.y : 0

            switch op | 0x20 {
            case UInt8(ascii: "m"):
                let x = try scanner.number() + dx, y = try scanner.number() + dy
                out.append(.move(x, y))
                current = (x, y)
                start = current
                lastCubic = nil
                lastQuad = nil
                // Pairs after a move are lines, relative if the move was.
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "l"):
                let x = try scanner.number() + dx, y = try scanner.number() + dy
                out.append(.line(x, y))
                current = (x, y)
                lastCubic = nil
                lastQuad = nil
            case UInt8(ascii: "h"):
                let x = try scanner.number() + dx
                out.append(.line(x, current.y))
                current.x = x
                lastCubic = nil
                lastQuad = nil
            case UInt8(ascii: "v"):
                let y = try scanner.number() + dy
                out.append(.line(current.x, y))
                current.y = y
                lastCubic = nil
                lastQuad = nil
            case UInt8(ascii: "c"):
                let x1 = try scanner.number() + dx, y1 = try scanner.number() + dy
                let x2 = try scanner.number() + dx, y2 = try scanner.number() + dy
                let x = try scanner.number() + dx, y = try scanner.number() + dy
                out.append(.cubic(x1, y1, x2, y2, x, y))
                lastCubic = (x2, y2)
                lastQuad = nil
                current = (x, y)
            case UInt8(ascii: "s"):
                let (x1, y1) = lastCubic.map { (2 * current.x - $0.0, 2 * current.y - $0.1) } ?? (current.x, current.y)
                let x2 = try scanner.number() + dx, y2 = try scanner.number() + dy
                let x = try scanner.number() + dx, y = try scanner.number() + dy
                out.append(.cubic(x1, y1, x2, y2, x, y))
                lastCubic = (x2, y2)
                lastQuad = nil
                current = (x, y)
            case UInt8(ascii: "q"):
                let x1 = try scanner.number() + dx, y1 = try scanner.number() + dy
                let x = try scanner.number() + dx, y = try scanner.number() + dy
                out.append(.quad(x1, y1, x, y))
                lastQuad = (x1, y1)
                lastCubic = nil
                current = (x, y)
            case UInt8(ascii: "t"):
                let (x1, y1) = lastQuad.map { (2 * current.x - $0.0, 2 * current.y - $0.1) } ?? (current.x, current.y)
                let x = try scanner.number() + dx, y = try scanner.number() + dy
                out.append(.quad(x1, y1, x, y))
                lastQuad = (x1, y1)
                lastCubic = nil
                current = (x, y)
            case UInt8(ascii: "a"):
                let rx = try scanner.number(), ry = try scanner.number(), rotation = try scanner.number()
                let large = try scanner.flag(), sweep = try scanner.flag()
                let x = try scanner.number() + dx, y = try scanner.number() + dy
                out.append(contentsOf: arc(from: current, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep, to: (x, y)))
                current = (x, y)
                lastCubic = nil
                lastQuad = nil
            case UInt8(ascii: "z"):
                out.append(.close)
                current = start
                lastCubic = nil
                lastQuad = nil
                // Z takes no numbers; what follows must be a command.
                command = nil
            default:
                throw SVGPathError(message: "unknown command \(Character(UnicodeScalar(op)))")
            }
        }
        return out
    }

    /// An elliptical arc as cubic curves, by SVG's own conversion from endpoint
    /// to centre parameters (SVG 1.1 appendix F.6).
    static func arc(
        from p0: (x: Double, y: Double), rx rxIn: Double, ry ryIn: Double, rotation: Double,
        large: Bool, sweep: Bool, to p1: (x: Double, y: Double)
    ) -> [SVGPathSegment] {
        if p0.x == p1.x && p0.y == p1.y { return [] }
        var rx = abs(rxIn), ry = abs(ryIn)
        if rx == 0 || ry == 0 { return [.line(p1.x, p1.y)] }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let mx = (p0.x - p1.x) / 2, my = (p0.y - p1.y) / 2
        let x1 = cosPhi * mx + sinPhi * my
        let y1 = -sinPhi * mx + cosPhi * my
        // Radii too small for the endpoints grow until they fit.
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 {
            rx *= lambda.squareRoot()
            ry *= lambda.squareRoot()
        }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var factor = denominator == 0 ? 0 : (max(0, numerator) / denominator).squareRoot()
        if large == sweep { factor = -factor }
        let cxp = factor * rx * y1 / ry
        let cyp = -factor * ry * x1 / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2

        func angle(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            atan2(ux * vy - uy * vx, ux * vx + uy * vy)
        }
        let theta1 = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }

        let pieces = max(1, Int((abs(delta) / (.pi / 2) - 1e-9).rounded(.up)))
        let step = delta / Double(pieces)
        let k = 4.0 / 3.0 * tan(step / 4)
        var segments: [SVGPathSegment] = []
        var t = theta1
        func point(_ a: Double) -> (Double, Double) {
            let ex = rx * cos(a), ey = ry * sin(a)
            return (cosPhi * ex - sinPhi * ey + cx, sinPhi * ex + cosPhi * ey + cy)
        }
        func derivative(_ a: Double) -> (Double, Double) {
            let ex = -rx * sin(a), ey = ry * cos(a)
            return (cosPhi * ex - sinPhi * ey, sinPhi * ex + cosPhi * ey)
        }
        for index in 0..<pieces {
            let t2 = t + step
            let (sx, sy) = point(t), (ex, ey) = index == pieces - 1 ? (p1.x, p1.y) : point(t2)
            let (d1x, d1y) = derivative(t), (d2x, d2y) = derivative(t2)
            segments.append(.cubic(sx + k * d1x, sy + k * d1y, ex - k * d2x, ey - k * d2y, ex, ey))
            t = t2
        }
        return segments
    }
}

private struct Scanner {
    let bytes: [UInt8]
    var index = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    static func isCommand(_ c: UInt8) -> Bool {
        switch c | 0x20 {
        case UInt8(ascii: "m"), UInt8(ascii: "l"), UInt8(ascii: "h"), UInt8(ascii: "v"), UInt8(ascii: "c"),
             UInt8(ascii: "s"), UInt8(ascii: "q"), UInt8(ascii: "t"), UInt8(ascii: "a"), UInt8(ascii: "z"):
            return (c >= UInt8(ascii: "A") && c <= UInt8(ascii: "Z")) || (c >= UInt8(ascii: "a") && c <= UInt8(ascii: "z"))
        default:
            return false
        }
    }

    func peek() -> UInt8? { index < bytes.count ? bytes[index] : nil }

    mutating func skipSeparators() {
        while let c = peek(), c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == UInt8(ascii: ",") { index += 1 }
    }

    /// An arc flag: one character, 0 or 1, separators optional.
    mutating func flag() throws -> Bool {
        skipSeparators()
        guard let c = peek(), c == UInt8(ascii: "0") || c == UInt8(ascii: "1") else {
            throw SVGPathError(message: "expected an arc flag at \(index)")
        }
        index += 1
        return c == UInt8(ascii: "1")
    }

    mutating func number() throws -> Double {
        skipSeparators()
        let begin = index
        if let c = peek(), c == UInt8(ascii: "-") || c == UInt8(ascii: "+") { index += 1 }
        var digits = false, dot = false
        while let c = peek() {
            if c >= UInt8(ascii: "0") && c <= UInt8(ascii: "9") {
                digits = true
                index += 1
            } else if c == UInt8(ascii: "."), !dot {
                dot = true
                index += 1
            } else {
                break
            }
        }
        if digits, let c = peek(), c == UInt8(ascii: "e") || c == UInt8(ascii: "E") {
            let save = index
            index += 1
            if let s = peek(), s == UInt8(ascii: "-") || s == UInt8(ascii: "+") { index += 1 }
            var exponent = false
            while let d = peek(), d >= UInt8(ascii: "0") && d <= UInt8(ascii: "9") {
                exponent = true
                index += 1
            }
            if !exponent { index = save }
        }
        guard digits, let value = Double(String(decoding: bytes[begin..<index], as: UTF8.self)) else {
            throw SVGPathError(message: "expected a number at \(begin)")
        }
        return value
    }
}
