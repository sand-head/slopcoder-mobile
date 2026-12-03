// The stub's content routes (docs/content.md), from the content fixtures the
// server publishes (`StubContentFixtures`, embedded from
// Tests/SlopcoderCoreTests/Fixtures/content/).
//
// Suggest: an empty query answers the fixture's `connectorsOnly`, its `query`
// (`gen`) its `suggestions`; any other matches the titles of every fixture
// row (prefix, then word start, then substring, as the server ranks). A query matching a row of the fixture's
// `partial` answer brings its notes and `complete: false`, so the muted notes
// and the one retry can be seen. Resolve: the fixture's four views by ref;
// any other row the stub suggests resolves reachable from its suggestion; a
// ref that doesn't parse is a 400 with a sentence.

import Foundation

enum StubContent {
    static func fixture(_ name: String) -> JSONValue { JSONValue.parse(StubContentFixtures.files[name] ?? "") ?? .null }

    static let refusal = "That isn't a content reference."

    private static func items(_ answer: String) -> [ContentSuggestion] {
        fixture("suggest")[answer]["items"].arrayValue.compactMap { $0.decoded(ContentSuggestion.self) }
    }

    /// Every row the stub can suggest, connectors first.
    static var everything: [ContentSuggestion] {
        var seen = Set<String>()
        return (items("connectorsOnly") + items("suggestions") + items("partial")).filter { seen.insert($0.ref).inserted }
    }

    static func suggest(_ query: String, limit: Int) -> ContentSuggestions {
        let wanted = query.lowercased()
        if wanted.isEmpty {
            return fixture("suggest")["connectorsOnly"].decoded(ContentSuggestions.self) ?? ContentSuggestions()
        }
        // The fixture's own query answers as the server did.
        if wanted == fixture("suggest")["query"].string?.lowercased() {
            return fixture("suggest")["suggestions"].decoded(ContentSuggestions.self) ?? ContentSuggestions()
        }
        func rank(_ title: String) -> Int? {
            // `#general` is a prefix match for `gen`, as a channel's name is.
            let title = String(title.lowercased().drop { $0 == "#" })
            if title.hasPrefix(wanted) { return 0 }
            if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(wanted) }) { return 1 }
            return title.contains(wanted) ? 2 : nil
        }
        let ranked = everything.enumerated().compactMap { index, item in rank(item.title).map { (rank: $0, index: index, item: item) } }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.item)
        let partial = fixture("suggest")["partial"].decoded(ContentSuggestions.self) ?? ContentSuggestions()
        let slow = ranked.contains { item in partial.items.contains { $0.ref == item.ref } }
        return ContentSuggestions(
            items: Array(ranked.prefix(max(0, min(limit, ContentLimits.maxSuggestions)))),
            notes: slow ? partial.notes : [],
            complete: !slow
        )
    }

    /// Nil for a ref that doesn't parse (the route's 400).
    static func resolve(_ ref: String) -> ContentItemView? {
        guard let parsed = ContentRefs.parse(ref) else { return nil }
        let views = fixture("resolve")
        for key in ["channel", "message", "offInSession", "notReadable"] {
            if let view = views[key].decoded(ContentItemView.self), view.ref == ref { return view }
        }
        if let known = everything.first(where: { $0.ref == ref }) {
            return ContentItemView(
                ref: ref, kind: known.kind, connectorId: known.connectorId, connectorName: known.connectorName,
                definitionKey: known.definitionKey, title: known.title, subtitle: known.subtitle, reachable: true
            )
        }
        let connector = everything.first { $0.connectorId == parsed.connectorId }
        return ContentItemView(
            ref: ref, kind: parsed.kind, connectorId: parsed.connectorId, connectorName: connector?.connectorName ?? "",
            definitionKey: connector?.definitionKey ?? "", reachable: false,
            problem: connector == nil ? "That connector is gone." : "\(connector?.connectorName ?? "The connector") has nothing by that name."
        )
    }
}
