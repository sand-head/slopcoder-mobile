// The session screen's decisions, made without a screen: whether a message
// steers or starts a turn, what each dial sends, how photos are counted, and
// how far back the screen goes looking for the request that is holding the turn.

import Foundation
import Testing
@testable import SlopcoderCore

/// What a model asked the phone to feel, in order.
@MainActor
final class Felt {
    private(set) var names: [String] = []

    var feedback: Feedback {
        Feedback(
            confirm: { self.names.append("confirm") },
            refuse: { self.names.append("refuse") },
            success: { self.names.append("success") },
            error: { self.names.append("error") },
            select: { self.names.append("select") }
        )
    }
}

private let never: SessionHub.Sleep = { _ in try await Task.sleep(nanoseconds: 60_000_000_000) }

/// One event of the given kind, as scrollback carries it.
private func event(_ ordinal: Int, _ kind: String, _ payload: JSONValue) -> String {
    let inner = payload.serialized().replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    return #"{"ordinal":\#(ordinal),"kind":"\#(kind)","payloadJson":"\#(inner)"}"#
}

/// A session on a server, answering what the screen asks and recording it.
@MainActor
final class SessionServer {
    var status = 0
    var total = 2
    var pendingApprovals: [String] = []
    /// Ordinals that are approval requests rather than plain text.
    var approvals: [Int: String] = [:]
    var thinking = "null"
    /// Answers for anything else, by a fragment of the URL; the first match wins.
    var answers: [(String, Int, String)] = []
    let transport: RoutedTransport
    let felt = Felt()
    private(set) var hub: SessionHub!
    private(set) var connector = FakeConnector()

    init() {
        transport = RoutedTransport { _ in (204, "") }
    }

    var stateJSON: String {
        let pending = pendingApprovals.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"id":"s1","title":"Fix the build","status":\#(status),"nextOrdinal":\#(total),"thinkingLevel":\#(thinking),"approvalMode":0,"pendingApprovalIds":[\#(pending)],"repoNames":["slopcoder"]}"#
    }

    nonisolated static func events(_ range: Range<Int>, approvals: [Int: String]) -> String {
        "[" + range.map { ordinal in
            if let request = approvals[ordinal] {
                return event(ordinal, "ApprovalRequested", ["requestId": .string(request), "toolName": "Bash", "inputJson": "ls", "reason": ""])
            }
            return event(ordinal, "AssistantText", ["text": .string("t\(ordinal)")])
        }.joined(separator: ",") + "]"
    }

    /// Route every request, then start a hub that answers `Subscribe` with the state.
    func model() async throws -> SessionModel {
        let snapshot = (total: total, state: stateJSON, answers: answers, approvals: approvals)
        transport.route { request in
            for (fragment, status, body) in snapshot.answers where request.url.contains(fragment) { return (status, body) }
            if request.url.contains("/scrollback") {
                let query = parseQuery(String(request.url.split(separator: "?").last ?? ""))
                let from = Int(query["from"] ?? "0") ?? 0
                let take = Int(query["take"] ?? "0") ?? 0
                let end = take == 0 ? snapshot.total : min(snapshot.total, from + take)
                return (200, SessionServer.events(from..<max(from, end), approvals: snapshot.approvals))
            }
            if request.url.hasSuffix("/presence") { return (204, "") }
            if request.url.hasSuffix("/connections/candidates") { return (200, "[]") }
            if request.url.contains("/facets") { return (200, "[]") }
            if request.url.hasSuffix("/api/seam/sessions/s1") { return (200, snapshot.state) }
            return (204, "")
        }
        connector = FakeConnector()
        hub = SessionHub(.init(baseUrl: "https://s", apiKey: "k"), connector: connector, sleep: never, pingIntervalMs: 999_999)
        try await hub.start()
        connector.last.seed = snapshot.state
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        let hub = self.hub
        let model = SessionModel(sessionId: "s1", seam: { seam }, hub: { hub }, feedback: felt.feedback, storeSleep: never)
        await model.open()
        return model
    }

    func calls(_ fragment: String) -> [HTTPRequest] { transport.calls.filter { $0.url.contains(fragment) } }

    func body(_ fragment: String) -> JSONValue {
        calls(fragment).last?.body.flatMap { JSONValue.parse($0) } ?? .null
    }

    func finish(_ model: SessionModel) {
        model.close()
        hub.stop()
    }
}

/// A file on disk holding `bytes`, as the picker's temporary copy would be.
private func tempFile(_ bytes: [UInt8]) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(bytes).write(to: url)
    return url
}

private func image(_ key: String) -> PendingImage {
    PendingImage(key: key, mediaType: "image/png", base64Data: "QUJD")
}

@MainActor
@Suite struct SessionModelTests {
    @Test func opensOnTheSessionWithItsDialsAndLetsGoWhenClosed() async throws {
        let server = SessionServer()
        server.thinking = "3"
        let model = try await server.model()
        #expect(model.title == "Fix the build")
        #expect(model.rows.count == 2)
        #expect(model.turnOptions.thinking == .high)
        #expect(model.composerAction == "Send")
        #expect(model.composerPlaceholder == "Message Fix the build…")
        #expect(server.connector.last.targets == ["Subscribe"])

        model.close()
        #expect(model.store == nil)
        #expect(await settled { server.connector.last.targets == ["Subscribe", "Unsubscribe"] })
        server.hub.stop()
    }

    @Test func anIdleSessionStartsATurnWithThePhotos() async throws {
        let server = SessionServer()
        let model = try await server.model()
        model.addImages([image("a")], problem: nil)
        model.draft = "  make it pass  "
        await model.send()

        #expect(server.calls("/steer").isEmpty)
        let body = server.body("/start")
        #expect(body["prompt"] == "make it pass")
        #expect(body["images"].array?.count == 1)
        #expect(model.draft == "")
        #expect(model.pendingImages.isEmpty)
        #expect(model.sendError == nil)
        #expect(server.felt.names == ["confirm"])
        server.finish(model)
    }

    @Test func aRunningSessionIsSteeredAndThePhotosWait() async throws {
        let server = SessionServer()
        server.status = 1
        let model = try await server.model()
        #expect(model.composerAction == "Steer")
        model.addImages([image("a")], problem: nil)
        model.draft = "also the docs"
        await model.send()

        #expect(server.body("/steer")["prompt"] == "also the docs")
        #expect(server.calls("/start").isEmpty)
        // Steering carries no photos; they stay for the next turn, and the
        // composer says so rather than leaving them sitting there unexplained.
        #expect(model.pendingImages.map(\.key) == ["a"])
        #expect(model.photosHeld == "Steering sends text only, so the photo stays here for your next message.")
        server.finish(model)
    }

    @Test func thePhotoNoteCountsAndGoesWhenThePhotosDo() async throws {
        let server = SessionServer()
        server.status = 1
        let model = try await server.model()
        model.addImages([image("a"), image("b")], problem: nil)
        model.draft = "and this"
        await model.send()
        #expect(model.photosHeld == "Steering sends text only, so the 2 photos stay here for your next message.")
        model.removeImage("a")
        #expect(model.photosHeld != nil)
        model.removeImage("b")
        #expect(model.photosHeld == nil)

        // A steer with nothing attached has nothing to say.
        model.draft = "once more"
        await model.send()
        #expect(model.photosHeld == nil)
        server.finish(model)
    }

    @Test func thePhotoNoteGoesWithThePhotosOnTheNextTurn() async throws {
        let server = SessionServer()
        server.status = 1
        server.answers = [("/steer", 404, "")]
        let model = try await server.model()
        model.addImages([image("a")], problem: nil)
        model.draft = "now"
        // The turn ended in between: this starts one, and the photo goes with it.
        await model.send()
        #expect(server.body("/start")["images"].array?.count == 1)
        #expect(model.photosHeld == nil)
        server.finish(model)
    }

    @Test func aFileIsUploadedThenRidesTheNextTurn() async throws {
        let server = SessionServer()
        server.answers = [("/uploads", 200, #"{"name":"clip.mov","mediaType":"video/quicktime","size":3,"path":".slop/uploads/s1/ab12cd-clip.mov"}"#)]
        let model = try await server.model()
        let picked = try tempFile([1, 2, 3])
        await model.attachFile(name: "clip one.mov", file: picked, size: 3, temporary: true)

        let upload = try #require(server.calls("/uploads").last)
        #expect(upload.url == "https://s/api/seam/sessions/s1/uploads?name=clip%20one.mov")
        #expect(upload.headers["Content-Type"] == "application/octet-stream")
        // Streamed from the file, never held as a body; the temporary copy is gone after.
        #expect(upload.bodyFile == picked)
        #expect(upload.body == nil)
        #expect(!FileManager.default.fileExists(atPath: picked.path))
        #expect(model.pendingFiles.map(\.name) == ["clip.mov"])
        #expect(model.uploadingFiles.isEmpty)

        model.draft = "what happens at 0:02?"
        await model.send()
        let files = server.body("/start")["files"].arrayValue
        #expect(files.count == 1)
        #expect(files.first?["path"] == ".slop/uploads/s1/ab12cd-clip.mov")
        #expect(files.first?["mediaType"] == "video/quicktime")
        #expect(model.pendingFiles.isEmpty)
        server.finish(model)
    }

    @Test func aFileTooLargeOrEmptyIsRefusedWithoutUploading() async throws {
        let server = SessionServer()
        let model = try await server.model()
        let huge = try tempFile([1])
        await model.attachFile(name: "huge.mov", file: huge, size: FileRules.maxFileBytes + 1, temporary: true)
        #expect(model.fileError == "huge.mov is over 1 GB.")
        #expect(server.calls("/uploads").isEmpty)
        #expect(!FileManager.default.fileExists(atPath: huge.path))
        await model.attachFile(name: "empty.bin", file: try tempFile([]), size: 0)
        #expect(model.fileError == "empty.bin is empty.")
        #expect(FileRules.problem(name: "max.mov", size: FileRules.maxFileBytes) == nil)
        #expect(FileRules.sizeLabel(FileRules.maxFileBytes) == "1.00 GB")
        server.finish(model)
    }

    @Test func theServersReasonForARefusedUploadIsShown() async throws {
        let server = SessionServer()
        server.answers = [("/uploads", 413, #"{"error":"huge.mov is larger than 1 GB.","file":"huge.mov"}"#)]
        let model = try await server.model()
        await model.attachFile(name: "huge.mov", file: try tempFile([1]), size: 1)
        #expect(model.fileError == "huge.mov is larger than 1 GB.")
        #expect(model.pendingFiles.isEmpty)
        #expect(model.uploadingFiles.isEmpty)
        server.finish(model)
    }

    @Test func aSteerLeavesTheFilesForTheNextTurn() async throws {
        let server = SessionServer()
        server.status = 1
        server.answers = [("/uploads", 200, #"{"name":"a.zip","mediaType":"application/zip","size":1,"path":"p/a.zip"}"#)]
        let model = try await server.model()
        await model.attachFile(name: "a.zip", file: try tempFile([1]), size: 1)
        model.addImages([image("a")], problem: nil)
        model.draft = "also this"
        await model.send()
        #expect(server.calls("/start").isEmpty)
        #expect(model.pendingFiles.count == 1)
        #expect(model.photosHeld == "Steering sends text only, so the 2 attachments stay here for your next message.")
        model.removeImage("a")
        #expect(model.photosHeld != nil)
        model.removeFile("p/a.zip")
        #expect(model.photosHeld == nil)
        server.finish(model)
    }

    @Test func aSteerTheTurnRefusedStartsOneInstead() async throws {
        let server = SessionServer()
        server.status = 1
        server.answers = [("/steer", 404, "")]
        let model = try await server.model()
        model.draft = "again"
        await model.send()
        #expect(server.calls("/steer").count == 1)
        #expect(server.body("/start")["prompt"] == "again")
        server.finish(model)
    }

    @Test func aRefusedMessageComesBackToTheComposer() async throws {
        let server = SessionServer()
        server.answers = [("/start", 404, "")]
        let model = try await server.model()
        model.draft = "hello"
        await model.send()
        #expect(model.draft == "hello")
        #expect(model.sendError == "The session did not accept the message.")
        #expect(server.felt.names == ["confirm", "error"])
        server.finish(model)
    }

    @Test func anOfflineSendSaysSoAndKeepsTheText() async throws {
        let server = SessionServer()
        server.answers = [("/start", -1, "")]
        let model = try await server.model()
        model.draft = "hello"
        await model.send()
        #expect(model.draft == "hello")
        #expect(model.sendError == describe(OfflineError()))
        server.finish(model)
    }

    @Test func aSlashCommandRunsThereAndOnlyATemplateSendsAPrompt() async throws {
        let server = SessionServer()
        server.answers = [("/slash/", 204, "")]
        let model = try await server.model()
        model.draft = "/compact"
        await model.send()
        #expect(server.body("/slash/")["input"] == "/compact")
        #expect(server.calls("/start").isEmpty)
        #expect(model.draft == "")

        server.answers = [("/slash/", 200, #"{"promptToSend":"review the diff"}"#)]
        let again = try await server.model()
        again.draft = "/review"
        await again.send()
        #expect(server.body("/start")["prompt"] == "review the diff")
        server.finish(model)
        again.close()
    }

    @Test func nothingIsSentForAnEmptyDraft() async throws {
        let server = SessionServer()
        let model = try await server.model()
        model.draft = "   \n "
        await model.send()
        #expect(server.calls("/start").isEmpty)
        #expect(server.felt.names.isEmpty)
        server.finish(model)
    }

    @Test func eachDialIsItsOwnCallAndShowsAtOnce() async throws {
        let server = SessionServer()
        let model = try await server.model()

        var next = model.turnOptions
        next.thinking = .low
        model.apply(next)
        #expect(model.turnOptions.thinking == .low)
        #expect(await settled { server.calls("/thinking").count == 1 })
        #expect(server.body("/thinking")["level"] == 1)

        next.approval = .always
        model.apply(next)
        #expect(await settled { server.calls("/approval-mode").count == 1 })
        #expect(server.body("/approval-mode")["mode"] == 2)
        #expect(server.body("/approval-mode")["useClassifier"] == true)

        next.facet = "reviewer"
        model.apply(next)
        #expect(await settled { server.calls("s1/facet").count == 1 })
        #expect(server.body("s1/facet")["facetName"] == "reviewer")

        // Each change sent only itself.
        #expect(server.calls("/thinking").count == 1)
        #expect(server.calls("/approval-mode").count == 1)
        #expect(server.calls("/thinking").allSatisfy { $0.method == "PUT" })
        server.finish(model)
    }

    @Test func aDialTheServerRefusedGoesBackAndSaysWhy() async throws {
        let server = SessionServer()
        server.thinking = "2"
        server.answers = [("/thinking", 500, "")]
        let model = try await server.model()
        #expect(model.turnOptions.thinking == .medium)

        var next = model.turnOptions
        next.thinking = .high
        model.apply(next)
        #expect(model.turnOptions.thinking == .high)
        #expect(await settled { model.dialError != nil })
        #expect(model.turnOptions.thinking == .medium)
        #expect(model.dialError == "Thinking was not changed: the server answered 500. It is still Medium.")
        #expect(server.felt.names == ["error"])
        server.finish(model)
    }

    @Test func anApprovalModeThatNeverReachedTheServerGoesBack() async throws {
        let server = SessionServer()
        server.answers = [("/approval-mode", -1, "")]
        let model = try await server.model()
        var next = model.turnOptions
        next.approval = .always
        model.apply(next)
        #expect(await settled { model.dialError != nil })
        #expect(model.turnOptions.approval == .dangerous)
        #expect(model.dialError == "Approvals were not changed: the server could not be reached. They are still Dangerous only.")
        server.finish(model)
    }

    @Test func aFacetThatFailedGoesBackAndAGoodChangeClearsTheNote() async throws {
        let server = SessionServer()
        server.answers = [("s1/facet", 500, "")]
        let model = try await server.model()
        var next = model.turnOptions
        next.facet = "review"
        model.apply(next)
        #expect(await settled { model.dialError != nil })
        #expect(model.turnOptions.facet == nil)
        #expect(model.dialError == "The facet was not changed: the server answered 500. It is still Default.")

        next = model.turnOptions
        next.thinking = .low
        model.apply(next)
        #expect(model.dialError == nil)
        #expect(await settled { server.calls("/thinking").count == 1 })
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(model.dialError == nil)
        #expect(model.turnOptions.thinking == .low)
        server.finish(model)
    }

    /// The model is chosen for the next turn and travels with it, so picking
    /// one sends nothing and has nothing to undo.
    @Test func choosingAModelSendsNothingUntilTheNextTurn() async throws {
        let server = SessionServer()
        let model = try await server.model()
        let before = server.transport.calls.count
        var next = model.turnOptions
        next.selection = ModelSelection(auto: false, connectionId: "c9", modelId: "m9")
        model.apply(next)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(server.transport.calls.count == before)
        model.draft = "go"
        await model.send()
        #expect(server.body("/start")["selection"]["modelId"] == "m9")
        server.finish(model)
    }

    @Test func aDialChangedBeforeTheSessionLoadedIsHeldButNotSent() {
        let model = SessionModel(sessionId: "s1", seam: { nil }, hub: { nil })
        model.apply(TurnOptions(thinking: .max))
        #expect(model.turnOptions.thinking == .max)
    }

    @Test func holdsAtMostFourPhotosAndSaysWhy() {
        let model = SessionModel(sessionId: "s1", seam: { nil }, hub: { nil })
        model.addImages([image("a"), image("b"), image("c")], problem: nil)
        model.addImages([image("d"), image("e")], problem: ImageRules.tooMany)
        #expect(model.pendingImages.map(\.key) == ["a", "b", "c", "d"])
        #expect(model.imageError == ImageRules.tooMany)
        model.removeImage("b")
        #expect(model.pendingImages.map(\.key) == ["a", "c", "d"])
        model.addImages([], problem: nil)
        #expect(model.imageError == nil)
    }

    @Test func stopIsFeltAndSent() async throws {
        let server = SessionServer()
        server.status = 1
        let model = try await server.model()
        model.stop()
        #expect(server.felt.names == ["refuse"])
        #expect(await settled { server.calls("/stop").count == 1 })
        #expect(server.calls("/stop")[0].method == "POST")
        server.finish(model)
    }

    @Test func approvingAndAnsweringReachTheServer() async throws {
        let server = SessionServer()
        let model = try await server.model()
        model.approve("r1", false)
        model.answer("q1", nil)
        #expect(server.felt.names == ["refuse", "confirm"])
        #expect(await settled { server.calls("/approvals").count == 1 && server.calls("/questions").count == 1 })
        #expect(server.body("/approvals") == ["requestId": "r1", "approved": false])
        #expect(server.body("/questions") == ["requestId": "q1", "answers": .null])
        server.finish(model)
    }

    @Test func aSubSessionsApprovalIsCarriedUpAndAnsweredAgainstTheSubSession() async throws {
        let server = SessionServer()
        let model = try await server.model()
        #expect(model.subSessionApprovals.isEmpty)

        let gate = SubSessionApproval(subSessionId: "child", handle: "brisk-comet-42", requestId: "r9", toolName: "run_bash", inputJson: #"{"command":"git push"}"#, reason: "pushes")
        model.approveSubSession(gate, true)
        #expect(server.felt.names == ["confirm"])
        #expect(await settled { server.calls("/sessions/child/approvals").count == 1 })
        #expect(server.body("/sessions/child/approvals") == ["requestId": "r9", "approved": true])
        // Never this session's own endpoint: the wait is not here.
        #expect(server.calls("/sessions/s1/approvals").isEmpty)
        server.finish(model)
    }

    @Test func subSessionApprovalsDecodeAndOlderServersSendNone() throws {
        let newer = try Wire.decode(SessionState.self, from: Data(#"{"id":"s1","subSessionApprovals":[{"subSessionId":"c1","handle":"brisk-comet-42","color":"violet","requestId":"r1","toolName":"run_bash","inputJson":"{}","reason":"pushes","refused":true,"preview":"the push"}]}"#.utf8))
        let gate = try #require(newer.subSessionApprovals?.first)
        #expect(gate.subSessionId == "c1" && gate.handle == "brisk-comet-42" && gate.color == "violet")
        #expect(gate.item == ApprovalItem(requestId: "r1", toolName: "run_bash", input: "{}", reason: "pushes", refused: true, preview: "the push"))
        let older = try Wire.decode(SessionState.self, from: Data(#"{"id":"s1"}"#.utf8))
        #expect(older.subSessionApprovals == nil)
    }

    @Test func aRefusedAnswerSaysWhyAndAnAcceptedOneClearsIt() async throws {
        let server = SessionServer()
        server.answers = [("/questions", 400, #"{"error":"“Which database?” does not offer “Oracle”."}"#)]
        let model = try await server.model()
        let answers = [UserQuestionAnswer(question: "Which database?", answer: "Oracle", selected: ["Oracle"])]
        await model.submitAnswer("q1", answers)
        #expect(model.questionProblems["q1"] == "“Which database?” does not offer “Oracle”.")
        #expect(model.answeringQuestions.isEmpty)
        #expect(server.felt.names.last == "error")

        // A 400 without the server's sentence gets one of ours.
        server.transport.route { request in request.url.contains("/questions") ? (400, "nope") : (204, "") }
        await model.submitAnswer("q1", answers)
        #expect(model.questionProblems["q1"] == "The server did not accept this answer. Check it and answer again.")

        // Another failure is not success either.
        server.transport.route { request in request.url.contains("/questions") ? (500, "") : (204, "") }
        await model.submitAnswer("q1", answers)
        #expect(model.questionProblems["q1"]?.hasPrefix("Not sent:") == true)
        server.transport.route { request in request.url.contains("/questions") ? (-1, "") : (204, "") }
        await model.submitAnswer("q1", answers)
        #expect(model.questionProblems["q1"] == "Not sent: the server could not be reached. Answer again when you are back online.")

        // Taken, or no longer waiting (404): nothing to say.
        server.transport.route { request in request.url.contains("/questions") ? (204, "") : (204, "") }
        await model.submitAnswer("q1", answers)
        #expect(model.questionProblems["q1"] == nil)
        model.close()
        server.hub.stop()
    }

    @Test func anAnswerToAQuestionNoLongerWaitingSaysNothing() async throws {
        let server = SessionServer()
        server.answers = [("/questions", 404, "")]
        let model = try await server.model()
        await model.submitAnswer("q1", [UserQuestionAnswer(question: "Which?", answer: "a", selected: ["a"])])
        #expect(model.questionProblems.isEmpty)
        server.finish(model)
    }

    @Test func anAnswerSendsWhatWasChosenAndWritten() async throws {
        let server = SessionServer()
        let model = try await server.model()
        model.answer("q1", [UserQuestionAnswer(question: "Which?", answer: "a, b; and c", selected: ["a", "b"], freeText: "and c")])
        #expect(await settled { server.calls("/questions").count == 1 })
        #expect(server.body("/questions") == ["requestId": "q1", "answers": [
            ["question": "Which?", "answer": "a, b; and c", "selected": ["a", "b"], "freeText": "and c"],
        ]])
        server.finish(model)
    }

    @Test func addsARepositoryOrSaysWhyNot() async throws {
        let server = SessionServer()
        server.answers = [("/workspace/repos", 200, #"{"value":"That is not a git URL."}"#)]
        let model = try await server.model()
        model.repoUrl = "  "
        await model.addRepository()
        #expect(server.calls("/workspace/repos").isEmpty)

        model.repoUrl = " nonsense "
        await model.addRepository()
        #expect(server.body("/workspace/repos") == ["url": "nonsense"])
        #expect(model.repoMessage == "That is not a git URL.")
        #expect(model.repoUrl == " nonsense ")

        server.answers = [("/workspace/repos", 200, #"{"value":null}"#)]
        let again = try await server.model()
        again.repoUrl = "https://git.example/a/b.git"
        await again.addRepository()
        #expect(again.repoMessage == "Repository added.")
        #expect(again.repoUrl == "")

        server.answers = [("/workspace/repos", 404, "")]
        let gone = try await server.model()
        gone.repoUrl = "https://git.example/a/b.git"
        await gone.addRepository()
        #expect(gone.repoMessage == "That session is gone.")
        server.finish(model)
        again.close()
        gone.close()
    }

    @Test func readsTheWorkspaceIntoTheSubtitle() async throws {
        let server = SessionServer()
        server.answers = [("/workspace/changes", 200, #"[{"repo":"slopcoder","branch":"fix-build"},{"repo":"docs","sandboxDown":true}]"#)]
        let model = try await server.model()
        await model.loadWorkspace()
        #expect(model.repoDetails?.map(\.line) == ["Branch · fix-build", "Workspace unavailable"])
        #expect(model.subtitle == Captions.sessionSubtitle(["slopcoder"], branches: ["slopcoder": "fix-build"]))
        server.finish(model)
    }

    @Test func wordsEachStateOfARepository() {
        typealias Repo = SessionModel.WorkspaceRepo
        #expect(Repo(repo: "a", notARepository: true).line == "Not a repository")
        #expect(Repo(repo: "a", error: "permission denied").line == "permission denied")
        #expect(Repo(repo: "a", branch: "abc123", detached: true).line == "Detached · abc123")
        #expect(Repo(repo: "a").line == "Branch unknown")
    }

    @Test func findsTheRequestHoldingTheTurnInWhatIsLoaded() async throws {
        let server = SessionServer()
        server.approvals = [1: "a1"]
        server.pendingApprovals = ["a1"]
        let model = try await server.model()
        #expect(model.waiting)
        #expect(await model.findCurrentRequest() == "1:main")
        #expect(model.jumpNotice == nil)
        server.finish(model)
    }

    @Test func pagesBackForARequestAboveWhatIsLoaded() async throws {
        let server = SessionServer()
        server.total = 300
        server.approvals = [50: "a1"]
        server.pendingApprovals = ["a1"]
        let model = try await server.model()
        #expect(model.store?.items.first?.ordinal == 180)
        #expect(await model.findCurrentRequest() == "50:main")
        #expect(server.transport.urls.contains("https://s/api/seam/sessions/s1/scrollback?from=60&take=120"))
        #expect(model.jumpSearching == false)
        server.finish(model)
    }

    @Test func saysWhenTheRequestIsNowhereInTheTranscript() async throws {
        let server = SessionServer()
        server.pendingApprovals = ["elsewhere"]
        let model = try await server.model()
        #expect(await model.findCurrentRequest() == nil)
        #expect(model.jumpNotice == "Current request was not found in the available transcript.")
        model.approvalsChanged()
        #expect(model.jumpNotice == nil)

        // With history to go through, it goes through all of it first.
        server.total = 200
        let longer = try await server.model()
        #expect(await longer.findCurrentRequest() == nil)
        #expect(longer.jumpNotice == "Current request was not found in the available transcript.")
        server.finish(model)
        longer.close()
    }

    @Test func givesUpAfterThreePagesAndSaysHowToGoOn() async throws {
        let server = SessionServer()
        server.total = 600
        server.pendingApprovals = ["deep"]
        let model = try await server.model()
        #expect(await model.findCurrentRequest() == nil)
        #expect(model.jumpNotice == "Request not found in three earlier pages. Choose Go to current request again to search further.")
        server.finish(model)
    }
}
