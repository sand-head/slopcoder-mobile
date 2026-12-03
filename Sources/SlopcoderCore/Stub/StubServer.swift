// The stub's two halves: the REST seam and the hub, in process.
//
// It answers the reads the screens make, records every request, and treats a
// message the way the server would from the outside: the prompt lands in the
// scrollback, the agent answers, the turn closes, and every hub socket watching
// the session is sent the delta. A path it does not know is a 404, as the
// server's own answer to anything it does not route — never a request left
// hanging.

import Foundation

/// One request the stub was asked, and what it answered.
public struct StubExchange: Sendable, Equatable {
    public var method: String
    /// The path under the server, without the query: `api/seam/sessions/`.
    public var path: String
    public var query: [String: String]
    public var status: Int
    public var body: JSONValue?
}

public final class StubServer: HTTPTransport, HubConnecting {
    private struct Session: Sendable {
        var summary: SessionSummary
        var events: [AgentEventEnvelope]
        var state: SessionState { StubWorld.state(summary, nextOrdinal: events.count) }
    }

    private struct State: Sendable {
        var sessions: [String: Session]
        var exchanges: [StubExchange] = []
        var sockets: [StubHubSocket] = []
        var alerts = PlanLimitAlertSettings.default
        /// The storage report has been asked for, so its first measurement has run.
        var storageMeasured = false
        /// Roots whose first scan has been asked for.
        var scannedRoots: Set<String> = []
        var git = StubWorld.gitConnections
        /// How many connections a token has made, for their ids.
        var gitMade = 0
        var repoLinks = StubWorld.RepoLinkBook()
        var connectors = StubConnectorBook(routineId: StubWorld.routineId, sessionId: StubWorld.idleId, runningSessionId: StubWorld.runningId)
    }

    private let state: Locked<State>
    private let base: String
    /// False plays a server from before the Connectors page: every
    /// `connectors/*` route (and the session and routine ones beside them) is a 404.
    public let connectorsPage: Bool

    public init(server: String = StubMode.credential.server, connectors: Bool = true) {
        connectorsPage = connectors
        base = trimTrailingSlashes(server) + "/"
        var sessions: [String: Session] = [:]
        for summary in StubWorld.sessions {
            sessions[summary.id] = Session(
                summary: summary,
                events: summary.id == StubWorld.idleId ? StubWorld.idleEvents : StubWorld.runningEvents
            )
        }
        state = Locked(State(sessions: sessions))
    }

    /// Everything asked so far, oldest first.
    public var exchanges: [StubExchange] { state.withLock { $0.exchanges } }

    // MARK: the seam

    public func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        let url = request.url.hasPrefix(base) ? String(request.url.dropFirst(base.count)) : request.url
        let parts = url.split(separator: "?", maxSplits: 1).map(String.init)
        let path = parts.first ?? ""
        let query = parts.count > 1 ? parseQuery(parts[1]) : [:]
        let body = request.body.flatMap { JSONValue.parse($0) }
        let (status, answer, delta) = route(request.method, path, query, body)
        let kept = Self.withoutSecrets(body)
        state.withLock { $0.exchanges.append(StubExchange(method: request.method, path: path, query: query, status: status, body: kept)) }
        if let delta { broadcast(delta) }
        return HTTPResponse(status: status, body: answer ?? Data())
    }

    /// A request's body as the record keeps it: a pasted token, app
    /// password, channel secret, MCP secret value or sign-in verifier is never
    /// kept, by the stub any more than by the app. The route read it already.
    static func withoutSecrets(_ body: JSONValue?) -> JSONValue? {
        guard case .object(var fields)? = body else { return body }
        var changed = false
        for key in ["token", "appPassword", "appVerifier"] where fields[key] != nil && fields[key] != .null {
            fields[key] = "<redacted>"
            changed = true
        }
        if case .object(var channel)? = fields["channel"], channel["secret"] != nil, channel["secret"] != .null {
            channel["secret"] = "<redacted>"
            fields["channel"] = .object(channel)
            changed = true
        }
        if case .object(var mcp)? = fields["mcp"], case .object(var secrets)? = mcp["secrets"] {
            for name in secrets.keys { secrets[name] = "<redacted>" }
            mcp["secrets"] = .object(secrets)
            fields["mcp"] = .object(mcp)
            changed = true
        }
        return changed ? .object(fields) : body
    }

    /// What the sign-in page does with a begin URL (`StubWebAuthenticator`).
    func browse(_ url: URL) -> StubConnectorBook.Browse {
        let result = state.withLock { $0.connectors.browse(url) }
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        // Recorded as the browser's request, ticket and all: a page load, not the seam.
        state.withLock {
            $0.exchanges.append(StubExchange(method: "GET", path: String((parts?.path ?? "").dropFirst()), query: [:], status: 200, body: nil))
        }
        return result
    }

    private func json<T: Encodable>(_ value: T) -> (Int, Data?, Delta?) {
        // The contract types always encode; a failure here is a bug in this file.
        (200, try? Wire.encode(value), nil)
    }

    private static let none: (Int, Data?, Delta?) = (204, nil, nil)
    private static let missing: (Int, Data?, Delta?) = (404, nil, nil)

    private func route(_ method: String, _ path: String, _ query: [String: String], _ body: JSONValue?) -> (Int, Data?, Delta?) {
        let segments = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        // Geometry is served outside the seam, as on the server.
        if method == "GET", segments.count == 4, segments[0] == "scenes", segments[1] == StubScene.id, segments[2] == "blobs" {
            return StubScene.blob(segments[3]).map { (200, $0, nil) } ?? Self.missing
        }
        guard segments.count >= 2, segments[0] == "api", segments[1] == "seam" else { return Self.missing }
        let rest = Array(segments.dropFirst(2))

        switch (method, rest.first, rest.count) {
        case ("GET", "sessions", 1):
            return json(state.withLock { stored in
                StubWorld.sessions.compactMap { stored.sessions[$0.id]?.summary }
            })
        case ("GET", "sessions", 2) where rest[1] == "recent-repos":
            return json([RecentRepo]())
        case (_, "sessions", _) where rest.count >= 2:
            return session(method, rest[1], Array(rest.dropFirst(2)), query, body)

        case (_, "connectors", _):
            return connectorsPage ? connectors(method, Array(rest.dropFirst()), body) : Self.missing
        case ("GET", "automations", 3) where rest[2] == "connector-check":
            guard connectorsPage else { return Self.missing }
            return state.withLock { stored in
                stored.connectors.grants[rest[1]].map { stored.connectors.check($0) }
            }.map(json) ?? Self.missing
        case ("POST", "automations", 2) where rest[1] == "connector-check":
            guard connectorsPage else { return Self.missing }
            let grants = (body?["grants"].arrayValue ?? []).compactMap { $0.decoded(RoutineConnectorGrant.self) }
            return json(state.withLock { $0.connectors.check(grants) })
        case ("PUT", "automations", 2) where rest[1] == StubWorld.routineId:
            // Only the grants are kept; the rest of the stub's routine is fixed.
            if connectorsPage, let sent = body?["connectorGrants"], sent != .null,
               let refusal = state.withLock({ $0.connectors.saveGrants(rest[1], sent) }) {
                return json(AutomationSaveResult(error: refusal))
            }
            return json(AutomationSaveResult())

        case ("GET", "connections", 2) where rest[1] == "candidates":
            return json(StubWorld.models)
        case ("GET", "connections", 1):
            return json([ConnectionSummary(id: "c1", kind: .anthropic, displayName: "Anthropic", createdAt: StubWorld.morning, enabled: true)])
        case ("GET", "user-config", 2) where rest[1] == "facet-catalog":
            return json(StubWorld.facets)
        case ("GET", "nodes", 1), ("GET", "channels", 1), ("GET", "skills", 1), ("GET", "memory", 1), ("GET", "mcp", 1):
            return json([JSONValue]())
        case ("GET", "git", 2) where rest[1] == "repos":
            return json(GitRepoListing(repos: [GitRepoRow(fullName: "sand/slopcoder", cloneUrl: "https://git.example/sand/slopcoder.git")]))
        case ("GET", "git", 2) where rest[1] == "connections":
            return json(state.withLock { $0.git })
        case ("GET", "git", 2) where rest[1] == "apps":
            return json(StubWorld.gitApps)
        case ("GET", "git", 2) where rest[1] == "kinds":
            return json(StubWorld.gitKinds)
        case ("GET", "git", 2) where rest[1] == "tangled":
            return json(StubWorld.tangledOptions)
        case ("POST", "git", 3) where rest[1] == "connections" && rest[2] == "tangled":
            let request = ConnectTangledRequest(handle: body?["handle"].string ?? "", appPassword: body?["appPassword"].string ?? "")
            return json(state.withLock { stored in
                let (result, after) = StubWorld.connectTangled(request, to: stored.git) {
                    stored.gitMade += 1
                    return String(format: "0199aa00-0000-7000-8000-%012d", 900 + stored.gitMade)
                }
                stored.git = after
                return result
            })
        case ("DELETE", "git", 3) where rest[1] == "connections":
            let removed = state.withLock { stored in
                let before = stored.git.count
                stored.git.removeAll { $0.id == rest[2] }
                return stored.git.count < before
            }
            return removed ? Self.none : Self.missing
        case ("POST", "git", 3) where rest[1] == "connections" && rest[2] == "token":
            // The body as the server binds it: a field missing or of the wrong
            // type is its zero value.
            let request = ConnectGitTokenRequest(
                kind: GitServiceKind(rawValue: body?["kind"].int ?? 0), baseUrl: body?["baseUrl"].string,
                token: body?["token"].string ?? "", username: body?["username"].string
            )
            return json(state.withLock { stored in
                let (result, after) = StubWorld.connectGitToken(request, to: stored.git) {
                    stored.gitMade += 1
                    return String(format: "0199aa00-0000-7000-8000-%012d", 900 + stored.gitMade)
                }
                stored.git = after
                return result
            })
        case ("GET", "repo-links", 1):
            return json(state.withLock { $0.repoLinks.list(repo: query["repo"]) })
        case ("POST", "repo-links", 1):
            return json(state.withLock { stored in
                stored.repoLinks.decide(
                    code: body?["codeRepoUrl"].string ?? "", peer: body?["peerRepoUrl"].string ?? "",
                    source: body?["source"].string, confirm: true, at: StubWorld.later
                )
            })
        case ("POST", "repo-links", 2) where rest[1] == "dismiss":
            return json(state.withLock { stored in
                stored.repoLinks.decide(
                    code: body?["codeRepoUrl"].string ?? "", peer: body?["peerRepoUrl"].string ?? "",
                    source: nil, confirm: false, at: StubWorld.later
                )
            })
        case ("PATCH", "repo-links", 2):
            // A field of the wrong type binds as missing on the server too.
            let result = state.withLock { stored in
                stored.repoLinks.update(rest[1], ciCounts: body?["ciCounts"].string, writeBack: body?["writeBack"].bool)
            }
            return result.map { json($0) } ?? Self.missing
        case ("DELETE", "repo-links", 2):
            return state.withLock { $0.repoLinks.delete(rest[1]) } ? Self.none : Self.missing
        case ("GET", "git-identity", 1):
            return json(GitIdentityPrefs(name: "Stub Person", email: "stub@example.invalid"))
        case ("GET", "protocol", 1):
            return json(ServerProtocol(version: "stub"))
        case ("GET", "session-search", 1):
            return json([SessionSearchHit]())

        case ("GET", "automations", 2) where rest[1] == "status":
            return json(RoutineStatus(
                anyRoutines: true, upcoming: [NextFire(routineId: StubWorld.routineId, name: StubWorld.routine.name, at: "2026-11-28T07:00:00Z")]
            ))
        case ("GET", "automations", 2) where rest[1] == "board":
            return json(RoutineBoard(routines: [RoutineCard(
                id: StubWorld.routineId, name: StubWorld.routine.name, kind: .job, enabled: true, scheduleEnabled: true,
                scheduleSentence: "every weekday at 7am", nextFire: "2026-11-28T07:00:00Z"
            )]))
        case ("GET", "automations", 1):
            return json([StubWorld.routine])
        case ("GET", "automations", 3) where rest[1] == StubWorld.routineId && rest[2] == "detail":
            var routine = StubWorld.routine
            if connectorsPage { routine.connectorGrants = state.withLock { $0.connectors.grants[StubWorld.routineId] } }
            return json(RoutineDetail(routine: routine, scheduleSentence: "every weekday at 7am", notifiesLabel: "this phone"))

        case ("GET", "usage", 2) where rest[1] == "analytics":
            return json(StubWorld.usage(UsageRange.allKnown.first { $0.name == query["range"] } ?? .days30))
        case ("GET", "usage", 2) where rest[1] == "limits":
            return json(StubWorld.limits)
        case ("GET", "usage", 2) where rest[1] == "limit-alerts":
            return json(state.withLock { $0.alerts })
        case ("PUT", "usage", 2) where rest[1] == "limit-alerts":
            let saved = PlanLimitAlertSettings(
                enabled: body?["enabled"].bool ?? true,
                thresholdPercent: PlanLimitWords.clampThreshold(body?["thresholdPercent"].int ?? 80),
                onForecast: body?["onForecast"].bool ?? true
            )
            state.withLock { $0.alerts = saved }
            return json(saved)

        case ("GET", "me", 1):
            return json(StubWorld.me)
        case ("GET", "admin", 3) where rest[1] == "storage" && rest[2] == "tree":
            let root = query["root"] ?? ""
            if let refusal = StubWorld.storagePathRefusal(query["path"] ?? "") { return (400, try? Wire.encode(["value": refusal]), nil) }
            let first = state.withLock { stored in stored.scannedRoots.insert(root).inserted }
            guard let tree = StubWorld.storageTree(root: root, path: query["path"] ?? "", measuring: first || query["refresh"] == "true") else {
                return Self.missing
            }
            return json(tree)
        case ("GET", "admin", 2) where rest[1] == "storage":
            let first = state.withLock { stored in
                defer { stored.storageMeasured = true }
                return !stored.storageMeasured
            }
            // The first read starts the first measurement; a refresh answers the
            // old figures, measuring; the read after either finds it finished.
            if first { return json(StubWorld.firstStorage) }
            return json(StubWorld.storage(measuring: query["refresh"] == "true"))

        case ("GET", "scenes", 3) where rest[1] == "session":
            return json(rest[2] == StubWorld.idleId ? [StubScene.summary] : [])
        case ("GET", "scenes", 3) where rest[1] == StubScene.id && rest[2] == "revisions":
            return json(StubScene.revisions)
        case ("GET", "scenes", 4) where rest[1] == StubScene.id && rest[2] == "revisions":
            return Int(rest[3]).flatMap(StubScene.detail).map(json) ?? Self.missing
        case ("POST", "scenes", 5) where rest[1] == StubScene.id && rest[2] == "revisions" && rest[4] == "restore":
            return json(SceneRestoreResult(error: "The stub server has no modelling engine to restore with."))

        case ("GET", "artifacts", 1):
            return json([StubWorld.artifact])
        case ("GET", "artifacts", 2) where rest[1] == StubWorld.artifactId:
            return json(ArtifactDetail(artifact: StubWorld.artifact, text: "# Why the upload test was flaky\n\nIt raced its own completion handler."))

        default:
            return Self.missing
        }
    }

    /// `connectors/*`, with `rest` after `connectors`.
    private func connectors(_ method: String, _ rest: [String], _ body: JSONValue?) -> (Int, Data?, Delta?) {
        let base = self.base
        func answer<T: Encodable>(_ value: T?) -> (Int, Data?, Delta?) { value.map(json) ?? Self.missing }
        switch (method, rest.first, rest.count) {
        case ("GET", nil, 0):
            return json(state.withLock { $0.connectors.connectors })
        case ("POST", nil, 0):
            return json(state.withLock { $0.connectors.create(body) })
        case ("GET", "directory", 1):
            return json(state.withLock { $0.connectors.directory })
        case ("POST", "oauth", 2) where rest[1] == "start":
            return json(state.withLock { $0.connectors.start(body, base: base) })
        case ("POST", "oauth", 2) where rest[1] == "complete":
            return json(state.withLock { $0.connectors.complete(body) })
        case ("GET", "oauth", 2):
            return answer(state.withLock { $0.connectors.status(rest[1]) })
        case ("GET", _, 1):
            return answer(state.withLock { $0.connectors.detail(rest[0]) })
        case ("PUT", _, 1):
            return answer(state.withLock { $0.connectors.update(rest[0], body) })
        case ("PATCH", _, 1):
            return answer(state.withLock { $0.connectors.patch(rest[0], body) })
        case ("DELETE", _, 1):
            return state.withLock { $0.connectors.delete(rest[0]) } ? Self.none : Self.missing
        case ("POST", _, 2) where rest[1] == "test":
            return answer(state.withLock { $0.connectors.test(rest[0]) })
        case ("POST", _, 3) where rest[1] == "tools" && rest[2] == "reviewed":
            return answer(state.withLock { $0.connectors.markReviewed(rest[0]) })
        case ("POST", _, 3) where rest[1] == "tools" && rest[2] == "preset":
            return answer(state.withLock { $0.connectors.preset(rest[0], body) })
        case ("PATCH", _, 3) where rest[1] == "tools":
            let name = rest[2].removingPercentEncoding ?? rest[2]
            return answer(state.withLock { $0.connectors.setTool(rest[0], name, body) })
        case ("POST", _, 2) where rest[1] == "pair":
            return answer(state.withLock { $0.connectors.pair(rest[0], body?["code"].string ?? "") })
        case ("POST", _, 2) where rest[1] == "unpair":
            return answer(state.withLock { $0.connectors.unpair(rest[0], body?["peerId"].string ?? "") })
        default:
            return Self.missing
        }
    }

    private func session(_ method: String, _ id: String, _ rest: [String], _ query: [String: String], _ body: JSONValue?) -> (Int, Data?, Delta?) {
        guard let current = state.withLock({ $0.sessions[id] }) else { return Self.missing }
        switch (method, rest.first, rest.count) {
        case ("GET", nil, 0):
            return json(current.state)
        case ("GET", "scrollback", 1):
            let from = max(0, Int(query["from"] ?? "0") ?? 0)
            let take = Int(query["take"] ?? "0") ?? 0
            let end = take == 0 ? current.events.count : min(current.events.count, from + take)
            return json(from < end ? Array(current.events[from..<end]) : [])
        case ("POST", "presence", 1), ("POST", "stop", 1):
            return Self.none
        case ("GET", "slash", 1):
            // The connectors fixture's commands, an MCP prompt among them.
            guard connectorsPage else { return json([SlashCommandInfo]()) }
            return json(StubConnectorBook.fixture("slash")["commands"].arrayValue.compactMap { $0.decoded(SlashCommandInfo.self) })
        case ("POST", "slash", 1):
            if body?["input"].string?.jsTrim == "/refresh" { state.withLock { $0.connectors.refresh(id) } }
            return Self.none
        case ("GET", "surface-images", 2):
            // The kept image of the connector surface; any other id is unknown here.
            guard connectorsPage, rest[1] == StubWorld.connectorImageId else { return Self.missing }
            return (200, StubWorld.connectorImagePng, nil)
        case ("GET", "connectors", 1):
            guard connectorsPage else { return Self.missing }
            return state.withLock { $0.connectors.sessions[id] }.map(json) ?? Self.missing
        case ("PATCH", "connectors", 2):
            guard connectorsPage else { return Self.missing }
            return state.withLock { $0.connectors.setSession(id, rest[1], body) }.map(json) ?? Self.missing
        case ("GET", "content", 2) where rest[1] == "suggest":
            // A server from before the Connectors page has no content routes either.
            guard connectorsPage else { return Self.missing }
            return json(StubContent.suggest(query["q"] ?? "", limit: Int(query["limit"] ?? "") ?? ContentLimits.maxSuggestions))
        case ("POST", "content", 2) where rest[1] == "resolve":
            guard connectorsPage else { return Self.missing }
            guard let view = StubContent.resolve(body?["ref"].string ?? "") else {
                return (400, try? Wire.encode(["error": StubContent.refusal]), nil)
            }
            return json(view)
        case ("GET", "workspace", 2) where rest[1] == "changes":
            return json([SessionModel.WorkspaceRepo(repo: "slopcoder", branch: "fix-upload-race")])
        case ("GET", "repo-links", 2) where rest[1] == "suggestions":
            // As the server: a directory in the workspace that isn't an attached
            // repository is a 200 saying so; one that isn't there at all is a 404.
            if query["repo"] == StubWorld.unattachedDirectory { return json(StubWorld.unattachedSuggestions(query["repo"])) }
            guard Self.isSessionRepo(query["repo"], of: current) else { return Self.missing }
            return json(state.withLock { $0.repoLinks.suggestions })
        case ("GET", "repo-links", 2) where rest[1] == "ci":
            if let sha = query["sha"], !Seam.isCommitSha(sha) { return (400, nil, nil) }
            guard Self.isSessionRepo(query["repo"], of: current),
                  let status = StubWorld.linkedCi(session: id, sha: query["sha"]) else { return Self.missing }
            return json(status)
        case ("POST", "start", 1):
            return answer(id, prompt: body?["prompt"].string, steering: false)
        case ("POST", "steer", 1):
            // As on the server: there is nothing to steer once the turn is over.
            guard current.summary.status == .running else { return Self.missing }
            return answer(id, prompt: body?["prompt"].string, steering: true)
        case ("POST", "surfaces", 2) where rest[1] == "messages":
            return surfaceMessage(id, body)
        case ("GET", "surfaces", 2):
            // The stub's one surface never changes after it is made.
            let known = rest[1] == StubWorld.surfaceId && current.events.contains { $0.kind == "SurfaceMessages" }
            return json(SurfaceSnapshot(
                surfaceId: rest[1], exists: known, revision: known ? 1 : 0,
                messagesJson: known ? JSONValue.array([StubWorld.surfaceCreate]).serialized() : "[]"
            ))
        default:
            return Self.missing
        }
    }

    /// A `repo` the session has: one of its directories, or none at all.
    private static func isSessionRepo(_ repo: String?, of session: Session) -> Bool {
        guard let repo else { return true }
        return (session.summary.repoNames ?? []).contains(repo)
    }

    /// A press: checked as far as a stub can (the surface, the revision, a
    /// press at all), recorded as the user's turn, answered, closed. Anything
    /// else a renderer sends is an error report, kept and forgotten.
    private func surfaceMessage(_ id: String, _ body: JSONValue?) -> (Int, Data?, Delta?) {
        guard let message = JSONValue.parse(body?["messageJson"].string ?? "") else {
            return json(SurfaceMessageResult(accepted: false, code: "PARSE_ERROR", error: "The message is not JSON."))
        }
        guard case .object(let action)? = message["action"].object.map(JSONValue.object) else {
            return json(SurfaceMessageResult(accepted: true, delivery: "recorded"))
        }
        guard action["surfaceId"] == .string(StubWorld.surfaceId), action["sourceComponentId"] == "go" else {
            return json(SurfaceMessageResult(accepted: false, code: "INVALID_ACTION", error: "There is no such button on that surface."))
        }
        guard body?["revision"].int == 1 else {
            return json(SurfaceMessageResult(accepted: false, code: "STALE_SURFACE", error: "The surface changed since it was drawn."))
        }
        let model = JSONValue.parse(body?["dataModelJson"].string ?? "") ?? [:]
        let delta: Delta? = state.withLock { stored -> Delta? in
            guard var session = stored.sessions[id] else { return nil }
            let first = session.events.count
            let at = Date().ISO8601Format()
            let runs = model["runs"].string ?? A2UINumberText.interpolated(model["runs"])
            let added = [
                StubWorld.event(first, "SurfaceActionReceived", [
                    "surfaceId": .string(StubWorld.surfaceId), "revision": 1, "sourceComponentId": "go", "actionName": "rerun",
                    "label": .string(StubWorld.surfaceButton),
                    "entered": [["field": .string(StubWorld.surfaceFieldLabel), "path": "/runs", "value": .string(runs)]],
                    "leftAsFilled": 0, "contextJson": .string(action["context"]?.serialized() ?? "{}"),
                    "answeredWait": false, "steered": false, "at": .string(at),
                ]),
                StubWorld.event(first + 1, "AssistantText", ["text": .string(StubWorld.reply), "at": .string(at)]),
                StubWorld.event(first + 2, "TurnCompleted", ["durationMs": 900]),
            ]
            session.events += added
            stored.sessions[id] = session
            return Delta(sessionId: id, state: session.state, events: added)
        }
        guard delta != nil else { return Self.missing }
        return (200, try? Wire.encode(SurfaceMessageResult(accepted: true, delivery: "started")), delta)
    }

    /// The prompt lands, the agent answers, the turn closes.
    private func answer(_ id: String, prompt: String?, steering: Bool) -> (Int, Data?, Delta?) {
        guard let prompt, !prompt.isEmpty else { return (400, nil, nil) }
        let delta: Delta? = state.withLock { stored -> Delta? in
            guard var session = stored.sessions[id] else { return nil }
            let first = session.events.count
            let at = Date().ISO8601Format()
            let added = [
                StubWorld.event(first, steering ? "SteeringPrompt" : "UserPrompt", ["text": .string(prompt), "at": .string(at)]),
                StubWorld.event(first + 1, "AssistantText", ["text": .string(StubWorld.reply), "at": .string(at)]),
                StubWorld.event(first + 2, "TurnCompleted", ["durationMs": 1_200]),
            ]
            session.events += added
            stored.sessions[id] = session
            return Delta(sessionId: id, state: session.state, events: added)
        }
        return delta == nil ? Self.missing : (204, nil, delta)
    }

    // MARK: the hub

    struct Delta: Sendable {
        var sessionId: String
        var state: SessionState
        var events: [AgentEventEnvelope]
    }

    public func connect(baseUrl: String, apiKey: String) async throws -> HubSocket {
        let socket = StubHubSocket(server: self)
        state.withLock { $0.sockets.append(socket) }
        return socket
    }

    /// The seed `Subscribe` answers with.
    func seed(_ sessionId: String) -> SessionState? {
        state.withLock { $0.sessions[sessionId]?.state }
    }

    func closed(_ socket: StubHubSocket) {
        state.withLock { $0.sockets.removeAll { $0 === socket } }
    }

    private func broadcast(_ delta: Delta) {
        guard let stateJSON = try? Wire.encode(delta.state), let eventsJSON = try? Wire.encode(delta.events),
              let seed = JSONValue.parse(stateJSON), let events = JSONValue.parse(eventsJSON)
        else { return }
        let frame = JSONValue.object([
            "type": 1,
            "target": "Delta",
            "arguments": [.string(delta.sessionId), seed, events, .null],
        ]).serialized() + String(HubProtocol.separator)
        for socket in state.withLock({ $0.sockets }) where socket.watches(delta.sessionId) { socket.push(frame) }
    }
}

/// One hub connection to the stub: the handshake, `Subscribe` answered with
/// the session's state, and whatever the server pushes after.
final class StubHubSocket: HubSocket {
    private struct State: Sendable {
        var inbox: [String] = []
        var waiter: CheckedContinuation<String, Error>?
        var watching: Set<String> = []
        var closed = false
    }

    private let state = Locked(State())
    private weak let server: StubServer?

    init(server: StubServer) {
        self.server = server
    }

    func watches(_ sessionId: String) -> Bool { state.withLock { $0.watching.contains(sessionId) } }

    func push(_ frame: String) {
        let waiting: CheckedContinuation<String, Error>? = state.withLock { state in
            if state.closed { return nil }
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter
            }
            state.inbox.append(frame)
            return nil
        }
        waiting?.resume(returning: frame)
    }

    func send(_ text: String) async throws {
        if text == HubProtocol.handshake {
            push("{}" + String(HubProtocol.separator))
            return
        }
        for record in HubProtocol.records(text) {
            guard let json = JSONValue.parse(record), json["type"].int == 1 else { continue }
            let id = json["invocationId"].stringValue
            let sessionId = json["arguments"].arrayValue.first?.string ?? ""
            var result = JSONValue.null
            switch json["target"].string {
            case "Subscribe":
                state.withLock { _ = $0.watching.insert(sessionId) }
                if let seed = server?.seed(sessionId), let data = try? Wire.encode(seed), let value = JSONValue.parse(data) {
                    result = value
                }
            case "Unsubscribe":
                state.withLock { _ = $0.watching.remove(sessionId) }
            default:
                break
            }
            push(JSONValue.object(["type": 3, "invocationId": .string(id), "result": result]).serialized() + String(HubProtocol.separator))
        }
    }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let ready: Result<String, Error>? = state.withLock { state in
                if state.closed { return .failure(HubError("The connection was closed.")) }
                if !state.inbox.isEmpty { return .success(state.inbox.removeFirst()) }
                state.waiter = continuation
                return nil
            }
            if let ready { continuation.resume(with: ready) }
        }
    }

    func close() {
        let waiting: CheckedContinuation<String, Error>? = state.withLock { state in
            state.closed = true
            let waiter = state.waiter
            state.waiter = nil
            return waiter
        }
        waiting?.resume(throwing: HubError("The connection was closed."))
        server?.closed(self)
    }
}
