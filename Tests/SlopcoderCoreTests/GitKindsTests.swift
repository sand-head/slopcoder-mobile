// GitLab, and git sign-in driven by the server's descriptors: `GET /git/kinds`
// decoded (the server's own GitLab line, pinned by its `GitLabForgeTests`) with
// unknown words kept, the token form per `instance` mode, capabilities with
// their kind fallback, and the stub's GitLab rules.

import Foundation
import Testing
@testable import SlopcoderCore

/// `GitLabForgeTests.Kinds_descriptor_on_the_wire`, verbatim.
private let gitLabLine = #"{"kind":3,"label":"GitLab","instance":"optional","defaultInstance":"https://gitlab.com","methods":["token","oauth"],"tokenHint":"A personal, project or group access token with the api scope (read_api can only read); a fine-grained token needs the permissions you will use.","capabilities":["repos.search","repos.private","repos.mirrors","repos.mirrorSync","changes","changes.drafts","changes.lineComments","changes.reviewVerdicts","changes.pendingReviews","changes.applicableSuggestions","issues","statuses.read","statuses.write","statuses.writeCreatesCi","ci.runs","ci.jobs","ci.logs","ci.control","ci.dispatch","deployments"]}"#

private func seam(_ transport: HTTPTransport) -> Seam { Seam(baseUrl: "https://s", apiKey: "k", transport: transport) }

@Suite struct GitKindWireTests {
    @Test func knowsTheNewKinds() {
        #expect([GitServiceKind.gitLab, .azureDevOps, .git].map(\.rawValue) == [3, 4, 5])
        #expect([GitServiceKind.gitLab, .azureDevOps, .git].allSatisfy { GitServiceKind.allKnown.contains($0) })
        #expect(SettingsLogic.gitServiceLabel(.gitLab) == "GitLab")
        #expect(SettingsLogic.gitServiceLabel(.azureDevOps) == "Azure DevOps")
        #expect(SettingsLogic.gitServiceLabel(.git) == "Git")
        #expect(SettingsLogic.gitServiceLabel(GitServiceKind(rawValue: 9)) == "Git service 9")
    }

    @Test func decodesTheServersGitLabLine() throws {
        let kind = try Wire.decode(GitKindSignIn.self, from: Data(gitLabLine.utf8))
        #expect(kind.kind == .gitLab)
        #expect(kind.name == "GitLab")
        #expect(kind.instance == .optional)
        #expect(kind.defaultInstance == "https://gitlab.com")
        #expect(kind.methods == [.token, .oAuth])
        #expect(kind.tokenHint?.hasPrefix("A personal, project or group access token with the api scope") == true)
        #expect(kind.capabilities == GitCapabilities.byKind[.gitLab])
        #expect(kind == StubWorld.gitKinds.first { $0.kind == .gitLab })
    }

    /// A newer server's words are kept and read as unknown; an odd entry costs only itself.
    @Test func keepsUnknownWords() async throws {
        let body = #"""
        [{"kind":5,"label":"","instance":"perRepository","defaultInstance":null,"methods":["token","sshKey",7],"tokenHint":null,"capabilities":["repos.search","ci.telepathy",null]},
         {"kind":4,"label":"Azure DevOps","instance":"perOrganisation","defaultInstance":"https://dev.azure.com","methods":["pat"],"capabilities":[]},
         "nonsense", 42,
         {"kind":"three"}]
        """#
        let kinds = try #require(try await seam(FakeTransport(.json(200, body))).gitKinds())
        #expect(kinds.count == 3)
        let git = kinds[0]
        #expect(git.kind == .git)
        #expect(git.name == "Git")
        #expect(!git.instance.isKnown && git.instance.rawValue == "perRepository")
        #expect(git.instanceMode == .required)
        #expect(git.methods.map(\.rawValue) == ["token", "sshKey"])
        #expect(git.signsInWithToken)
        #expect(git.capabilities == ["repos.search", "ci.telepathy"])
        // Unknown instance word with a default: asked, and optional.
        #expect(kinds[1].instanceMode == .optional)
        #expect(!kinds[1].signsInWithToken)
        #expect(kinds[2].kind.rawValue == -1)
        #expect(!kinds[2].signsInWithToken)
        #expect(GitTokenForm.tokenKinds(kinds).map(\.kind) == [.git])
    }

    @Test func readsAMissingRouteAsAnOlderServer() async throws {
        let transport = FakeTransport(.json(404))
        #expect(try await seam(transport).gitKinds() == nil)
        #expect(transport.url(0) == "https://s/api/seam/git/kinds")
        #expect(try await seam(FakeTransport(.json(200, "null"))).gitKinds() == [])
        #expect(GitTokenForm.tokenKinds(nil).map(\.kind) == [.gitHub, .forgejo])
    }

    @Test func readsCapabilitiesOrTheirAbsence() throws {
        let row = try Wire.decode(GitConnectionSummary.self, from: Data(#"{"id":"c","kind":3,"username":"u","credential":1,"capabilities":["issues","ci.telepathy",3]}"#.utf8))
        #expect(row.capabilities == ["issues", "ci.telepathy"])
        let old = try Wire.decode(GitConnectionSummary.self, from: Data(#"{"id":"c","kind":3,"username":"u"}"#.utf8))
        #expect(old.capabilities == nil)
        let odd = try Wire.decode(GitConnectionSummary.self, from: Data(#"{"id":"c","kind":3,"capabilities":"issues"}"#.utf8))
        #expect(odd.capabilities == nil)
    }

    /// The account name rides only when there is one, and the token never in a description.
    @Test func sendsAUsernameOnlyWhenGiven() throws {
        #expect(JSONValue.parse(try Wire.encode(ConnectGitTokenRequest(kind: .gitLab, token: "t"))) == ["kind": 3, "token": "t"])
        let named = ConnectGitTokenRequest(kind: .git, baseUrl: "https://git.example", token: "secret-t", username: "sand")
        #expect(JSONValue.parse(try Wire.encode(named)) == ["kind": 5, "baseUrl": "https://git.example", "token": "secret-t", "username": "sand"])
        var dumped = ""
        dump(named, to: &dumped)
        for text in ["\(named)", String(reflecting: named), dumped] {
            #expect(!text.contains("secret-t"), "\(text)")
            #expect(text.contains("sand"), "\(text)")
        }
    }
}

@Suite struct GitCapabilityTests {
    @Test func namesEveryCapabilityAsTheServerPinsThem() {
        #expect(GitCapability.all.count == 25)
        #expect(Set(GitCapability.all).count == 25)
        #expect(GitCapability.all.first == "repos.search")
        #expect(GitCapability.all.last == "deployments")
        #expect(GitCapability.all.contains("statuses.writeCreatesCi"))
    }

    /// The server's list when it sent one, the kind's when it didn't, nothing for a kind unknown.
    @Test func preferTheServersListAndFallBackOnTheKind() {
        let sent = GitConnectionSummary(kind: .gitHub, capabilities: ["issues"])
        #expect(GitCapabilities.can(sent, GitCapability.issues))
        #expect(!GitCapabilities.can(sent, GitCapability.ciRuns))
        // An empty list is the server saying "nothing", not an older server.
        #expect(GitCapabilities.of(GitConnectionSummary(kind: .gitHub, capabilities: [])).isEmpty)

        let old = GitConnectionSummary(kind: .gitHub)
        #expect(GitCapabilities.can(old, GitCapability.threadedReplies))
        #expect(!GitCapabilities.can(old, GitCapability.mirrors))
        #expect(GitCapabilities.can(GitConnectionSummary(kind: .forgejo), GitCapability.mirrorSync))
        #expect(!GitCapabilities.can(GitConnectionSummary(kind: .tangled), GitCapability.statusesWrite))
        #expect(GitCapabilities.can(GitConnectionSummary(kind: .gitLab), GitCapability.statusWriteCreatesCi))
        #expect(!GitCapabilities.can(GitConnectionSummary(kind: .gitLab), GitCapability.threadedReplies))
        #expect(GitCapabilities.of(GitConnectionSummary(kind: .git)).isEmpty)
        #expect(GitCapabilities.of(GitConnectionSummary(kind: GitServiceKind(rawValue: 77))).isEmpty)
        // Every fallback name is one the server pins.
        #expect(GitCapabilities.byKind.values.allSatisfy { $0.allSatisfy(GitCapability.all.contains) })
    }

    @Test func recognisesGitLabByItsHostAndDrawsTheGenericMark() {
        #expect(kindFromUrl("https://gitlab.com/gitlab-org/gitlab-runner.git") == .gitLab)
        #expect(kindFromUrl("https://GitLab.com/a/b/c") == .gitLab)
        #expect(kindFromUrl("https://gitlab.example/a/b") == nil)
        #expect(SettingsLogic.gitHost(GitConnectionSummary(kind: .gitLab)) == "gitlab.com")
        #expect(SettingsLogic.gitHost(GitConnectionSummary(kind: .gitLab, baseUrl: "https://gitlab.example:8443")) == "gitlab.example:8443")
    }

    @Test func recognisesAzureDevOpsByItsHosts() {
        #expect(kindFromUrl("https://dev.azure.com/powershell/PowerShell/_git/PSGallery-Cache-Repo") == .azureDevOps)
        #expect(kindFromUrl("https://powershell@dev.azure.com/powershell/PowerShell/_git/PSGallery-Cache-Repo") == .azureDevOps)
        #expect(kindFromUrl("https://PowerShell.visualstudio.com/_git/PowerShell") == .azureDevOps)
        #expect(kindFromUrl("https://dev.azure.com.evil.example/a") == nil)
        #expect(SettingsLogic.gitHost(GitConnectionSummary(kind: .azureDevOps, baseUrl: "https://dev.azure.com/powershell")) == "dev.azure.com/powershell")
        #expect(SettingsLogic.gitHost(GitConnectionSummary(kind: .git, baseUrl: "https://git.example/team/")) == "git.example/team")
        #expect(SettingsLogic.gitServiceLabel(.azureDevOps) == "Azure DevOps")
        #expect(GitCapabilities.byKind[.azureDevOps] == StubWorld.gitKinds.first { $0.kind == .azureDevOps }?.capabilities)
    }

    /// The server's pinned kind-4 line.
    @Test func decodesTheServersAzureLine() throws {
        let line = #"{"kind":4,"label":"Azure DevOps","instance":"required","defaultInstance":null,"methods":["token","oauth"],"tokenHint":"A personal access token created in this organization (not \"All accessible organizations\"), with Code (read and write) and Build (read and execute); Code (status) to write commit statuses.","capabilities":["repos.search","repos.private","changes","changes.drafts","changes.lineComments","changes.multiLineComments","statuses.read","statuses.write","ci.runs","ci.jobs","ci.logs","ci.control","ci.dispatch"],"username":"none"}"#
        let azure = try Wire.decode(GitKindSignIn.self, from: Data(line.utf8))
        #expect(azure == StubWorld.gitKinds.first { $0.kind == .azureDevOps })
        #expect(GitCapabilities.byKind[.azureDevOps] == azure.capabilities)
    }

    @Test func listsTheKindsInTheEmptyHint() throws {
        #expect(SettingsLogic.gitEmptyHint(kinds: StubWorld.gitKinds, tangled: true)
            .hasPrefix("No git accounts connected. Connect GitHub, Forgejo, Tangled, GitLab, Azure DevOps or a plain git host to pick repositories"))
        #expect(SettingsLogic.gitEmptyHint(kinds: StubWorld.gitKinds, tangled: false).contains("Connect GitHub, Forgejo, GitLab, Azure DevOps or a plain git host to"))
        #expect(SettingsLogic.gitEmptyHint(kinds: nil, tangled: false).contains("Connect GitHub or a Forgejo instance to"))
    }
}

@MainActor
@Suite struct GitKindFormTests {
    let kinds = StubWorld.gitKinds
    let apps = [
        GitAppSummary(id: "gh", kind: .gitHub),
        GitAppSummary(id: "fj", kind: .forgejo, baseUrl: "http://forge.internal:3000"),
        GitAppSummary(id: "gl", kind: .gitLab, baseUrl: "https://gitlab.com"),
        GitAppSummary(id: "gl2", kind: .gitLab, baseUrl: "https://gitlab.internal"),
    ]

    func form(_ transport: HTTPTransport = FakeTransport(), kinds: [GitKindSignIn]? = StubWorld.gitKinds, replacing: GitConnectionSummary? = nil, apps: [GitAppSummary]? = nil) -> GitTokenForm {
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        return GitTokenForm(replacing: replacing, apps: apps ?? self.apps, kinds: kinds, seam: { seam })
    }

    @Test func offersTheKindsATokenSignsInTo() {
        let form = form()
        #expect(form.services.map(\.kind) == [.gitHub, .forgejo, .gitLab, .azureDevOps, .git])
        form.choose(.tangled)
        #expect(form.kind == .gitHub)
        form.choose(.gitLab)
        #expect(form.kind == .gitLab)
    }

    /// Fixed: no field, nothing sent.
    @Test func fixedAsksForNoInstance() {
        let form = form()
        #expect(form.kind == .gitHub)
        #expect(!form.asksForInstance)
        #expect(form.instances.isEmpty)
        form.baseUrl = "https://github.com"
        form.token = "ghp_x"
        #expect(form.request == ConnectGitTokenRequest(kind: .gitHub, baseUrl: nil, token: "ghp_x"))
        #expect(form.scopes == "A classic token needs the repo scope (and workflow, to push changes to workflow files).")
    }

    /// Optional: the field shows the default as its placeholder; empty sends none.
    @Test func optionalSendsNothingWhenLeftEmpty() {
        let form = form()
        form.choose(.gitLab)
        #expect(form.asksForInstance)
        #expect(!form.requiresInstance)
        #expect(form.instancePlaceholder == "https://gitlab.com")
        #expect(form.instanceHint.hasSuffix("Leave it empty for https://gitlab.com."))
        #expect(form.instanceHint.hasPrefix("One of the instances registered here, or any GitLab on the public internet."))
        #expect(form.instances.map(\.id) == ["gl", "gl2"])
        form.token = " glpat-x "
        #expect(form.problem == nil)
        #expect(form.request == ConnectGitTokenRequest(kind: .gitLab, baseUrl: nil, token: "glpat-x"))
        form.baseUrl = "  https://gitlab.example "
        #expect(form.request == ConnectGitTokenRequest(kind: .gitLab, baseUrl: "https://gitlab.example", token: "glpat-x"))
        #expect(form.dirty)
        // A Forgejo's registered instance isn't GitLab's.
        form.pick(apps[1])
        #expect(form.baseUrl == "  https://gitlab.example ")
        form.pick(apps[3])
        #expect(form.pickedInstance?.id == "gl2")
    }

    /// Required: it must be typed, in the kind's own name.
    @Test func requiredMustBeTyped() {
        let form = form()
        form.choose(.forgejo)
        #expect(form.requiresInstance)
        #expect(form.instancePlaceholder == "https://git.example.com")
        #expect(!form.instanceHint.contains("Leave it empty"))
        form.token = "fj"
        #expect(form.problem == "Enter the Forgejo instance's URL.")
        #expect(!form.asksForUsername)
        form.username = "sand"
        form.baseUrl = "https://forge.example"
        // A kind that doesn't ask for one sends none.
        #expect(form.request == ConnectGitTokenRequest(kind: .forgejo, baseUrl: "https://forge.example", token: "fj"))
    }

    /// A plain git host: instance and username both required, as `PlainGitForge.SignInForm` has them.
    @Test func plainGitAsksForAUsername() throws {
        let line = #"{"kind":5,"label":"Git","instance":"required","defaultInstance":null,"methods":["token"],"tokenHint":"The password or access token your git host accepts over https, with the username it goes with. It is used only for the repository, or the repositories under the prefix, you enter here.","capabilities":[],"username":"required"}"#
        let git = try Wire.decode(GitKindSignIn.self, from: Data(line.utf8))
        #expect(git.username == .required)
        let generic = form(kinds: [git])
        #expect(generic.kind == .git)
        #expect(generic.asksForUsername && generic.requiresUsername)
        #expect(generic.problem == "Paste the password or token.")
        generic.token = "t"
        #expect(generic.problem == "Enter the repository's https URL, or a prefix ending in /.")
        #expect((generic.instanceLabel, generic.tokenLabel) == ("repository url or prefix", "password or token"))
        #expect(generic.instancePlaceholder == "https://git.example.com/team/")
        #expect(generic.instanceHint.hasPrefix("An https URL: the credential is used for that repository, or every repository under that path."))
        generic.baseUrl = "https://git.example/team"
        #expect(generic.problem == "Enter the username that goes with the secret.")
        generic.username = " sand "
        #expect(generic.request == ConnectGitTokenRequest(kind: .git, baseUrl: "https://git.example/team", token: "t", username: "sand"))
        // A password is sent as typed, spaces and all.
        generic.token = " correct horse "
        #expect(generic.request?.token == " correct horse ")
        // Absent (an older server) is none; an unknown word asks without insisting.
        #expect(try Wire.decode(GitKindSignIn.self, from: Data(gitLabLine.utf8)).username == .none)
        let odd = GitKindSignIn(kind: .git, label: "Git", instance: .required, username: GitKindUsername(rawValue: "perHost"))
        let asked = form(kinds: [odd])
        #expect(asked.asksForUsername && !asked.requiresUsername)
        asked.token = "t"
        asked.baseUrl = "https://git.example"
        #expect(asked.request?.username == nil)
    }

    /// An unknown `instance` word asks for one: optional when it has a default.
    @Test func anUnknownInstanceWordStillAsks() {
        let odd = GitKindSignIn(kind: GitServiceKind(rawValue: 9), label: "Bitforge", instance: GitKindInstance(rawValue: "perOrganisation"),
                                defaultInstance: "https://dev.azure.com", methods: [.token])
        let form = form(kinds: [odd])
        #expect(form.asksForInstance && !form.requiresInstance)
        #expect(form.instancePlaceholder == "https://dev.azure.com")
        #expect(form.scopes.isEmpty)
    }

    /// Azure DevOps: an organization's URL, never a private host.
    @Test func azureAsksForTheOrganization() {
        let form = form(apps: apps + [GitAppSummary(id: "ado", kind: .azureDevOps, baseUrl: "https://dev.azure.com/sand", clientId: "entra")])
        form.choose(.azureDevOps)
        #expect(form.kind == .azureDevOps)
        #expect((form.instanceLabel, form.tokenLabel, form.instancePlaceholder) == ("organization url", "token", "https://dev.azure.com/your-organization"))
        #expect(form.instanceHint == "Your organization's URL; the token is used only within it.")
        #expect(!form.asksForUsername)
        form.token = " pat "
        #expect(form.problem == "Enter the organization's URL, such as https://dev.azure.com/your-organization.")
        #expect(form.instances.map(\.id) == ["ado"])
        #expect(form.oAuthHint(server: nil)?.hasPrefix("Or sign in to Azure DevOps instead") == true)
        form.baseUrl = "https://dev.azure.com/sand"
        #expect(form.request == ConnectGitTokenRequest(kind: .azureDevOps, baseUrl: "https://dev.azure.com/sand", token: "pat"))
    }

    /// The web sign-in is pointed at only where the kind has it and an app is registered for it.
    @Test func pointsAtTheWebSignInWhereThereIsOne() {
        let form = form()
        form.choose(.gitLab)
        #expect(form.oAuthHint(server: "https://slop.example/")?.contains("open https://slop.example/settings/connections on a computer") == true)
        #expect(form.oAuthHint(server: nil)?.hasPrefix("Or sign in to GitLab instead") == true)
        let bare = self.form(apps: [])
        bare.choose(.gitLab)
        #expect(bare.oAuthHint(server: nil) == nil)
        let tokenOnly = self.form(kinds: [GitKindSignIn(kind: .git, label: "Git", instance: .required, methods: [.token])])
        #expect(tokenOnly.oAuthHint(server: nil) == nil)
    }

    /// A plain git host's registration is trust in its origin, not an app to sign in through.
    @Test func signsInThroughOnlyTheAppsOfAnOAuthKind() {
        let all = apps + [GitAppSummary(id: "pg", kind: .git, baseUrl: "https://git.internal")]
        #expect(SettingsLogic.gitOAuthApps(all, kinds: kinds).map(\.id) == ["gh", "fj", "gl", "gl2"])
        #expect(SettingsLogic.gitOAuthApps([GitAppSummary(id: "ado", kind: .azureDevOps, baseUrl: "https://dev.azure.com/sand", clientId: "e")], kinds: kinds).map(\.id) == ["ado"])
        #expect(SettingsLogic.gitOAuthApps(all, kinds: nil).map(\.id) == ["gh", "fj", "gl", "gl2"])
        let gitLabByToken = kinds.map { $0.kind == .gitLab ? GitKindSignIn(kind: .gitLab, label: "GitLab", instance: .optional, methods: [.token]) : $0 }
        #expect(SettingsLogic.gitOAuthApps(all, kinds: gitLabByToken).map(\.id) == ["gh", "fj"])
        // A registered origin is still offered as the host to type, as on the web.
        let form = self.form(apps: all)
        form.choose(.git)
        #expect(form.instances.map(\.id) == ["pg"])
        #expect(form.oAuthHint(server: nil) == nil)
    }

    /// A server from before `/git/kinds`: today's GitHub and Forgejo, with the web form's words.
    @Test func fallsBackOnGitHubAndForgejo() {
        let form = form(kinds: nil)
        #expect(form.services.map(\.kind) == [.gitHub, .forgejo])
        form.choose(.gitLab)
        #expect(form.kind == .gitHub)
        #expect(form.scopes.hasPrefix("A classic token needs repo (and workflow to push changes to workflow files)."))
        form.choose(.forgejo)
        #expect(form.instances.map(\.id) == ["fj"])
        form.token = "f"
        #expect(form.problem == "Enter the Forgejo instance's URL.")
    }

    /// A GitLab replacement keeps its instance; one whose kind the list lacks still works from the row.
    @Test func replacesAGitLabTokenOnItsInstance() {
        let row = GitConnectionSummary(id: "c", kind: .gitLab, baseUrl: "https://gitlab.com", username: "u", trouble: "x", credential: .token)
        let form = form(replacing: row)
        #expect(form.locked && form.kind == .gitLab)
        #expect(form.baseUrl == "https://gitlab.com")
        form.token = "glpat-new"
        #expect(form.request == ConnectGitTokenRequest(kind: .gitLab, baseUrl: "https://gitlab.com", token: "glpat-new"))

        let older = self.form(kinds: nil, replacing: row)
        #expect(older.kind == .gitLab)
        #expect(older.asksForInstance)
        older.token = "glpat-new"
        #expect(older.request?.baseUrl == "https://gitlab.com")
    }
}

@Suite struct StubGitLabTests {
    let server = StubServer()
    var seam: Seam { Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server) }

    func connect(_ baseUrl: String?, _ token: String) async throws -> ConnectGitTokenResult {
        try await seam.connectGitToken(ConnectGitTokenRequest(kind: .gitLab, baseUrl: baseUrl, token: token))
    }

    @Test func describesItsKinds() async throws {
        let kinds = try #require(try await seam.gitKinds())
        #expect(kinds.map(\.kind) == [.gitHub, .forgejo, .tangled, .gitLab, .azureDevOps, .git])
        #expect(kinds.map(\.instance) == [.fixed, .required, .fixed, .optional, .required, .required])
        #expect((kinds[5].label, kinds[5].username, kinds[5].capabilities, kinds[5].defaultInstance) == ("Git", .required, [], nil))
        #expect(kinds[2].methods == [.appPassword])
        #expect(try await seam.gitConnections().allSatisfy { $0.capabilities == GitCapabilities.byKind[$0.kind] })
    }

    @Test func connectsGitLabComByDefault() async throws {
        let made = try await connect(nil, "glpat-live")
        let id = try #require(made.id)
        let row = try #require(try await seam.gitConnections().first { $0.id == id })
        #expect((row.kind, row.displayName, row.baseUrl, row.credential) == (.gitLab, "stub · gitlab.com", "https://gitlab.com", .token))
        #expect(row.capabilities == GitCapabilities.byKind[.gitLab])
        #expect(SettingsLogic.gitMeta(row, in: .fixed("2026-12-03T12:00:00Z")).hasPrefix("GitLab · gitlab.com · token"))
        // The same account on the same instance replaces in place, the URL spelt either way.
        #expect(try await connect("https://GitLab.com/", "glpat-again") == ConnectGitTokenResult(id: id))
        #expect(try await connect("https://gitlab.example", "glpat-live").id != nil)
    }

    @Test func refusesWhatTheServerRefuses() async throws {
        #expect(try await connect("http://gitlab.example", "glpat-live").error == StubWorld.gitLabHttpsOnly)
        #expect(try await connect("https://user:pw@gitlab.example", "glpat-live").error
            == "The instance URL is invalid: The instance URL must not contain credentials, a query, or a fragment.")
        #expect(try await connect("https://gitlab.example", "glpat-dead").error == "That token was rejected by GitLab. Check the token and try again.")
        #expect(try await connect(nil, StubWorld.gitLabCloneOnlyToken).error
            == "This token can't reach GitLab's API: it has neither the api nor the read_api scope (it has: read_repository). Create one with the api scope.")
        #expect(try await connect("https://gitlab.internal", "glpat-live").error == StubWorld.gitLabPrivateRefusal("gitlab.internal"))
        #expect(try await connect("https://169.254.169.254", "glpat-live").error == StubWorld.gitLabReservedRefusal("169.254.169.254"))
        #expect(try await seam.connectGitToken(ConnectGitTokenRequest(kind: GitServiceKind(rawValue: 99), token: "x")).error
            == "That kind of git service can't be connected.")
        #expect(try await seam.gitConnections().count == 3)
    }

    /// `GitLabForge.NamesApi`: an `api` segment that is last or followed by `v` and digits.
    @Test func refusesGitLabsApiAddress() async throws {
        for url in ["https://gitlab.example/api", "https://gitlab.example/api/v4", "https://gitlab.example/API/V4",
                    "https://example.com/gitlab/api/v4", "https://gitlab.example/api/v4/projects"] {
            #expect(try await connect(url, "glpat-live").error == StubWorld.gitLabApiUrlRefusal, "\(url)")
        }
        #expect(StubWorld.gitLabApiUrlRefusal == "That is GitLab's API address. Enter the instance's own address without /api or /api/v4 (such as https://gitlab.example.com, or https://example.com/gitlab for an instance under a path).")
        for url in ["https://example.com/gitlab", "https://gitlab.example/apiary", "https://gitlab.example/api/docs", "https://gitlab.example/api/v"] {
            #expect(try await connect(url, "glpat-live").id != nil, "\(url)")
        }
    }
}

@Suite struct StubPlainGitTests {
    let server = StubServer()
    var seam: Seam { Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server) }

    func connect(_ baseUrl: String?, _ token: String = "secret", username: String? = "sand") async throws -> ConnectGitTokenResult {
        try await seam.connectGitToken(ConnectGitTokenRequest(kind: .git, baseUrl: baseUrl, token: token, username: username))
    }

    @Test func connectsARepositoryOrAPrefixAsTheUsername() async throws {
        let made = try #require(try await connect("https://Git.Example:443/team/app.git", " pass word ").id)
        let row = try #require(try await seam.gitConnections().first { $0.id == made })
        #expect((row.kind, row.displayName, row.baseUrl, row.username) == (.git, "sand · git.example/team/app.git", "https://git.example/team/app.git", "sand"))
        #expect(row.capabilities == [])
        let prefix = try #require(try await connect("https://git.example:8443/team/").id)
        let second = try #require(try await seam.gitConnections().first { $0.id == prefix })
        #expect((second.displayName, second.baseUrl) == ("sand · git.example:8443/team", "https://git.example:8443/team/"))
        let host = try #require(try await connect("https://git.example").id)
        #expect(try await seam.gitConnections().first { $0.id == host }?.baseUrl == "https://git.example/")
        // The registered origin may be on the private network, under any path.
        #expect(try await connect("https://git.internal/infra/").id != nil)
    }

    @Test func refusesWithTheServersSentences() async throws {
        let cases: [(String?, String)] = [
            (nil, "Enter the repository's https URL, or a prefix ending in /."),
            ("https://git.example/" + String(repeating: "a", count: 520), "That URL is far too long."),
            ("https://git.example/a b", "The URL may not contain spaces, control characters, backslashes or %-escapes."),
            ("https://git.example/a%2Fb", "The URL may not contain spaces, control characters, backslashes or %-escapes."),
            ("https://git.example\\a", "The URL may not contain spaces, control characters, backslashes or %-escapes."),
            ("http://git.example/a", "Only an https URL can carry a credential: http would send it in the clear."),
            ("https://sand@git.example/a", "Leave the username out of the URL; it has its own field."),
            ("https://git.example/a?x=1", "The URL may not have a query or a fragment."),
            ("https://git.example/a#b", "The URL may not have a query or a fragment."),
            ("https://git.example/a//", "The path has an empty segment."),
            ("https://git.example/a/../b", "The path may not have empty, . or .. segments."),
            ("https://git.example/./b", "The path may not have empty, . or .. segments."),
            ("https://git.example//b", "The path may not have empty, . or .. segments."),
            ("https://GitHub.com/a/b", "github.com has its own kind of connection; connect it as that, not as a plain git host."),
            ("https://team.visualstudio.com/a", "team.visualstudio.com has its own kind of connection; connect it as that, not as a plain git host."),
            ("https://git.lan/a", "'git.lan' resolves to a private, internal or link-local address. Only a host an administrator registered may be on a private network."),
            ("https://169.254.169.254/a", "'169.254.169.254' resolves only to reserved addresses, which a git host may never use."),
        ]
        for (url, sentence) in cases {
            #expect(try await connect(url).error == sentence, "\(url ?? "nil")")
        }
        #expect(try await connect("https://git.example/a", username: nil).error == "Enter the username that goes with the secret.")
        #expect(try await connect("https://git.example/a", username: "a:b").error
            == "That username can't be sent over git's https: it has a colon or control characters in it.")
        #expect(try await connect("https://git.example/a", "  ").error == "Paste the password or token.")
        #expect(try await connect("https://git.example/a", "a\u{7}b").error == "That password has control characters in it, or is far too long.")
        #expect(try await connect("https://git.example:8443/a", "dead").error == "git.example:8443 refused that username and secret. Check both and try again.")
        #expect(try await seam.gitConnections().count == 3)
    }
}

@Suite struct StubAzureDevOpsTests {
    let server = StubServer()
    var seam: Seam { Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server) }

    func connect(_ baseUrl: String?, _ token: String = "pat-live") async throws -> ConnectGitTokenResult {
        try await seam.connectGitToken(ConnectGitTokenRequest(kind: .azureDevOps, baseUrl: baseUrl, token: token))
    }

    /// `AzureDevOpsForgeTests`' accepted forms, each naming one organization.
    @Test func connectsAnOrganizationInAnySpelling() async throws {
        let made = try #require(try await connect("https://dev.azure.com/PowerShell").id)
        let row = try #require(try await seam.gitConnections().first { $0.id == made })
        #expect((row.kind, row.displayName, row.baseUrl, row.credential) == (.azureDevOps, "stub · dev.azure.com/powershell", "https://dev.azure.com/powershell", .token))
        #expect(row.capabilities == GitCapabilities.byKind[.azureDevOps])
        #expect(SettingsLogic.gitMeta(row, in: .fixed("2026-12-03T12:00:00Z")).hasPrefix("Azure DevOps · dev.azure.com/powershell · token"))
        for spelling in [
            "https://dev.azure.com/powershell/", "  https://dev.azure.com/powershell/PowerShell/_git/PSGallery-Cache-Repo  ",
            "https://powershell@dev.azure.com/powershell/PowerShell/_git/PSGallery-Cache-Repo", "https://PowerShell.visualstudio.com/",
            "https://powershell.visualstudio.com/DefaultCollection/PowerShell", "https://DEV.AZURE.COM/powershell",
        ] {
            #expect(try await connect(spelling) == ConnectGitTokenResult(id: made), "\(spelling)")
        }
        #expect(try await connect("https://dev.azure.com/dnceng-public").id != made)
    }

    @Test func refusesWithTheServersSentences() async throws {
        let none = StubWorld.azureNoOrganization
        let cases: [(String?, String)] = [
            (nil, none), ("", none), ("dev.azure.com/powershell", none), ("https://dev.azure.com/", none),
            ("https://dev.azure.com/-bad", none), ("https://dev.azure.com/a_b", none), ("https://dev.azure.com/%2e%2e", none),
            ("https://dev.azure.com\\powershell", none), ("ftp://dev.azure.com/powershell", none),
            ("https://vs-ssh.visualstudio.com/", none), ("https://user:pw@powershell.visualstudio.com/", none),
            ("http://dev.azure.com/powershell", StubWorld.azureHttpsOnly),
            ("https://dev.azure.com:8443/powershell", StubWorld.azureServerRefusal("dev.azure.com:8443")),
            ("https://tfs.example.com/tfs/DefaultCollection", StubWorld.azureServerRefusal("tfs.example.com")),
            ("https://dev.azure.com.evil.example/powershell", StubWorld.azureServerRefusal("dev.azure.com.evil.example")),
            ("https://evil.example/dev.azure.com/powershell", StubWorld.azureServerRefusal("evil.example")),
            ("https://a.b.visualstudio.com/", StubWorld.azureServerRefusal("a.b.visualstudio.com")),
            ("https://someone@dev.azure.com/powershell", "Leave the user name out of the organization's URL."),
        ]
        for (url, sentence) in cases {
            #expect(try await connect(url).error == sentence, "\(url ?? "nil")")
        }
        #expect(StubWorld.azureServerRefusal("x").hasSuffix("Azure DevOps Server (on your own servers) is not supported yet; only organizations on dev.azure.com (or their older visualstudio.com addresses) are."))
        #expect(try await connect("https://dev.azure.com/sand", "pat-dead").error
            == "The organization sand refused that token. Check that it was created in sand (or for all organizations), is not expired or revoked, and try again.")
        #expect(try await connect("https://dev.azure.com/sand", StubWorld.azureAnonymousToken).error
            == "The organization sand answered as if no token had been given: it does not accept this one.")
        #expect(try await connect("https://dev.azure.com/sand", "  ").error == "Paste a token.")
        #expect(try await seam.gitConnections().count == 3)
    }
}
