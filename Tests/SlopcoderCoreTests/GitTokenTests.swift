// Token sign-in for git accounts: the wire shapes the server's
// `GitTokenSeamTests` pins, what a row says and offers, the form's decisions,
// and the stub's port of the server's rules.

import Foundation
import Testing
@testable import SlopcoderCore

private let secret = "ghp_s3cr3t_never_shown"

@Suite struct GitTokenWireTests {
    /// A row exactly as the server writes it now: `credential` is the last key.
    @Test func readsATokenRow() throws {
        let row = #"[{"id":"0199aa00-0000-7000-8000-000000000123","kind":0,"displayName":"octo · github.com","baseUrl":null,"username":"octo","createdAt":"2026-12-01T10:00:00+00:00","lastValidatedAt":null,"trouble":null,"credential":1}]"#
        let decoded = try Wire.decode([GitConnectionSummary].self, from: Data(row.utf8))
        #expect(decoded.count == 1)
        #expect(decoded[0].credential == .token)
        #expect(decoded[0].kind == .gitHub)
        #expect(decoded[0].username == "octo")
    }

    /// An older server sends no `credential`: everything it has is OAuth.
    @Test func readsAMissingCredentialAsOAuth() throws {
        let row = #"{"id":"g","kind":1,"displayName":"sand · git.example","baseUrl":"https://git.example","username":"sand","createdAt":"2026-12-01T10:00:00Z","lastValidatedAt":null,"trouble":"Sign-in expired and couldn't be renewed — reconnect it."}"#
        let decoded = try Wire.decode(GitConnectionSummary.self, from: Data(row.utf8))
        #expect(decoded.credential == .oAuth)
        #expect(SettingsLogic.gitRowFix(decoded) == .reconnect)
    }

    /// A kind a newer server adds survives, and is neither reconnected nor replaced.
    @Test func keepsAnUnknownCredential() throws {
        let row = #"{"id":"g","kind":0,"username":"octo","createdAt":"2026-12-01T10:00:00Z","trouble":"Something new is wrong.","credential":7}"#
        let decoded = try Wire.decode(GitConnectionSummary.self, from: Data(row.utf8))
        #expect(decoded.credential.rawValue == 7)
        #expect(decoded.credential.name == nil)
        #expect(SettingsLogic.gitRowFix(decoded) == .none)
        let again = try Wire.decode(GitConnectionSummary.self, from: try Wire.encode(decoded))
        #expect(again.credential.rawValue == 7)
    }

    @Test func readsAWrongTypeAsOAuthRatherThanFailingTheList() throws {
        let rows = #"[{"id":"a","credential":"token"},{"id":"b","credential":1}]"#
        let decoded = try Wire.decode([GitConnectionSummary].self, from: Data(rows.utf8))
        #expect(decoded.map(\.credential) == [.oAuth, .token])
    }

    /// GitHub has no instance, so the body carries none; enums are integers.
    @Test func writesTheRequestTheServerBinds() throws {
        let github = JSONValue.parse(try Wire.encode(ConnectGitTokenRequest(kind: .gitHub, baseUrl: nil, token: "ghp_x")))
        #expect(github == ["kind": 0, "token": "ghp_x"])
        #expect(github?.object?["baseUrl"] == nil)
        let forgejo = JSONValue.parse(try Wire.encode(ConnectGitTokenRequest(kind: .forgejo, baseUrl: "https://git.example", token: "f")))
        #expect(forgejo == ["kind": 1, "baseUrl": "https://git.example", "token": "f"])
    }

    @Test func readsBothAnswers() throws {
        let made = try Wire.decode(ConnectGitTokenResult.self, from: Data(#"{"id":"0199aa00-0000-7000-8000-000000000123","error":null}"#.utf8))
        #expect(made == ConnectGitTokenResult(id: "0199aa00-0000-7000-8000-000000000123"))
        let refused = try Wire.decode(ConnectGitTokenResult.self, from: Data(#"{"id":null,"error":"That token was rejected by GitHub. Check the token and try again."}"#.utf8))
        #expect(refused.id == nil)
        #expect(refused.error == "That token was rejected by GitHub. Check the token and try again.")
    }

    /// Nothing that describes the request shows the token.
    @Test func neverDescribesTheToken() {
        let request = ConnectGitTokenRequest(kind: .forgejo, baseUrl: "https://git.example", token: secret)
        var dumped = ""
        dump(request, to: &dumped)
        for text in ["\(request)", String(describing: request), String(reflecting: request), dumped] {
            #expect(!text.contains(secret), "\(text)")
            #expect(text.contains("<redacted>"), "\(text)")
        }
    }
}

@Suite struct GitTokenSeamTests {
    func seam(_ transport: HTTPTransport) -> Seam { Seam(baseUrl: "https://s", apiKey: "slop_k", transport: transport) }

    @Test func postsToTheTokenRouteWithTheSeamsHeaders() async throws {
        let transport = FakeTransport(.json(200, #"{"id":"c-1","error":null}"#))
        let result = try await seam(transport).connectGitToken(ConnectGitTokenRequest(kind: .gitHub, token: "ghp_live"))
        #expect(result == ConnectGitTokenResult(id: "c-1"))
        #expect(transport.url(0) == "https://s/api/seam/git/connections/token")
        #expect(transport.method() == "POST")
        #expect(transport.headers()[clientHeader] == "1")
        #expect(transport.headers()["Authorization"] == "Bearer slop_k")
        #expect(transport.headers()["Content-Type"] == "application/json")
        #expect(transport.body() == ["kind": 0, "token": "ghp_live"])
    }

    @Test func passesARefusalThrough() async throws {
        let transport = FakeTransport(.json(200, #"{"id":null,"error":"sand on git.example is already connected through sign-in. Disconnect that connection first to use a token instead."}"#))
        let result = try await seam(transport).connectGitToken(ConnectGitTokenRequest(kind: .forgejo, baseUrl: "https://git.example", token: "t"))
        #expect(result.id == nil)
        #expect(result.error?.hasPrefix("sand on git.example is already connected") == true)
    }

    /// A server from before token sign-in has no such route.
    @Test func saysAnOlderServerCannot() async throws {
        let result = try await seam(FakeTransport(.json(404))).connectGitToken(ConnectGitTokenRequest(token: "t"))
        #expect(result == ConnectGitTokenResult(error: Seam.noTokenSignIn))
    }

    /// A failure's words name the route and the status, not what was sent.
    @Test func keepsTheTokenOutOfAFailure() async throws {
        do {
            _ = try await seam(FakeTransport(.json(500, "boom"))).connectGitToken(ConnectGitTokenRequest(token: secret))
            Issue.record("a 500 should throw")
        } catch {
            #expect(!describe(error).contains(secret))
            #expect(!String(describing: error).contains(secret))
            #expect(describe(error) == "POST api/seam/git/connections/token failed: 500")
        }
    }
}

@Suite struct GitRowTests {
    let context = TimeContext.fixed("2026-12-02T12:00:00Z")

    @Test func saysATokenConnectionIsOne() {
        let token = GitConnectionSummary(kind: .forgejo, baseUrl: "http://forge.internal:3000", username: "sand", createdAt: "2026-11-27T09:00:00Z", credential: .token)
        #expect(SettingsLogic.gitMeta(token, in: context) == "Forgejo · forge.internal:3000 · token · connected 2026-11-27")
        let oauth = GitConnectionSummary(kind: .gitHub, username: "octo", createdAt: "2026-11-27T09:00:00Z")
        #expect(SettingsLogic.gitMeta(oauth, in: context) == "GitHub · github.com · sign-in · connected 2026-11-27")
    }

    /// A troubled token is replaced, never reconnected: OAuth would make a second connection.
    @Test func offersTheFixThatFitsHowItSignsIn() {
        func row(_ credential: GitCredentialKind, _ trouble: String?) -> GitConnectionSummary {
            GitConnectionSummary(trouble: trouble, credential: credential)
        }
        #expect(SettingsLogic.gitRowFix(row(.token, "The token was rejected — paste a new one.")) == .replaceToken)
        #expect(SettingsLogic.gitRowFix(row(.oAuth, "Sign-in expired and couldn't be renewed — reconnect it.")) == .reconnect)
        #expect(SettingsLogic.gitRowFix(row(.token, nil)) == .none)
        #expect(SettingsLogic.gitRowFix(row(.oAuth, nil)) == .none)
        #expect(SettingsLogic.gitRowFix(row(GitCredentialKind(rawValue: 9), "?")) == .none)
    }

    @Test func offersOnlyRegisteredForgejoInstances() {
        let apps = [
            GitAppSummary(id: "gh", kind: .gitHub),
            GitAppSummary(id: "fj", kind: .forgejo, baseUrl: "https://git.example"),
            GitAppSummary(id: "blank", kind: .forgejo, baseUrl: ""),
        ]
        #expect(SettingsLogic.gitTokenInstances(apps).map(\.id) == ["fj"])
        #expect(apps.map(SettingsLogic.gitAppLabel) == ["GitHub", "git.example", "Forgejo"])
    }

    /// The web form's words, for a server from before `/git/kinds`.
    @Test func saysWhichScopesEachServiceNeeds() {
        let hints = GitKindSignIn.fallback.map(\.tokenHint)
        #expect(hints[0]?.hasPrefix("A classic token needs repo (and workflow to push changes to workflow files).") == true)
        #expect(hints[1] == "Create one under Settings → Applications on the instance, with read and write on repository and issue, and read on user.")
    }
}

@MainActor
@Suite struct GitTokenFormTests {
    let registered = GitAppSummary(id: "fj", kind: .forgejo, baseUrl: "http://forge.internal:3000")
    let troubled = GitConnectionSummary(
        id: "0199AA00-0000-7000-8000-0000000000C2", kind: .forgejo, baseUrl: "http://forge.internal:3000", username: "sand",
        trouble: "The token expires on 2026-12-04 — paste a new one before then.", credential: .token
    )

    func form(_ transport: HTTPTransport, replacing: GitConnectionSummary? = nil) -> GitTokenForm {
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        return GitTokenForm(replacing: replacing, apps: [GitAppSummary(id: "gh", kind: .gitHub), registered], seam: { seam })
    }

    @Test func startsBlankForGitHub() {
        let form = form(FakeTransport())
        #expect(form.kind == .gitHub)
        #expect(!form.locked)
        #expect(!form.asksForInstance)
        #expect(form.title == "Connect with a token")
        #expect(form.confirm == "Validate & connect")
        #expect(!form.dirty)
        // Registered instances are offered for the kind that asks for one.
        #expect(form.instances.isEmpty)
        form.choose(.forgejo)
        #expect(form.instances.map(\.id) == ["fj"])
    }

    @Test func refusesWhatNeedsNoServerAndSendsNothing() async {
        let transport = FakeTransport()
        let form = form(transport)
        #expect(await form.submit() == nil)
        #expect(form.error == "Paste a token.")
        form.token = "   "
        #expect(form.problem == "Paste a token.")
        form.choose(.forgejo)
        #expect(form.error == nil)
        form.token = "f"
        #expect(form.problem == "Enter the Forgejo instance's URL.")
        #expect(await form.submit() == nil)
        #expect(form.error == "Enter the Forgejo instance's URL.")
        #expect(transport.calls.isEmpty)
    }

    /// A URL typed while Forgejo was chosen is not sent once GitHub is.
    @Test func sendsNoInstanceForGitHub() {
        let form = form(FakeTransport())
        form.choose(.forgejo)
        form.pick(registered)
        #expect(form.baseUrl == "http://forge.internal:3000")
        #expect(form.pickedInstance?.id == "fj")
        form.token = "  ghp_x \n"
        #expect(form.request == ConnectGitTokenRequest(kind: .forgejo, baseUrl: "http://forge.internal:3000", token: "ghp_x"))
        form.choose(.gitHub)
        #expect(form.request == ConnectGitTokenRequest(kind: .gitHub, baseUrl: nil, token: "ghp_x"))
    }

    @Test func knowsATypedRegisteredInstance() {
        let form = form(FakeTransport())
        form.choose(.forgejo)
        form.baseUrl = " HTTP://forge.internal:3000/ "
        #expect(form.pickedInstance?.id == "fj")
        form.baseUrl = "https://codeberg.org"
        #expect(form.pickedInstance == nil)
    }

    /// A replacement is for the same account, on the same instance.
    @Test func keepsAReplacementsServiceAndInstance() {
        let form = form(FakeTransport(), replacing: troubled)
        #expect(form.locked)
        #expect(form.kind == .forgejo)
        #expect(form.baseUrl == "http://forge.internal:3000")
        #expect(form.title == "Replace the token")
        #expect(form.confirm == "Validate & replace")
        form.choose(.gitHub)
        form.pick(GitAppSummary(id: "other", kind: .forgejo, baseUrl: "https://elsewhere.example"))
        #expect(form.kind == .forgejo)
        #expect(form.baseUrl == "http://forge.internal:3000")
        #expect(!form.dirty)
        form.token = "new"
        #expect(form.dirty)
    }

    @Test func showsTheServersSentenceAndKeepsTheTokenToFixIt() async {
        let transport = FakeTransport(.json(200, #"{"id":null,"error":"That token was rejected by GitHub. Check the token and try again."}"#))
        let form = form(transport)
        form.token = "ghp_dead"
        #expect(await form.submit() == nil)
        #expect(form.error == "That token was rejected by GitHub. Check the token and try again.")
        #expect(form.token == "ghp_dead")
        #expect(!form.busy)
    }

    @Test func forgetsTheTokenOnceItIsStored() async {
        let made = form(FakeTransport(.json(200, #"{"id":"new-id","error":null}"#)))
        made.token = secret
        #expect(await made.submit() == .connected)
        #expect(made.token == "")
        #expect(made.error == nil)

        // The id comes back in the server's case; the row's may differ.
        let replaced = form(FakeTransport(.json(200, #"{"id":"0199aa00-0000-7000-8000-0000000000c2","error":null}"#)), replacing: troubled)
        replaced.token = "forgejo_sand"
        #expect(await replaced.submit() == .replaced)
        #expect(GitTokenOutcome.replaced.note == "Token replaced.")

        // Another account's token connects that account instead, and says so.
        let other = form(FakeTransport(.json(200, #"{"id":"someone-else","error":null}"#)), replacing: troubled)
        other.token = "t"
        #expect(await other.submit() == .connected)
        #expect(GitTokenOutcome.connected.note == "Connected.")
    }

    @Test func isBusyWhileItWaitsAndSendsOnce() async {
        let transport = RoutedTransport(delay: { _ in .milliseconds(150) }) { _ in (200, #"{"id":"c","error":null}"#) }
        let form = form(transport)
        form.token = "ghp_x"
        let first = Task { await form.submit() }
        #expect(await settled { form.busy })
        #expect(form.confirm == "Validating…")
        form.choose(.forgejo)
        #expect(form.kind == .gitHub)
        #expect(await form.submit() == nil)
        #expect(await first.value == .connected)
        #expect(!form.busy)
        #expect(transport.calls.count == 1)
    }

    @Test func saysAFailureWithoutTheToken() async {
        let form = form(FakeTransport(.json(500)))
        form.token = secret
        #expect(await form.submit() == nil)
        #expect(form.error == "POST api/seam/git/connections/token failed: 500")
        #expect(form.error?.contains(secret) == false)
        form.forget()
        #expect(form.token == "")
    }

    @Test func saysWhenTheServerCannotBeReached() async {
        let form = form(FakeTransport(.fail(URLError(.notConnectedToInternet))))
        form.token = secret
        #expect(await form.submit() == nil)
        #expect(form.error == "Could not reach slopcoder.")
    }
}

@MainActor
@Suite struct StubGitTests {
    let server = StubServer()
    var seam: Seam { Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server) }

    func connect(_ kind: GitServiceKind, _ baseUrl: String? = nil, _ token: String) async throws -> ConnectGitTokenResult {
        try await seam.connectGitToken(ConnectGitTokenRequest(kind: kind, baseUrl: baseUrl, token: token))
    }

    /// The page's three reads, all answered: both kinds of row, and the apps.
    @Test func showsBothKindsOfAccount() async throws {
        let git = try await seam.gitConnections()
        #expect(git.map(\.credential) == [.oAuth, .token, .appPassword])
        #expect(git.map { SettingsLogic.gitRowFix($0, tangled: true) } == [.none, .replaceToken, .signInAgain])
        #expect(try await seam.gitApps().map(\.kind) == [.gitHub, .forgejo, .git])
        #expect(server.exchanges.allSatisfy { $0.status < 400 })
    }

    @Test func connectsANewTokenAndReplacesItInPlace() async throws {
        let made = try await connect(.gitHub, nil, "ghp_live")
        let id = try #require(made.id)
        #expect(made.error == nil)
        var git = try await seam.gitConnections()
        #expect(git.count == 4)
        let row = try #require(git.first { $0.id == id })
        #expect(row.credential == .token)
        #expect(row.username == StubWorld.defaultTokenLogin)
        #expect(row.displayName == "stub · github.com")
        #expect(row.baseUrl == nil)

        let again = try await connect(.gitHub, "https://github.com/", "ghp_rotated")
        #expect(again == ConnectGitTokenResult(id: id))
        git = try await seam.gitConnections()
        #expect(git.count == 4)
    }

    @Test func replacesTheTroubledTokenOnTheRegisteredPrivateInstance() async throws {
        let replaced = try await connect(.forgejo, "HTTP://Forge.Internal:3000/", "forgejo_sand")
        #expect(replaced == ConnectGitTokenResult(id: StubWorld.tokenConnectionId))
        let row = try #require(try await seam.gitConnections().first { $0.id == StubWorld.tokenConnectionId })
        #expect(row.trouble == nil)
        #expect(SettingsLogic.gitRowFix(row) == .none)
    }

    @Test func refusesAnAccountConnectedThroughOAuth() async throws {
        let refused = try await connect(.gitHub, nil, "ghp_stubperson")
        #expect(refused == ConnectGitTokenResult(error: "stub-person on github.com is already connected through sign-in. Disconnect that connection first to use a token instead."))
        #expect(try await seam.gitConnections().count == 3)
    }

    /// The server's fixed sentences, word for word (its `GitTokenOriginTests`).
    @Test func refusesAPrivateInstanceNobodyRegistered() async throws {
        let cases: [(String, String)] = [
            ("http://10.0.0.5:9", "10.0.0.5 is not on the public internet. A Forgejo instance on a private network has to be registered by an administrator before a token can be used with it."),
            ("http://localhost:9", "localhost is not on the public internet. A Forgejo instance on a private network has to be registered by an administrator before a token can be used with it."),
            ("https://192.168.1.20/forgejo", "192.168.1.20 is not on the public internet. A Forgejo instance on a private network has to be registered by an administrator before a token can be used with it."),
            ("https://Forge.LAN", "forge.lan is not on the public internet. A Forgejo instance on a private network has to be registered by an administrator before a token can be used with it."),
            ("http://[::1]:3000", "::1 is not on the public internet. A Forgejo instance on a private network has to be registered by an administrator before a token can be used with it."),
            ("http://169.254.169.254", "169.254.169.254 is a link-local or reserved address, which no Forgejo instance may use."),
            ("http://[fe80::1]", "fe80::1 is a link-local or reserved address, which no Forgejo instance may use."),
            ("http://0.0.0.0", "0.0.0.0 is a link-local or reserved address, which no Forgejo instance may use."),
        ]
        for (url, sentence) in cases {
            #expect(try await connect(.forgejo, url, "t") == ConnectGitTokenResult(error: sentence), "\(url)")
        }
        #expect(try await seam.gitConnections().count == 3)

        let made = try await connect(.forgejo, "https://codeberg.org", "t")
        #expect(made.error == nil)
        let row = try #require(try await seam.gitConnections().first { $0.id == made.id })
        #expect(row.baseUrl == "https://codeberg.org")
        #expect(row.displayName == "stub · codeberg.org")
    }

    /// Registering a private origin lets a token reach it; nothing lets one
    /// reach link-local, as on the server.
    @Test func refusesLinkLocalEvenWhenRegistered() {
        let apps = [
            GitAppSummary(id: "lan", kind: .forgejo, baseUrl: "http://10.0.0.5:9"),
            GitAppSummary(id: "meta", kind: .forgejo, baseUrl: "http://169.254.169.254"),
        ]
        func connect(_ url: String) -> ConnectGitTokenResult {
            StubWorld.connectGitToken(ConnectGitTokenRequest(kind: .forgejo, baseUrl: url, token: "t"), to: [], apps: apps) { "new" }.result
        }
        #expect(connect("http://10.0.0.5:9") == ConnectGitTokenResult(id: "new"))
        #expect(connect("http://169.254.169.254") == ConnectGitTokenResult(error: StubWorld.reservedRefusal("169.254.169.254")))
        #expect(StubWorld.reservedRefusal("169.254.169.254") == "169.254.169.254 is a link-local or reserved address, which no Forgejo instance may use.")
        #expect(StubWorld.redirectRefusal == "The instance answered with a redirect, which is never followed. Enter the URL the instance itself answers at.")
    }

    @Test func refusesWhatTheServerRefuses() async throws {
        #expect(try await connect(.gitHub, nil, "  ").error == "Paste a token.")
        #expect(try await connect(.gitHub, nil, "ghp a").error == "That doesn't look like a token: it has spaces, control or non-ASCII characters in it, or is far too long.")
        #expect(try await connect(.gitHub, nil, String(repeating: "a", count: 4097)).error?.hasPrefix("That doesn't look like a token") == true)
        #expect(try await connect(GitServiceKind(rawValue: 99), nil, "t").error == "That kind of git service can't be connected.")
        #expect(try await connect(.gitHub, nil, "ghp_é").error?.hasPrefix("That doesn't look like a token") == true)
        #expect(try await connect(.tangled, nil, "t").error == "Tangled connects with an app password or by signing in, not with a token.")
        #expect(try await connect(.gitHub, "https://git.example", "t").error == "A GitHub token is for github.com; leave the instance URL empty.")
        #expect(try await connect(.forgejo, nil, "t").error == "The instance URL is invalid: The instance URL must be an absolute http(s) URL with a safe base path.")
        #expect(try await connect(.forgejo, "ftp://git.example", "t").error == "The instance URL is invalid: The instance URL must be an absolute http(s) URL with a safe base path.")
        #expect(try await connect(.forgejo, "https://u:p@git.example", "t").error == "The instance URL is invalid: The instance URL must not contain credentials, a query, or a fragment.")
        #expect(try await connect(.gitHub, nil, "ghp_dead").error == "That token was rejected by GitHub. Check the token and try again.")
        #expect(try await connect(.forgejo, StubWorld.registeredForgejo, "dead").error == "That token was rejected by the Forgejo instance. Check the token and try again.")
        #expect(try await seam.gitConnections().count == 3)
    }

    /// The stub's record of what it was asked never keeps a token either.
    @Test func keepsNoTokenInItsRecord() async throws {
        _ = try await connect(.gitHub, nil, secret)
        let asked = try #require(server.exchanges.last)
        #expect(asked.path == "api/seam/git/connections/token")
        #expect(asked.body?["token"] == "<redacted>")
        #expect(asked.body?.serialized().contains(secret) == false)
    }

    @Test func disconnects() async throws {
        #expect(try await seam.deleteGitConnection(StubWorld.oAuthConnectionId))
        #expect(try await seam.gitConnections().map(\.id) == [StubWorld.tokenConnectionId, StubWorld.tangledConnectionId])
        #expect(try await seam.deleteGitConnection(StubWorld.oAuthConnectionId) == false)
        // With the OAuth row gone, its account may connect by token.
        #expect(try await connect(.gitHub, nil, "ghp_stubperson").id != nil)
    }

    @Test func sortsWrittenHostsAsTheEgressGuardSortsAddresses() {
        for host in ["10.1.2.3", "172.20.0.1", "192.168.0.10", "127.0.0.1", "100.64.0.1", "192.0.0.8", "::1", "fd00::1", "fec0::1",
                     "::ffff:10.0.0.1", "localhost", "a.local", "forge.internal", "box"] {
            #expect(StubWorld.hostReach(host) == .privateNetwork, "\(host)")
        }
        for host in ["169.254.1.1", "0.0.0.0", "224.0.0.1", "255.255.255.255", "::", "fe80::1", "ff02::1", "fd00:ec2::254", "::ffff:169.254.169.254"] {
            #expect(StubWorld.hostReach(host) == .reserved, "\(host)")
        }
        for host in ["codeberg.org", "8.8.8.8", "93.184.216.34", "172.32.0.1", "2001:db8::1", "2606:2800:220:1:248:1893:25c8:1946", "git.example"] {
            #expect(StubWorld.hostReach(host) == .publicInternet, "\(host)")
        }
    }
}
