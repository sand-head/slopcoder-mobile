// One session screen's data and work: the live store, the draft and what rides
// with it, the dials, the workspace panel and the session switcher.
//
// The view lays this out and keeps only what is its own — which sheet is open,
// whether the reader is at the end of the transcript, the scroll handle. The
// model outlives an appearance: pushing a review over the session stops the
// store (`close`) and coming back opens it again (`open`), while the draft and
// the photos waiting on it stay, as they did when they were the view's state.

import Foundation
import Observation

@MainActor
@Observable
public final class SessionModel {
    /// One repository in the session's workspace, as `workspace/changes` lists it.
    public struct WorkspaceRepo: Codable, Hashable, Sendable {
        public var repo: String
        public var branch: String?
        public var detached: Bool?
        public var sandboxDown: Bool?
        public var notARepository: Bool?
        public var error: String?

        public init(repo: String, branch: String? = nil, detached: Bool? = nil, sandboxDown: Bool? = nil, notARepository: Bool? = nil, error: String? = nil) {
            self.repo = repo
            self.branch = branch
            self.detached = detached
            self.sandboxDown = sandboxDown
            self.notARepository = notARepository
            self.error = error
        }

        /// What the workspace panel says under the repository's name.
        public var line: String {
            if sandboxDown == true { return "Workspace unavailable" }
            if notARepository == true { return "Not a repository" }
            if let error, !error.isEmpty { return error }
            if let branch, !branch.isEmpty { return "\(detached == true ? "Detached · " : "Branch · ")\(branch)" }
            return "Branch unknown"
        }
    }

    public let sessionId: String

    public private(set) var store: SessionStore?
    public var draft = ""
    public private(set) var pendingImages: [PendingImage] = []
    public private(set) var imageError: String?
    /// Files already uploaded into the workspace, waiting to ride the next prompt.
    public private(set) var pendingFiles: [FileAttachment] = []
    /// Names of the files still uploading, in the order they were picked.
    public private(set) var uploadingFiles: [String] = []
    public private(set) var fileError: String?
    public private(set) var sending = false
    public private(set) var sendError: String?
    public var jumpNotice: String?
    /// Photos and files that a steer could not carry, and are waiting for the next turn.
    public private(set) var photosHeld: String?
    public private(set) var jumpSearching = false
    public private(set) var models: [ModelCandidate] = []
    public private(set) var facets: [FacetOption] = []
    public private(set) var commands: [SlashCommandInfo] = []
    /// The `@` menu, and the labels picked in this draft (see `ContentComposer`).
    public let content: ContentComposer
    /// What the dials say since the screen last opened, ahead of the server.
    public private(set) var options: TurnOptions?
    /// Why the last dial change did not take, said in the panel it was made from.
    public private(set) var dialError: String?
    public private(set) var loadingEarlier = false

    public private(set) var repoDetails: [WorkspaceRepo]?
    public private(set) var repoError: String?
    public var repoUrl = ""
    public private(set) var addingRepo = false
    public private(set) var repoMessage: String?

    public private(set) var directory: [SessionSummary]?
    public private(set) var directoryError: String?
    public var directoryQuery = ""

    @ObservationIgnored private var commandsAsked = false
    /// Where a surface's `openUrl` goes, once its scheme is allowed: the
    /// app's own link handling, so a link to one of its screens opens there.
    @ObservationIgnored public var openLink: (@MainActor (URL) -> Void)? {
        didSet { store?.surfaces.openURL = openLink }
    }
    /// A link pressed on a connector's surface, waiting for the person to see
    /// where it goes before the system browser opens it.
    public var connectorLink: ConnectorLink?
    @ObservationIgnored private let seam: @MainActor () -> Seam?
    @ObservationIgnored private let hub: @MainActor () -> SessionHub?
    @ObservationIgnored private let isActive: @MainActor () -> Bool
    @ObservationIgnored private let feedback: Feedback
    @ObservationIgnored private let storeSleep: SessionHub.Sleep?

    /// `seam` and `hub` are asked each time they are needed, as the screen
    /// asked the app: signing out takes them away mid-screen.
    public init(
        sessionId: String,
        seam: @escaping @MainActor () -> Seam?,
        hub: @escaping @MainActor () -> SessionHub?,
        isActive: @escaping @MainActor () -> Bool = { true },
        feedback: Feedback = .silent,
        storeSleep: SessionHub.Sleep? = nil
    ) {
        self.sessionId = sessionId
        self.seam = seam
        self.hub = hub
        self.isActive = isActive
        self.feedback = feedback
        self.storeSleep = storeSleep
        content = ContentComposer(sessionId: sessionId, seam: seam)
    }

    // MARK: what the screen shows

    public var state: SessionState? { store?.state }
    public var running: Bool { state?.status == .running }
    public var archived: Bool { state?.archivedAt != nil }
    public var parentDriven: Bool { state?.parentSessionId != nil }
    public var title: String { state?.title ?? "Session" }
    public var contextPercent: Int? { TranscriptLayout.contextPercent(state?.lastUsage) }
    public var statusLine: String? { TranscriptLayout.statusLine(state) }

    /// Something is holding the turn until a person answers.
    public var waiting: Bool {
        !(state?.pendingApprovalIds.isEmpty ?? true) || !(state?.pendingQuestionIds.isEmpty ?? true)
    }

    public var subtitle: String {
        var branches: [String: String] = [:]
        for repo in repoDetails ?? [] { if let branch = repo.branch { branches[repo.repo] = branch } }
        return Captions.sessionSubtitle(state?.repoNames ?? [], branches: branches)
    }

    public var rows: [DisplayRow] { TranscriptLayout.rows(store?.items ?? []) }
    public var mentions: [SubSessionMention] { TranscriptLayout.mentions(store?.items ?? []) }
    /// The spinner above the first row: there is history still to load.
    public var showsEarlier: Bool { store?.canLoadEarlier == true || store?.loading == true || store == nil }

    public var composerPlaceholder: String { running ? "Steer this conversation…" : "Message \(title)…" }
    public var composerAction: String { running ? "Steer" : "Send" }
    public var draftIsEmpty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The model an Auto session last routed to, whose dial the panel follows.
    public var routed: (connectionId: String?, modelId: String?)? {
        state?.autoRoute == true ? (state?.connectionId, state?.selectedModel) : nil
    }

    /// The session's dials: what it is running as, and what it was last told.
    public var turnOptions: TurnOptions {
        options ?? state.map(TranscriptLayout.turnOptions) ?? TurnOptions()
    }

    public var dials: TurnDials { TurnDials(options: turnOptions, models: models, routed: routed) }

    public var visibleDirectory: [SessionSummary]? {
        directory?.filter { matchesSession($0, query: directoryQuery) }
    }

    // MARK: lifetime

    /// Open the session's live view, and the catalogs the dials offer. Called
    /// each time the screen appears.
    public func open() async {
        guard let seam = seam(), let hub = hub() else { return }
        store?.stop()
        options = nil
        let opened = storeSleep.map { SessionStore(seam: seam, hub: hub, id: sessionId, sleep: $0, isActive: isActive) }
            ?? SessionStore(seam: seam, hub: hub, id: sessionId, isActive: isActive)
        opened.surfaces.openURL = openLink
        opened.surfaces.openConnectorURL = { [weak self] url, origin in self?.connectorLink = ConnectorLink(url: url, origin: origin) }
        opened.onSurfaceErrors = { [weak self] messages in self?.reportSurfaceErrors(messages) }
        opened.onPublished = { [weak self] in self?.settleQueuedPresses() }
        store = opened
        async let modelList = try? seam.models()
        async let facetList = try? seam.facets()
        await opened.start()
        models = await modelList ?? []
        facets = await facetList ?? []
        if options == nil, let state = opened.state { options = TranscriptLayout.turnOptions(state) }
    }

    /// The screen went: stop watching, and let go of the hub's listener.
    public func close() {
        store?.stop()
        store = nil
    }

    // MARK: the composer

    public func addImages(_ added: [PendingImage], problem: String?) {
        pendingImages = Array((pendingImages + added).prefix(ImageRules.maxImages))
        imageError = problem
    }

    public func removeImage(_ key: String) {
        pendingImages.removeAll { $0.key == key }
        if pendingImages.isEmpty && pendingFiles.isEmpty { photosHeld = nil }
    }

    /// Room left for files, counting the ones still uploading.
    public var fileRoom: Int { FileRules.maxFiles - pendingFiles.count - uploadingFiles.count }

    /// Upload one picked file into the session's workspace, streamed from
    /// `file` on disk. It joins the composer once the server has it; a refusal
    /// is said beside the composer. A `temporary` copy is deleted afterwards,
    /// whatever happened.
    public func attachFile(name: String, file: URL, size: Int64, temporary: Bool = false) async {
        defer { if temporary { try? FileManager.default.removeItem(at: file) } }
        let name = name.isEmpty ? "file" : name
        if fileRoom <= 0 {
            fileError = FileRules.tooMany
            return
        }
        if let problem = FileRules.problem(name: name, size: size) {
            fileError = problem
            return
        }
        guard let seam = seam() else { return }
        fileError = nil
        uploadingFiles.append(name)
        defer { if let at = uploadingFiles.firstIndex(of: name) { uploadingFiles.remove(at: at) } }
        do {
            guard let file = try await seam.upload(sessionId, name: name, file: file) else {
                fileError = "The session did not accept \(name)."
                return
            }
            pendingFiles.append(file)
        } catch {
            fileError = describe(error)
        }
    }

    /// A reason a file could not even be read off the phone, said like a refusal.
    public func refuseFile(_ problem: String) {
        fileError = problem
    }

    public func removeFile(_ path: String) {
        pendingFiles.removeAll { $0.path == path }
        if pendingFiles.isEmpty && pendingImages.isEmpty { photosHeld = nil }
    }

    /// The slash menu's commands, the first time a slash is typed.
    public func loadCommands() {
        guard !commandsAsked, let seam = seam() else { return }
        commandsAsked = true
        let sessionId = self.sessionId
        Task { commands = (try? await seam.slashCommands(sessionId)) ?? [] }
    }

    /// Each dial is its own call: changing the thinking level must not also
    /// re-send an approval mode somebody changed on another device.
    public func apply(_ next: TurnOptions) {
        let previous = options ?? state.map(TranscriptLayout.turnOptions)
        options = next
        dialError = nil
        guard let seam = seam(), let previous else { return }
        let sessionId = self.sessionId
        // The model is not among these: it is chosen for the next turn and
        // travels with it (see `send`), so there is nothing to send or undo.
        Task {
            if next.thinking != previous.thinking {
                do { try await seam.setThinking(sessionId, level: next.thinking) } catch { refused(.thinking, next, previous, error) }
            }
            if next.approval != previous.approval {
                do {
                    try await seam.setApprovalMode(sessionId, SetApprovalRequest(mode: next.approval, useClassifier: true))
                } catch {
                    refused(.approval, next, previous, error)
                }
            }
            if next.facet != previous.facet {
                do { try await seam.setFacet(sessionId, facetName: next.facet) } catch { refused(.facet, next, previous, error) }
            }
        }
    }

    private enum Dial { case thinking, approval, facet }

    /// A dial the server did not take goes back to what the server last said —
    /// unless it has been moved again since — and the panel says so.
    private func refused(_ dial: Dial, _ tried: TurnOptions, _ previous: TurnOptions, _ error: Error) {
        if error is CancellationError { return }
        let server = state.map(TranscriptLayout.turnOptions) ?? previous
        var current = options ?? server
        let why = error is OfflineError ? "the server could not be reached"
            : (error as? SeamError).map { "the server answered \($0.status)" } ?? describe(error)
        switch dial {
        case .thinking:
            if current.thinking == tried.thinking { current.thinking = server.thinking }
            options = current
            dialError = "Thinking was not changed: \(why). It is still \(dials.thinkingLabel)."
        case .approval:
            if current.approval == tried.approval { current.approval = server.approval }
            options = current
            dialError = "Approvals were not changed: \(why). They are still \(dials.approvalLabel)."
        case .facet:
            if current.facet == tried.facet { current.facet = server.facet }
            options = current
            dialError = "The facet was not changed: \(why). It is still \(current.facet ?? "Default")."
        }
        feedback.error()
    }

    public func send() async {
        guard let seam = seam(), let state, !sending, uploadingFiles.isEmpty else { return }
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty { return }
        sending = true
        sendError = nil
        photosHeld = nil
        defer { sending = false }
        do {
            draft = ""
            feedback.confirm()
            // Each picked `@label` still in the text goes as its token `@[label](ref)`.
            var prompt = content.expand(typed)
            if parseSlashCommand(prompt) != nil {
                // The command ran there; only a repo template leaves a prompt to send.
                guard let expanded = try await seam.runSlashCommand(sessionId, input: prompt)?.promptToSend, !expanded.isEmpty else {
                    content.sent()
                    return
                }
                prompt = expanded
            }
            // Steering is refused when the turn has just ended; start one instead.
            if running, try await seam.steer(sessionId, SteerRequest(prompt: prompt)) {
                content.sent()
                // A steer is text only (SteerRequest has no images or files),
                // so they wait for the next turn — said, so they are not a
                // silent no-op.
                photosHeld = Self.photosHeld(pendingImages.count, files: pendingFiles.count)
                return
            }
            let sent = pendingImages
            let sentFiles = pendingFiles
            let started = try await seam.start(sessionId, StartSessionRequest(
                prompt: prompt,
                selection: options?.selection ?? TranscriptLayout.turnOptions(state).selection,
                images: sent.isEmpty ? nil : sent.map(\.attachment),
                files: sentFiles.isEmpty ? nil : sentFiles
            ))
            if !started { throw SeamError(status: 404, message: "The session did not accept the message.") }
            content.sent()
            let keys = Set(sent.map(\.key))
            pendingImages.removeAll { keys.contains($0.key) }
            let paths = Set(sentFiles.map(\.path))
            pendingFiles.removeAll { paths.contains($0.path) }
            imageError = nil
            fileError = nil
        } catch {
            // What was typed comes back, ahead of anything typed since.
            draft = draft.isEmpty ? typed : "\(typed)\n\n\(draft)"
            sendError = describe(error)
            feedback.error()
        }
    }

    static func photosHeld(_ count: Int, files: Int = 0) -> String? {
        switch (count, files) {
        case (0, 0): return nil
        case (1, 0): return "Steering sends text only, so the photo stays here for your next message."
        case (_, 0): return "Steering sends text only, so the \(count) photos stay here for your next message."
        case (0, 1): return "Steering sends text only, so the file stays here for your next message."
        case (0, _): return "Steering sends text only, so the \(files) files stay here for your next message."
        default: return "Steering sends text only, so the \(count + files) attachments stay here for your next message."
        }
    }

    public func stop() {
        feedback.refuse()
        let seam = seam()
        let sessionId = self.sessionId
        Task { _ = try? await seam?.stop(sessionId) }
    }

    // MARK: the transcript

    public func approve(_ requestId: String, _ approved: Bool) {
        if approved { feedback.confirm() } else { feedback.refuse() }
        let seam = seam()
        let sessionId = self.sessionId
        Task { _ = try? await seam?.approve(sessionId, ResolveApprovalRequest(requestId: requestId, approved: approved)) }
    }

    /// Approvals a sub-session is blocked at, carried up to this session.
    public var subSessionApprovals: [SubSessionApproval] { state?.subSessionApprovals ?? [] }

    /// Answer a sub-session's approval from here: against the sub-session,
    /// where the wait lives. Its card leaves when the next state stops listing it.
    public func approveSubSession(_ gate: SubSessionApproval, _ approved: Bool) {
        if approved { feedback.confirm() } else { feedback.refuse() }
        let seam = seam()
        Task { _ = try? await seam?.approve(gate.subSessionId, ResolveApprovalRequest(requestId: gate.requestId, approved: approved)) }
    }

    /// Why the last answer to a question did not take, by request id, in words
    /// for the card; the card keeps its draft, and the question stays pending.
    public private(set) var questionProblems: [String: String] = [:]
    /// Questions whose answer is on its way.
    public private(set) var answeringQuestions: Set<String> = []

    public func answer(_ requestId: String, _ answers: [UserQuestionAnswer]?) {
        feedback.confirm()
        Task { await submitAnswer(requestId, answers) }
    }

    /// Sends an answer (nil dismisses) and says what became of it. A 400 is
    /// the server refusing it (an option it did not offer, two on a
    /// single-choice question): its sentence is shown and nothing was
    /// recorded. A 404 means the question is no longer waiting. Anything else
    /// is said as not sent.
    public func submitAnswer(_ requestId: String, _ answers: [UserQuestionAnswer]?) async {
        guard let seam = seam(), !answeringQuestions.contains(requestId) else { return }
        answeringQuestions.insert(requestId)
        questionProblems[requestId] = nil
        defer { answeringQuestions.remove(requestId) }
        do {
            // False is the 404: answered elsewhere, or no longer waiting. The
            // card follows `pendingQuestionIds`, as it always has.
            _ = try await seam.answer(sessionId, ResolveQuestionRequest(requestId: requestId, answers: answers))
        } catch let error as SeamError where error.status == 400 {
            questionProblems[requestId] = error.fromServer && !error.message.isEmpty
                ? error.message
                : "The server did not accept this answer. Check it and answer again."
            feedback.error()
        } catch is CancellationError {
            return
        } catch is OfflineError {
            questionProblems[requestId] = "Not sent: the server could not be reached. Answer again when you are back online."
            feedback.error()
        } catch {
            questionProblems[requestId] = "Not sent: \(describe(error))"
            feedback.error()
        }
    }

    // MARK: surfaces

    /// Surfaces a `render_ui` call is waiting on.
    public var pendingSurfaceIds: [String] { state?.pendingSurfaceIds ?? [] }

    /// Whether a press can go anywhere: an archived session's surfaces are
    /// closed, and a sub-session's are its parent's agent's business.
    public var canPress: Bool { !archived && !parentDriven }

    /// What the person typed or chose in a surface input, written through its
    /// binding. Returns what changed, for the dependants to redraw.
    @discardableResult
    public func surfaceInput(_ surfaceId: String, node: A2UINodeID, _ value: JSONValue) -> A2UIChangeSet? {
        guard let store else { return nil }
        let changes = store.surfaces.write(surfaceId, node: node, value)
        if changes?.isEmpty == false { store.surfacesChanged() }
        return changes
    }

    /// A press on a surface: the dispatcher's envelope, sent and answered. Not
    /// fire-and-forget — the surface says where it stands, and a second press
    /// waits for the first.
    public func press(_ surfaceId: String, node: A2UINodeID) async {
        guard let store, canPress, !store.surfaces.pressState(surfaceId).sending else { return }
        let book = store.surfaces
        guard let press = book.press(surfaceId, node: node) else {
            store.surfacesChanged()
            return
        }
        guard let seam = seam() else {
            book.setPress(surfaceId, SurfacePressWords.offline)
            store.surfacesChanged()
            return
        }
        feedback.confirm()
        book.setPress(surfaceId, SurfacePress(sending: true, notice: "Sending…"))
        store.surfacesChanged()
        let next: SurfacePress
        do {
            if let result = try await seam.sendSurfaceMessage(sessionId, press.request) {
                next = SurfacePressWords.notice(result)
                if result.accepted, result.delivery == "queued", let action = JSONValue.parse(press.request.messageJson)?["action"] {
                    queuedPresses.append(QueuedPress(
                        surfaceId: surfaceId, componentId: action["sourceComponentId"].stringValue,
                        context: action["context"].isNull ? [:] : action["context"], from: store.state?.nextOrdinal ?? 0
                    ))
                }
            } else {
                next = SurfacePressWords.unsupported
            }
        } catch is OfflineError {
            next = SurfacePressWords.offline
        } catch {
            next = SurfacePress(notice: "Not sent: \(describe(error))", failed: true)
        }
        if next.failed { feedback.error() }
        book.setPress(surfaceId, next)
        store.surfacesChanged()
    }

    /// Sends what a surface's renderer hit to the agent, quietly: nothing is
    /// shown, and a failure to send is dropped. Never for a surface that
    /// cannot be pressed here (an archived session, a sub-session's).
    func reportSurfaceErrors(_ messages: [String]) {
        guard canPress, let seam = seam() else { return }
        let sessionId = self.sessionId
        Task {
            for message in messages {
                _ = try? await seam.sendSurfaceMessage(sessionId, SurfaceMessageRequest(messageJson: message))
            }
        }
    }

    /// Presses the server held for an Antigravity turn, in the order pressed.
    @ObservationIgnored private var queuedPresses: [QueuedPress] = []

    /// Called whenever the session or its transcript changes: a held press
    /// whose record has appeared was delivered; one whose session went idle
    /// without it was not.
    public func settleQueuedPresses() {
        guard let store, !queuedPresses.isEmpty else { return }
        let settled = QueuedPress.settle(queuedPresses, items: store.items, running: running)
        guard settled.waiting.count != queuedPresses.count else { return }
        queuedPresses = settled.waiting
        for press in settled.delivered { store.surfaces.setPress(press.surfaceId, SurfacePressWords.delivered) }
        for press in settled.undelivered { store.surfaces.setPress(press.surfaceId, SurfacePressWords.notDelivered) }
        store.surfacesChanged()
    }

    /// The list keeps the reader on the row they were reading while the page
    /// arrives above it.
    public func loadEarlier() {
        guard let store, store.canLoadEarlier, !loadingEarlier else { return }
        loadingEarlier = true
        Task {
            _ = await store.loadEarlier()
            loadingEarlier = false
        }
    }

    /// An approval was answered, here or elsewhere: what the last search said
    /// about it no longer holds.
    public func approvalsChanged() { jumpNotice = nil }

    /// The approval or question that is holding the turn, for the screen to
    /// scroll to — paging back through earlier messages if it is above what is
    /// loaded. Nil, with `jumpNotice` saying why, when it cannot be found.
    public func findCurrentRequest() async -> String? {
        guard let store, !jumpSearching else { return nil }
        jumpNotice = nil

        func target() -> String? {
            TranscriptLayout.rows(store.items).last { row in
                guard let request = row.requestId else { return false }
                return store.isPending(approval: request) || store.isPending(question: request)
            }?.id
        }
        func stillWaiting() -> Bool {
            !(store.state?.pendingApprovalIds.isEmpty ?? true) || !(store.state?.pendingQuestionIds.isEmpty ?? true)
        }

        if let id = target() { return id }
        guard store.canLoadEarlier else {
            jumpNotice = "Current request was not found in the available transcript."
            return nil
        }
        jumpSearching = true
        defer { jumpSearching = false }
        for _ in 0..<3 {
            let result = await store.loadEarlier()
            if !stillWaiting() {
                jumpNotice = "The request is no longer pending."
                return nil
            }
            if let error = result.error {
                jumpNotice = "Could not load earlier messages: \(error)"
                return nil
            }
            if !result.progress {
                jumpNotice = "Could not find the request in earlier messages."
                return nil
            }
            if let id = target() { return id }
            if !result.hasMore {
                jumpNotice = "Current request was not found in the available transcript."
                return nil
            }
        }
        jumpNotice = "Request not found in three earlier pages. Choose Go to current request again to search further."
        return nil
    }

    // MARK: the panel

    public func loadWorkspace() async {
        guard let seam = seam() else { return }
        do {
            let rows = try await seam.get([WorkspaceRepo].self, "api/seam/sessions/\(encodeURIComponent(sessionId))/workspace/changes")
            if let rows {
                repoDetails = rows
                repoError = nil
            } else {
                repoError = "Workspace is unavailable."
            }
        } catch is CancellationError {
            return
        } catch {
            repoError = "Could not load workspace details."
        }
    }

    public func addRepository() async {
        guard let seam = seam(), !addingRepo else { return }
        let url = repoUrl.trimmingCharacters(in: .whitespaces)
        if url.isEmpty { return }
        addingRepo = true
        defer { addingRepo = false }
        do {
            if let problem = try await seam.addSessionRepository(sessionId, url: url) {
                repoMessage = problem
            } else {
                repoUrl = ""
                repoMessage = "Repository added."
            }
        } catch {
            repoMessage = describe(error)
        }
    }

    public func loadDirectory() async {
        guard let seam = seam() else { return }
        do {
            directory = try await seam.sessions()
            directoryError = nil
        } catch is CancellationError {
            return
        } catch {
            directoryError = describe(error)
        }
    }
}

/// A connector surface's link, shown with its host before it opens.
public struct ConnectorLink: Identifiable, Hashable, Sendable {
    public var url: URL
    public var origin: SurfaceOrigin
    public var id: String { url.absoluteString }

    public init(url: URL, origin: SurfaceOrigin) {
        self.url = url
        self.origin = origin
    }

    /// "Open docs.example.com?"
    public var title: String { url.scheme?.lowercased() == "mailto" ? "Write to \(SurfaceLinks.host(url))?" : "Open \(SurfaceLinks.host(url))?" }

    public var message: String {
        "This link is on a surface from \(origin.connector) (\(origin.tool)), not the agent. It opens outside slopcoder:\n\(url.absoluteString)"
    }
}
