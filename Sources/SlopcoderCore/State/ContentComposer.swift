// The composer's `@` menu for one session (docs/content.md, "The composer").
//
// Typing `@que` asks the server 150 ms after the last keystroke; an answer for
// a query that is no longer the one being typed is dropped. `complete: false`
// asks once more after 600 ms if the query hasn't changed. A 404 (a server from
// before phase 7, or a session that isn't the caller's) means no content rows
// and no error, and this session stops asking.
//
// Picking a row puts `@label` in the text box and remembers label → token for
// this draft. At send, `expand` turns each remembered `@label` still in the text
// into its token `@[label](ref)`; one the person edited no longer matches and
// goes as typed. The label is display only; the ref is what is sent.

import Foundation
import Observation

@MainActor
@Observable
public final class ContentComposer {
    /// The rows to show, best first: at most `ContentLimits.shownRows`.
    public private(set) var rows: [ContentSuggestion] = []
    public private(set) var notes: [ContentSourceNote] = []
    /// A sentence the server sent with a refusal, shown muted under the rows.
    public private(set) var problem: String?
    /// The query the rows answer, or nil when the menu is closed.
    public private(set) var query: String?
    /// False once the server answered 404: no content rows for this session.
    public private(set) var supported = true

    /// Label → token, in the order picked.
    public private(set) var picks: [(label: String, token: String)] = []

    @ObservationIgnored private let sessionId: String
    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let sleep: SessionHub.Sleep
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    public init(
        sessionId: String,
        seam: @escaping @MainActor () -> Seam?,
        sleep: @escaping SessionHub.Sleep = { try await Task.sleep(nanoseconds: UInt64($0) * 1_000_000) }
    ) {
        self.sessionId = sessionId
        self.seam = seam
        self.sleep = sleep
    }

    public var isOpen: Bool { query != nil && (!rows.isEmpty || !notes.isEmpty || problem != nil) }

    /// Every keystroke: opens, narrows or closes the menu.
    public func draftChanged(_ draft: String) {
        let next = supported ? ContentWords.atQuery(draft) : nil
        if next == query { return }
        query = next
        asking?.cancel()
        generation += 1
        guard let next else {
            close()
            return
        }
        let mine = generation
        asking = Task { [weak self] in await self?.ask(next, generation: mine) }
    }

    private func ask(_ wanted: String, generation mine: Int) async {
        do { try await sleep(ContentLimits.suggestDebounceMs) } catch { return }
        var retried = false
        while true {
            guard !Task.isCancelled, mine == generation, let seam = seam() else { return }
            let answer: ContentSuggestions?
            do {
                answer = try await seam.contentSuggestions(sessionId, query: wanted)
            } catch {
                guard mine == generation, !(error is CancellationError) else { return }
                rows = []
                notes = []
                // A refusal in the server's words is said; anything else is just no rows.
                problem = (error as? SeamError).flatMap { $0.fromServer ? ContentWords.plain($0.message, cap: 200) : nil }
                return
            }
            // An older query's answer, or the menu closed meanwhile.
            guard mine == generation, query == wanted else { return }
            guard let answer else {
                supported = false
                close()
                return
            }
            rows = Self.shown(answer.items)
            notes = answer.notes
            problem = nil
            if answer.complete || retried { return }
            retried = true
            do { try await sleep(ContentLimits.retryIncompleteMs) } catch { return }
        }
    }

    /// Rows whose ref is one this build can send, de-duplicated, capped.
    static func shown(_ items: [ContentSuggestion]) -> [ContentSuggestion] {
        var seen = Set<String>()
        return Array(items.filter { ContentRefs.parse($0.ref) != nil && seen.insert($0.ref).inserted }.prefix(ContentLimits.shownRows))
    }

    /// Closes the menu without picking.
    public func close() {
        asking?.cancel()
        asking = nil
        rows = []
        notes = []
        problem = nil
    }

    /// The draft with the `@query` being typed replaced by `@label `; remembers the token.
    public func pick(_ suggestion: ContentSuggestion, in draft: String) -> String {
        guard ContentRefs.parse(suggestion.ref) != nil else { return draft }
        var label = ContentWords.label(suggestion.title)
        let token = { (label: String) in ContentMentions.format(label, suggestion.ref) }
        // The same label for a different ref gets the connector's name, then a number.
        let base = label
        var attempt = 1
        while let taken = picks.first(where: { $0.label == label }), taken.token != token(label) {
            attempt += 1
            let suffix = attempt == 2 ? ContentWords.plain(suggestion.connectorName, cap: 40) : "\(attempt - 1)"
            label = ContentMentions.label("\(base) · \(suffix)")
            if attempt > 20 { break }
        }
        if !picks.contains(where: { $0.label == label }) { picks.append((label, token(label))) }

        var text = draft
        if let typed = ContentWords.atQuery(draft) {
            text = String(String.UnicodeScalarView(draft.unicodeScalars.dropLast(typed.unicodeScalars.count + 1)))
        }
        query = nil
        generation += 1
        close()
        return text + "@" + label + " "
    }

    /// What is sent: each remembered `@label` still in the text, as its token.
    /// Longest label first, so `@Team chat` is never cut short by `@Team`; a label
    /// followed by a letter or digit was edited and stays as typed.
    public func expand(_ text: String) -> String {
        if picks.isEmpty || !text.contains("@") { return text }
        let ordered = picks.sorted { $0.label.utf16.count > $1.label.utf16.count }
            .map { (needle: Array(("@" + $0.label).utf16), token: $0.token) }
        let units = Array(text.utf16)
        var out: [UInt16] = []
        var index = 0
        outer: while index < units.count {
            if units[index] == 0x40, index == 0 || !ContentMentions.isLetterOrDigit(units[index - 1]) {
                for pick in ordered {
                    let end = index + pick.needle.count
                    guard end <= units.count, Array(units[index..<end]) == pick.needle else { continue }
                    if end < units.count, ContentMentions.isLetterOrDigit(units[end]) || UTF16.isLeadSurrogate(units[end]) { continue }
                    out += Array(pick.token.utf16)
                    index = end
                    continue outer
                }
            }
            out.append(units[index])
            index += 1
        }
        return String(decoding: out, as: UTF16.self)
    }

    /// The message went: forget this draft's picks.
    public func sent() {
        picks = []
        query = nil
        generation += 1
        close()
    }
}
