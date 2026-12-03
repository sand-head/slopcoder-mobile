// What the `@` menu, the mention chips and the chip's sheet say
// (docs/content.md, "The composer"). The rules that matter:
//
// - Titles, subtitles, labels, notes and problems come from a connector or the
//   server: each is drawn as plain text through `plain` (one line, control and
//   invisible format characters gone, capped), never as markdown, never as a link.
// - A web URL is shown as its host and opened only after a tap, and only an
//   absolute https one (`webLink`). No remote image is ever loaded.
// - The label is display only. What is sent is the token with the ref.

import Foundation

public struct ContentRowWords: Hashable, Sendable {
    public var title: String
    /// The connector's name, then the subtitle.
    public var detail: String
    /// "turns on for this session", for a connector that is off here (said
    /// differently while a turn runs).
    public var turnsOn: String?
}

/// A message's text cut into plain runs and mention tokens.
public enum ContentPiece: Hashable, Sendable {
    case text(String)
    case mention(ContentMention)
}

public enum ContentWords {
    public static let turnsOnLine = "turns on for this session"
    /// While a turn runs, sending steers, and a steer turns nothing on (decision 9).
    public static let turnsOnAfterTurnLine = "off in this session; turns on with your next message after this turn"
    public static let gone = "Nothing to show: this session is gone, or this server can't look mentions up."

    /// Connector-supplied text as one plain line: the invisible format characters
    /// (`ContentMentions.invisibleFormat`: bidi controls, zero-widths, tags; not
    /// ZWJ) and control characters dropped, whitespace runs one space, trimmed,
    /// at most `cap` characters with `…`.
    public static func plain(_ text: String?, cap: Int = 120) -> String {
        guard let text else { return "" }
        var out = String.UnicodeScalarView()
        var space = false
        for scalar in ContentMentions.withoutInvisible(text).unicodeScalars {
            let category = scalar.properties.generalCategory
            if scalar.properties.isWhitespace || category == .control || category == .lineSeparator || category == .paragraphSeparator {
                space = !out.isEmpty
                continue
            }
            if space { out.append(" ") }
            space = false
            out.append(scalar)
        }
        let line = String(out)
        guard line.count > cap else { return line }
        return String(line.prefix(max(1, cap - 1))).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The label the text box shows and the token carries: `ContentMentions.label`
    /// over the plain title, so what the person sees is what was sent.
    public static func label(_ title: String) -> String {
        ContentMentions.label(plain(title, cap: 400))
    }

    /// A chip: `@label`, plain.
    public static func chip(_ mention: ContentMention) -> String { "@" + plain(mention.label, cap: ContentLimits.maxLabelChars + 1) }

    /// `running`: a turn is running, so what is sent now is a steer.
    public static func row(_ suggestion: ContentSuggestion, running: Bool = false) -> ContentRowWords {
        let name = plain(suggestion.connectorName, cap: 60)
        let subtitle = plain(suggestion.subtitle, cap: 120)
        let title = plain(suggestion.title, cap: 120)
        return ContentRowWords(
            title: title.isEmpty ? (name.isEmpty ? "Untitled" : name) : title,
            detail: [name, subtitle].filter { !$0.isEmpty && $0 != title }.joined(separator: " · "),
            turnsOn: suggestion.kind == .connector && suggestion.turnsOn ? (running ? turnsOnAfterTurnLine : turnsOnLine) : nil
        )
    }

    public static func note(_ note: ContentSourceNote) -> String { plain(note.message, cap: 160) }

    /// What a kind is called in the sheet. Unknown: "Item".
    public static func kindWord(_ kind: ContentKind) -> String {
        switch kind {
        case .connector: return "Connector"
        case .channel: return "Channel"
        case .message: return "Message"
        case .resource: return "Resource"
        case .document: return "Document"
        case .issue: return "Issue"
        case .pullRequest: return "Pull request"
        default: return "Item"
        }
    }

    /// A Kubai icon by kind (the chip's), generic for one this build doesn't know.
    public static func kindIcon(_ kind: ContentKind) -> String {
        switch kind {
        case .connector: return "plug"
        case .channel: return "messages-square"
        case .message: return "message-square"
        case .resource: return "file-text"
        case .issue: return "target"
        case .pullRequest: return "git-pull-request"
        default: return "file"
        }
    }

    /// A Kubai icon for a connector's definition (git ones draw `GitMark` instead).
    public static func definitionIcon(_ key: String) -> String {
        switch key {
        case "fluxer", "telegram": return "messages-square"
        case "ntfy": return "bell"
        case "email": return "message-square"
        default: return ConnectorWords.isGitDefinition(key) ? "git-branch" : "plug"
        }
    }

    /// Only an absolute https URL with a host and no credentials; its host is what is shown.
    public static func webLink(_ text: String?) -> (url: URL, host: String)? {
        guard let text, let components = URLComponents(string: text), components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty, components.user == nil, components.password == nil,
              let url = components.url
        else { return nil }
        return (url, plain(host.lowercased(), cap: 80))
    }

    /// `text` with its well-formed tokens cut out, in order.
    public static func pieces(_ text: String) -> [ContentPiece] {
        let mentions = ContentMentions.parse(text)
        if mentions.isEmpty { return [.text(text)] }
        let units = Array(text.utf16)
        var out: [ContentPiece] = []
        var copied = 0
        for mention in mentions {
            if mention.start > copied { out.append(.text(String(decoding: units[copied..<mention.start], as: UTF16.self))) }
            out.append(.mention(mention))
            copied = mention.start + mention.length
        }
        if copied < units.count { out.append(.text(String(decoding: units[copied...], as: UTF16.self))) }
        return out
    }

    /// The text with each token shown as `@label`: for a copy, a preview, a notification.
    public static func shown(_ text: String) -> String {
        pieces(text).map { piece in
            switch piece {
            case .text(let text): return text
            case .mention(let mention): return chip(mention)
            }
        }.joined()
    }

    /// The query being typed after `@` at the end of the draft, or nil when there
    /// is none: the `@` starts the text or follows whitespace, and nothing after
    /// it is whitespace yet. (The text field doesn't say where its caret is, so
    /// the end of the draft stands for it, as with the slash menu.)
    public static func atQuery(_ draft: String) -> String? {
        let scalars = Array(draft.unicodeScalars)
        var index = scalars.count - 1
        while index >= 0, !scalars[index].properties.isWhitespace { index -= 1 }
        let token = scalars[(index + 1)...]
        guard token.first == "@" else { return nil }
        let query = String(String.UnicodeScalarView(token.dropFirst()))
        // A whole token (`@[…](…)`), pasted or already expanded, is not a query.
        if query.hasPrefix("[") || query.utf16.count > 100 { return nil }
        return query
    }

    // MARK: the sheet

    public struct Detail: Hashable, Sendable {
        public var title: String
        /// "Channel · Team chat"
        public var kind: String
        public var subtitle: String?
        /// The server's sentence when it isn't reachable, as given (made plain).
        public var problem: String?
        public var webHost: String?
        public var webUrl: URL?
    }

    public static func detail(_ view: ContentItemView, label: String) -> Detail {
        let title = plain(view.title, cap: 160)
        let subtitle = plain(view.subtitle, cap: 160)
        let link = view.reachable ? webLink(view.webUrl) : nil
        let problem = view.reachable ? nil : plain(view.problem, cap: 300)
        return Detail(
            title: title.isEmpty ? "@" + plain(label, cap: 81) : title,
            kind: [kindWord(view.kind), plain(view.connectorName, cap: 60)].filter { !$0.isEmpty }.joined(separator: " · "),
            subtitle: subtitle.isEmpty ? nil : subtitle,
            problem: view.reachable ? nil : (problem?.isEmpty == false ? problem : "Not reachable from this session."),
            webHost: link?.host,
            webUrl: link?.url
        )
    }
}
