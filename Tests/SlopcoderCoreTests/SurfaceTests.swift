// Surfaces in the transcript: folded from `SurfaceMessages`, drawn from the
// session's `SurfaceBook`, pressed through the seam (docs/a2ui.md).

import Foundation
import Testing
@testable import SlopcoderCore

private let basic = "https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json"

private func envelope(_ ordinal: Int, _ kind: String, _ payload: JSONValue) -> AgentEventEnvelope {
    AgentEventEnvelope(ordinal: ordinal, kind: kind, payloadJson: payload.serialized())
}

/// A `SurfaceMessages` event for surface `form`.
private func messages(_ ordinal: Int, revision: Int, _ list: [JSONValue], surface: String = "form") -> AgentEventEnvelope {
    envelope(ordinal, "SurfaceMessages", [
        "surfaceId": .string(surface), "revision": .number(Double(revision)), "source": "render_ui",
        "messagesJson": .string(JSONValue.array(list).serialized()), "at": "2026-11-29T12:00:00+00:00",
    ])
}

private let create: JSONValue = ["version": "1.0", "createSurface": [
    "surfaceId": "form", "catalogId": .string(basic),
    "components": [
        ["id": "root", "component": "Column", "children": ["note", "go"]],
        ["id": "note", "component": "TextField", "label": "Release note", "value": ["@path": "/note"]],
        ["id": "go", "component": "Button", "child": "goLabel", "action": ["event": [
            "name": "deploy", "context": ["note": ["@path": "/note"]], "userMessage": "Deploy now",
        ]]],
        ["id": "goLabel", "component": "Text", "text": "Deploy to staging"],
    ],
    "dataModel": ["note": "draft"],
]]

private func setNote(_ value: String) -> JSONValue {
    ["version": "1.0", "updateDataModel": ["surfaceId": "form", "path": "/note", "value": .string(value)]]
}

private func text(_ ordinal: Int, _ words: String) -> AgentEventEnvelope {
    envelope(ordinal, "AssistantText", ["text": .string(words)])
}

private func tool(_ ordinal: Int, _ name: String, finished: Bool, error: Bool = false) -> AgentEventEnvelope {
    finished
        ? envelope(ordinal, "ToolCallFinished", ["toolName": .string(name), "result": "ok", "isError": .bool(error)])
        : envelope(ordinal, "ToolCallStarted", ["toolName": .string(name), "inputJson": "{}"])
}

private func pressed(_ ordinal: Int) -> AgentEventEnvelope {
    envelope(ordinal, "SurfaceActionReceived", [
        "surfaceId": "form", "revision": 1, "sourceComponentId": "go", "actionName": "deploy", "label": "Deploy to staging",
        "userMessage": "Deploy now", "entered": [["field": "Release note", "path": "/note", "value": "after 5pm"]],
        "leftAsFilled": 0, "contextJson": "{}", "answeredWait": false, "steered": true,
    ])
}

@MainActor
private func value(_ book: SurfaceBook, _ id: String = "form") -> String? {
    guard case .binding(let binding)? = book.item(id, folded: SurfaceItem(surfaceId: id, revision: 0)).tree?.ordered
        .first(where: { $0.componentId == "note" })?.prop("value")
    else { return nil }
    return binding.value?.string
}

@MainActor
@Suite struct SurfaceTests {
    @Test func aSurfaceIsOneItemWhereItFirstAppearedAndItsToolRowsAreHidden() {
        var folder = TranscriptFolder()
        let items = folder.fold([
            tool(0, "render_ui", finished: false),
            messages(1, revision: 1, [create]),
            tool(2, "render_ui", finished: true),
            text(3, "Here is the form."),
            tool(4, "mcp__slopcoder__render_ui", finished: false),
            messages(5, revision: 2, [setNote("later")]),
            tool(6, "mcp__slopcoder__render_ui", finished: true),
            tool(7, "ui_catalog", finished: false),
            tool(8, "ui_catalog", finished: true, error: true),
            pressed(9),
        ])
        #expect(items.map(\.kind) == [.surface, .text, .tool, .surfaceAction])
        #expect(items[0].key == "surface:form")
        #expect(items[0].surface?.revision == 2)
        // A failed tool call stays, since its row carries the error.
        #expect(items[2].tool?.isError == true)
        guard case .surfaceAction(let press) = items[3].body else { Issue.record("no press"); return }
        #expect(press.line == "pressed “Deploy to staging” on form · Release note = after 5pm")
        #expect(press.steered)
    }

    @Test func aSurfaceIsNeverPartOfAToolRun() {
        var folder = TranscriptFolder()
        let items = folder.fold([
            envelope(0, "CommandExecuted", ["command": "ls", "output": "a"]),
            messages(1, revision: 1, [create]),
            envelope(2, "CommandExecuted", ["command": "ls", "output": "b"]),
        ])
        let rows = TranscriptLayout.rows(items)
        #expect(rows.filter { if case .toolRun = $0 { return true } else { return false } }.isEmpty)
        #expect(rows.contains { $0.id == "surface:form" })
    }

    @Test func theBookFoldsInOrderAndDeletes() {
        let book = SurfaceBook()
        #expect(book.ingest([messages(1, revision: 1, [create]), messages(2, revision: 2, [setNote("second")])]).isEmpty)
        #expect(value(book) == "second")
        #expect(book.revision("form") == 2)
        let item = book.item("form", folded: SurfaceItem(surfaceId: "form", revision: 0))
        #expect(item.status == .ready && item.revision == 2)
        #expect(item.tree.map(A2UIPlainText.describe) == "Release note: second\n[Deploy to staging]")

        book.ingest([messages(1, revision: 1, [create]), messages(2, revision: 2, [setNote("second")]),
                     messages(3, revision: -1, [["version": "1.0", "deleteSurface": ["surfaceId": "form"]]])])
        let gone = book.item("form", folded: SurfaceItem(surfaceId: "form", revision: -1))
        #expect(gone.status == .unavailable && gone.tree == nil)
    }

    @Test func refoldingIsIdempotentAndKeepsWhatWasTyped() throws {
        let book = SurfaceBook()
        let window = [messages(5, revision: 1, [create]), text(6, "fill it in")]
        book.ingest(window)
        let note = try #require(book.item("form", folded: SurfaceItem(surfaceId: "form", revision: 1)).tree?.ordered.first { $0.componentId == "note" })
        #expect(book.write("form", node: note.id, "typed by hand")?.updated.isEmpty == false)
        let version = book.version

        // The same events again, then a window that reaches further back.
        book.ingest(window)
        #expect(book.version == version)
        book.ingest([text(3, "earlier"), text(4, "still earlier")] + window)
        #expect(book.version == version)
        #expect(value(book) == "typed by hand")

        // A refold of the transcript places the one item where it was.
        var folder = TranscriptFolder()
        folder.fold(window)
        let again = folder.refold([text(3, "earlier"), text(4, "still earlier")] + window)
        #expect(again.filter { $0.kind == .surface }.map(\.key) == ["surface:form"])
    }

    @Test func aWindowThatStartsAfterTheSurfaceFetchesItsBase() throws {
        let book = SurfaceBook()
        let fetches = book.ingest([text(40, "…"), messages(41, revision: 3, [setNote("in the window")])])
        #expect(fetches == [SurfaceBook.Fetch(surfaceId: "form", before: 40)])
        #expect(book.item("form", folded: SurfaceItem(surfaceId: "form", revision: 3)).status == .loading)
        // Asked again while the fetch is out, it is not asked twice.
        #expect(book.ingest([text(40, "…"), messages(41, revision: 3, [setNote("in the window")])]).isEmpty)

        let created = JSONValue.parse(create.serialized().replacingOccurrences(of: #""note":"draft""#, with: #""note":"from the server""#))!
        book.applyBase(fetches[0], snapshot: SurfaceSnapshot(
            surfaceId: "form", exists: true, revision: 2, messagesJson: JSONValue.array([created]).serialized()
        ))
        // The base, then the window on top of it.
        #expect(value(book) == "in the window")
        #expect(book.revision("form") == 3)
        // An earlier page holding events before the base changes nothing.
        let version = book.version
        book.ingest([messages(10, revision: 1, [create]), text(40, "…"), messages(41, revision: 3, [setNote("in the window")])])
        #expect(book.version == version)
    }

    @Test func anOldServerShowsNothingAndNoError() {
        let book = SurfaceBook()
        let fetches = book.ingest([messages(41, revision: 3, [setNote("x")])])
        book.applyBase(fetches[0], snapshot: nil)
        let item = book.item("form", folded: SurfaceItem(surfaceId: "form", revision: 3))
        #expect(item.status == .unavailable && item.tree == nil)
        // Offline instead: tried again on the next fold.
        let other = SurfaceBook()
        let first = other.ingest([messages(41, revision: 3, [setNote("x")])])
        other.applyBase(first[0], snapshot: nil, offline: true)
        #expect(other.ingest([messages(41, revision: 3, [setNote("x")])]) == first)
    }

    @Test func aPressIsTheDispatchersEnvelopeWithTheDataModelAndRevision() throws {
        let book = SurfaceBook()
        book.now = { Date(timeIntervalSince1970: 1_780_000_000) }
        book.ingest([messages(1, revision: 4, [create])])
        let tree = try #require(book.item("form", folded: SurfaceItem(surfaceId: "form", revision: 4)).tree)
        let note = try #require(tree.ordered.first { $0.componentId == "note" })
        let go = try #require(tree.ordered.first { $0.componentId == "go" })
        book.write("form", node: note.id, "after 5pm")
        let press = try #require(book.press("form", node: go.id))
        #expect(press.request.revision == 4)
        #expect(JSONValue.parse(press.request.dataModelJson ?? "") == ["note": "after 5pm"])
        let action = try #require(JSONValue.parse(press.request.messageJson))
        #expect(action["version"] == "1.0")
        #expect(action["action"]["name"] == "deploy")
        #expect(action["action"]["sourceComponentId"] == "go")
        #expect(action["action"]["context"] == ["note": "after 5pm"])
        #expect(action["action"]["userMessage"] == "Deploy now")
    }

    @Test func whatTheRendererHitsIsReportedOnceAndCapped() throws {
        let broken: JSONValue = ["version": "1.0", "createSurface": [
            "surfaceId": "form", "catalogId": .string(basic),
            "components": [
                ["id": "root", "component": "Column", "children": ["a", "b"]],
                ["id": "a", "component": "Text", "text": ["@call": "noSuchFunction"]],
                ["id": "b", "component": "TextField", "label": "x", "value": ["@path": "/x"]],
            ],
        ]]
        let book = SurfaceBook()
        book.ingest([messages(1, revision: 1, [broken])])
        let tree = try #require(book.item("form", folded: SurfaceItem(surfaceId: "form", revision: 1)).tree)
        let reports = book.takeErrors()
        #expect(reports.count == 1)
        let report = try #require(JSONValue.parse(reports[0]))
        #expect(report["version"] == "1.0")
        #expect(report["error"]["surfaceId"] == "form")
        #expect(report["error"]["code"] == "EXPRESSION_ERROR")
        // Drawing it again, typing beside it: the same problem is not reported twice.
        let field = try #require(tree.ordered.first { $0.componentId == "b" })
        book.write("form", node: field.id, "typed")
        _ = book.item("form", folded: SurfaceItem(surfaceId: "form", revision: 1))
        #expect(book.takeErrors().isEmpty)

        var capped = SurfaceErrorReports()
        for index in 0..<50 {
            capped.add(["version": "1.0", "error": ["code": "EXPRESSION_ERROR", "surfaceId": "s", "path": .string("/components/\(index)"), "message": "x"]])
        }
        #expect(capped.take().count == SurfaceErrorReports.perSurface)
    }

    @Test func aThirdPartysSurfaceAndItsPressesSayWhoseTheyAre() throws {
        let recipe: JSONValue = ["version": "1.0", "createSurface": [
            "surfaceId": "mcp:recipes:recipe-card", "catalogId": .string(basic),
            "components": [["id": "root", "component": "Text", "text": "Soup"]],
        ]]
        var folder = TranscriptFolder()
        let items = folder.fold([
            envelope(0, "SurfaceMessages", [
                "surfaceId": "mcp:recipes:recipe-card", "revision": 1, "source": "mcp:recipes/get_recipe",
                "messagesJson": .string(JSONValue.array([recipe]).serialized()),
            ]),
            messages(1, revision: 1, [create]),
            envelope(2, "SurfaceActionReceived", [
                "surfaceId": "mcp:recipes:recipe-card", "revision": 1, "sourceComponentId": "cook", "actionName": "cook",
                "label": "Cook it", "entered": [], "leftAsFilled": 0, "contextJson": #"{"dish":"Soup"}"#,
                "answeredWait": false, "steered": false, "origin": "mcp:recipes/get_recipe",
            ]),
            pressed(3),
        ])
        let third = try #require(items[0].surface)
        #expect(third.origin == SurfaceOrigin(server: "recipes", tool: "get_recipe"))
        #expect(third.origin?.caption == "from MCP server recipes · tool get_recipe")
        #expect(items[1].surface?.origin == nil)
        guard case .surfaceAction(let press) = items[2].body, case .surfaceAction(let own) = items[3].body else {
            Issue.record("no presses")
            return
        }
        #expect(press.line == "pressed “Cook it” on mcp:recipes:recipe-card (from MCP server recipes)")
        #expect(press.context == ["dish": "Soup"])
        #expect(own.origin == nil && !own.line.contains("MCP"))

        // The book keeps what the fold says about it.
        let book = SurfaceBook()
        book.ingest([envelope(0, "SurfaceMessages", [
            "surfaceId": "mcp:recipes:recipe-card", "revision": 1, "source": "mcp:recipes/get_recipe",
            "messagesJson": .string(JSONValue.array([recipe]).serialized()),
        ])])
        #expect(book.item("mcp:recipes:recipe-card", folded: third).origin == third.origin)

        #expect(SurfaceOrigin("render_ui") == nil)
        #expect(SurfaceOrigin("server") == nil)
        #expect(SurfaceOrigin("mcp:/tool") == nil)
        #expect(SurfaceOrigin("mcp:noslash") == nil)
        #expect(SurfaceOrigin("mcp:a/b/c") == SurfaceOrigin(server: "a", tool: "b/c"))
    }

    @Test func aHeldPressIsDeliveredOnlyByItsOwnRecord() {
        func press(_ ordinal: Int, component: String = "go", context: JSONValue = ["note": "a"], steered: Bool = false, answered: Bool = false) -> Item {
            Item(key: "\(ordinal)", ordinal: ordinal, body: .surfaceAction(SurfaceActionItem(
                surfaceId: "form", revision: 1, sourceComponentId: component, actionName: "deploy", label: "Go", userMessage: nil,
                entered: [], leftAsFilled: 0, answeredWait: answered, steered: steered, context: context
            )))
        }
        let first = QueuedPress(surfaceId: "form", componentId: "go", context: ["note": "a"], from: 10)
        let second = QueuedPress(surfaceId: "form", componentId: "go", context: ["note": "b"], from: 10)
        // Still running, nothing yet: waiting.
        #expect(QueuedPress.settle([first], items: [], running: true).waiting == [first])
        // A steered press, or one before it, is not its record.
        let unrelated = [press(5), press(12, steered: true), press(13, answered: true), press(14, component: "other")]
        #expect(QueuedPress.settle([first], items: unrelated, running: false).undelivered == [first])
        // Two held presses, matched by what they carry, whatever the order of their records.
        let both = QueuedPress.settle([first, second], items: [press(20, context: ["note": "b"]), press(30)], running: false)
        #expect(both.delivered == [first, second] && both.undelivered.isEmpty)
        // One record answers one press only.
        let once = QueuedPress.settle([first, first], items: [press(20)], running: false)
        #expect(once.delivered.count == 1 && once.undelivered.count == 1)
    }

    @Test func refusalsAreSaidInWords() {
        #expect(SurfacePressWords.notice(SurfaceMessageResult(accepted: false, code: "STALE_SURFACE")).notice
            == "This changed since you saw it. Look it over and press again.")
        #expect(SurfacePressWords.notice(SurfaceMessageResult(accepted: true, delivery: "steered")).failed == false)
        let notStarted = SurfacePressWords.notice(SurfaceMessageResult(accepted: false, code: "NOT_STARTED", error: "No usable model."))
        #expect(notStarted.failed && notStarted.notice?.contains("could not start a turn") == true)
        #expect(SurfacePressWords.notice(SurfaceMessageResult(accepted: false, code: "INVALID_ACTION", error: "No such button.")).notice
            == "The server did not take this press: No such button.")
        #expect(SurfaceLinks.isAllowed(URL(string: "https://example.com/x")!))
        #expect(SurfaceLinks.isAllowed(URL(string: "mailto:a@example.com")!))
        #expect(!SurfaceLinks.isAllowed(URL(string: "javascript:alert(1)")!))
        #expect(!SurfaceLinks.isAllowed(URL(string: "file:///etc/passwd")!))
    }

    @Test func pendingSurfaceIdsDecodeAndOlderServersSendNone() throws {
        let newer = try Wire.decode(SessionState.self, from: Data(#"{"id":"s1","pendingSurfaceIds":["form"]}"#.utf8))
        #expect(newer.pendingSurfaceIds == ["form"])
        let older = try Wire.decode(SessionState.self, from: Data(#"{"id":"s1"}"#.utf8))
        #expect(older.pendingSurfaceIds == nil)
        let result = try Wire.decode(SurfaceMessageResult.self, from: Data(#"{"accepted":false,"code":"BUSY","error":"between turns"}"#.utf8))
        #expect(result.code == "BUSY" && !result.accepted)
    }
}

// MARK: - through the session screen's model

/// Scrollback holding a surface, served as the session's whole history.
private func scrollback(_ events: [AgentEventEnvelope]) -> String {
    "[" + events.map { event in
        let inner = event.payloadJson.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return #"{"ordinal":\#(event.ordinal),"kind":"\#(event.kind)","payloadJson":"\#(inner)"}"#
    }.joined(separator: ",") + "]"
}

@MainActor
@Suite struct SurfaceSessionTests {
    func server(_ events: [AgentEventEnvelope], answer: (Int, String)) -> SessionServer {
        let server = SessionServer()
        server.total = (events.last?.ordinal ?? -1) + 1
        server.answers = [("/scrollback", 200, scrollback(events)), ("/surfaces/messages", answer.0, answer.1)]
        return server
    }

    func pressGo(_ model: SessionModel) async throws {
        let item = try #require(model.store?.items.compactMap(\.surface).first)
        let go = try #require(item.tree?.ordered.first { $0.componentId == "go" })
        await model.press("form", node: go.id)
    }

    @Test func aPressIsSentAndItsDeliveryShown() async throws {
        let server = server([text(0, "hi"), messages(1, revision: 1, [create])], answer: (200, #"{"accepted":true,"delivery":"started"}"#))
        let model = try await server.model()
        let item = try #require(model.store?.items.compactMap(\.surface).first)
        let note = try #require(item.tree?.ordered.first { $0.componentId == "note" })
        model.surfaceInput("form", node: note.id, "after 5pm")
        try await pressGo(model)

        let body = server.body("/surfaces/messages")
        #expect(body["revision"] == 1)
        #expect(JSONValue.parse(body["dataModelJson"].stringValue) == ["note": "after 5pm"])
        #expect(JSONValue.parse(body["messageJson"].stringValue)?["action"]["context"] == ["note": "after 5pm"])
        let after = try #require(model.store?.items.compactMap(\.surface).first)
        #expect(after.press == SurfacePress(notice: "Sent. The agent is on it."))
        server.finish(model)
    }

    @Test func aRefusedPressSaysWhyAndRecordsNothing() async throws {
        let server = server([messages(0, revision: 1, [create])], answer: (200, #"{"accepted":false,"code":"STALE_SURFACE","error":"changed"}"#))
        let model = try await server.model()
        try await pressGo(model)
        let after = try #require(model.store?.items.compactMap(\.surface).first)
        #expect(after.press.failed)
        #expect(after.press.notice == "This changed since you saw it. Look it over and press again.")
        #expect(server.felt.names.last == "error")
        server.finish(model)
    }

    @Test func rendererErrorsAreSentQuietly() async throws {
        let broken: JSONValue = ["version": "1.0", "createSurface": [
            "surfaceId": "form", "catalogId": .string(basic),
            "components": [["id": "root", "component": "Text", "text": ["@call": "noSuchFunction"]]],
        ]]
        let server = server([messages(0, revision: 1, [broken])], answer: (200, #"{"accepted":true,"delivery":"recorded"}"#))
        let model = try await server.model()
        #expect(await settled { server.calls("/surfaces/messages").count == 1 })
        let sent = server.body("/surfaces/messages")
        #expect(JSONValue.parse(sent["messageJson"].stringValue)?["error"]["code"] == "EXPRESSION_ERROR")
        #expect(sent["revision"] == .null || !sent.has("revision"))
        // Nothing is said on the surface about it.
        #expect(model.store?.items.compactMap(\.surface).first?.press == SurfacePress())
        server.finish(model)
    }

    @Test func anOldServerWithoutTheRouteSaysSo() async throws {
        let server = server([messages(0, revision: 1, [create])], answer: (404, ""))
        let model = try await server.model()
        try await pressGo(model)
        #expect(model.store?.items.compactMap(\.surface).first?.press == SurfacePressWords.unsupported)
        server.finish(model)
    }

    @Test func aWindowAfterTheSurfaceIsFetchedOnceAndAnOldServerShowsNothing() async throws {
        let server = server([text(0, "hi"), messages(1, revision: 2, [setNote("x")])], answer: (404, ""))
        server.answers.insert(("/surfaces/form", 404, ""), at: 0)
        let model = try await server.model()
        #expect(await settled { model.store?.items.compactMap(\.surface).first?.status == .unavailable })
        #expect(server.calls("/surfaces/form?before=0").count == 1)
        server.finish(model)
    }

    @Test func aWindowAfterTheSurfaceDrawsTheFetchedBase() async throws {
        let server = server([text(0, "hi"), messages(1, revision: 2, [setNote("from the window")])], answer: (404, ""))
        let snapshot = SurfaceSnapshot(surfaceId: "form", exists: true, revision: 1, messagesJson: JSONValue.array([create]).serialized())
        let encoded = String(decoding: try Wire.encode(snapshot), as: UTF8.self)
        server.answers.insert(("/surfaces/form", 200, encoded), at: 0)
        let model = try await server.model()
        #expect(await settled { model.store?.items.compactMap(\.surface).first?.status == .ready })
        let tree = try #require(model.store?.items.compactMap(\.surface).first?.tree)
        #expect(A2UIPlainText.describe(tree) == "Release note: from the window\n[Deploy to staging]")
        server.finish(model)
    }
}
