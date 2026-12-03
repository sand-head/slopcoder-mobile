import Foundation
import Testing
@testable import SlopcoderCore

// Content (phase 7, docs/content.md in the slopcoder repo): the port of
// `ContentRefs` and `ContentMentions` case for case on mentions.json, the wire
// against the other fixtures, the seam's old-server answers, the composer's
// `@` menu (debounce, stale answers, picks and expansion), the words, the stub.

private func contentFixture(_ name: String) throws -> JSONValue {
    try #require(JSONValue.parse(String(decoding: fixture("content/\(name).json"), as: UTF8.self)))
}

private func stubSeam(_ server: StubServer) -> Seam {
    Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server)
}

private let sessionId = "s1"

// MARK: - mentions.json

@Suite struct ContentMentionTests {
    @Test func labelsAsTheServerDoes() throws {
        let cases = try contentFixture("mentions")
        let inputs = cases["labelInputs"].arrayValue.compactMap(\.string)
        let outputs = cases["labelOutputs"].arrayValue.compactMap(\.string)
        #expect(inputs.count == 15 && inputs.count == outputs.count)
        for (input, output) in zip(inputs, outputs) {
            #expect(ContentMentions.label(input) == output, "\(input.debugDescription)")
        }
        #expect(ContentMentions.label(nil) == "item")
    }

    @Test func dropsTheSameInvisibleCharactersAsTheServer() throws {
        let cases = try contentFixture("mentions")
        let table = cases["invisibleFormat"].arrayValue.compactMap(\.string).map { range -> ClosedRange<UInt32> in
            let ends = range.split(separator: "-").map { UInt32($0, radix: 16) ?? 0 }
            return ends[0]...ends[1]
        }
        #expect(table.count == 21)
        #expect(table == ContentMentions.invisibleFormat)
        let inputs = cases["invisibleInputs"].arrayValue.compactMap(\.string)
        let outputs = cases["invisibleOutputs"].arrayValue.compactMap(\.string)
        #expect(inputs.count == 3 && inputs.count == outputs.count)
        for (input, output) in zip(inputs, outputs) {
            #expect(ContentMentions.withoutInvisible(input) == output, "\(input.debugDescription)")
        }
        // ZWJ stays, so an emoji family survives everywhere text is shown.
        #expect(ContentWords.plain("👨\u{200D}👩\u{200D}👧") == "👨\u{200D}👩\u{200D}👧")
        #expect(ContentMentions.withoutInvisible(nil) == "")
    }

    @Test func parsesEveryValidRefAndSpellsItBack() throws {
        let refs = try contentFixture("mentions")["validRefs"].arrayValue.compactMap(\.string)
        #expect(refs.count == 6)
        for ref in refs {
            let parsed = try #require(ContentRefs.parse(ref), "\(ref)")
            #expect(parsed.text == ref)
        }
        let message = try #require(ContentRefs.parse(refs[2]))
        #expect(message.kind == .message && message.id == "1287000000000000101/1287000000000009001")
        let document = try #require(ContentRefs.parse(refs[5]))
        #expect(document.id == "café/ü")
        #expect(ContentRefs.parse(refs[0])?.kind == .connector && ContentRefs.parse(refs[0])?.id == nil)
    }

    @Test func refusesEveryRejectedRef() throws {
        let refs = try contentFixture("mentions")["rejectedRefs"].arrayValue.compactMap(\.string)
        #expect(refs.count == 13)
        for ref in refs { #expect(ContentRefs.parse(ref) == nil, "\(ref.prefix(90))") }
        #expect(ContentRefs.parse(nil) == nil)
    }

    @Test func findsTheTokensTheServerFinds() throws {
        let cases = try contentFixture("mentions")
        let text = try #require(cases["text"].string)
        let expected = cases["parsed"].arrayValue.compactMap { $0.decoded(ContentMention.self) }
        #expect(expected.count == 4)
        #expect(ContentMentions.parse(text) == expected)
        // Offsets are UTF-16: the ☕ before the last one is one unit, the label's é one.
        let units = Array(text.utf16)
        for mention in expected {
            let token = String(decoding: units[mention.start..<(mention.start + mention.length)], as: UTF16.self)
            #expect(token == "@[\(mention.label)](\(mention.ref))")
        }
    }

    @Test func formatsTheInsertsTheServerSends() throws {
        let suggest = try contentFixture("suggest")
        for answer in ["suggestions", "connectorsOnly", "partial"] {
            for item in suggest[answer]["items"].arrayValue.compactMap({ $0.decoded(ContentSuggestion.self) }) {
                #expect(ContentMentions.format(item.title, item.ref) + " " == item.insert)
            }
        }
    }

    @Test func edgesOfTheTokenPattern() {
        let ref = "connector:019ad100-0000-7000-8000-000000000008"
        // An astral letter before the @ is two surrogates, neither a letter to C#.
        #expect(ContentMentions.parse("𝐀@[x](\(ref))").count == 1)
        #expect(ContentMentions.parse("é@[x](\(ref))").isEmpty)
        #expect(ContentMentions.parse("@@[x](\(ref))").map(\.start) == [1])
        #expect(ContentMentions.parse("@[\(String(repeating: "a", count: 81))](\(ref))").count == 1)
        #expect(ContentMentions.parse("@[\(String(repeating: "a", count: 82))](\(ref))").isEmpty)
        #expect(ContentMentions.parse("@[x](\(ref) )").isEmpty)
        #expect(ContentMentions.parse("@[x](\(ref))@[y](\(ref))").map(\.label) == ["x", "y"])
        #expect(ContentRefs.escapeData("a b/ü~") == "a%20b%2F%C3%BC~")
        #expect(ContentRefs.parse("content:019ad100-0000-7000-8000-000000000008/resource/%FF") == nil)
    }
}

// MARK: - the wire

@Suite struct ContentWireTests {
    @Test func decodesSuggestions() throws {
        let suggest = try contentFixture("suggest")
        #expect(suggest["query"].string == "gen")
        let answer = try #require(suggest["suggestions"].decoded(ContentSuggestions.self))
        #expect(answer.items.map(\.kind) == [.channel, .resource, .issue, .document])
        #expect(answer.complete && answer.notes.isEmpty)
        let connectors = try #require(suggest["connectorsOnly"].decoded(ContentSuggestions.self))
        #expect(connectors.items.filter(\.turnsOn).map(\.connectorName) == ["Local files"])
        let partial = try #require(suggest["partial"].decoded(ContentSuggestions.self))
        #expect(!partial.complete)
        #expect(partial.notes.map(\.severity) == [.warning, .info])
        #expect(partial.notes[0].message == "Team chat isn't connected right now.")
    }

    @Test func keepsUnknownWordsAndSkipsUnreadableRows() throws {
        let json = #"{"items":[{"ref":"connector:019ad100-0000-7000-8000-000000000008","kind":"wiki","title":"W","insert":"x"},7],"notes":[{"severity":"loud","message":"m"}],"complete":true}"#
        let answer = try #require(JSONValue.parse(json)?.decoded(ContentSuggestions.self))
        #expect(answer.items.count == 1 && !answer.items[0].kind.isKnown && answer.items[0].kind.rawValue == "wiki")
        #expect(answer.notes[0].severity.shown == .warning)
        #expect(ContentWords.kindIcon(answer.items[0].kind) == "file")
        #expect(ContentWords.kindWord(answer.items[0].kind) == "Item")
    }

    @Test func decodesResolveViewsAndEncodesTheRequest() throws {
        let resolve = try contentFixture("resolve")
        let request = try #require(resolve["request"].decoded(ResolveContentRequest.self))
        #expect(JSONValue.parse(String(decoding: try Wire.encode(request), as: UTF8.self)) == resolve["request"])
        let channel = try #require(resolve["channel"].decoded(ContentItemView.self))
        #expect(channel.reachable && channel.title == "#general" && channel.webUrl?.hasPrefix("https://fluxer.app/") == true)
        let off = try #require(resolve["offInSession"].decoded(ContentItemView.self))
        #expect(!off.reachable && off.title == nil && off.problem == "Team chat is off in this session.")
    }

    @Test func theSessionFixtureStillReads() throws {
        let session = try contentFixture("session")
        let connectors = try #require(session["session"].decoded(SessionConnectors.self))
        #expect(connectors.connectors.map(\.definitionKey) == ["fluxer", "telegram"])
        #expect(connectors.connectors[0].toolsOff == [ContentToolNames.sendMessage])
        let teamChat = try #require(session["teamChat"].decoded(ConnectorSummary.self))
        #expect(teamChat.capabilities.contains { $0.key == .content && $0.available })
        // Chat connectors now lend tools: the session sheet gives them a switch
        // (no git sentence under it), and the routine editor offers a grant on them.
        let telegram = try #require(session["telegram"].decoded(ConnectorSummary.self))
        #expect(teamChat.sessionSwitch.offersSwitch && telegram.sessionSwitch.offersSwitch)
        #expect(connectors.connectors.allSatisfy { $0.sessionSwitch.offersSwitch })
        let grant = try #require(session["agentGrant"].decoded(RoutineConnectorGrant.self))
        #expect(grant.tools == [ContentToolNames.sendMessage: .never] && grant.grantedBy == .agent && grant.needsReview)
    }

    /// The tools a chat connector lends are the server's list (`ContentToolNames.ChatTools`
    /// in the contract), which the fixture carries: a tool added there fails here until
    /// `ConnectorWords.chatSessionTools` names it too.
    @Test func theChatToolListIsTheServers() throws {
        guard case .object(let lists) = try contentFixture("session")["chatTools"] else {
            Issue.record("session.json has no chatTools")
            return
        }
        #expect(lists.count == 2)
        for (key, tools) in lists.entries {
            #expect(ConnectorWords.chatSessionTools(key) == (tools.array ?? []).compactMap(\.string), "\(key)")
            #expect(ConnectorWords.isChat(key))
        }
    }
}

// MARK: - chat connectors in the session sheet and routine grants

@MainActor
@Suite struct ChatConnectorTests {
    private let fluxerOff = "Off: the agent can't read or post through it in this session. Mentioning it in a message turns it on."
    private let telegramOff = "Off: the agent can't post through it in this session. Mentioning it in a message turns it on."

    @Test func theSessionSheetSaysWhatEachChatSwitchMeans() throws {
        let session = try #require(try contentFixture("session")["session"].decoded(SessionConnectors.self))
        var teamChat = session.connectors[0]
        var telegram = session.connectors[1]
        // Fluxer: four tools behind the expander, in the server's order, one of them off here.
        #expect(ConnectorWords.chatSessionTools(teamChat.definitionKey) == ["list_content", "search_content", "read_content", "send_message"])
        #expect(teamChat.on && ConnectorWords.sessionSwitchDetail(teamChat) == nil)
        #expect(ConnectorWords.toolsButton(teamChat) == "tools · 1 off")
        teamChat.on = false
        #expect(ConnectorWords.sessionSwitchDetail(teamChat) == fluxerOff)
        // Telegram: one tool, no expander; off says so, and so does its tool off.
        #expect(ConnectorWords.chatSessionTools(telegram.definitionKey) == ["send_message"])
        #expect(!telegram.on && ConnectorWords.sessionSwitchDetail(telegram) == telegramOff)
        telegram.on = true
        #expect(ConnectorWords.sessionSwitchDetail(telegram) == nil)
        telegram.toolsOff = ["send_message"]
        #expect(ConnectorWords.sessionSwitchDetail(telegram) == "send_message is off in this session.")
        #expect(ConnectorWords.legacyNote == "This session started before connectors could be chosen per session, so every one is on except chat connectors, which stay off until you turn them on or mention one. Turning one off keeps the rest on.")
        #expect(ConnectorWords.chatSessionTools("mcp").isEmpty && ConnectorWords.chatSessionTools("ntfy").isEmpty)
    }

    @Test func aChatGrantDecidesSendMessageOnly() async throws {
        let session = try contentFixture("session")
        let list = "[" + [session["teamChat"], session["telegram"]].map { String(decoding: try! Wire.encode($0), as: UTF8.self) }.joined(separator: ",") + "]"
        let transport = RoutedTransport { request in
            request.method == "GET" && request.url.hasSuffix("/api/seam/connectors") ? (200, list) : (404, "")
        }
        let seam = Seam(baseUrl: "https://x", apiKey: "k", transport: transport)
        let model = RoutineEditorModel(routineId: nil, seam: { seam }, router: Router())
        _ = await model.load()
        let teamChatId = try #require(session["teamChat"]["id"].string)
        let telegramId = try #require(session["telegram"]["id"].string)
        #expect(Set(model.ungranted.map(\.id)) == [teamChatId, telegramId])
        await model.addGrant(teamChatId)
        // No detail is read for it: the grant's one decision is named here.
        #expect(!transport.urls.contains { $0.contains("/connectors/\(teamChatId)") })
        #expect(model.isChatGrant(teamChatId))
        #expect(model.grantToolList(teamChatId).map(\.name) == ["send_message"])
        #expect(model.undecided(teamChatId) == ["send_message"])
        await model.decide(teamChatId, tool: "send_message", .allow)
        #expect(model.undecided(teamChatId).isEmpty)
        #expect(ConnectorWords.chatGrantNote("fluxer") == "With this grant its runs can read the channels the bot can read; sending is decided below.")
        #expect(ConnectorWords.chatGrantNote("telegram") == "Telegram keeps no history to read; this grant decides only whether its runs may send.")
        #expect(ConnectorWords.chatGrantNote("mcp") == nil)
    }

    @Test func theAgentsNeverIsReadable() throws {
        var grant = try #require(try contentFixture("session")["agentGrant"].decoded(RoutineConnectorGrant.self))
        #expect(ConnectorWords.grantToolNote(grant, tool: "send_message") == "the agent can't allow itself to send; choose Allowed to let its runs post")
        grant.tools["send_message"] = .allow
        #expect(ConnectorWords.grantToolNote(grant, tool: "send_message") == nil)
        grant.tools["send_message"] = .never
        grant.grantedBy = .person
        #expect(ConnectorWords.grantToolNote(grant, tool: "send_message") == nil)
    }
}

// MARK: - the seam

@Suite struct ContentSeamTests {
    @Test func asksWithTheQueryEncoded() async throws {
        let transport = FakeTransport(.json(200, #"{"items":[],"notes":[],"complete":true}"#))
        let seam = Seam(baseUrl: "https://x", apiKey: "k", transport: transport)
        let answer = try await seam.contentSuggestions("a b", query: "#gen & co")
        #expect(answer == ContentSuggestions())
        #expect(transport.lastURL == "https://x/api/seam/sessions/a%20b/content/suggest?q=%23gen%20%26%20co&limit=20")
        #expect(transport.method() == "GET")
    }

    @Test func anOldServerHasNoRowsAndNoError() async throws {
        let seam = Seam(baseUrl: "https://x", apiKey: "k", transport: FakeTransport(.json(404)))
        #expect(try await seam.contentSuggestions(sessionId, query: "") == nil)
        #expect(try await seam.resolveContent(sessionId, ref: "connector:019ad100-0000-7000-8000-000000000008") == .gone)
    }

    @Test func resolveSaysTheServersSentenceOrItsOwn() async throws {
        let transport = FakeTransport(.json(400, #"{"error":"Not a ref.‮\n"}"#), .json(400, ""), .json(200, "{}"))
        let seam = Seam(baseUrl: "https://x", apiKey: "k", transport: transport)
        #expect(try await seam.resolveContent(sessionId, ref: "x") == .refused("Not a ref."))
        #expect(transport.body(0) == ["ref": "x"])
        #expect(transport.method(0) == "POST" && transport.url(0) == "https://x/api/seam/sessions/s1/content/resolve")
        #expect(try await seam.resolveContent(sessionId, ref: "x") == .refused(Seam.contentRefused))
        guard case .item(let view) = try await seam.resolveContent(sessionId, ref: "x") else { Issue.record("no item"); return }
        #expect(!view.reachable)
    }
}

// MARK: - the composer

private let gen = ##"{"items":[{"ref":"content:019ad100-0000-7000-8000-000000000011/channel/1287000000000000101","kind":"channel","connectorId":"019ad100-0000-7000-8000-000000000011","connectorName":"Team chat","definitionKey":"fluxer","title":"#general","subtitle":"Sand Town","insert":"@[#general](content:019ad100-0000-7000-8000-000000000011/channel/1287000000000000101) ","turnsOn":false}],"notes":[],"complete":true}"##

private func answering(_ title: String) -> String {
    gen.replacingOccurrences(of: "#general", with: title)
}

@MainActor
@Suite struct ContentComposerTests {
    private func composer(_ transport: HTTPTransport, sleeps: Recorder<Int>? = nil) -> ContentComposer {
        let seam = Seam(baseUrl: "https://x", apiKey: "k", transport: transport)
        return ContentComposer(sessionId: sessionId, seam: { seam }, sleep: { ms in
            sleeps?.add(ms)
            try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
        })
    }

    @Test func waitsForTheLastKeystroke() async throws {
        let transport = RoutedTransport { _ in (200, gen) }
        let sleeps = Recorder<Int>()
        let model = composer(transport, sleeps: sleeps)
        model.draftChanged("look at @")
        model.draftChanged("look at @g")
        model.draftChanged("look at @ge")
        model.draftChanged("look at @gen")
        #expect(await settled { !model.rows.isEmpty })
        #expect(transport.urls.count == 1)
        #expect(transport.urls[0].hasSuffix("suggest?q=gen&limit=20"))
        #expect(sleeps.values.allSatisfy { $0 == 150 })
        #expect(model.isOpen && model.query == "gen")
    }

    @Test func dropsAnAnswerForAnOlderQuery() async throws {
        // "@a" answers slowly, "@ab" at once: the slow answer must not win.
        let transport = RoutedTransport(delay: { $0.url.contains("q=a&") ? .milliseconds(400) : .zero }) { request in
            (200, request.url.contains("q=a&") ? answering("Old") : answering("New"))
        }
        let model = composer(transport)
        model.draftChanged("@a")
        #expect(await settled { transport.calls.count == 1 })
        model.draftChanged("@ab")
        #expect(await settled { model.rows.first?.title == "New" })
        try await Task.sleep(nanoseconds: 600_000_000)
        #expect(model.rows.map(\.title) == ["New"])
    }

    @Test func closesWhenTheTokenEnds() async throws {
        let model = composer(RoutedTransport { _ in (200, gen) })
        model.draftChanged("@gen")
        #expect(await settled { model.isOpen })
        model.draftChanged("@gen ")
        #expect(!model.isOpen && model.query == nil && model.rows.isEmpty)
    }

    @Test func anOldServerMeansNoRowsAndNoMoreAsking() async throws {
        let transport = RoutedTransport { _ in (404, "") }
        let model = composer(transport)
        model.draftChanged("@g")
        #expect(await settled { !model.supported })
        #expect(model.rows.isEmpty && model.problem == nil && !model.isOpen)
        model.draftChanged("@ge")
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(transport.calls.count == 1)
    }

    @Test func anIncompleteAnswerAsksOnceMore() async throws {
        let partial = gen.replacingOccurrences(of: #""notes":[],"complete":true"#, with: #""notes":[{"connectorId":"c","connectorName":"Team chat","severity":"warning","message":"Team chat isn't connected right now."}],"complete":false"#)
        let transport = RoutedTransport { _ in (200, partial) }
        let sleeps = Recorder<Int>()
        let model = composer(transport, sleeps: sleeps)
        model.draftChanged("@gen")
        #expect(await settled { transport.calls.count == 2 })
        try await Task.sleep(nanoseconds: 900_000_000)
        #expect(transport.calls.count == 2)
        #expect(sleeps.values == [150, 600])
        #expect(model.notes.map(ContentWords.note) == ["Team chat isn't connected right now."])
    }

    @Test func aServerRefusalIsSaidAndAnythingElseIsQuiet() async throws {
        let transport = RoutedTransport { _ in (429, #"{"error":"Slow down."}"#) }
        let model = composer(transport)
        model.draftChanged("@g")
        #expect(await settled { model.problem == "Slow down." })
        transport.route { _ in (500, "") }
        model.draftChanged("@ge")
        #expect(await settled { transport.calls.count == 2 })
        #expect(await settled { model.problem == nil })
        #expect(model.supported)
    }

    @Test func picksShowTheLabelAndSendTheToken() throws {
        let model = composer(RoutedTransport { _ in (200, gen) })
        let row = try #require(JSONValue.parse(gen)?.decoded(ContentSuggestions.self)?.items.first)
        let draft = model.pick(row, in: "compare @gen")
        #expect(draft == "compare @#general ")
        let typed = draft + "with @#generalist and mail@#general, and @#general."
        #expect(model.expand(typed) == "compare \(row.insert)with @#generalist and mail@#general, and @[#general](\(row.ref)).")
        // A label the person edited goes as typed.
        #expect(model.expand("compare @#genral") == "compare @#genral")
        model.sent()
        #expect(model.picks.isEmpty)
        #expect(model.expand(typed) == typed)
    }

    @Test func aSecondLabelForAnotherRefTakesTheConnectorsName() throws {
        let model = composer(RoutedTransport { _ in (200, gen) })
        let first = try #require(JSONValue.parse(gen)?.decoded(ContentSuggestions.self)?.items.first)
        var other = first
        other.ref = "content:019ad100-0000-7000-8000-000000000012/channel/9"
        other.connectorName = "Other chat"
        var draft = model.pick(first, in: "@ge")
        draft = model.pick(other, in: draft + "and @ge")
        #expect(draft == "@#general and @#general · Other chat ")
        #expect(model.picks.map(\.label) == ["#general", "#general · Other chat"])
        #expect(model.expand(draft) == "@[#general](\(first.ref)) and @[#general · Other chat](\(other.ref)) ")
        // Picking the same row again reuses its label.
        #expect(model.pick(first, in: "@g") == "@#general ")
        #expect(model.picks.count == 2)
    }

    @Test func aHostileTitleIsOneSafeLabel() throws {
        let model = composer(RoutedTransport { _ in (200, gen) })
        var row = try #require(JSONValue.parse(gen)?.decoded(ContentSuggestions.self)?.items.first)
        row.title = "evil\u{202E}txt\n](javascript:x) [b]"
        let draft = model.pick(row, in: "@e")
        #expect(draft == "@eviltxt javascript:x b ")
        #expect(ContentMentions.parse(model.expand(draft)).map(\.ref) == [row.ref])
        // A row whose ref isn't one is never inserted.
        row.ref = "javascript:alert(1)"
        #expect(model.pick(row, in: "@e") == "@e")
        #expect(ContentComposer.shown([row]).isEmpty)
    }
}

@MainActor
@Suite struct ContentSendTests {
    @Test func theSentPromptCarriesTheTokens() async throws {
        let server = SessionServer()
        let model = try await server.model()
        let row = try #require(JSONValue.parse(gen)?.decoded(ContentSuggestions.self)?.items.first)
        model.draft = model.content.pick(row, in: "read @gen")
        model.draft += "please"
        await model.send()
        #expect(server.body("/start")["prompt"].string == "read \(row.insert)please")
        #expect(model.content.picks.isEmpty)
        server.finish(model)
    }
}

// MARK: - words

@Suite struct ContentWordsTests {
    @Test func theQueryIsTheTokenAtTheEnd() {
        #expect(ContentWords.atQuery("@") == "")
        #expect(ContentWords.atQuery("hi @gen") == "gen")
        #expect(ContentWords.atQuery("hi\n@gen") == "gen")
        #expect(ContentWords.atQuery("mail@gen") == nil)
        #expect(ContentWords.atQuery("@gen ") == nil)
        #expect(ContentWords.atQuery("hi") == nil)
        #expect(ContentWords.atQuery("") == nil)
        #expect(ContentWords.atQuery("@[x](connector:1)") == nil)
    }

    @Test func connectorTextIsOnePlainLine() {
        #expect(ContentWords.plain("  a\n\tb\u{202E}c\u{200B}d\u{0007} ") == "a bcd")
        #expect(ContentWords.plain(String(repeating: "x", count: 200), cap: 10) == "xxxxxxxxx…")
        #expect(ContentWords.plain(nil) == "")
        // Every bidi control the web drops (all general category Cf), in rows, chips, labels and the sheet.
        let bidi: [UInt32] = [0x200E, 0x200F, 0x061C] + Array(0x202A...0x202E) + Array(0x2066...0x2069)
        for value in bidi {
            let scalar = Unicode.Scalar(value)!
            #expect(ContentWords.plain("a\(Character(scalar))b") == "ab", "U+\(String(value, radix: 16))")
        }
        #expect(ContentWords.label("gen \u{202E}txt.exe\u{202C} bidi") == "gen txt.exe bidi")
        let mention = ContentMention(start: 0, length: 0, label: "gen \u{202E}txt.exe\u{202C} bidi", ref: "connector:x")
        #expect(ContentWords.chip(mention) == "@gen txt.exe bidi")
    }

    @Test func rowsSayWhereAndWhetherTheyTurnOn() throws {
        let suggest = try contentFixture("suggest")
        let connectors = try #require(suggest["connectorsOnly"].decoded(ContentSuggestions.self)).items
        let local = try #require(connectors.last)
        #expect(ContentWords.row(local) == ContentRowWords(title: "Local files", detail: "", turnsOn: "turns on for this session"))
        // A steer turns nothing on, so a running session's row doesn't promise it.
        #expect(ContentWords.row(local, running: true).turnsOn == "off in this session; turns on with your next message after this turn")
        let channel = try #require(suggest["suggestions"].decoded(ContentSuggestions.self)?.items.first)
        #expect(ContentWords.row(channel) == ContentRowWords(title: "#general", detail: "Team chat · Sand Town", turnsOn: nil))
    }

    @Test func onlyAnHttpsLinkIsOffered() {
        #expect(ContentWords.webLink("https://Fluxer.app/channels/1")?.host == "fluxer.app")
        #expect(ContentWords.webLink("http://fluxer.app/") == nil)
        #expect(ContentWords.webLink("javascript:alert(1)") == nil)
        #expect(ContentWords.webLink("https://user:pw@fluxer.app/") == nil)
        #expect(ContentWords.webLink("/relative") == nil)
        #expect(ContentWords.webLink(nil) == nil)
    }

    @Test func aMessageIsCutIntoTextAndChips() throws {
        let text = try #require(try contentFixture("mentions")["text"].string)
        let pieces = ContentWords.pieces(text)
        #expect(pieces.filter { if case .mention = $0 { return true } else { return false } }.count == 4)
        #expect(ContentWords.shown(text).hasPrefix("Compare @#general with @General guidelines, ask @Docs (@Café ☕ notes). Not these: mail@[x]"))
        #expect(ContentWords.pieces("plain") == [.text("plain")])
    }

    @Test func theSheetSaysWhatTheServerSaid() throws {
        let resolve = try contentFixture("resolve")
        let channel = try #require(resolve["channel"].decoded(ContentItemView.self))
        let shown = ContentWords.detail(channel, label: "#general")
        #expect(shown.title == "#general" && shown.kind == "Channel · Team chat" && shown.subtitle == "Sand Town")
        #expect(shown.webHost == "fluxer.app" && shown.problem == nil)
        let unreadable = try #require(resolve["notReadable"].decoded(ContentItemView.self))
        let refused = ContentWords.detail(unreadable, label: "#releases")
        #expect(refused.title == "@#releases" && refused.webUrl == nil)
        #expect(refused.problem == "The Team chat bot can't read that channel (it needs View Channel and Read Message History there).")
    }
}

// MARK: - the stub

@Suite struct StubContentTests {
    @Test func theStubEmbedsTheFixturesUnchanged() throws {
        let names = ["mentions", "resolve", "session", "suggest"]
        #expect(Set(StubContentFixtures.files.keys) == Set(names))
        for name in names {
            #expect(Data((StubContentFixtures.files[name] ?? "").utf8) == (try fixture("content/\(name).json")), "\(name).json: run scripts/embed-connector-fixtures.py")
        }
    }

    @Test func suggestsAndResolvesFromTheFixtures() async throws {
        let seam = stubSeam(StubServer())
        let suggest = try contentFixture("suggest")
        let empty = try #require(try await seam.contentSuggestions(StubWorld.idleId, query: ""))
        #expect(empty == suggest["connectorsOnly"].decoded(ContentSuggestions.self))
        let gen = try #require(try await seam.contentSuggestions(StubWorld.idleId, query: "gen"))
        #expect(gen == suggest["suggestions"].decoded(ContentSuggestions.self))
        let guide = try #require(try await seam.contentSuggestions(StubWorld.idleId, query: "GUI"))
        #expect(guide.items.map(\.title) == ["General guidelines"] && guide.complete)
        let chat = try #require(try await seam.contentSuggestions(StubWorld.idleId, query: "chat"))
        #expect(chat.items.map(\.title) == ["Team chat"])
        let release = try #require(try await seam.contentSuggestions(StubWorld.idleId, query: "rel"))
        #expect(release.items.map(\.title) == ["Release checklist"])
        #expect(!release.complete && release.notes.count == 2)

        let resolve = try contentFixture("resolve")
        for key in ["channel", "message", "offInSession", "notReadable"] {
            let view = try #require(resolve[key].decoded(ContentItemView.self))
            #expect(try await seam.resolveContent(StubWorld.idleId, ref: view.ref) == .item(view))
        }
        #expect(try await seam.resolveContent(StubWorld.idleId, ref: "nope") == .refused(StubContent.refusal))
    }

    @Test func anOldStubHasNoContent() async throws {
        let seam = stubSeam(StubServer(connectors: false))
        #expect(try await seam.contentSuggestions(StubWorld.idleId, query: "gen") == nil)
        #expect(try await seam.resolveContent(StubWorld.idleId, ref: "connector:019ad100-0000-7000-8000-000000000008") == .gone)
    }
}
