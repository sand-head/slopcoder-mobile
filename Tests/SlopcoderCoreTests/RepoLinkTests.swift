// Repo links: the wire (against the server's own output, `Fixtures/repo-links.json`,
// a byte-for-byte copy of the slopcoder repo's `tests/fixtures/repo-links.json`),
// the seam's seven routes, what the app says — above all that nothing but a
// read `passing` looks like a pass — the models behind the banner, the
// Connections rows and the CI page, and the stub.

import Foundation
import Testing
@testable import SlopcoderCore

/// The fixture, decoded by the app's own types.
private struct RepoLinksFixture: Decodable {
    var links: [RepoLinkSummary]
    var updateRefused: RepoLinkResult
    var updated: RepoLinkResult
    var suggestions: RepoLinkSuggestions
    var ci: [String: LinkedCiStatus]

    static func load() throws -> RepoLinksFixture {
        try Wire.decode(RepoLinksFixture.self, from: fixture("repo-links.json"))
    }
}

private func seam(_ transport: HTTPTransport) -> Seam { Seam(baseUrl: "https://s", apiKey: "slop_k", transport: transport) }

private func stubSeam(_ server: StubServer) -> Seam {
    Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server)
}

@Suite struct RepoLinkWireTests {
    @Test func decodesTheServersLinks() throws {
        let f = try RepoLinksFixture.load()
        #expect(f.links.count == 1)
        let link = f.links[0]
        #expect(link == RepoLinkSummary(
            id: "019ad000-0000-7000-8000-000000000001",
            codeRepoUrl: "https://git.sand.town/sand_head/slopcoder-mobile", codeHost: "git.sand.town",
            peerRepoUrl: "https://github.com/sand-head/slopcoder-mobile", peerHost: "github.com",
            kind: .mirror, source: .forgeDeclared, ciCounts: .peerOnly, writeBack: true, writeBackAvailable: true,
            confirmedAt: "2026-12-02T10:00:00+00:00", problem: nil
        ))
        #expect([link.kind.isKnown, link.source.isKnown, link.ciCounts.isKnown] == [true, true, true])
        #expect(f.updated == RepoLinkResult(link: link, error: nil))
        #expect(f.updateRefused == RepoLinkResult(link: nil, error: "ciCounts must be both, peerOnly or codeHostOnly."))
    }

    @Test func decodesTheServersSuggestions() throws {
        let s = try RepoLinksFixture.load().suggestions
        #expect(s.codeRepoUrl == "https://git.sand.town/sand_head/slopcoder-mobile")
        #expect(s.suggestions == [RepoLinkSuggestion(
            codeRepoUrl: "https://git.sand.town/sand_head/slopcoder-mobile",
            peerRepoUrl: "https://gitlab.com/sand-head/slopcoder-mobile", peerHost: "gitlab.com",
            source: .gitRemote, connectionAvailable: false,
            note: "Connect gitlab.com under Settings › Connections to link it."
        )])
        #expect(s.notes == ["Forgejo lists a repository's push mirrors only to its administrators; only the checkout's remotes were looked at."])
    }

    @Test func decodesTheFourCiSamples() throws {
        let ci = try RepoLinksFixture.load().ci
        #expect(Set(ci.keys) == Set(StubWorld.LinkedCiSample.allCases.filter { $0 != .noCiOnTheCodeHost }.map(\.rawValue)))
        for status in ci.values {
            #expect(status.repo == "slopcoder-mobile")
            #expect(status.sha == "efe5f7dd81905391990e8cb3b6738a2a14b929b7")
            #expect(status.writeBack == nil)
            #expect(status.hosts.map(\.role) == [.codeHost, .peer])
            #expect(status.hosts.map(\.host) == ["git.sand.town", "github.com"])
            #expect(status.verdict.isKnown)
        }
        let green = try #require(ci["allGreenOnTheMirrorCountedOnly"])
        #expect(green.verdict == .passing)
        #expect((green.hosts[0].counted, green.hosts[0].answer, green.hosts[0].runs.first?.result) == (false, .failing, .failure))
        #expect(green.hosts[1].runs == [LinkedCiRun(
            id: "46770266177", number: "138", pipeline: "ci", trigger: "push", state: .completed, result: .success,
            webUrl: "https://github.com/sand-head/slopcoder-mobile/actions/runs/46770266177"
        )])

        let behind = try #require(ci["mirrorBehind"])
        #expect(behind.verdict == .incomplete)
        #expect((behind.hosts[1].state, behind.hosts[1].answer) == (.notMirrored, .notMirrored))
        #expect(behind.hosts[1].detail == "github.com has no commit efe5f7dd81905391990e8cb3b6738a2a14b929b7 yet.")
        #expect(behind.hosts[1].mirror == LinkedMirrorInfo(
            lastSyncedAt: "2026-12-02T08:00:00+00:00", lastError: nil, interval: "8h0m0s", syncOnCommit: true
        ))

        #expect(ci["bothCountedOneFails"]?.verdict == .failing)
        let unreachable = try #require(ci["mirrorUnreachable"])
        #expect((unreachable.verdict, unreachable.hosts[1].state) == (.incomplete, .unavailable))
        #expect(unreachable.hosts[1].detail == "Couldn't reach GitHub: connection refused (scripted)")
    }

    /// A word a newer server adds is kept as it came and reads as unknown; a
    /// value of the wrong type is unknown too. Neither fails the document.
    @Test func keepsUnknownWords() throws {
        let text = #"""
        {"repo":"r","sha":"s","verdict":"flaky","writeBack":"posted","hosts":[
          {"host":"h","repo":"o/r","role":"buildFarm","counted":true,"state":"rateLimited","answer":"passing",
           "runs":[{"id":"1","pipeline":"p","trigger":"t","state":"paused","result":"vanished"}],
           "statuses":[],"checks":[],"deployments":[]},
          {"host":"h2","repo":"o/r","role":7,"counted":true,"state":null,"answer":3}
        ]}
        """#
        let status = try Wire.decode(LinkedCiStatus.self, from: Data(text.utf8))
        #expect(status.verdict == LinkedCiAnswer(rawValue: "flaky"))
        #expect(!status.verdict.isKnown)
        let host = status.hosts[0]
        #expect((host.role.rawValue, host.state.rawValue, host.answer) == ("buildFarm", "rateLimited", .passing))
        #expect((host.runs[0].state.rawValue, host.runs[0].result?.rawValue) == ("paused", "vanished"))
        let odd = status.hosts[1]
        #expect((odd.role.rawValue, odd.state.rawValue, odd.answer.rawValue) == ("", "", ""))
        #expect(odd.runs.isEmpty && odd.deployments.isEmpty && odd.mirror == nil)

        let link = try Wire.decode(RepoLinkSummary.self, from: Data(#"{"id":"x","kind":"fork","source":"guessed","ciCounts":"weekends"}"#.utf8))
        #expect((link.kind.rawValue, link.source.rawValue, link.ciCounts.rawValue) == ("fork", "guessed", "weekends"))
        #expect(!link.kind.isKnown && !link.source.isKnown && !link.ciCounts.isKnown)
        // And goes back out as it came.
        #expect(JSONValue.parse(try Wire.encode(UpdateRepoLinkRequest(ciCounts: link.ciCounts))) == ["ciCounts": "weekends"])
    }

    @Test func writesTheRequestsTheServerBinds() throws {
        #expect(JSONValue.parse(try Wire.encode(ConfirmRepoLinkRequest(codeRepoUrl: "https://a/o/r", peerRepoUrl: "https://b/o/r", source: .gitRemote)))
            == ["codeRepoUrl": "https://a/o/r", "peerRepoUrl": "https://b/o/r", "source": "gitRemote"])
        #expect(JSONValue.parse(try Wire.encode(DismissRepoLinkRequest(codeRepoUrl: "https://a/o/r", peerRepoUrl: "https://b/o/r")))
            == ["codeRepoUrl": "https://a/o/r", "peerRepoUrl": "https://b/o/r"])
        // A field left nil is left out, so the server leaves it as it is.
        #expect(JSONValue.parse(try Wire.encode(UpdateRepoLinkRequest(writeBack: false))) == ["writeBack": false])
        #expect(JSONValue.parse(try Wire.encode(UpdateRepoLinkRequest(ciCounts: .codeHostOnly))) == ["ciCounts": "codeHostOnly"])
    }
}

@Suite struct RepoLinkSeamTests {
    @Test func listsLinksForARepository() async throws {
        let transport = FakeTransport(.json(200, "[]"))
        #expect(try await seam(transport).repoLinks().isEmpty)
        #expect(try await seam(transport).repoLinks(repo: "https://git.sand.town/a b").isEmpty)
        #expect(transport.url(0) == "https://s/api/seam/repo-links")
        #expect(transport.url(1) == "https://s/api/seam/repo-links?repo=https%3A%2F%2Fgit.sand.town%2Fa%20b")
        #expect(try await seam(FakeTransport(.json(404))).repoLinks().isEmpty)
    }

    @Test func decidesAndPassesARefusalThrough() async throws {
        let transport = FakeTransport(.json(200, #"{"link":null,"error":"gitlab.com has no CI this can read."}"#))
        let request = ConfirmRepoLinkRequest(codeRepoUrl: "https://a/o/r", peerRepoUrl: "https://gitlab.com/o/r", source: .gitRemote)
        #expect(try await seam(transport).confirmRepoLink(request) == RepoLinkResult(error: "gitlab.com has no CI this can read."))
        #expect((transport.method(0), transport.url(0)) == ("POST", "https://s/api/seam/repo-links"))
        #expect(transport.body(0)["source"] == "gitRemote")

        transport.reset(.json(200, #"{"link":null,"error":null}"#))
        #expect(try await seam(transport).dismissRepoLink(DismissRepoLinkRequest(codeRepoUrl: "https://a/o/r", peerRepoUrl: "https://b/o/r")) == RepoLinkResult())
        #expect((transport.method(0), transport.url(0)) == ("POST", "https://s/api/seam/repo-links/dismiss"))

        let old = try await seam(FakeTransport(.json(404))).confirmRepoLink(request)
        #expect(old == RepoLinkResult(error: Seam.noRepoLinks))
    }

    @Test func updatesAndDeletesByIdWithAGoneLinkAsNil() async throws {
        let transport = FakeTransport(.json(200, #"{"link":{"id":"l"},"error":null}"#))
        let updated = try await seam(transport).updateRepoLink("l", UpdateRepoLinkRequest(ciCounts: .both))
        #expect(updated?.link?.id == "l")
        #expect((transport.method(0), transport.url(0), transport.body(0)) == ("PATCH", "https://s/api/seam/repo-links/l", ["ciCounts": "both"]))
        #expect(try await seam(FakeTransport(.json(404))).updateRepoLink("l", UpdateRepoLinkRequest(writeBack: true)) == nil)

        let deleting = FakeTransport(.json(204))
        #expect(try await seam(deleting).deleteRepoLink("l"))
        #expect((deleting.method(0), deleting.url(0)) == ("DELETE", "https://s/api/seam/repo-links/l"))
        #expect(try await seam(FakeTransport(.json(404))).deleteRepoLink("l") == false)
    }

    @Test func asksASessionForSuggestionsAndCi() async throws {
        let transport = FakeTransport(.json(200, #"{"codeRepoUrl":"c","suggestions":[],"notes":["n"]}"#))
        #expect(try await seam(transport).repoLinkSuggestions("s-1", repo: "slop coder")?.notes == ["n"])
        #expect(try await seam(transport).repoLinkSuggestions("s-1", repo: nil) != nil)
        #expect(transport.url(0) == "https://s/api/seam/sessions/s-1/repo-links/suggestions?repo=slop%20coder")
        #expect(transport.url(1) == "https://s/api/seam/sessions/s-1/repo-links/suggestions")
        #expect(try await seam(FakeTransport(.json(404))).repoLinkSuggestions("s-1", repo: nil) == nil)

        let sha = String(repeating: "a", count: 40)
        let ci = FakeTransport(.json(200, #"{"repo":"r","sha":"s","verdict":"passing","hosts":[]}"#))
        #expect(try await seam(ci).linkedCi("s-1", repo: "r", sha: sha)?.verdict == .passing)
        #expect(try await seam(ci).linkedCi("s-1", repo: nil) != nil)
        #expect(ci.url(0) == "https://s/api/seam/sessions/s-1/repo-links/ci?repo=r&sha=\(sha)")
        #expect(ci.url(1) == "https://s/api/seam/sessions/s-1/repo-links/ci")
        #expect(try await seam(FakeTransport(.json(404))).linkedCi("s-1", repo: "r") == nil)
    }

    @Test func refusesASha() async throws {
        #expect(Seam.isCommitSha(String(repeating: "F", count: 64)))
        for bad in ["", "abc", String(repeating: "g", count: 40), String(repeating: "a", count: 41), String(repeating: "١", count: 40)] {
            #expect(!Seam.isCommitSha(bad), "\(bad)")
        }
        // Not sent at all…
        let transport = FakeTransport(.json(200, "{}"))
        await #expect(throws: SeamError(status: 400, message: Seam.notASha)) {
            _ = try await seam(transport).linkedCi("s-1", repo: nil, sha: "HEAD")
        }
        #expect(transport.calls.isEmpty)
        // …and the server's 400 reads the same.
        await #expect(throws: SeamError(status: 400, message: Seam.notASha)) {
            _ = try await seam(FakeTransport(.json(400))).linkedCi("s-1", repo: nil, sha: String(repeating: "a", count: 40))
        }
    }
}

@Suite struct RepoLinkWordsTests {
    let context = TimeContext.fixed("2026-12-03T12:00:00Z")

    @Test func wordsEveryVerdict() {
        let words = LinkedCiAnswer.allKnown.map(RepoLinkWords.answerTitle)
        #expect(words == ["Failing", "Waiting for approval", "Incomplete", "Passing", "No CI ran", "Not mirrored yet", "Unavailable", "No CI of its own"])
        #expect(RepoLinkWords.answerTitle(LinkedCiAnswer(rawValue: "flaky")) == "Unknown (flaky)")
        #expect(RepoLinkWords.answerTitle(LinkedCiAnswer(rawValue: "")) == "Unknown")
    }

    /// The rule: green is `passing` and nothing else.
    @Test func onlyPassingIsAPass() {
        for answer in LinkedCiAnswer.allKnown + [LinkedCiAnswer(rawValue: "flaky"), LinkedCiAnswer(rawValue: "")] {
            #expect((RepoLinkWords.tone(answer) == .pass) == (answer == .passing), "\(answer.rawValue)")
        }
        #expect(RepoLinkWords.tone(.notMirrored) == .pending)
        #expect(RepoLinkWords.tone(.unavailable) == .pending)
        #expect(RepoLinkWords.tone(.failing) == .fail)
        #expect(RepoLinkWords.tone(.noneRan) == .none)
        #expect(RepoLinkWords.icon(.pass) == "circle-check")
        #expect([LinkedCiTone.fail, .pending, .none].allSatisfy { RepoLinkWords.icon($0) != "circle-check" })
    }

    /// A host that wasn't read is what its state says, whatever its answer claims.
    @Test func aHostNotReadIsNeverAPass() {
        for state in [LinkedCiHostState.notMirrored, .unavailable, LinkedCiHostState(rawValue: "rateLimited"), LinkedCiHostState(rawValue: "")] {
            let host = LinkedCiHost(host: "github.com", state: state, answer: .passing)
            #expect(RepoLinkWords.hostTone(host) != .pass, "\(state.rawValue)")
            #expect(RepoLinkWords.answerTitle(RepoLinkWords.hostAnswer(host)) != "Passing")
        }
        #expect(RepoLinkWords.hostAnswer(LinkedCiHost(state: .notMirrored, answer: .passing)) == .notMirrored)
        #expect(RepoLinkWords.hostAnswer(LinkedCiHost(state: .unavailable, answer: .passing)) == .unavailable)
        #expect(RepoLinkWords.hostTone(LinkedCiHost(state: .read, answer: .passing)) == .pass)
    }

    /// A code host with no CI of its own (`noCi`, never counted) is neutral,
    /// and leaves the verdict to its peers: a passing mirror is still a pass.
    @Test func aCodeHostWithNoCiOfItsOwnIsNeutral() {
        let status = StubWorld.linkedCi(.noCiOnTheCodeHost)
        let plain = status.hosts[0]
        #expect((plain.role, plain.counted, plain.state, plain.answer) == (.codeHost, false, .noCi, .noCi))
        #expect(RepoLinkWords.hostTitle(plain) == "No CI of its own")
        #expect(RepoLinkWords.hostTone(plain) == .none)
        #expect(RepoLinkWords.icon(RepoLinkWords.hostTone(plain)) == "info")
        #expect(RepoLinkWords.hostMeta(plain) == "code host · not counted")
        #expect(plain.detail == "It is a plain git remote, with no CI of its own.")
        #expect(RepoLinkWords.shownVerdict(status) == .passing)
        #expect(RepoLinkWords.countedLine(status) == "Counting github.com only.")
        // Even marked counted, it doesn't make a pass incomplete; an unread counted host still does.
        var marked = status
        marked.hosts[0].counted = true
        #expect(RepoLinkWords.shownVerdict(marked) == .passing)
        marked.hosts.append(LinkedCiHost(host: "c", counted: true, state: .unavailable, answer: .passing))
        #expect(RepoLinkWords.shownVerdict(marked) == .incomplete)
        // The words decode, and a read host's `noneRan` is still "No CI ran".
        #expect(LinkedCiAnswer.noCi.isKnown && LinkedCiHostState.noCi.isKnown)
        #expect(RepoLinkWords.hostTitle(LinkedCiHost(counted: false, state: .read, answer: .noneRan, detail: "x")) == "No CI ran")
    }

    /// A `passing` verdict over a counted host that wasn't read is shown as incomplete.
    @Test func aVerdictOverAnUnreadHostIsNeverAPass() {
        let status = LinkedCiStatus(verdict: .passing, hosts: [
            LinkedCiHost(host: "a", counted: true, state: .read, answer: .passing),
            LinkedCiHost(host: "b", counted: true, state: .unavailable, answer: .passing),
        ])
        #expect(RepoLinkWords.shownVerdict(status) == .incomplete)
        #expect(RepoLinkWords.verdictTone(status) == .pending)
        // A host that isn't counted doesn't hold it back.
        var uncounted = status
        uncounted.hosts[1].counted = false
        #expect(RepoLinkWords.shownVerdict(uncounted) == .passing)
        #expect(RepoLinkWords.shownVerdict(LinkedCiStatus(verdict: LinkedCiAnswer(rawValue: "great"))).rawValue == "great")
        #expect(RepoLinkWords.verdictTone(LinkedCiStatus(verdict: LinkedCiAnswer(rawValue: "great"))) == .pending)
    }

    @Test func readsTheFixtureSamples() throws {
        let ci = try RepoLinksFixture.load().ci
        let green = try #require(ci["allGreenOnTheMirrorCountedOnly"])
        #expect(RepoLinkWords.verdictTone(green) == .pass)
        #expect(RepoLinkWords.countedLine(green) == "Counting github.com only.")
        #expect(RepoLinkWords.hostMeta(green.hosts[0]) == "code host · not counted · read")
        #expect(RepoLinkWords.hostTone(green.hosts[0]) == .fail)
        #expect(RepoLinkWords.runLine(green.hosts[0].runs[0]) == "#171 ci.yml · push · failure")

        let behind = try #require(ci["mirrorBehind"])
        #expect(RepoLinkWords.answerTitle(RepoLinkWords.shownVerdict(behind)) == "Incomplete")
        #expect(RepoLinkWords.verdictTone(behind) == .pending)
        #expect(RepoLinkWords.hostMeta(behind.hosts[1]) == "mirror · counted · not mirrored yet")
        #expect(RepoLinkWords.answerTitle(RepoLinkWords.hostAnswer(behind.hosts[1])) == "Not mirrored yet")
        #expect(RepoLinkWords.hostTone(behind.hosts[1]) == .pending)
        #expect(RepoLinkWords.mirrorLine(try #require(behind.hosts[1].mirror), in: context)
            == "push mirror · last synced 2026-12-02 08:00 · every 8h0m0s · syncs on push")
        #expect(RepoLinkWords.countedLine(behind) == "Counting git.sand.town and github.com.")

        let failing = try #require(ci["bothCountedOneFails"])
        #expect(RepoLinkWords.verdictTone(failing) == .fail)
        let unreachable = try #require(ci["mirrorUnreachable"])
        #expect(RepoLinkWords.verdictTone(unreachable) == .pending)
        #expect(RepoLinkWords.hostMeta(unreachable.hosts[1]) == "mirror · counted · unavailable")
        #expect(RepoLinkWords.hostTone(unreachable.hosts[1]) == .pending)
    }

    /// Only an absolute http(s) URL is opened, whatever the server sent.
    @Test func opensOnlyHttpLinks() {
        #expect(RepoLinkWords.openable("https://github.com/o/r/actions/runs/1")?.host == "github.com")
        #expect(RepoLinkWords.openable("http://forge.internal:3000/o/r")?.host == "forge.internal")
        for bad in [nil, "", "javascript:alert(1)", "/o/r/actions", "file:///etc/passwd", "slopcoder://settings", "https://", "mailto:a@b"] as [String?] {
            #expect(RepoLinkWords.openable(bad) == nil, "\(bad ?? "nil")")
        }
    }

    @Test func wordsRunsChecksAndDeployments() {
        #expect(RepoLinkWords.runLine(LinkedCiRun(id: "9", pipeline: "", trigger: "", state: .running)) == "run 9 · running")
        #expect(RepoLinkWords.runTone(LinkedCiRun(id: "9", state: .running)) == .pending)
        #expect(RepoLinkWords.runOutcome(LinkedCiRun(id: "9", result: .timedOut)) == "timed out")
        #expect(RepoLinkWords.runTone(LinkedCiRun(id: "9", result: LinkedCiRunResult(rawValue: "odd"))) == .pending)
        #expect(RepoLinkWords.runTone(LinkedCiRun(id: "9", result: .success)) == .pass)
        #expect(RepoLinkWords.checkLine(LinkedCiCheck(name: "lint", state: "success", description: "Woodpecker")) == "lint · success — Woodpecker")
        #expect(RepoLinkWords.deploymentLine(LinkedDeployment(environment: "production", state: "success", at: "2026-12-02T10:00:00+00:00"), in: context)
            == "production · success · 2026-12-02 10:00")
    }

    @Test func wordsTheOfferAsTheWebDoes() throws {
        let unavailable = try RepoLinksFixture.load().suggestions.suggestions[0]
        #expect(RepoLinkWords.offer(unavailable, repo: "slopcoder-mobile")
            == "gitlab.com/sand-head/slopcoder-mobile looks like a mirror of slopcoder-mobile. Connect gitlab.com under Settings › Connections to link it.")
        var available = unavailable
        available.connectionAvailable = true
        available.note = nil
        #expect(RepoLinkWords.offer(available, repo: nil)
            == "gitlab.com/sand-head/slopcoder-mobile looks like a mirror of this repository (a remote of the checkout). Link it to see its CI beside this one?")
        available.source = .forgeDeclared
        #expect(RepoLinkWords.offer(available, repo: "r").hasSuffix("of r (its push mirror). Link it to see its CI beside this one?"))
        available.source = RepoLinkSource(rawValue: "telepathy")
        #expect(RepoLinkWords.offer(available, repo: "r").contains("of r. Link it"))
        var noNote = unavailable
        noNote.note = nil
        #expect(RepoLinkWords.offer(noNote, repo: "r").hasSuffix("of r. Connect gitlab.com under Settings › Connections to link it."))
        #expect(RepoLinkWords.linked(unavailable)
            == "Linked gitlab.com/sand-head/slopcoder-mobile. The agent's CI reads now include it; change what counts under Settings › Connections.")
    }

    @Test func wordsARowAsTheWebDoes() throws {
        let link = try RepoLinksFixture.load().links[0]
        #expect(RepoLinkWords.linkName(link) == "git.sand.town/sand_head/slopcoder-mobile → github.com/sand-head/slopcoder-mobile")
        #expect(RepoLinkWords.linkMeta(link, in: context) == "mirror · found as a push mirror · linked 2026-12-02")
        #expect(RepoLinkWords.countOptions(link).map(\.label) == ["count both hosts", "count github.com only", "count git.sand.town only"])
        #expect(RepoLinkWords.countsLabel(RepoLinkCiCounts(rawValue: "weekends"), link) == "counting weekends")
        #expect(RepoLinkWords.writeBackLine(link)
            == "Writes the combined verdict of github.com to git.sand.town as the slopcoder/linked-ci status when the agent reads CI.")
        #expect(RepoLinkWords.writeBackUnavailable(link) == nil)
        var bare = link
        bare.writeBackAvailable = false
        bare.source = .manual
        bare.confirmedAt = nil
        #expect(RepoLinkWords.writeBackUnavailable(bare) == "git.sand.town does not take commit statuses, so there is nothing to write back to.")
        #expect(RepoLinkWords.linkMeta(bare, in: context) == "mirror · added by hand")
        #expect(RepoLinkWords.unlinked(link) == "Unlinked github.com/sand-head/slopcoder-mobile. A session may offer it again.")
        #expect(RepoLinkWords.short("http://x/y") == "http://x/y")
    }

    /// The two repo-link actions say what approving does, not what is posted.
    @Test func headsTheLinkActionsPreviews() {
        #expect(Captions.approvalPreviewLabel("sync_repo_mirror") == "What approving it does — read it before approving")
        #expect(Captions.approvalPreviewLabel("dispatch_ci_workflow") == "What approving it does — read it before approving")
        #expect(Captions.approvalPreviewLabel("create_pull_request") == "What will be posted — read it before approving")
    }

    /// Neither has a card of its own (nor on the web): the generic card, with
    /// its input laid out, under the approval card's preview.
    @Test func drawsTheLinkActionsWithTheGenericCard() {
        let sync = buildProposalCard("sync_repo_mirror", inputJson: #"{"repo":"slopcoder-mobile"}"#)
        #expect(sync.verb == "Sync repo mirror")
        let dispatch = buildProposalCard("dispatch_ci_workflow", inputJson: #"{"repo":"slopcoder-mobile","host":"github.com","workflow":"ci.yml","ref":"main","inputs":{"level":"full"}}"#)
        #expect(dispatch.verb == "Dispatch ci workflow")
        #expect(!dispatch.facets.isEmpty || !dispatch.blocks.isEmpty)
    }
}

@MainActor
@Suite struct RepoLinkModelTests {
    @Test func offersTheStubsSuggestionsOnce() async throws {
        let server = StubServer()
        let offers = RepoLinkOffers(sessionId: StubWorld.idleId, seam: { stubSeam(server) })
        await offers.load(repos: ["slopcoder"])
        #expect(offers.visible.map(\.suggestion.peerHost) == ["gitlab.com", "github.com"])
        #expect(offers.visible.map(\.canLink) == [false, true])
        #expect(offers.shownNotes == StubWorld.repoLinkNotes)
        await offers.load(repos: ["slopcoder"])
        #expect(server.exchanges.filter { $0.path.hasSuffix("/repo-links/suggestions") }.count == 1)

        // No link from one without a connection.
        #expect(await offers.link(offers.visible[0]) == false)
        #expect(!server.exchanges.contains { $0.method == "POST" })

        let github = offers.visible[1]
        #expect(await offers.link(github))
        #expect(offers.notice == RepoLinkWords.linked(github.suggestion))
        #expect(offers.visible.map(\.suggestion.peerHost) == ["gitlab.com"])

        offers.notNow(offers.visible[0])
        #expect(offers.visible.isEmpty)
        #expect(offers.shownNotes.isEmpty)
    }

    @Test func saysNeverAndShowsARefusal() async throws {
        let server = StubServer()
        let offers = RepoLinkOffers(sessionId: StubWorld.runningId, seam: { stubSeam(server) })
        await offers.load(repos: [nil])
        #expect(offers.visible.count == 2)
        // Without a connection to its host the server would refuse a dismissal too.
        #expect(offers.visible[0].canDismiss == false)
        #expect(await offers.never(offers.visible[0]) == false)
        #expect(!server.exchanges.contains { $0.method == "POST" })
        #expect(await offers.never(offers.visible[1]))
        #expect(offers.visible.map(\.suggestion.peerHost) == ["gitlab.com"])
        // The pair is not offered again, by a fresh look either.
        let again = RepoLinkOffers(sessionId: StubWorld.runningId, seam: { stubSeam(server) })
        await again.load(repos: [nil])
        #expect(again.visible.map(\.suggestion.peerHost) == ["gitlab.com"])

        let transport = FakeTransport(
            .json(200, #"{"codeRepoUrl":"c","suggestions":[{"codeRepoUrl":"https://a/o/r","peerRepoUrl":"https://b/o/r","peerHost":"b","source":"gitRemote","connectionAvailable":true}],"notes":[]}"#),
            .json(200, #"{"link":null,"error":"b has no CI this can read."}"#)
        )
        let refusing = RepoLinkOffers(sessionId: "s", seam: { seam(transport) })
        await refusing.load(repos: [nil])
        #expect(await refusing.link(refusing.visible[0]) == false)
        #expect(refusing.error == "b has no CI this can read.")
        #expect(refusing.visible.count == 1)
    }

    /// A directory that isn't attached: the server's note, shown on its own, and nothing to do.
    @Test func showsAnUnattachedDirectorysNoteWithoutActions() async throws {
        let server = StubServer()
        let offers = RepoLinkOffers(sessionId: StubWorld.idleId, seam: { stubSeam(server) })
        await offers.load(repos: [StubWorld.unattachedDirectory])
        #expect(offers.visible.isEmpty)
        #expect(offers.shownNotes == ["\"scratch\" is not one of the session's attached repositories, so no links are suggested for it."])

        // Beside a real repository's offers, both kinds of note show, each once.
        let both = RepoLinkOffers(sessionId: StubWorld.idleId, seam: { stubSeam(server) })
        await both.load(repos: ["slopcoder", StubWorld.unattachedDirectory])
        #expect(both.visible.count == 2)
        #expect(both.shownNotes == StubWorld.repoLinkNotes + offers.shownNotes)
        // An answer without a code repository offers nothing, even if it lists suggestions.
        let transport = FakeTransport(.json(200, #"{"codeRepoUrl":"","suggestions":[{"codeRepoUrl":"","peerRepoUrl":"https://b/o/r","peerHost":"b","source":"gitRemote","connectionAvailable":true}],"notes":["The workspace root is not one of the session's attached repositories, so no links are suggested for it."]}"#))
        let root = RepoLinkOffers(sessionId: "s", seam: { seam(transport) })
        await root.load(repos: [nil])
        #expect(root.visible.isEmpty)
        #expect(root.shownNotes.count == 1)
    }

    @Test func asksAboutAClientSessionsRootOrEachRepository() {
        let client = SessionState(repoNames: ["a"], clientWorkspace: ClientWorkspace())
        #expect(RepoLinkOffers.repos(of: client) == [nil])
        #expect(RepoLinkOffers.repos(of: SessionState(repoNames: ["a", "b"])) == ["a", "b"])
    }

    @Test func managesTheStubsLinks() async throws {
        let server = StubServer()
        let list = RepoLinksList(seam: { stubSeam(server) })
        await list.load()
        let links = try #require(list.links)
        #expect(links.map(\.id) == [StubWorld.repoLinkId, StubWorld.troubledRepoLinkId])

        await list.setCounts(links[0], .both)
        #expect(list.links?[0].ciCounts == .both)
        #expect(list.error == nil)

        // The switch is disabled where write-back is unavailable; asked anyway, it says why, without a call.
        let before = server.exchanges.count
        await list.setWriteBack(links[1], true)
        #expect(list.error == "tangled.org does not take commit statuses, so there is nothing to write back to.")
        #expect(server.exchanges.count == before)

        await list.setWriteBack(links[0], false)
        #expect(list.links?[0].writeBack == false)

        #expect(await list.unlink(links[1]))
        #expect(list.notice == RepoLinkWords.unlinked(links[1]))
        #expect(list.links?.map(\.id) == [StubWorld.repoLinkId])
    }

    @Test func reloadsAfterARefusedOrGoneUpdate() async throws {
        let server = StubServer()
        let list = RepoLinksList(seam: { stubSeam(server) })
        await list.load()
        let link = try #require(list.links?.first)
        await list.setCounts(link, RepoLinkCiCounts(rawValue: "weekends"))
        #expect(list.error == StubWorld.repoLinkCountsRefusal)
        #expect(list.links?.first?.ciCounts == .peerOnly)

        _ = try await stubSeam(server).deleteRepoLink(link.id)
        await list.setCounts(link, .both)
        #expect(list.error == RepoLinkWords.linkGone)
        #expect(list.links?.map(\.id) == [StubWorld.troubledRepoLinkId])
    }

    @Test func readsLinkedCi() async throws {
        let server = StubServer()
        let ci = LinkedCiModel(sessionId: StubWorld.runningId, repo: "slopcoder", seam: { stubSeam(server) })
        await ci.load()
        #expect(ci.status == StubWorld.linkedCi(.mirrorBehind))
        #expect(ci.error == nil)

        let gone = LinkedCiModel(sessionId: StubWorld.idleId, repo: "elsewhere", seam: { stubSeam(server) })
        await gone.load()
        #expect(gone.status == nil)
        #expect(gone.error == LinkedCiModel.notFound)
    }
}

@Suite struct StubRepoLinkTests {
    let server = StubServer()
    var seam: Seam { stubSeam(server) }

    @Test func servesTheFixturesLinkAndSuggestion() async throws {
        let f = try RepoLinksFixture.load()
        let links = try await seam.repoLinks()
        #expect(links.first == f.links[0])
        #expect(links[1].problem != nil && !links[1].writeBackAvailable)
        #expect(try await seam.repoLinks(repo: "https://git.sand.town/sand_head/slopcoder-mobile.git") == f.links)

        let found = try #require(try await seam.repoLinkSuggestions(StubWorld.idleId, repo: "slopcoder"))
        #expect(found.codeRepoUrl == f.suggestions.codeRepoUrl)
        #expect(found.suggestions.first == f.suggestions.suggestions[0])
        #expect(found.notes == f.suggestions.notes)
        #expect(try await seam.repoLinkSuggestions(StubWorld.idleId, repo: "nope") == nil)
        #expect(try await seam.repoLinkSuggestions(StubWorld.idleId, repo: StubWorld.unattachedDirectory)
            == StubWorld.unattachedSuggestions(StubWorld.unattachedDirectory))
        #expect(StubWorld.unattachedSuggestions(nil).notes
            == ["The workspace root is not one of the session's attached repositories, so no links are suggested for it."])
        #expect(try await seam.repoLinkSuggestions("0199aa00-0000-7000-8000-00000000dead", repo: nil) == nil)
    }

    /// Each of the four samples is reachable, exactly as the server wrote it.
    @Test func servesEachCiSample() async throws {
        let f = try RepoLinksFixture.load()
        for sample in StubWorld.LinkedCiSample.allCases {
            let sha = try #require(StubWorld.linkedCiShas[sample])
            let status = try await seam.linkedCi(StubWorld.idleId, repo: "slopcoder", sha: sha)
            // The stub's own sample is not in the fixture.
            #expect(status == (sample == .noCiOnTheCodeHost ? StubWorld.linkedCi(sample) : f.ci[sample.rawValue]), "\(sample)")
        }
        #expect(try await seam.linkedCi(StubWorld.idleId, repo: nil) == f.ci["allGreenOnTheMirrorCountedOnly"])
        #expect(try await seam.linkedCi(StubWorld.runningId, repo: nil) == f.ci["mirrorBehind"])
        #expect(try await seam.linkedCi(StubWorld.idleId, repo: nil, sha: String(repeating: "c", count: 40)) == nil)
        #expect(try await seam.linkedCi(StubWorld.idleId, repo: "nope") == nil)
        // A bad SHA that gets past the app is the server's 400.
        let raw = try await seam.requestRaw("GET", "api/seam/sessions/\(StubWorld.idleId)/repo-links/ci?sha=HEAD", answering: [400])
        #expect(raw.status == 400)
    }

    @Test func updatesAsTheServerDoes() async throws {
        let f = try RepoLinksFixture.load()
        #expect(try await seam.updateRepoLink(StubWorld.repoLinkId, UpdateRepoLinkRequest(ciCounts: RepoLinkCiCounts(rawValue: "weekly"))) == f.updateRefused)
        #expect(try await seam.updateRepoLink(StubWorld.repoLinkId, UpdateRepoLinkRequest(ciCounts: .peerOnly)) == f.updated)
        #expect(try await seam.updateRepoLink(StubWorld.troubledRepoLinkId, UpdateRepoLinkRequest(writeBack: true))
            == RepoLinkResult(error: "The connection for tangled.org is gone or needs a new sign-in."))
        #expect(try await seam.updateRepoLink("019ad000-0000-7000-8000-00000000beef", UpdateRepoLinkRequest(writeBack: true)) == nil)
        #expect(try await seam.deleteRepoLink(StubWorld.troubledRepoLinkId))
        #expect(try await seam.deleteRepoLink(StubWorld.troubledRepoLinkId) == false)
    }

    @Test func decidesAsTheServerDoes() async throws {
        func confirm(_ code: String, _ peer: String) async throws -> RepoLinkResult {
            try await seam.confirmRepoLink(ConfirmRepoLinkRequest(codeRepoUrl: code, peerRepoUrl: peer, source: .gitRemote))
        }
        let code = StubWorld.linkedCodeRepo
        #expect(try await confirm("git@x", "https://github.com/o/r").error == "The repository's address is not an https or ssh repository URL.")
        #expect(try await confirm(code, "nope").error == "The counterpart's address is not an https or ssh repository URL.")
        #expect(try await confirm(code, code + "/").error == "A repository cannot be linked to itself.")
        #expect(try await confirm("https://codeberg.org/o/r", "https://github.com/o/r").error == "No connection of yours serves codeberg.org.")
        #expect(try await confirm(code, "https://gitlab.com/sand-head/slopcoder-mobile").error
            == "No connection of yours serves gitlab.com; add one under Settings › Connections first.")

        // A plain git remote is never the counterpart, only the code host.
        #expect(try await confirm(code, "https://git.internal/sand/slopcoder-mobile").error == StubWorld.plainGitPeerRefusal("git.internal"))
        #expect(StubWorld.plainGitPeerRefusal("h") == "h is a plain git remote with no CI, so it can't be the linked mirror whose CI is read. Link it the other way round: the plain git repository as the code host, a repository with CI as its counterpart.")
        let fromPlain = try #require(try await confirm("https://git.internal/sand/notes", "https://github.com/sand-head/notes").link)
        #expect(!fromPlain.writeBackAvailable)
        #expect(try await seam.deleteRepoLink(fromPlain.id))

        let made = try #require(try await confirm(code, "https://github.com/stub-person/slopcoder-mobile").link)
        #expect((made.source, made.ciCounts, made.writeBack, made.writeBackAvailable) == (.gitRemote, .both, false, true))
        // The request's source is ignored: the server (and the stub) decide it.
        let byHand = try #require(try await seam.confirmRepoLink(ConfirmRepoLinkRequest(
            codeRepoUrl: code, peerRepoUrl: "https://github.com/sand-head/other", source: .forgeDeclared
        )).link)
        #expect(byHand.source == .manual)
        #expect(try await seam.deleteRepoLink(byHand.id))
        #expect(try await seam.repoLinks().count == 3)
        #expect(try await seam.repoLinkSuggestions(StubWorld.idleId, repo: nil)?.suggestions.map(\.peerHost) == ["gitlab.com"])

        // As on the server, a dismissal needs both connections too.
        #expect(try await seam.dismissRepoLink(DismissRepoLinkRequest(codeRepoUrl: code, peerRepoUrl: "https://gitlab.com/sand-head/slopcoder-mobile")).error
            == "No connection of yours serves gitlab.com; add one under Settings › Connections first.")
        // "Never" on a linked pair unlinks it and keeps it from being offered.
        let dismissed = try await seam.dismissRepoLink(DismissRepoLinkRequest(codeRepoUrl: code, peerRepoUrl: made.peerRepoUrl))
        #expect(dismissed == RepoLinkResult())
        #expect(try await seam.repoLinks().count == 2)
        #expect(try await seam.repoLinkSuggestions(StubWorld.idleId, repo: nil)?.suggestions.map(\.peerHost) == ["gitlab.com"])
        // Confirming undoes it.
        #expect(try await confirm(code, made.peerRepoUrl).link != nil)
    }
}
