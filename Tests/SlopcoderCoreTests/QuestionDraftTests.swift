// The question card's decisions: single and multiple choice, the blank,
// what is sent, and how an answer reads back.

import Foundation
import Testing
@testable import SlopcoderCore

@Suite struct QuestionDraftTests {
    let single = UserQuestion(text: "Which?", options: ["a", "b", "c"], allowFreeText: false)
    let multi = UserQuestion(text: "Which ones?", options: ["x", "y", "z"], allowFreeText: true, multiSelect: true)
    let open = UserQuestion(text: "Why?", options: [], allowFreeText: true)

    @Test func singleChoiceSelectsOneAndATapOnItClearsIt() {
        var draft = QuestionDraft()
        draft.toggle("a", question: 0, of: single)
        draft.toggle("b", question: 0, of: single)
        #expect(draft.selection(0, of: single) == ["b"])
        draft.toggle("b", question: 0, of: single)
        #expect(draft.selection(0, of: single).isEmpty)
        // Not an option: never selected, so never sent.
        draft.toggle("d", question: 0, of: single)
        #expect(draft.selection(0, of: single).isEmpty)
    }

    @Test func multipleChoiceChecksAnyNumberInOptionOrder() {
        var draft = QuestionDraft()
        draft.toggle("z", question: 1, of: multi)
        draft.toggle("x", question: 1, of: multi)
        #expect(draft.selection(1, of: multi) == ["x", "z"])
        draft.toggle("z", question: 1, of: multi)
        #expect(draft.selection(1, of: multi) == ["x"])
    }

    @Test func everyQuestionNeedsASelectionOrTextBeforeSubmitting() {
        var draft = QuestionDraft()
        let questions = [single, multi, open]
        #expect(!draft.canSubmit(questions))
        draft.toggle("a", question: 0, of: single)
        draft.typed[1] = "   "
        #expect(!draft.canSubmit(questions))
        draft.typed[1] = "neither"
        #expect(!draft.canSubmit(questions))
        draft.typed[2] = "because"
        #expect(draft.canSubmit(questions))
        #expect(!QuestionDraft().canSubmit([]))
    }

    @Test func theAnswersCarryTheStructureAndTheCombinedText() {
        var draft = QuestionDraft()
        draft.toggle("y", question: 1, of: multi)
        draft.toggle("x", question: 1, of: multi)
        draft.typed[1] = "  and the rest "
        draft.toggle("c", question: 0, of: single)
        draft.typed[2] = "it was late"
        let answers = draft.answers([single, multi, open])
        #expect(answers == [
            UserQuestionAnswer(question: "Which?", answer: "c", selected: ["c"], freeText: nil),
            UserQuestionAnswer(question: "Which ones?", answer: "x, y; and the rest", selected: ["x", "y"], freeText: "and the rest"),
            UserQuestionAnswer(question: "Why?", answer: "it was late", selected: [], freeText: "it was late"),
        ])
        #expect(QuestionDraft.compose(selected: [], freeText: nil) == "")
    }

    @Test func anAnswerReadsBackWithItsStructureOrAsPlainText() {
        let card = QuestionItem(requestId: "q", questions: [multi, single, open], answers: [
            UserQuestionAnswer(question: "Which ones?", answer: "x, y; more", selected: ["x", "y"], freeText: "more"),
            UserQuestionAnswer(question: "Which?", answer: "b"),
        ], resolved: true)
        #expect(AnsweredQuestion(card, index: 0) == .structured(chosen: ["x", "y"], written: "more"))
        #expect(AnsweredQuestion(card, index: 0).line == "x, y; more")
        #expect(AnsweredQuestion(card, index: 1) == .plain("b"))
        #expect(AnsweredQuestion(card, index: 2) == .dismissed)
        #expect(AnsweredQuestion(QuestionItem(requestId: "q", questions: [single], answers: nil, resolved: true), index: 0) == .dismissed)
    }

    @Test func theWireCarriesMultiSelectAndTheStructuredAnswer() throws {
        let asked = try Wire.decode(UserQuestion.self, from: Data(#"{"text":"t","options":["a"],"allowFreeText":false,"multiSelect":true}"#.utf8))
        #expect(asked.multiSelect)
        let older = try Wire.decode(UserQuestion.self, from: Data(#"{"text":"t","options":["a"]}"#.utf8))
        #expect(!older.multiSelect)
        let answered = try Wire.decode(UserQuestionAnswer.self, from: Data(#"{"question":"t","answer":"a; b","selected":["a"],"freeText":"b"}"#.utf8))
        #expect(answered.selected == ["a"] && answered.freeText == "b" && answered.isStructured)
        let plain = try Wire.decode(UserQuestionAnswer.self, from: Data(#"{"question":"t","answer":"a"}"#.utf8))
        #expect(!plain.isStructured)
    }
}
