// Content (connectors phase 7): @-mentions in the composer and the shared
// reference format. Hand-ported from `src/SlopCoder.Contracts/IContentApi.cs`;
// behaviour in the slopcoder repo's `docs/content.md`; the exact wire in
// `Tests/SlopcoderCoreTests/Fixtures/content/` (a byte-for-byte copy of that
// repo's `tests/fixtures/content/`). `mentions.json` there is computed by the
// C# `ContentMentions` and `ContentRefs`, and `ContentMentionTests` runs every
// case of it against this port: change the rules there first, then here.
//
// Offsets and lengths count UTF-16 code units, as C# strings do. Everything in
// a suggestion or an item except `ref`, `kind`, `connectorId`, `connectorName`,
// `definitionKey` and the ref in `insert` is connector-supplied text: drawn as
// plain text (`ContentWords.plain`), never as markup, never as a link.

import Foundation

// MARK: - words

/// What a content reference points at. An unknown kind shows its title with a
/// generic icon; its token still works, since the server decides what it means.
public struct ContentKind: WireWord {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let connector = ContentKind(rawValue: "connector")
    public static let channel = ContentKind(rawValue: "channel")
    public static let message = ContentKind(rawValue: "message")
    public static let resource = ContentKind(rawValue: "resource")
    public static let document = ContentKind(rawValue: "document")
    public static let issue = ContentKind(rawValue: "issue")
    public static let pullRequest = ContentKind(rawValue: "pullRequest")
    public static let allKnown: [ContentKind] = [.connector, .channel, .message, .resource, .document, .issue, .pullRequest]
}

/// `ContentToolNames`: the built-in tools content adds.
public enum ContentToolNames {
    public static let listContent = "list_content"
    public static let searchContent = "search_content"
    public static let readContent = "read_content"
    public static let sendMessage = "send_message"
}

/// `ContentLimits`: numbers both clients and the server agree on.
public enum ContentLimits {
    public static let suggestDebounceMs = 150
    public static let maxSuggestions = 20
    public static let maxLabelChars = 80
    public static let maxMentionsPerMessage = 10
    /// The composer shows this many rows (docs/content.md, "Ranking").
    public static let shownRows = 8
    /// `complete: false`: ask once more after this long if the query is unchanged.
    public static let retryIncompleteMs = 600
}

// MARK: - refs

/// A parsed reference: a whole connector (`id` nil) or one item of it.
public struct ContentRef: Hashable, Sendable {
    /// Lowercase, with hyphens: the canonical spelling.
    public var connectorId: String
    public var kind: ContentKind
    /// The source's own id for the item, decoded; nil for a connector.
    public var id: String?

    public init(connectorId: String, kind: ContentKind, id: String?) {
        self.connectorId = connectorId
        self.kind = kind
        self.id = id
    }

    /// The ref's one spelling.
    public var text: String {
        id.map { ContentRefs.item(connectorId, kind: kind.rawValue, id: $0) } ?? ContentRefs.connector(connectorId)
    }
}

/// `ContentRefs`: `connector:<uuid>` or `content:<uuid>/<kind>/<id>`. Only the
/// canonical spelling parses, so one item has one ref and refs compare as strings.
public enum ContentRefs {
    public static let connectorScheme = "connector:"
    public static let contentScheme = "content:"
    public static let maxEncodedIdLength = 1024

    public static func connector(_ connectorId: String) -> String { connectorScheme + connectorId }

    public static func item(_ connectorId: String, kind: String, id: String) -> String {
        "\(contentScheme)\(connectorId)/\(kind)/\(escapeData(id))"
    }

    /// `Uri.EscapeDataString`: UTF-8, only RFC 3986 unreserved characters
    /// literal, uppercase hex.
    public static func escapeData(_ text: String) -> String {
        var out = ""
        for byte in text.utf8 {
            if isUnreserved(byte) {
                out.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                out += "%" + String(byte, radix: 16, uppercase: true).leftPadded(2)
            }
        }
        return out
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"):
            return true
        default:
            return byte == UInt8(ascii: "-") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "_") || byte == UInt8(ascii: "~")
        }
    }

    /// Nil for anything that is not a ref in its canonical spelling.
    public static func parse(_ text: String?) -> ContentRef? {
        guard let text else { return nil }
        if text.hasPrefix(connectorScheme) {
            let rest = String(text.dropFirst(connectorScheme.count))
            return isCanonicalUuid(rest) ? ContentRef(connectorId: rest, kind: .connector, id: nil) : nil
        }
        guard text.hasPrefix(contentScheme) else { return nil }
        let parts = text.dropFirst(contentScheme.count).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, isCanonicalUuid(parts[0]) else { return nil }
        let kind = parts[1]
        guard (1...32).contains(kind.utf16.count), kind.unicodeScalars.allSatisfy(isAsciiLetter), kind != ContentKind.connector.rawValue
        else { return nil }
        let encoded = parts[2]
        guard (1...maxEncodedIdLength).contains(encoded.utf16.count), encoded.unicodeScalars.allSatisfy(isEncodedCharacter),
              let decoded = unescapeData(encoded), !decoded.isEmpty, escapeData(decoded) == encoded,
              !decoded.unicodeScalars.contains(where: isControl)
        else { return nil }
        return ContentRef(connectorId: parts[0], kind: ContentKind(rawValue: kind), id: decoded)
    }

    /// `%XX` into bytes, then strict UTF-8; nil when that isn't UTF-8. (C# keeps
    /// such bytes escaped, which the re-escape check then refuses: the same answer.)
    static func unescapeData(_ text: String) -> String? {
        var bytes: [UInt8] = []
        let units = Array(text.utf8)
        var index = 0
        while index < units.count {
            if units[index] == UInt8(ascii: "%"), index + 2 < units.count,
               let high = hexValue(units[index + 1]), let low = hexValue(units[index + 2]) {
                bytes.append(high << 4 | low)
                index += 3
            } else {
                bytes.append(units[index])
                index += 1
            }
        }
        var decoder = UTF8()
        var iterator = bytes.makeIterator()
        var out = String.UnicodeScalarView()
        while true {
            switch decoder.decode(&iterator) {
            case .scalarValue(let scalar): out.append(scalar)
            case .emptyInput: return String(out)
            case .error: return nil
            }
        }
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return byte - UInt8(ascii: "a") + 10
        default: return nil
        }
    }

    /// `Guid.ToString("D")`: 8-4-4-4-12 lowercase hex.
    static func isCanonicalUuid(_ text: String) -> Bool {
        let units = Array(text.utf8)
        guard units.count == 36 else { return false }
        for (index, unit) in units.enumerated() {
            if [8, 13, 18, 23].contains(index) {
                if unit != UInt8(ascii: "-") { return false }
            } else if !((UInt8(ascii: "0")...UInt8(ascii: "9")).contains(unit) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(unit)) {
                return false
            }
        }
        return true
    }

    private static func isAsciiLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("A"..."Z").contains(scalar) || ("a"..."z").contains(scalar)
    }

    /// `[A-Za-z0-9%._~-]`.
    private static func isEncodedCharacter(_ scalar: Unicode.Scalar) -> Bool {
        scalar.isASCII && (isUnreserved(UInt8(scalar.value)) || scalar == "%")
    }

    /// `char.IsControl`: general category Cc.
    static func isControl(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.generalCategory == .control }
}

private extension String {
    func leftPadded(_ width: Int) -> String { count >= width ? self : String(repeating: "0", count: width - count) + self }
}

// MARK: - mention tokens

/// One mention found in a message's text. `start` and `length` count UTF-16 code units.
public struct ContentMention: Hashable, Sendable, Codable {
    public var start: Int
    public var length: Int
    public var label: String
    public var ref: String

    public init(start: Int, length: Int, label: String, ref: String) {
        self.start = start
        self.length = length
        self.label = label
        self.ref = ref
    }
}

/// `ContentMentions`: the token `@[label](ref)` as stored and sent. The label
/// is display text only; the ref is what the server reads.
public enum ContentMentions {
    public static func format(_ label: String, _ ref: String) -> String { "@[\(self.label(label))](\(ref))" }

    /// The invisible format characters every client and the server drop
    /// (decision 18): Unicode 16's Cf minus U+200D ZWJ, which emoji sequences
    /// need. A fixed table, not the toolchain's own Unicode data, so all three
    /// implementations agree; `mentions.json` holds it as `invisibleFormat`.
    public static let invisibleFormat: [ClosedRange<UInt32>] = [
        0x00AD...0x00AD, 0x0600...0x0605, 0x061C...0x061C, 0x06DD...0x06DD, 0x070F...0x070F,
        0x0890...0x0891, 0x08E2...0x08E2, 0x180E...0x180E, 0x200B...0x200C, 0x200E...0x200F,
        0x202A...0x202E, 0x2060...0x206F, 0xFEFF...0xFEFF, 0xFFF9...0xFFFB, 0x110BD...0x110BD,
        0x110CD...0x110CD, 0x13430...0x1343F, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A, 0xE0001...0xE0001,
        0xE0020...0xE007F,
    ]

    public static func isInvisibleFormat(_ scalar: Unicode.Scalar) -> Bool {
        for range in invisibleFormat {
            if scalar.value < range.lowerBound { return false }
            if scalar.value <= range.upperBound { return true }
        }
        return false
    }

    /// `text` without the `invisibleFormat` code points.
    public static func withoutInvisible(_ text: String?) -> String {
        guard let text else { return "" }
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !isInvisibleFormat($0) }))
    }

    /// The invisible format characters dropped first; then one line (whitespace
    /// and control runs become one space), `[ ] ( ) \`
    /// dropped, trimmed, at most 80 UTF-16 units without splitting a pair, then
    /// `…`. Empty becomes `item`.
    public static func label(_ raw: String?) -> String {
        var line = String.UnicodeScalarView()
        var count = 0
        var space = false
        for scalar in withoutInvisible(raw).unicodeScalars {
            if ContentRefs.isControl(scalar) || scalar.properties.isWhitespace {
                space = count > 0
                continue
            }
            if "[]()\\".unicodeScalars.contains(scalar) { continue }
            if space {
                line.append(" ")
                count += 1
            }
            space = false
            line.append(scalar)
            count += scalar.utf16.count
        }
        var label = String(line)
        let units = Array(label.utf16)
        if units.count > ContentLimits.maxLabelChars {
            var cut = ContentLimits.maxLabelChars
            if UTF16.isLeadSurrogate(units[cut - 1]) { cut -= 1 }
            var kept = String(decoding: units[0..<cut], as: UTF16.self)
            while kept.unicodeScalars.last?.properties.isWhitespace == true { kept.unicodeScalars.removeLast() }
            label = kept + "…"
        }
        return label.isEmpty ? "item" : label
    }

    /// Every well-formed token, in order. A port of the C# regex
    /// `@\[([^\[\]()\\\r\n]{1,81})\]\(((?:connector|content):[^\s()]{1,1100})\)`
    /// scanned left to right (a match, even one then refused, is consumed), an
    /// `@` not after a letter or digit, and a ref `ContentRefs.parse` accepts.
    public static func parse(_ text: String?) -> [ContentMention] {
        guard let text, text.contains("@[") else { return [] }
        let units = Array(text.utf16)
        var found: [ContentMention] = []
        var index = 0
        while index < units.count {
            guard units[index] == 0x40, let end = matchToken(units, at: index) else {
                index += 1
                continue
            }
            defer { index = end.end }
            if index > 0, isLetterOrDigit(units[index - 1]) { continue }
            let ref = String(decoding: units[end.refStart..<(end.end - 1)], as: UTF16.self)
            guard ContentRefs.parse(ref) != nil else { continue }
            let label = String(decoding: units[(index + 2)..<end.labelEnd], as: UTF16.self)
            found.append(ContentMention(start: index, length: end.end - index, label: label, ref: ref))
        }
        return found
    }

    private static let connectorScheme = Array(ContentRefs.connectorScheme.utf16)
    private static let contentScheme = Array(ContentRefs.contentScheme.utf16)

    /// Where the token starting at `at` (an `@`) ends, or nil when the pattern
    /// doesn't match there. Each run in the pattern excludes the character that
    /// ends it, so the greedy match is the only one.
    private static func matchToken(_ units: [UInt16], at start: Int) -> (labelEnd: Int, refStart: Int, end: Int)? {
        var index = start + 1
        guard index < units.count, units[index] == 0x5B else { return nil }  // [
        index += 1
        let labelStart = index
        while index < units.count, !isLabelStop(units[index]) { index += 1 }
        let labelLength = index - labelStart
        guard (1...81).contains(labelLength), index < units.count, units[index] == 0x5D else { return nil }  // ]
        let labelEnd = index
        index += 1
        guard index < units.count, units[index] == 0x28 else { return nil }  // (
        index += 1
        let refStart = index
        let scheme: [UInt16]
        if units[index...].starts(with: connectorScheme) {
            scheme = connectorScheme
        } else if units[index...].starts(with: contentScheme) {
            scheme = contentScheme
        } else {
            return nil
        }
        index += scheme.count
        let runStart = index
        while index < units.count, !isRefStop(units[index]) { index += 1 }
        guard (1...1100).contains(index - runStart), index < units.count, units[index] == 0x29 else { return nil }  // )
        return (labelEnd, refStart, index + 1)
    }

    /// `[\[\]()\\\r\n]`.
    private static func isLabelStop(_ unit: UInt16) -> Bool {
        unit == 0x5B || unit == 0x5D || unit == 0x28 || unit == 0x29 || unit == 0x5C || unit == 0x0D || unit == 0x0A
    }

    /// `[\s()]`, .NET's `\s` being `[\f\n\r\t\v\x85\p{Z}]`.
    private static func isRefStop(_ unit: UInt16) -> Bool {
        if unit == 0x28 || unit == 0x29 { return true }
        if (0x09...0x0D).contains(unit) || unit == 0x85 { return true }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .spaceSeparator, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }

    /// `char.IsLetterOrDigit` on one UTF-16 unit: a surrogate half is neither.
    static func isLetterOrDigit(_ unit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber: return true
        default: return false
        }
    }
}

// MARK: - the composer's seam

/// One thing the composer can insert after `@`.
public struct ContentSuggestion: Codable, Hashable, Sendable {
    public var ref: String
    public var kind: ContentKind
    public var connectorId: String
    public var connectorName: String
    /// `fluxer`, `mcp`, `github`…: for its icon.
    public var definitionKey: String
    /// Connector-supplied.
    public var title: String
    /// Connector-supplied; may be nil.
    public var subtitle: String?
    /// The exact token, followed by a space.
    public var insert: String
    /// A connector row: it is off in this session and a message mentioning it turns it on.
    public var turnsOn: Bool

    public init(
        ref: String, kind: ContentKind, connectorId: String, connectorName: String, definitionKey: String,
        title: String, subtitle: String? = nil, insert: String, turnsOn: Bool = false
    ) {
        self.ref = ref
        self.kind = kind
        self.connectorId = connectorId
        self.connectorName = connectorName
        self.definitionKey = definitionKey
        self.title = title
        self.subtitle = subtitle
        self.insert = insert
        self.turnsOn = turnsOn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ref = c.lenient(.ref) ?? ""
        kind = c.lenient(.kind) ?? ContentKind(rawValue: "")
        connectorId = c.lenient(.connectorId) ?? ""
        connectorName = c.lenient(.connectorName) ?? ""
        definitionKey = c.lenient(.definitionKey) ?? ""
        title = c.lenient(.title) ?? ""
        subtitle = c.lenient(.subtitle)
        insert = c.lenient(.insert) ?? ""
        turnsOn = c.lenient(.turnsOn) ?? false
    }
}

/// A connector the server could not ask in time, or at all, for this query.
public struct ContentSourceNote: Codable, Hashable, Sendable {
    public var connectorId: String
    public var connectorName: String
    public var severity: ConnectorSeverity
    /// "Team chat isn't connected right now." Shown muted under the list.
    public var message: String

    public init(connectorId: String, connectorName: String, severity: ConnectorSeverity, message: String) {
        self.connectorId = connectorId
        self.connectorName = connectorName
        self.severity = severity
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        connectorId = c.lenient(.connectorId) ?? ""
        connectorName = c.lenient(.connectorName) ?? ""
        severity = c.lenient(.severity) ?? ConnectorSeverity(rawValue: "")
        message = c.lenient(.message) ?? ""
    }
}

/// The answer to one composer query.
public struct ContentSuggestions: Codable, Hashable, Sendable {
    /// Ranked best first, at most `ContentLimits.maxSuggestions`.
    public var items: [ContentSuggestion]
    public var notes: [ContentSourceNote]
    /// False when a connector did not answer within the server's budget.
    public var complete: Bool

    public init(items: [ContentSuggestion] = [], notes: [ContentSourceNote] = [], complete: Bool = true) {
        self.items = items
        self.notes = notes
        self.complete = complete
    }

    /// Entry by entry, so one this build can't read costs only itself.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let items: [JSONValue] = c.lenient(.items) ?? []
        let notes: [JSONValue] = c.lenient(.notes) ?? []
        self.items = items.compactMap { $0.decoded(ContentSuggestion.self) }
        self.notes = notes.compactMap { $0.decoded(ContentSourceNote.self) }
        complete = c.lenient(.complete) ?? true
    }
}

/// Look up one ref, for a chip's details.
public struct ResolveContentRequest: Codable, Hashable, Sendable {
    public var ref: String
    public init(ref: String) { self.ref = ref }
}

/// A ref as the session can see it now.
public struct ContentItemView: Codable, Hashable, Sendable {
    public var ref: String
    public var kind: ContentKind
    public var connectorId: String
    public var connectorName: String
    public var definitionKey: String
    /// Connector-supplied; nil when unreachable.
    public var title: String?
    public var subtitle: String?
    public var reachable: Bool
    /// Why not, when unreachable: the server's sentence, shown as given.
    public var problem: String?
    /// An absolute https link on the service; shown as its host, opened only after a tap.
    public var webUrl: String?

    public init(
        ref: String, kind: ContentKind, connectorId: String, connectorName: String, definitionKey: String,
        title: String? = nil, subtitle: String? = nil, reachable: Bool, problem: String? = nil, webUrl: String? = nil
    ) {
        self.ref = ref
        self.kind = kind
        self.connectorId = connectorId
        self.connectorName = connectorName
        self.definitionKey = definitionKey
        self.title = title
        self.subtitle = subtitle
        self.reachable = reachable
        self.problem = problem
        self.webUrl = webUrl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ref = c.lenient(.ref) ?? ""
        kind = c.lenient(.kind) ?? ContentKind(rawValue: "")
        connectorId = c.lenient(.connectorId) ?? ""
        connectorName = c.lenient(.connectorName) ?? ""
        definitionKey = c.lenient(.definitionKey) ?? ""
        title = c.lenient(.title)
        subtitle = c.lenient(.subtitle)
        reachable = c.lenient(.reachable) ?? false
        problem = c.lenient(.problem)
        webUrl = c.lenient(.webUrl)
    }
}

/// What `resolveContent` came back with.
public enum ContentResolution: Hashable, Sendable {
    case item(ContentItemView)
    /// 404: the session is gone or not the caller's, or the server has no route.
    case gone
    /// 400 (or an unreadable answer): the sentence to show.
    case refused(String)
}
