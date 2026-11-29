// A tool card as an A2UI surface drawn with the transcript catalog, ported
// from `SlopCoder.Contracts/Presentation/{ToolCardSurfaces,CanonicalJson}.cs`.
//
// `buildToolCard` still decides what a tool looks like; this says the card
// again in A2UI's words and decides nothing about tools. Pure and total, and
// held to the C# byte for byte by `ToolCardSurfaceTests`, which replays
// `Fixtures/tool-card-surfaces.json` (a copy of the file the web suite
// generates): positional component ids, keys in schema order, defaults and
// empties left out, and `CanonicalJSON`'s spelling.
//
// The shape: a `ToolCard` root whose `state` is bound to `/state`, its facets
// as `Chip`s, then one component per block in reading order, each run of
// blocks hidden behind the chevron wrapped in a `Details` written before its
// blocks. A bare card is a basic-catalog `Column` of its blocks. State is
// data: a change of state alone is `stateUpdate`; a changed card is a new surface.

import Foundation

/// Where a tool call stands, as the card's mark shows it.
public enum ToolCardState: String, Hashable, Sendable, CaseIterable {
    case running, ok, failed, pending
}

public enum ToolCardSurface {
    public static let catalogId = "urn:slopcoder:a2ui:catalog:transcript:v1"
    public static let statePath = "/state"
    /// The verb whose code blocks are file contents, previewed rather than shown whole.
    static let readVerb = "Read"

    /// The card as one self-contained `createSurface` message, as JSON text.
    public static func from(_ card: ToolCard, state: ToolCardState, surfaceId: String) -> String {
        CanonicalJSON.serialize(createSurface(card, state, surfaceId))
    }

    /// The `updateDataModel` message that moves a card surface to `state`.
    public static func stateUpdate(surfaceId: String, state: ToolCardState) -> String {
        CanonicalJSON.serialize(["version": "1.0", "updateDataModel": [
            "surfaceId": .string(surfaceId), "path": .string(statePath), "value": .string(state.rawValue),
        ]])
    }

    /// The chip tone a facet wears: counts of added and removed lines, and a failing exit code, earn colour.
    public static func facetTone(_ facet: String) -> String {
        if facet.hasPrefix("+") { return "positive" }
        if facet.hasPrefix("-") { return "negative" }
        if facet.hasPrefix("exit 0") { return "neutral" }
        if facet.hasPrefix("exit ") { return "negative" }
        return "neutral"
    }

    private static func ids(_ list: [String]) -> JSONValue { .array(list.map(JSONValue.string)) }

    private static func createSurface(_ card: ToolCard, _ state: ToolCardState, _ surfaceId: String) -> JSONValue {
        var components: [JSONValue] = []
        var blockIds: [String] = []
        var openByDefault: [Bool] = []
        var bodies: [JSONValue] = []
        for block in card.blocks {
            let id = "block_\(blockIds.count)"
            blockIds.append(id)
            openByDefault.append(block.open)
            bodies.append(self.block(block, id: id, card: card))
        }

        if card.bare {
            components.append(.object(JSONObject([
                ("id", "root"), ("component", "Column"), ("@catalogId", .string(A2UISchemas.basicCatalogId)), ("children", ids(blockIds)),
            ])))
            components += bodies
        } else {
            var root = JSONObject([("id", "root"), ("component", "ToolCard"), ("verb", .string(card.verb))])
            if let subject = card.subject, !subject.isEmpty { root["subject"] = .string(subject) }
            if card.subjectStyle != .plain { root["subjectStyle"] = .string(card.subjectStyle.rawValue) }
            if let title = card.title, !title.isEmpty { root["title"] = .string(title) }
            root["state"] = ["@path": .string(statePath)]
            if !card.facets.isEmpty { root["facets"] = ids(card.facets.indices.map { "facet_\($0)" }) }

            var children: [String] = []
            var body: [JSONValue] = []
            var run: Int?
            var runs = 0
            for index in bodies.indices {
                if openByDefault[index] {
                    run = nil
                    children.append(blockIds[index])
                } else {
                    if run == nil {
                        let detailsId = "details_\(runs)"
                        runs += 1
                        children.append(detailsId)
                        body.append(.object(JSONObject([("id", .string(detailsId)), ("component", "Details"), ("children", [])])))
                        run = body.count - 1
                    }
                    if let at = run, case .object(var details) = body[at] {
                        details["children"] = .array((details["children"]?.arrayValue ?? []) + [.string(blockIds[index])])
                        body[at] = .object(details)
                    }
                }
                body.append(bodies[index])
            }
            if !children.isEmpty { root["children"] = ids(children) }
            components.append(.object(root))
            for (index, facet) in card.facets.enumerated() {
                var chip = JSONObject([("id", .string("facet_\(index)")), ("component", "Chip"), ("text", .string(facet))])
                let tone = facetTone(facet)
                if tone != "neutral" { chip["tone"] = .string(tone) }
                components.append(.object(chip))
            }
            components += body
        }

        return .object(JSONObject([
            ("version", "1.0"),
            ("createSurface", .object(JSONObject([
                ("surfaceId", .string(surfaceId)), ("catalogId", .string(catalogId)), ("components", .array(components)),
                ("dataModel", ["state": .string(state.rawValue)]),
            ]))),
        ]))
    }

    private static func block(_ block: ToolBlock, id: String, card: ToolCard) -> JSONValue {
        var o = JSONObject([("id", .string(id))])
        func label() {
            if let label = block.label, !label.isEmpty { o["label"] = .string(label) }
        }
        switch block.content {
        case .text(let tone, let text):
            o["component"] = "PlainText"
            o["text"] = .string(text)
            label()
            if tone != .plain { o["tone"] = tone == .error ? "error" : "muted" }
        case .code(_, let text):
            // `Code.language` is the agents'; cards draw no language.
            o["component"] = "Code"
            o["text"] = .string(text)
            label()
            if card.verb == readVerb {
                o["peek"] = true
                o["title"] = .string(card.subject.flatMap { $0.isEmpty ? nil : $0 } ?? readVerb)
            }
        case .diff(let lines):
            o["component"] = "Diff"
            label()
            o["lines"] = .array(lines.map { line in
                var l = JSONObject([("kind", .string(kindName(line.kind))), ("text", .string(line.text))])
                if let old = line.oldNumber, old >= 0 { l["oldLine"] = .number(Double(old)) }
                if let new = line.newNumber, new >= 0 { l["newLine"] = .number(Double(new)) }
                return .object(l)
            })
        case .list(let entries):
            o["component"] = "EntryList"
            label()
            o["entries"] = .array(entries.map { entry in
                var e = JSONObject([("text", .string(entry.text))])
                if let detail = entry.detail, !detail.isEmpty { e["detail"] = .string(detail) }
                return .object(e)
            })
        case .pairs(let pairs):
            o["component"] = "Pairs"
            label()
            o["pairs"] = .array(pairs.map { .object(JSONObject([("key", .string($0.key)), ("value", .string($0.value))])) })
        case .artifact(let name, let kind, let size, let artifactId):
            // The resource blocks carry ids; their labels are drawn by nobody.
            o["component"] = "Artifact"
            o["name"] = .string(name)
            o["kind"] = .string(kind)
            if let size, !size.isEmpty { o["size"] = .string(size) }
            if let artifactId, !artifactId.isEmpty { o["artifactId"] = .string(artifactId) }
        case .scene(let scene, let revision, let renderId):
            o["component"] = "SceneRender"
            o["scene"] = .string(scene)
            if let revision { o["revision"] = .number(Double(revision)) }
            if let renderId, !renderId.isEmpty { o["renderId"] = .string(renderId) }
        case .image(let imageId, let mediaType, let size):
            o["component"] = "ToolImage"
            o["imageId"] = .string(imageId)
            o["mediaType"] = .string(mediaType)
            if !size.isEmpty { o["size"] = .string(size) }
            let subject = card.subject.flatMap { $0.isEmpty ? nil : $0 }
            o["description"] = .string(subject != nil && card.subjectStyle == .path
                ? "\(subject!), as the agent saw it"
                : "The image \(card.verb.lowercased()) returned")
            o["title"] = .string(subject ?? card.verb)
        }
        // `component` second, as the C# writes it.
        var ordered = JSONObject([("id", .string(id))])
        if let component = o["component"] { ordered["component"] = component }
        for (key, value) in o.entries where key != "id" && key != "component" { ordered[key] = value }
        return .object(ordered)
    }

    private static func kindName(_ kind: DiffKind) -> String {
        switch kind {
        case .add: return "add"
        case .remove: return "remove"
        case .hunk: return "hunk"
        default: return "context"
        }
    }

    /// The part of a card surface that is not its state: two equal ones draw
    /// the same card, and only `/state` need change between them.
    public static func components(_ surface: String) -> String? {
        guard let start = surface.range(of: #","components":"#), let end = surface.range(of: #","dataModel":"#, options: .backwards),
              start.upperBound <= end.lowerBound
        else { return nil }
        return String(surface[start.upperBound..<end.lowerBound])
    }
}

/// JSON text with one spelling per document, as `CanonicalJson.cs` writes it:
/// keys in the order held, no whitespace, integers in decimal, strings
/// escaping `"` and `\`, `\b \f \n \r \t`, `\u00xx` (lowercase) for the other
/// controls, and every other character as itself.
public enum CanonicalJSON {
    public static func serialize(_ value: JSONValue) -> String {
        var out = ""
        write(&out, value)
        return out
    }

    private static func write(_ out: inout String, _ value: JSONValue) {
        switch value {
        case .null: out += "null"
        case .bool(let flag): out += flag ? "true" : "false"
        case .number(let number):
            if number.rounded() == number, abs(number) < 9.2e18 { out += String(Int64(number)) } else { out += A2UINumberText.javascript(number) }
        case .string(let text): string(&out, text)
        case .array(let items):
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                write(&out, item)
            }
            out += "]"
        case .object(let object):
            out += "{"
            for (index, (key, item)) in object.entries.enumerated() {
                if index > 0 { out += "," }
                string(&out, key)
                out += ":"
                write(&out, item)
            }
            out += "}"
        }
    }

    static func string(_ out: inout String, _ text: String) {
        out += "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 {
                    out += "\\u00" + String(format: "%02x", scalar.value)
                } else {
                    // A Swift string holds no unpaired surrogate: decoding put U+FFFD there already.
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        out += "\""
    }
}

/// Tool cards resolved for drawing: the adapter's surface, resolved once per
/// distinct component list with `A2UIOneShot` and kept, most recently used
/// last. State is data: a card whose components are unchanged — a call that
/// was running and has finished — gets the same tree back with its state set,
/// so its nodes keep their ids and the views drawn from them keep their own
/// state (opened, "show more", the peek sheet). A changed card is a new
/// surface, resolved afresh.
@MainActor
public final class ToolCardSurfaces {
    public static let shared = ToolCardSurfaces()

    public static let surfaceId = "tool-card"
    public let capacity: Int
    private var trees: [String: (tree: A2UIResolvedSurface, used: Int)] = [:]
    private var clock = 0
    /// How many surfaces have been resolved (for tests: a hit resolves nothing).
    public private(set) var resolutions = 0

    public init(capacity: Int = 512) {
        self.capacity = max(1, capacity)
    }

    /// The card as a resolved tree in `state`, or nil if it would not resolve.
    public func tree(_ card: ToolCard, state: ToolCardState) -> A2UIResolvedSurface? {
        let surface = ToolCardSurface.from(card, state: state, surfaceId: Self.surfaceId)
        let key = ToolCardSurface.components(surface) ?? surface
        clock += 1
        if let hit = trees[key] {
            trees[key] = (hit.tree, clock)
            return Self.setting(state, in: hit.tree)
        }
        resolutions += 1
        let result = A2UIOneShot.resolve(JSONValue.parse(surface) ?? .null, catalogs: A2UITranscriptCatalog.withBasic)
        guard let tree = result.tree, tree.root != nil else { return nil }
        trees[key] = (tree, clock)
        if trees.count > capacity, let oldest = trees.min(by: { $0.value.used < $1.value.used })?.key { trees[oldest] = nil }
        return Self.setting(state, in: tree)
    }

    /// The tree with its card's `state` (the one binding to `/state`) read as
    /// `state`: the state update, applied to the value.
    static func setting(_ state: ToolCardState, in tree: A2UIResolvedSurface) -> A2UIResolvedSurface {
        guard let rootId = tree.root, var root = tree.nodes[rootId], root.type == "ToolCard",
              let index = root.props.firstIndex(where: { $0.name == "state" }),
              case .binding(var binding) = root.props[index].value
        else { return tree }
        if binding.value == .string(state.rawValue) { return tree }
        binding.value = .string(state.rawValue)
        root.props[index] = A2UIField("state", .binding(binding))
        var next = tree
        next.nodes[rootId] = root
        return next
    }
}
