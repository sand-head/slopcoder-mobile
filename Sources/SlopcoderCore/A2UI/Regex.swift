// Regular expressions, written here rather than handed to the platform.
//
// Two dialects share one parser and one matcher:
//
// - `.dialect`, the A2UI regex dialect the `regex` function uses (protocol
//   §"The regex function"): a portable subset of ECMAScript `Pattern` in
//   Unicode mode with no flags, checked statically for constructs that
//   backtrack catastrophically before it ever runs.
// - `.schema`, ECMAScript in Unicode mode as JSON Schema's `pattern` and
//   `patternProperties` use it, with `\p{...}` for the property escapes the
//   spec's own schemas name (`\p{XID_Start}`, `\p{XID_Continue}`).
//
// Why not NSRegularExpression: on Linux it is ICU through
// swift-corelibs-foundation, on iOS ICU through Apple's Foundation, and
// neither is ECMAScript — `\w`, `\b`, `$` before a final newline and `.`
// differ. Translating a pattern for ICU and hoping two builds of ICU agree is
// the hard way to get the same answer on both platforms. Here the matcher is
// ours, so the semantics are the spec's on every platform: matching is by
// code point, `\d \w \b` are ASCII, `\s` is ECMAScript's WhiteSpace and
// LineTerminator set, `.` excludes U+000A, U+000D, U+2028 and U+2029, `^` and
// `$` match only at the ends, and a match is a search, like `RegExp.test`.
//
// Run time is bounded twice: the static check rejects the patterns whose
// backtracking explodes, and the matcher — a backtracking VM over an explicit
// stack, so no input can overflow the call stack — gives up after a fixed
// number of steps.

import Foundation

public struct A2UIRegex: Sendable {
    public enum Dialect: Sendable { case dialect, schema }

    public let pattern: String
    private let program: RegexProgram
    let ast: RegexNode

    /// Parses `pattern`. A pattern that does not parse in the dialect, or uses
    /// a construct it leaves out, throws `.expression` with
    /// `UNSUPPORTED_SYNTAX`; in `.dialect`, a pattern the safety check rejects
    /// throws with that rule's token.
    public init(_ pattern: String, dialect: Dialect) throws {
        self.pattern = pattern
        let scalars = Array(pattern.unicodeScalars)
        if dialect == .dialect, scalars.count > A2UILimits.maxPatternLength {
            throw A2UIError(.expression, "PATTERN_TOO_LONG: the pattern is longer than \(A2UILimits.maxPatternLength) code points.")
        }
        var parser = RegexParser(scalars, dialect: dialect)
        let ast = try parser.parse()
        if dialect == .dialect { try RegexSafety.check(ast) }
        self.ast = ast
        program = try RegexCompiler.compile(ast)
    }

    /// Whether the pattern matches anywhere in `value`. Throws `.expression`
    /// when the match runs past its step budget.
    public func test(_ value: String) throws -> Bool {
        try program.search(Array(value.unicodeScalars).map(\.value))
    }

    static func error(_ message: String) -> A2UIError {
        A2UIError(.expression, "UNSUPPORTED_SYNTAX: \(message)")
    }
}

// MARK: - character sets

/// A set of code points: sorted, disjoint, closed ranges, plus Unicode
/// properties (schema dialect only).
struct CharSet: Hashable, Sendable {
    var ranges: [ClosedRange<UInt32>]
    var properties: [UnicodeProperty] = []
    var negated = false

    static let maxScalar: UInt32 = 0x10FFFF

    init(_ ranges: [ClosedRange<UInt32>], properties: [UnicodeProperty] = [], negated: Bool = false) {
        self.ranges = Self.normalize(ranges)
        self.properties = properties
        self.negated = negated
        if negated, properties.isEmpty {
            self.ranges = Self.complement(self.ranges)
            self.negated = false
        }
    }

    static func single(_ scalar: UInt32) -> CharSet { CharSet([scalar...scalar]) }

    static let digit = CharSet([0x30...0x39])
    static let word = CharSet([0x30...0x39, 0x41...0x5A, 0x5F...0x5F, 0x61...0x7A])
    static let space = CharSet([
        0x09...0x0D, 0x20...0x20, 0xA0...0xA0, 0x1680...0x1680, 0x2000...0x200A,
        0x2028...0x2029, 0x202F...0x202F, 0x205F...0x205F, 0x3000...0x3000, 0xFEFF...0xFEFF,
    ])
    /// `.`: everything but the line terminators.
    static let dot = CharSet([0x0A...0x0A, 0x0D...0x0D, 0x2028...0x2029], negated: true)

    var isEmpty: Bool { ranges.isEmpty && properties.isEmpty && !negated }

    func contains(_ scalar: UInt32) -> Bool {
        var found = false
        var low = 0
        var high = ranges.count - 1
        while low <= high {
            let mid = (low + high) / 2
            if ranges[mid].upperBound < scalar {
                low = mid + 1
            } else if ranges[mid].lowerBound > scalar {
                high = mid - 1
            } else {
                found = true
                break
            }
        }
        if !found, !properties.isEmpty, let unicode = Unicode.Scalar(scalar) {
            found = properties.contains { $0.matches(unicode) }
        }
        return found != negated
    }

    func union(_ other: CharSet) -> CharSet {
        if negated || other.negated {
            // Only property sets keep a negation; the safety check never
            // meets one. Approximate by everything, which over-reports overlap.
            return CharSet([0...Self.maxScalar])
        }
        return CharSet(ranges + other.ranges, properties: properties + other.properties)
    }

    func overlaps(_ other: CharSet) -> Bool {
        if !properties.isEmpty || !other.properties.isEmpty || negated || other.negated { return true }
        var i = 0
        var j = 0
        while i < ranges.count, j < other.ranges.count {
            if ranges[i].overlaps(other.ranges[j]) { return true }
            if ranges[i].upperBound < other.ranges[j].upperBound { i += 1 } else { j += 1 }
        }
        return false
    }

    static func normalize(_ ranges: [ClosedRange<UInt32>]) -> [ClosedRange<UInt32>] {
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var out: [ClosedRange<UInt32>] = []
        for range in sorted {
            if let last = out.last, range.lowerBound <= last.upperBound &+ 1 {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, range.upperBound)
            } else {
                out.append(range)
            }
        }
        return out
    }

    static func complement(_ ranges: [ClosedRange<UInt32>]) -> [ClosedRange<UInt32>] {
        var out: [ClosedRange<UInt32>] = []
        var next: UInt32 = 0
        for range in ranges {
            if range.lowerBound > next { out.append(next...(range.lowerBound - 1)) }
            if range.upperBound >= maxScalar { return out }
            next = range.upperBound + 1
        }
        if next <= maxScalar { out.append(next...maxScalar) }
        return out
    }
}

/// The property escapes the schema dialect knows.
struct UnicodeProperty: Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case xidStart, xidContinue, idStart, idContinue, alphabetic, whiteSpace
        case category(Set<String>)
    }

    var kind: Kind
    var negated: Bool

    init?(name: String, negated: Bool) {
        self.negated = negated
        switch name {
        case "XID_Start", "XIDS": kind = .xidStart
        case "XID_Continue", "XIDC": kind = .xidContinue
        case "ID_Start", "IDS": kind = .idStart
        case "ID_Continue", "IDC": kind = .idContinue
        case "Alphabetic", "Alpha": kind = .alphabetic
        case "White_Space", "space": kind = .whiteSpace
        case "L", "Letter": kind = .category(["Lu", "Ll", "Lt", "Lm", "Lo"])
        case "N", "Number": kind = .category(["Nd", "Nl", "No"])
        case "P", "Punctuation": kind = .category(["Pc", "Pd", "Ps", "Pe", "Pi", "Pf", "Po"])
        case "S", "Symbol": kind = .category(["Sm", "Sc", "Sk", "So"])
        case "Z", "Separator": kind = .category(["Zs", "Zl", "Zp"])
        case "Lu", "Ll", "Lt", "Lm", "Lo", "Nd", "Nl", "No", "Zs": kind = .category([name])
        default: return nil
        }
    }

    func matches(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        let result: Bool
        switch kind {
        case .xidStart: result = properties.isXIDStart
        case .xidContinue: result = properties.isXIDContinue
        case .idStart: result = properties.isIDStart
        case .idContinue: result = properties.isIDContinue
        case .alphabetic: result = properties.isAlphabetic
        case .whiteSpace: result = properties.isWhitespace
        case .category(let names): result = names.contains(Self.abbreviation(properties.generalCategory))
        }
        return result != negated
    }

    private static func abbreviation(_ category: Unicode.GeneralCategory) -> String {
        switch category {
        case .uppercaseLetter: return "Lu"
        case .lowercaseLetter: return "Ll"
        case .titlecaseLetter: return "Lt"
        case .modifierLetter: return "Lm"
        case .otherLetter: return "Lo"
        case .decimalNumber: return "Nd"
        case .letterNumber: return "Nl"
        case .otherNumber: return "No"
        case .connectorPunctuation: return "Pc"
        case .dashPunctuation: return "Pd"
        case .openPunctuation: return "Ps"
        case .closePunctuation: return "Pe"
        case .initialPunctuation: return "Pi"
        case .finalPunctuation: return "Pf"
        case .otherPunctuation: return "Po"
        case .mathSymbol: return "Sm"
        case .currencySymbol: return "Sc"
        case .modifierSymbol: return "Sk"
        case .otherSymbol: return "So"
        case .spaceSeparator: return "Zs"
        case .lineSeparator: return "Zl"
        case .paragraphSeparator: return "Zp"
        default: return "C"
        }
    }
}

// MARK: - syntax tree

indirect enum RegexNode: Hashable, Sendable {
    case empty
    case set(CharSet)
    case start, end
    case boundary(Bool)
    case group(RegexNode)
    case look(RegexNode, negative: Bool)
    case concat([RegexNode])
    case alt([RegexNode])
    case rep(RegexNode, min: Int, max: Int?, lazy: Bool)
}

struct RegexParser {
    private let scalars: [Unicode.Scalar]
    private let dialect: A2UIRegex.Dialect
    private var index = 0
    private var depth = 0

    init(_ scalars: [Unicode.Scalar], dialect: A2UIRegex.Dialect) {
        self.scalars = scalars
        self.dialect = dialect
    }

    mutating func parse() throws -> RegexNode {
        let node = try disjunction()
        if index < scalars.count { throw A2UIRegex.error("unexpected '\(scalars[index])' at \(index)") }
        return node
    }

    private var current: Unicode.Scalar? { index < scalars.count ? scalars[index] : nil }

    private func peek(_ offset: Int) -> Unicode.Scalar? {
        index + offset < scalars.count ? scalars[index + offset] : nil
    }

    private mutating func disjunction() throws -> RegexNode {
        depth += 1
        defer { depth -= 1 }
        guard depth <= 128 else { throw A2UIRegex.error("groups nested too deeply") }
        var branches = [try alternative()]
        while current == "|" {
            index += 1
            branches.append(try alternative())
        }
        return branches.count == 1 ? branches[0] : .alt(branches)
    }

    private mutating func alternative() throws -> RegexNode {
        var items: [RegexNode] = []
        while let scalar = current, scalar != "|", scalar != ")" {
            items.append(try term())
        }
        if items.isEmpty { return .empty }
        return items.count == 1 ? items[0] : .concat(items)
    }

    private mutating func term() throws -> RegexNode {
        let scalar = current!
        switch scalar {
        case "^":
            index += 1
            return try noQuantifier(.start)
        case "$":
            index += 1
            return try noQuantifier(.end)
        case "\\" where peek(1) == "b":
            index += 2
            return try noQuantifier(.boundary(true))
        case "\\" where peek(1) == "B":
            index += 2
            return try noQuantifier(.boundary(false))
        case "(" where peek(1) == "?":
            if peek(2) == "=" || peek(2) == "!" {
                let negative = peek(2) == "!"
                index += 3
                let body = try disjunction()
                try expect(")")
                return try noQuantifier(.look(body, negative: negative))
            }
            if peek(2) == "<" {
                if peek(3) == "=" || peek(3) == "!" { throw A2UIRegex.error("lookbehind is not allowed") }
                throw A2UIRegex.error("named groups are not allowed")
            }
            if peek(2) == ":" {
                index += 3
                let body = try disjunction()
                try expect(")")
                return try quantified(.group(body))
            }
            throw A2UIRegex.error("inline flags and unknown group syntax are not allowed")
        default:
            return try quantified(try atom())
        }
    }

    private mutating func noQuantifier(_ node: RegexNode) throws -> RegexNode {
        if let scalar = current, "*+?".unicodeScalars.contains(scalar) || (scalar == "{" && isQuantifierBrace()) {
            throw A2UIRegex.error("nothing to repeat")
        }
        return node
    }

    private mutating func atom() throws -> RegexNode {
        let scalar = current!
        switch scalar {
        case ".":
            index += 1
            return .set(.dot)
        case "(":
            index += 1
            let body = try disjunction()
            try expect(")")
            return .group(body)
        case "[":
            return .set(try characterClass())
        case "\\":
            index += 1
            return try atomEscape()
        case "*", "+", "?":
            throw A2UIRegex.error("nothing to repeat")
        case "{", "}", "]", ")":
            throw A2UIRegex.error("lone '\(scalar)'")
        default:
            index += 1
            return .set(.single(scalar.value))
        }
    }

    private mutating func atomEscape() throws -> RegexNode {
        guard let scalar = current else { throw A2UIRegex.error("pattern ends with '\\'") }
        if ("1"..."9").contains(scalar) { throw A2UIRegex.error("backreferences are not allowed") }
        if scalar == "k" { throw A2UIRegex.error("named backreferences are not allowed") }
        if let set = try classEscape() { return .set(set) }
        return .set(.single(try characterEscape(inClass: false)))
    }

    /// `\d \D \w \W \s \S`, and `\p{...}` in the schema dialect. Nil when the
    /// escape is not a class escape; the cursor is then where it was.
    private mutating func classEscape() throws -> CharSet? {
        guard let scalar = current else { return nil }
        switch scalar {
        case "d": index += 1; return .digit
        case "D": index += 1; return CharSet(CharSet.digit.ranges, negated: true)
        case "w": index += 1; return .word
        case "W": index += 1; return CharSet(CharSet.word.ranges, negated: true)
        case "s": index += 1; return .space
        case "S": index += 1; return CharSet(CharSet.space.ranges, negated: true)
        case "p", "P":
            guard dialect == .schema else { throw A2UIRegex.error("Unicode property escapes are not allowed") }
            let negated = scalar == "P"
            index += 1
            try expect("{")
            var name = ""
            while let next = current, next != "}" {
                name.unicodeScalars.append(next)
                index += 1
            }
            try expect("}")
            if let equals = name.firstIndex(of: "=") { name = String(name[name.index(after: equals)...]) }
            guard let property = UnicodeProperty(name: name, negated: negated) else {
                throw A2UIRegex.error("unknown Unicode property '\(name)'")
            }
            return CharSet([], properties: [property])
        default:
            return nil
        }
    }

    private mutating func characterEscape(inClass: Bool) throws -> UInt32 {
        guard let scalar = current else { throw A2UIRegex.error("pattern ends with '\\'") }
        index += 1
        switch scalar {
        case "t": return 0x09
        case "n": return 0x0A
        case "v": return 0x0B
        case "f": return 0x0C
        case "r": return 0x0D
        case "b" where inClass: return 0x08
        case "-" where inClass: return 0x2D
        case "0":
            if let next = current, ("0"..."9").contains(next) { throw A2UIRegex.error("legacy octal escapes are not allowed") }
            return 0
        case "c":
            throw A2UIRegex.error("control escapes (\\cX) are not allowed")
        case "x":
            guard let value = hex(count: 2) else { throw A2UIRegex.error("malformed \\x escape") }
            return value
        case "u":
            if current == "{" {
                index += 1
                var digits = ""
                while let next = current, next != "}" {
                    digits.unicodeScalars.append(next)
                    index += 1
                }
                try expect("}")
                guard !digits.isEmpty, digits.count <= 8, let value = UInt32(digits, radix: 16), value <= CharSet.maxScalar else {
                    throw A2UIRegex.error("malformed \\u{...} escape")
                }
                return value
            }
            guard let value = hex(count: 4) else { throw A2UIRegex.error("malformed \\u escape") }
            // A surrogate pair spelled as two escapes is one code point.
            if (0xD800...0xDBFF).contains(value), current == "\\", peek(1) == "u" {
                let saved = index
                index += 2
                if let low = hex(count: 4), (0xDC00...0xDFFF).contains(low) {
                    return 0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00)
                }
                index = saved
            }
            return value
        default:
            // Unicode mode allows identity escapes of syntax characters only.
            if "^$\\.*+?()[]{}|/".unicodeScalars.contains(scalar) { return scalar.value }
            throw A2UIRegex.error("'\\\(scalar)' is not a valid escape")
        }
    }

    private mutating func hex(count: Int) -> UInt32? {
        guard index + count <= scalars.count else { return nil }
        var value: UInt32 = 0
        for offset in 0..<count {
            guard let digit = hexDigit(scalars[index + offset]) else { return nil }
            value = value * 16 + digit
        }
        index += count
        return value
    }

    private func hexDigit(_ scalar: Unicode.Scalar) -> UInt32? {
        switch scalar.value {
        case 0x30...0x39: return scalar.value - 0x30
        case 0x41...0x46: return scalar.value - 0x41 + 10
        case 0x61...0x66: return scalar.value - 0x61 + 10
        default: return nil
        }
    }

    private mutating func characterClass() throws -> CharSet {
        index += 1 // [
        var negated = false
        if current == "^" {
            negated = true
            index += 1
        }
        var ranges: [ClosedRange<UInt32>] = []
        var properties: [UnicodeProperty] = []
        while let scalar = current, scalar != "]" {
            let first = try classAtom()
            if current == "-", let next = peek(1), next != "]" {
                index += 1
                let second = try classAtom()
                guard case .single(let low) = first, case .single(let high) = second else {
                    throw A2UIRegex.error("a class escape cannot bound a range")
                }
                guard low <= high else { throw A2UIRegex.error("range out of order in character class") }
                ranges.append(low...high)
                continue
            }
            switch first {
            case .single(let value): ranges.append(value...value)
            case .set(let set):
                // Class escapes are never negated sets: `\D` is already its
                // complement's ranges, and `\P{...}` negates its property.
                ranges.append(contentsOf: set.ranges)
                properties.append(contentsOf: set.properties)
            }
            _ = scalar
        }
        try expect("]")
        return CharSet(ranges, properties: properties, negated: negated)
    }

    private enum ClassAtom {
        case single(UInt32)
        case set(CharSet)
    }

    private mutating func classAtom() throws -> ClassAtom {
        guard let scalar = current else { throw A2UIRegex.error("unterminated character class") }
        if scalar == "\\" {
            index += 1
            if let set = try classEscape() { return .set(set) }
            if let next = current, ("1"..."9").contains(next) { throw A2UIRegex.error("backreferences are not allowed") }
            return .single(try characterEscape(inClass: true))
        }
        index += 1
        return .single(scalar.value)
    }

    private func isQuantifierBrace() -> Bool {
        var probe = index + 1
        var digits = 0
        while probe < scalars.count, ("0"..."9").contains(scalars[probe]) { probe += 1; digits += 1 }
        guard digits > 0, probe < scalars.count else { return false }
        if scalars[probe] == "}" { return true }
        guard scalars[probe] == "," else { return false }
        probe += 1
        while probe < scalars.count, ("0"..."9").contains(scalars[probe]) { probe += 1 }
        return probe < scalars.count && scalars[probe] == "}"
    }

    private mutating func quantified(_ node: RegexNode) throws -> RegexNode {
        guard let scalar = current else { return node }
        var min = 0
        var max: Int?
        switch scalar {
        case "*": index += 1; min = 0; max = nil
        case "+": index += 1; min = 1; max = nil
        case "?": index += 1; min = 0; max = 1
        case "{":
            guard isQuantifierBrace() else { throw A2UIRegex.error("lone '{'") }
            index += 1
            min = number()
            if current == "," {
                index += 1
                max = current == "}" ? nil : number()
            } else {
                max = min
            }
            try expect("}")
            if let max, max < min { throw A2UIRegex.error("numbers out of order in {} quantifier") }
        default:
            return node
        }
        var lazy = false
        if current == "?" {
            lazy = true
            index += 1
        }
        if let next = current, "*+?".unicodeScalars.contains(next) || (next == "{" && isQuantifierBrace()) {
            throw A2UIRegex.error("nothing to repeat")
        }
        return .rep(node, min: min, max: max, lazy: lazy)
    }

    private mutating func number() -> Int {
        var value = 0
        while let scalar = current, ("0"..."9").contains(scalar) {
            value = Swift.min(value * 10 + Int(scalar.value - 0x30), 1_000_000)
            index += 1
        }
        return value
    }

    private mutating func expect(_ scalar: Unicode.Scalar) throws {
        guard current == scalar else { throw A2UIRegex.error("expected '\(scalar)' at \(index)") }
        index += 1
    }
}

// MARK: - the static safety check

enum RegexSafety {
    static func check(_ node: RegexNode) throws {
        switch node {
        case .empty, .set, .start, .end, .boundary:
            return
        case .group(let inner), .look(let inner, _):
            try check(inner)
        case .alt(let branches):
            for branch in branches { try check(branch) }
        case .concat(let items):
            for item in items { try check(item) }
            try checkAdjacent(items)
        case .rep(let body, _, let max, _):
            try check(body)
            if max == nil || max! > 1, containsUnbounded(body) {
                throw A2UIError(.expression, "NESTED_QUANTIFIER: a repeated subexpression contains an unbounded quantifier.")
            }
            if max == nil, case .alt(let branches) = unwrap(body) {
                for i in branches.indices {
                    for j in branches.indices where j > i {
                        if first(branches[i]).set.overlaps(first(branches[j]).set) {
                            throw A2UIError(
                                .expression,
                                "OVERLAPPING_ALTERNATION: an unbounded quantifier repeats alternatives that can start with the same character."
                            )
                        }
                    }
                }
            }
        }
    }

    /// Rule 4: two unbounded atoms whose characters overlap, with only
    /// assertions or empty-matching items between them.
    private static func checkAdjacent(_ items: [RegexNode]) throws {
        var candidates: [CharSet] = []
        for item in items {
            let unwrapped = unwrap(item)
            if case .rep(let body, let min, nil, _) = unwrapped {
                let set = alphabet(body)
                if candidates.contains(where: { $0.overlaps(set) }) {
                    throw A2UIError(
                        .expression,
                        "ADJACENT_OVERLAP: two unbounded quantifiers over overlapping characters are adjacent."
                    )
                }
                if min == 0 || nullable(body) {
                    candidates.append(set)
                } else {
                    candidates = [set]
                }
            } else if nullable(item) {
                continue
            } else {
                candidates = []
            }
        }
    }

    /// Groups unwrapped, so `(a+)` counts as `a+`.
    private static func unwrap(_ node: RegexNode) -> RegexNode {
        var current = node
        while case .group(let inner) = current { current = inner }
        return current
    }

    private static func containsUnbounded(_ node: RegexNode) -> Bool {
        switch node {
        case .empty, .set, .start, .end, .boundary: return false
        case .group(let inner), .look(let inner, _): return containsUnbounded(inner)
        case .alt(let items), .concat(let items): return items.contains(where: containsUnbounded)
        case .rep(let body, _, let max, _): return max == nil || containsUnbounded(body)
        }
    }

    static func nullable(_ node: RegexNode) -> Bool {
        switch node {
        case .empty, .start, .end, .boundary, .look: return true
        case .set: return false
        case .group(let inner): return nullable(inner)
        case .alt(let items): return items.contains(where: nullable)
        case .concat(let items): return items.allSatisfy(nullable)
        case .rep(let body, let min, _, _): return min == 0 || nullable(body)
        }
    }

    /// What the node's first consumed character can be.
    static func first(_ node: RegexNode) -> (set: CharSet, nullable: Bool) {
        switch node {
        case .empty, .start, .end, .boundary, .look: return (CharSet([]), true)
        case .set(let set): return (set, false)
        case .group(let inner): return first(inner)
        case .alt(let items):
            var set = CharSet([])
            var empty = false
            for item in items {
                let part = first(item)
                set = set.union(part.set)
                empty = empty || part.nullable
            }
            return (set, empty)
        case .concat(let items):
            var set = CharSet([])
            for item in items {
                let part = first(item)
                set = set.union(part.set)
                if !part.nullable { return (set, false) }
            }
            return (set, true)
        case .rep(let body, let min, _, _):
            let part = first(body)
            return (part.set, min == 0 || part.nullable)
        }
    }

    /// Every character the node can consume.
    private static func alphabet(_ node: RegexNode) -> CharSet {
        switch node {
        case .empty, .start, .end, .boundary, .look: return CharSet([])
        case .set(let set): return set
        case .group(let inner): return alphabet(inner)
        case .alt(let items), .concat(let items): return items.reduce(CharSet([])) { $0.union(alphabet($1)) }
        case .rep(let body, _, _, _): return alphabet(body)
        }
    }
}

// MARK: - the matcher

/// A backtracking VM. Repetition keeps its count in registers, which a
/// backtrack restores, so `{2,500}` costs a few instructions rather than five
/// hundred copies of its body.
struct RegexProgram: Sendable {
    enum Instruction: Sendable {
        case set(Int)
        case start, end
        case boundary(Bool)
        case split(prefer: Int, other: Int)
        case jump(Int)
        case look(start: Int, negative: Bool)
        case match
        case setRegister(Int, Int)
        case markPosition(Int)
        /// Decides the next iteration of a loop: `counter` and `mark` are its
        /// registers; `body` and `exit` are where to go.
        case loop(counter: Int, mark: Int, min: Int, max: Int?, lazy: Bool, body: Int, exit: Int)
        case increment(Int)
    }

    var instructions: [Instruction]
    var sets: [CharSet]
    var registerCount: Int
    var anchoredAtStart: Bool

    private enum Frame {
        case resume(pc: Int, position: Int)
        case restore(register: Int, value: Int)
    }

    func search(_ input: [UInt32]) throws -> Bool {
        var budget = A2UILimits.regexStepBudget
        let starts = anchoredAtStart ? 0...0 : 0...input.count
        for start in starts {
            var registers = Array(repeating: 0, count: registerCount)
            if try run(0, start, input, &registers, &budget) != nil { return true }
        }
        return false
    }

    /// Runs from `pc` at `position`; the end position of a match, or nil.
    private func run(_ startPc: Int, _ startPosition: Int, _ input: [UInt32], _ registers: inout [Int], _ budget: inout Int) throws -> Int? {
        var stack: [Frame] = []
        var pc = startPc
        var position = startPosition

        func setRegister(_ register: Int, _ value: Int, _ registers: inout [Int], _ stack: inout [Frame]) {
            stack.append(.restore(register: register, value: registers[register]))
            registers[register] = value
        }

        while true {
            budget -= 1
            if budget < 0 {
                throw A2UIError(.expression, "The regular expression took too long to match and was stopped.")
            }
            var failed = false
            switch instructions[pc] {
            case .set(let index):
                if position < input.count, sets[index].contains(input[position]) {
                    position += 1
                    pc += 1
                } else {
                    failed = true
                }
            case .start:
                if position == 0 { pc += 1 } else { failed = true }
            case .end:
                if position == input.count { pc += 1 } else { failed = true }
            case .boundary(let wanted):
                let before = position > 0 && CharSet.word.contains(input[position - 1])
                let after = position < input.count && CharSet.word.contains(input[position])
                if (before != after) == wanted { pc += 1 } else { failed = true }
            case .split(let prefer, let other):
                stack.append(.resume(pc: other, position: position))
                pc = prefer
            case .jump(let target):
                pc = target
            case .look(let start, let negative):
                var inner = registers
                let matched = try run(start, position, input, &inner, &budget) != nil
                if matched != negative { pc += 1 } else { failed = true }
            case .match:
                return position
            case .setRegister(let register, let value):
                setRegister(register, value, &registers, &stack)
                pc += 1
            case .markPosition(let register):
                setRegister(register, position, &registers, &stack)
                pc += 1
            case .increment(let register):
                setRegister(register, registers[register] + 1, &registers, &stack)
                pc += 1
            case .loop(let counter, let mark, let min, let max, let lazy, let body, let exit):
                let count = registers[counter]
                if count < min {
                    pc = body
                } else if let max, count >= max {
                    pc = exit
                } else if count > min, registers[mark] == position {
                    // An iteration past the minimum that matched nothing ends
                    // the loop rather than spinning on it.
                    pc = exit
                } else if lazy {
                    stack.append(.resume(pc: body, position: position))
                    pc = exit
                } else {
                    stack.append(.resume(pc: exit, position: position))
                    pc = body
                }
            }
            if failed {
                var resumed = false
                while let frame = stack.popLast() {
                    switch frame {
                    case .restore(let register, let value):
                        registers[register] = value
                    case .resume(let nextPc, let nextPosition):
                        pc = nextPc
                        position = nextPosition
                        resumed = true
                    }
                    if resumed { break }
                }
                if !resumed { return nil }
            }
        }
    }
}

enum RegexCompiler {
    static func compile(_ node: RegexNode) throws -> RegexProgram {
        var builder = Builder()
        builder.emit(node)
        builder.instructions.append(.match)
        // Lookahead bodies are compiled after the main program, each ending in
        // its own match.
        while !builder.pendingLooks.isEmpty {
            let (site, body, negative) = builder.pendingLooks.removeFirst()
            let start = builder.instructions.count
            builder.emit(body)
            builder.instructions.append(.match)
            builder.instructions[site] = .look(start: start, negative: negative)
        }
        guard builder.instructions.count <= 100_000 else { throw A2UIRegex.error("pattern too complex") }
        var anchored = false
        if case .start = builder.instructions.first { anchored = true }
        return RegexProgram(
            instructions: builder.instructions, sets: builder.sets,
            registerCount: builder.registers, anchoredAtStart: anchored
        )
    }

    private struct Builder {
        var instructions: [RegexProgram.Instruction] = []
        var sets: [CharSet] = []
        var registers = 0
        var pendingLooks: [(Int, RegexNode, Bool)] = []

        mutating func emit(_ node: RegexNode) {
            switch node {
            case .empty:
                return
            case .set(let set):
                sets.append(set)
                instructions.append(.set(sets.count - 1))
            case .start:
                instructions.append(.start)
            case .end:
                instructions.append(.end)
            case .boundary(let wanted):
                instructions.append(.boundary(wanted))
            case .group(let inner):
                emit(inner)
            case .look(let inner, let negative):
                pendingLooks.append((instructions.count, inner, negative))
                instructions.append(.look(start: -1, negative: negative))
            case .concat(let items):
                for item in items { emit(item) }
            case .alt(let branches):
                var jumps: [Int] = []
                for (offset, branch) in branches.enumerated() {
                    if offset < branches.count - 1 {
                        let split = instructions.count
                        instructions.append(.split(prefer: split + 1, other: -1))
                        emit(branch)
                        jumps.append(instructions.count)
                        instructions.append(.jump(-1))
                        instructions[split] = .split(prefer: split + 1, other: instructions.count)
                    } else {
                        emit(branch)
                    }
                }
                for jump in jumps { instructions[jump] = .jump(instructions.count) }
            case .rep(let body, let min, let max, let lazy):
                if min == 1, max == 1 {
                    emit(body)
                    return
                }
                let counter = registers
                let mark = registers + 1
                registers += 2
                instructions.append(.setRegister(counter, 0))
                instructions.append(.setRegister(mark, -1))
                let loop = instructions.count
                instructions.append(.jump(-1)) // placeholder for .loop
                let bodyStart = instructions.count
                instructions.append(.markPosition(mark))
                emit(body)
                instructions.append(.increment(counter))
                instructions.append(.jump(loop))
                let exit = instructions.count
                instructions[loop] = .loop(counter: counter, mark: mark, min: min, max: max, lazy: lazy, body: bodyStart, exit: exit)
            }
        }
    }
}
