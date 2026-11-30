// The question card's decisions, made without a screen: what tapping an
// option does, when the card may submit, what the answers it sends say, and
// how an answered question reads afterwards.
//
// The wire (`UserQuestion`, `UserQuestionAnswer`): a question is single or
// multiple choice (`multiSelect`), and always has a fill-in-the-blank; an
// answer sends the options chosen (`selected`, verbatim, in option order) and
// what was written (`freeText`), and `answer`, the combined text an older
// server reads: the options joined with ", ", then the text, after "; " when
// both are there.

import Foundation

/// What has been chosen and written so far, per question (by index).
public struct QuestionDraft: Hashable, Sendable {
    public private(set) var selected: [Int: Set<String>] = [:]
    public var typed: [Int: String] = [:]

    public init() {}

    public func isSelected(_ option: String, question index: Int) -> Bool {
        selected[index]?.contains(option) ?? false
    }

    /// A tap on an option. Single choice: it becomes the one selected, or is
    /// cleared if it already was. Multiple choice: it is checked or unchecked.
    public mutating func toggle(_ option: String, question index: Int, of question: UserQuestion) {
        guard question.options.contains(option) else { return }
        var chosen = selected[index] ?? []
        if chosen.contains(option) {
            chosen.remove(option)
        } else if question.multiSelect {
            chosen.insert(option)
        } else {
            chosen = [option]
        }
        selected[index] = chosen.isEmpty ? nil : chosen
    }

    /// The options chosen for a question, verbatim, in its option order, once each.
    public func selection(_ index: Int, of question: UserQuestion) -> [String] {
        let chosen = selected[index] ?? []
        var seen = Set<String>()
        let ordered = question.options.filter { chosen.contains($0) && seen.insert($0).inserted }
        // A single-choice question never sends more than one.
        return question.multiSelect ? ordered : Array(ordered.prefix(1))
    }

    /// What was written for a question, trimmed; nil when nothing was.
    public func written(_ index: Int) -> String? {
        let text = (typed[index] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// A question is answered by a selection, some text, or both.
    public func isAnswered(_ index: Int, of question: UserQuestion) -> Bool {
        !selection(index, of: question).isEmpty || written(index) != nil
    }

    /// The card submits once every question is answered.
    public func canSubmit(_ questions: [UserQuestion]) -> Bool {
        !questions.isEmpty && questions.indices.allSatisfy { isAnswered($0, of: questions[$0]) }
    }

    /// The answers to send, one per question, in order.
    public func answers(_ questions: [UserQuestion]) -> [UserQuestionAnswer] {
        questions.enumerated().map { index, question in
            let chosen = selection(index, of: question)
            let text = written(index)
            return UserQuestionAnswer(
                question: question.text, answer: Self.compose(selected: chosen, freeText: text), selected: chosen, freeText: text
            )
        }
    }

    /// The combined, human-readable answer.
    public static func compose(selected: [String], freeText: String?) -> String {
        let options = selected.joined(separator: ", ")
        guard let freeText, !freeText.isEmpty else { return options }
        return options.isEmpty ? freeText : "\(options); \(freeText)"
    }
}

/// How an answered question reads on the card once it is no longer pending.
public enum AnsweredQuestion: Hashable, Sendable {
    /// From a client that sent the structure: the options chosen and the text written.
    case structured(chosen: [String], written: String?)
    /// From an older client or server: only the combined text.
    case plain(String)
    /// Dismissed, or no answer for this question.
    case dismissed

    public init(_ question: QuestionItem, index: Int) {
        guard let answers = question.answers, answers.indices.contains(index) else {
            self = .dismissed
            return
        }
        let given = answers[index]
        if given.isStructured {
            let written = given.freeText.flatMap { $0.isEmpty ? nil : $0 }
            let chosen = given.selected ?? []
            self = chosen.isEmpty && written == nil ? .plain(given.answer) : .structured(chosen: chosen, written: written)
        } else {
            self = given.answer.isEmpty ? .dismissed : .plain(given.answer)
        }
    }

    /// One line, for a place too small for the structure (and VoiceOver).
    public var line: String {
        switch self {
        case .structured(let chosen, let written): return QuestionDraft.compose(selected: chosen, freeText: written)
        case .plain(let text): return text
        case .dismissed: return "dismissed"
        }
    }
}
