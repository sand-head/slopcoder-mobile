// Tangled as a third git service: the wire shapes (`GitServiceKind` 2,
// `GitCredentialKind` 2, `GET /git/tangled`, `POST /git/connections/tangled`),
// what a row says and offers, the app-password form, and the stub's port of
// the server's sign-in rules.

import Foundation
import Testing
@testable import SlopcoderCore

private let password = "abcd-efgh-ijkl-mnop"

@Suite struct TangledWireTests {
    @Test func knowsTheKindAndTheCredential() throws {
        #expect(GitServiceKind.tangled.rawValue == 2)
        #expect(GitServiceKind.tangled.name == "Tangled")
        #expect(GitCredentialKind.appPassword.rawValue == 2)
        let row = #"{"id":"t","kind":2,"displayName":"alice.bsky.social · tangled.org","baseUrl":"https://tangled.org","username":"alice.bsky.social","createdAt":"2026-12-01T10:00:00Z","lastValidatedAt":null,"trouble":null,"credential":2}"#
        let decoded = try Wire.decode(GitConnectionSummary.self, from: Data(row.utf8))
        #expect(decoded.kind == .tangled)
        #expect(decoded.credential == .appPassword)
        #expect(decoded.username == "alice.bsky.social")
    }

    @Test func readsTheSignInOptions() throws {
        let options = try Wire.decode(TangledSignInOptions.self, from: Data(#"{"oAuth":true,"instance":"https://tangled.org"}"#.utf8))
        #expect(options == TangledSignInOptions(oAuth: true, instance: "https://tangled.org"))
    }

    @Test func writesTheRequestTheServerBinds() throws {
        let body = JSONValue.parse(try Wire.encode(ConnectTangledRequest(handle: "alice.bsky.social", appPassword: "p")))
        #expect(body == ["handle": "alice.bsky.social", "appPassword": "p"])
    }

    @Test func neverDescribesThePassword() {
        let request = ConnectTangledRequest(handle: "alice.bsky.social", appPassword: password)
        var dumped = ""
        dump(request, to: &dumped)
        for text in ["\(request)", String(reflecting: request), dumped] {
            #expect(!text.contains(password), "\(text)")
            #expect(text.contains("alice.bsky.social"), "\(text)")
        }
    }
}

@Suite struct TangledSeamTests {
    func seam(_ transport: HTTPTransport) -> Seam { Seam(baseUrl: "https://s", apiKey: "slop_k", transport: transport) }

    @Test func asksHowTangledMayBeConnected() async throws {
        let transport = FakeTransport(.json(200, #"{"oAuth":false,"instance":"https://tangled.org"}"#))
        #expect(try await seam(transport).tangledSignIn() == TangledSignInOptions(oAuth: false, instance: "https://tangled.org"))
        #expect(transport.url(0) == "https://s/api/seam/git/tangled")
    }

    /// `null` is a server without Tangled; a 404 is one from before it.
    @Test func readsNoTangledAsNil() async throws {
        #expect(try await seam(FakeTransport(.json(200, "null"))).tangledSignIn() == nil)
        #expect(try await seam(FakeTransport(.json(200, ""))).tangledSignIn() == nil)
        #expect(try await seam(FakeTransport(.json(404))).tangledSignIn() == nil)
    }

    @Test func postsTheSignIn() async throws {
        let transport = FakeTransport(.json(200, #"{"id":"c-1","error":null}"#))
        let result = try await seam(transport).connectTangled(ConnectTangledRequest(handle: "alice.bsky.social", appPassword: password))
        #expect(result == ConnectGitTokenResult(id: "c-1"))
        #expect(transport.url(0) == "https://s/api/seam/git/connections/tangled")
        #expect(transport.method() == "POST")
        #expect(transport.headers()[clientHeader] == "1")
        #expect(transport.body() == ["handle": "alice.bsky.social", "appPassword": .string(password)])
    }

    @Test func passesARefusalThroughAndWordsAMissingRoute() async throws {
        let refused = try await seam(FakeTransport(.json(200, #"{"id":null,"error":"The PDS refused that handle and app password."}"#)))
            .connectTangled(ConnectTangledRequest(handle: "a", appPassword: password))
        #expect(refused == ConnectGitTokenResult(error: "The PDS refused that handle and app password."))
        let old = try await seam(FakeTransport(.json(404))).connectTangled(ConnectTangledRequest(handle: "a", appPassword: password))
        #expect(old == ConnectGitTokenResult(error: Seam.noTangled))
    }

    @Test func keepsThePasswordOutOfAFailure() async throws {
        do {
            _ = try await seam(FakeTransport(.json(500))).connectTangled(ConnectTangledRequest(handle: "a", appPassword: password))
            Issue.record("a 500 should throw")
        } catch {
            #expect(describe(error) == "POST api/seam/git/connections/tangled failed: 500")
        }
    }
}

@Suite struct TangledRowTests {
    let context = TimeContext.fixed("2026-12-02T12:00:00Z")

    @Test func saysTheHandleAndHowItSignsIn() {
        let row = GitConnectionSummary(kind: .tangled, baseUrl: "https://tangled.org", username: "alice.bsky.social", createdAt: "2026-11-27T09:00:00Z", credential: .appPassword)
        #expect(SettingsLogic.gitMeta(row, in: context) == "Tangled · tangled.org · app password · connected 2026-11-27")
        var oauth = row
        oauth.credential = .oAuth
        oauth.baseUrl = nil
        #expect(SettingsLogic.gitMeta(oauth, in: context) == "Tangled · tangled.org · sign-in · connected 2026-11-27")
        #expect(SettingsLogic.gitCredentialLabel(GitCredentialKind(rawValue: 9)) == nil)
    }

    /// Either kind of Tangled session is cured by signing in again — offered
    /// only where the server offers Tangled, as on the web.
    @Test func offersSigningInAgain() {
        let troubled = "Sign-in expired and couldn't be renewed — sign in again with an app password."
        let password = GitConnectionSummary(kind: .tangled, trouble: troubled, credential: .appPassword)
        let oauth = GitConnectionSummary(kind: .tangled, trouble: troubled, credential: .oAuth)
        #expect(SettingsLogic.gitRowFix(password, tangled: true) == .signInAgain)
        #expect(SettingsLogic.gitRowFix(oauth, tangled: true) == .signInAgain)
        #expect(SettingsLogic.gitRowFix(password, tangled: false) == .none)
        #expect(SettingsLogic.gitRowFix(oauth, tangled: false) == .none)
        #expect(SettingsLogic.gitRowFix(GitConnectionSummary(kind: .tangled, credential: .appPassword), tangled: true) == .none)
        // An app password on another kind is nothing this build knows how to cure.
        #expect(SettingsLogic.gitRowFix(GitConnectionSummary(kind: .gitHub, trouble: "?", credential: .appPassword), tangled: true) == .none)
    }

    @Test func recognisesTangledByItsHost() {
        #expect(kindFromUrl("https://tangled.org/@alice.bsky.social/core") == .tangled)
        #expect(kindFromUrl("https://Tangled.org/did:plc:aaa/core") == .tangled)
        #expect(kindFromUrl("https://knot.example.com/did:plc:aaa/core") == nil)
        #expect(kindFromUrl("https://github.com/o/r.git") == .gitHub)
        #expect(recentToChoice(RecentRepo(cloneUrl: "https://tangled.org/@alice.bsky.social/core")).kind == .tangled)
    }

    @Test func neverOffersTangledForAToken() async {
        let form = await GitTokenForm(seam: { nil })
        #expect(await form.services.map(\.kind) == [.gitHub, .forgejo])
        #expect(GitTokenForm.tokenKinds(StubWorld.gitKinds).map(\.kind) == [.gitHub, .forgejo, .gitLab, .azureDevOps, .git])
        await form.choose(.tangled)
        #expect(await form.kind == .gitHub)
    }
}

@MainActor
@Suite struct TangledFormTests {
    func form(
        _ transport: HTTPTransport, again: GitConnectionSummary? = nil, oAuth: Bool = false
    ) -> TangledSignInForm {
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        return TangledSignInForm(again: again, options: TangledSignInOptions(oAuth: oAuth, instance: "https://tangled.org"), seam: { seam })
    }

    @Test func startsBlank() {
        let form = form(FakeTransport())
        #expect(form.title == "Connect Tangled")
        #expect(form.confirm == "Sign in")
        #expect(!form.dirty)
        #expect(form.oAuthHint(server: "https://slop.example.com") == nil)
    }

    /// The server's first two checks, before anything is sent. There is no
    /// shape check: any password is the PDS's to judge.
    @Test func refusesWhatNeedsNoServer() async {
        let transport = FakeTransport()
        let form = form(transport)
        form.appPassword = password
        #expect(await form.submit() == nil)
        #expect(form.error == "Type your handle.")
        #expect(form.appPassword == password)
        form.handle = " @@alice.bsky.social "
        #expect(form.identifier == "alice.bsky.social")
        form.appPassword = "  \n"
        #expect(await form.submit() == nil)
        #expect(form.error == "Type an app password.")
        #expect(TangledSignInForm.passwordProblem(String(repeating: "a", count: 1025)) == "Type an app password.")
        #expect(TangledSignInForm.passwordProblem(String(repeating: "a", count: 1024)) == nil)
        #expect(transport.calls.isEmpty)
        // Not shaped like Bluesky's: sent all the same.
        for other in ["my account password", "abcd_efgh_ijkl_mnop", "x"] {
            form.appPassword = other
            #expect(form.problem == nil, "\(other)")
            #expect(form.request?.appPassword == other.trimmingCharacters(in: .whitespaces))
        }
    }

    /// The server's sentence once the PDS reports the account password.
    @Test func showsTheMainPasswordRefusal() async {
        let refusal = "That is not an app password. Create one in your account's settings and sign in with that; your account password is never accepted here."
        #expect(TangledSignInForm.notAnAppPassword == refusal)
        let transport = FakeTransport(.json(200, #"{"id":null,"error":"That is not an app password. Create one in your account's settings and sign in with that; your account password is never accepted here."}"#))
        let form = form(transport)
        form.handle = "alice.bsky.social"
        form.appPassword = "hunter2"
        #expect(await form.submit() == nil)
        #expect(form.error == refusal)
        #expect(form.appPassword == "")
        #expect(transport.calls.count == 1)
        #expect(SettingsLogic.tangledAppPasswordHint.hasSuffix("Your account password is refused."))
    }

    @Test func sendsTheTrimmedRequestAndForgetsThePasswordEitherWay() async {
        let transport = FakeTransport(.json(200, #"{"id":null,"error":"The PDS refused that handle and app password."}"#))
        let form = form(transport)
        form.handle = "@alice.bsky.social"
        form.appPassword = " \(password) "
        #expect(form.request == ConnectTangledRequest(handle: "alice.bsky.social", appPassword: password))
        #expect(await form.submit() == nil)
        #expect(form.error == "The PDS refused that handle and app password.")
        #expect(form.appPassword == "")
        #expect(form.handle == "@alice.bsky.social")
        #expect(transport.body() == ["handle": "alice.bsky.social", "appPassword": .string(password)])

        transport.reset(.json(200, #"{"id":"c","error":null}"#))
        form.appPassword = password
        #expect(await form.submit() == "Connected to Tangled.")
        #expect(form.error == nil)
        #expect(form.appPassword == "")
    }

    @Test func signsTheSameAccountInAgain() {
        let row = GitConnectionSummary(id: "c3", kind: .tangled, username: "sand.bsky.social", trouble: "x", credential: .appPassword)
        let form = form(FakeTransport(), again: row)
        #expect(form.handle == "sand.bsky.social")
        #expect(form.title == "Sign in to Tangled again")
        #expect(!form.dirty)
        form.appPassword = "a"
        #expect(form.dirty)
    }

    @Test func isBusyWhileItWaitsAndSendsOnce() async {
        let transport = RoutedTransport(delay: { _ in .milliseconds(150) }) { _ in (200, #"{"id":"c","error":null}"#) }
        let form = form(transport)
        form.handle = "alice.bsky.social"
        form.appPassword = password
        let first = Task { await form.submit() }
        #expect(await settled { form.busy })
        #expect(form.confirm == "Signing in…")
        #expect(await form.submit() == nil)
        #expect(await first.value == "Connected to Tangled.")
        #expect(!form.busy)
        #expect(transport.calls.count == 1)
    }

    /// The browser sign-in is the web's: said, only when offered.
    @Test func pointsAtTheWebForOAuth() {
        let form = form(FakeTransport(), oAuth: true)
        #expect(form.oAuthHint(server: "https://slop.example.com/") == "Or sign in through your account's server instead: that round trip lands in a browser, so open https://slop.example.com/settings/connections on a computer and press Connect Tangled there.")
    }
}

@MainActor
@Suite struct StubTangledTests {
    let server = StubServer()
    var seam: Seam { Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server) }

    func connect(_ handle: String, _ password: String) async throws -> ConnectGitTokenResult {
        try await seam.connectTangled(ConnectTangledRequest(handle: handle, appPassword: password))
    }

    @Test func offersTangledWithAnAppPassword() async throws {
        #expect(try await seam.tangledSignIn() == TangledSignInOptions(oAuth: false, instance: "https://tangled.org"))
        let row = try #require(try await seam.gitConnections().first { $0.kind == .tangled })
        #expect(row.credential == .appPassword)
        #expect(SettingsLogic.gitRowFix(row, tangled: true) == .signInAgain)
    }

    /// Any shape of password reaches the stand-in PDS; only what it says counts.
    @Test func sendsAnyPasswordShape() async throws {
        #expect(try await connect("alice.bsky.social", "hunter2").id != nil)
        #expect(StubWorld.tangledMainPassword == "stub-account-password")
    }

    @Test func connectsAndSignsInAgainInPlace() async throws {
        let made = try await connect("@Alice.bsky.social", password)
        let id = try #require(made.id)
        var rows = try await seam.gitConnections()
        #expect(rows.count == 4)
        let row = try #require(rows.first { $0.id == id })
        #expect((row.kind, row.username, row.displayName, row.baseUrl, row.credential)
            == (.tangled, "alice.bsky.social", "alice.bsky.social · tangled.org", "https://tangled.org", .appPassword))

        #expect(try await connect("alice.bsky.social", "wxyz-wxyz-wxyz-wxyz") == ConnectGitTokenResult(id: id))
        #expect(try await connect(StubWorld.tangledHandle, password) == ConnectGitTokenResult(id: StubWorld.tangledConnectionId))
        rows = try await seam.gitConnections()
        #expect(rows.count == 4)
        #expect(rows.first { $0.id == StubWorld.tangledConnectionId }?.trouble == nil)
    }

    @Test func refusesWhatTheServerRefuses() async throws {
        #expect(try await connect(" @ ", password).error == "Type your handle.")
        #expect(try await connect("alice.bsky.social", " ").error == "Type an app password.")
        #expect(try await connect("alice.bsky.social", String(repeating: "a", count: 1025)).error == "Type an app password.")
        #expect(try await connect("alice.bsky.social", StubWorld.tangledMainPassword).error == TangledSignInForm.notAnAppPassword)
        #expect(try await connect("alice.bsky.social", StubWorld.tangledRevokedPassword).error == "The PDS refused that handle and app password.")
        #expect(try await connect("nobody.invalid", password).error == "Couldn't find that account: its identity did not resolve")
        #expect(try await seam.gitConnections().count == 3)
    }

    @Test func keepsNoPasswordInItsRecord() async throws {
        _ = try await connect("alice.bsky.social", password)
        let asked = try #require(server.exchanges.last)
        #expect(asked.path == "api/seam/git/connections/tangled")
        #expect(asked.body?["appPassword"] == "<redacted>")
        #expect(asked.body?["handle"] == "alice.bsky.social")
        #expect(asked.body?.serialized().contains(password) == false)
    }
}
