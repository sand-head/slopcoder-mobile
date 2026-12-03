#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// One session: the transcript, live, and the composer under it.
///
/// The transcript reads top to bottom and stays pinned to its end while a turn
/// streams; scrolling up lets go of that, and a button brings it back. The
/// composer floats over the transcript in glass, so the list runs under it.
struct SessionScreen: View {
    let sessionId: String

    @Environment(AppModel.self) private var app
    /// The screen's data and work: made the first time the screen is drawn and
    /// kept for as long as SwiftUI keeps this view — one session, since a
    /// route's screen is identified by its route. Its live store is opened on
    /// each appearance and stopped on each disappearance; see `SessionView`.
    @State private var kept = Kept<SessionModel>()

    var body: some View {
        let app = self.app
        let sessionId = self.sessionId
        SessionView(sessionId: sessionId, screen: kept.model {
            let made = SessionModel(
                sessionId: sessionId,
                seam: { app.seam },
                hub: { app.hub },
                isActive: { UIApplication.shared.applicationState == .active },
                feedback: .haptics
            )
            // A surface's openUrl, through the app's own link handling.
            made.openLink = { url in _ = app.follow(url.absoluteString) }
            return made
        })
    }
}

private struct SessionView: View {
    let sessionId: String
    @Bindable var screen: SessionModel

    private enum SheetKind: String, Identifiable {
        case context, usage, switcher, terminal
        var id: String { rawValue }
    }

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase
    /// Present where the window is laid out as an iPad's is; there usage is a
    /// popover from the ring rather than a sheet over the whole session.
    @Environment(Drawer.self) private var drawer: Drawer?

    /// The reader is at the end of the transcript; the list says so.
    @State private var pinned = true
    @State private var scroller = TranscriptScroller()
    @State private var sheet: SheetKind?
    /// What the session is modelling, for the panel; made when the panel first opens.
    @State private var scenePanel: ScenePanelModel?
    /// Unlinked mirrors of the session's repositories, offered over the transcript.
    @State private var linkOffers = Kept<RepoLinkOffers>()

    private var state: SessionState? { screen.state }
    private var archived: Bool { screen.archived }
    private var parentDriven: Bool { screen.parentDriven }
    private var title: String { screen.title }
    private var subtitle: String { screen.subtitle }
    private var contextPercent: Int? { screen.contextPercent }

    var body: some View {
        Group {
            if let error = screen.store?.error {
                VStack(alignment: .leading) {
                    ErrorText(error)
                    Spacer()
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                transcript
            }
        }
        .pageBackground()
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task(id: sessionId) { await screen.open() }
        .onDisappear { screen.close() }
        // Shake for the terminal: the machine itself, wanted exactly when the
        // agent's account of what it did stops being enough.
        .onShake(enabled: sheet == nil && !archived && scenePhase == .active) {
            Haptics.confirm()
            sheet = .terminal
        }
        .sheet(item: sheetBinding) { kind in
            switch kind {
            case .context: contextSheet
            case .usage: usageSheet
            case .switcher: switcherSheet
            case .terminal: TerminalSheet(sessionId: sessionId)
            }
        }
        .fullScreenCover(isPresented: terminalCover) {
            TerminalSheet(sessionId: sessionId, fullScreen: true)
        }
        // A connector's link: its host first, then the system browser — never the app's own routing.
        .alert(
            screen.connectorLink?.title ?? "",
            isPresented: Binding(get: { screen.connectorLink != nil }, set: { if !$0 { screen.connectorLink = nil } }),
            presenting: screen.connectorLink
        ) { link in
            Button("Cancel", role: .cancel) {}
            Button("Open") { UIApplication.shared.open(link.url) }
        } message: { link in
            Text(link.message)
        }
    }

    /// Where the system can arrange a view around a fold (iOS 27.1), the terminal
    /// takes the whole window so that it can: its screen above the fold of an
    /// iPhone Duo set down like a laptop, its keys below. Before that it is a sheet.
    private static var terminalTakesTheWindow: Bool {
        if #available(iOS 27.1, *) { return true }
        return false
    }

    private var sheetBinding: Binding<SheetKind?> {
        Binding(
            get: {
                if sheet == .terminal && SessionView.terminalTakesTheWindow { return nil }
                if sheet == .usage && usagePops { return nil }
                return sheet
            },
            // A sheet finishing its own dismissal must not close a terminal
            // that was opened from it.
            set: { next in if next != nil || !(sheet == .terminal && SessionView.terminalTakesTheWindow) { sheet = next } }
        )
    }

    private var usagePops: Bool { drawer != nil }

    private var usagePopover: Binding<Bool> {
        Binding(
            get: { sheet == .usage && usagePops },
            set: { shown in if !shown, sheet == .usage { sheet = nil } }
        )
    }

    private var terminalCover: Binding<Bool> {
        Binding(
            get: { sheet == .terminal && SessionView.terminalTakesTheWindow },
            set: { shown in if !shown, sheet == .terminal { sheet = nil } }
        )
    }

    // MARK: the transcript

    private var transcript: some View {
        let rows = screen.rows
        let context = rowContext
        return GeometryReader { proxy in
            // The list runs under the bars, the banner, the composer and the
            // keyboard, and is told how much of it each covers.
            TranscriptList(
                rows: rows,
                context: context,
                live: screen.store?.live,
                showsEarlier: screen.showsEarlier,
                insets: proxy.safeAreaInsets,
                scroller: scroller,
                onPinned: { pinned = $0 },
                onNearTop: screen.loadEarlier
            )
            .ignoresSafeArea()
        }
        // Only the list ignores the safe area, so the reader itself ends where
        // the footer begins, and this sits just above it. Floating here, the
        // button is no part of the footer — whose height is the list's bottom
        // inset — and it is always there, only faded: its coming and going
        // changes no layout, so it cannot move the transcript.
        .overlay(alignment: .bottom) { jumpToLatest }
        // A different session is a different list: nothing a row held, and no
        // measurement, carries over.
        .id(sessionId)
        .safeAreaInset(edge: .top) {
            VStack(spacing: 6) {
                ConnectionBanner()
                if offersLinks { RepoLinkBanner(offers: offers) }
            }
            .padding(.horizontal, 10)
        }
        // Asked once per set of repositories; a sub-session's are its parent's to decide.
        .task(id: offerRepos.map { $0 ?? "\u{0}" }) {
            if !offerRepos.isEmpty { await offers.load(repos: offerRepos) }
        }
        .safeAreaInset(edge: .bottom) { footer }
        .onChange(of: state?.pendingApprovalIds.count ?? 0) { _, _ in screen.approvalsChanged() }
    }

    private var offers: RepoLinkOffers {
        let app = self.app
        let sessionId = self.sessionId
        return linkOffers.model { RepoLinkOffers(sessionId: sessionId, seam: { app.seam }, feedback: .haptics) }
    }

    /// Whether this session offers to link mirrors: its own, live, not archived.
    private var offersLinks: Bool { state != nil && !archived && !parentDriven }

    private var offerRepos: [String?] {
        guard offersLinks, let state else { return [] }
        return RepoLinkOffers.repos(of: state)
    }

    private var jumpToLatest: some View {
        Button {
            scroller.toEnd()
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.foreground)
                .frame(width: 36, height: 36)
                .glassSurface(cornerRadius: 18, interactive: true)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Jump to the latest")
        .padding(.bottom, 8)
        .opacity(pinned ? 0 : 1)
        .allowsHitTesting(!pinned)
        .accessibilityHidden(pinned)
        .animation(.easeOut(duration: 0.15), value: pinned)
    }

    private var rowContext: RowContext {
        RowContext(
            sessionId: sessionId,
            parentDriven: parentDriven,
            roster: state?.subSessions ?? [],
            mentions: screen.mentions,
            pendingApprovals: state?.pendingApprovalIds ?? [],
            pendingQuestions: state?.pendingQuestionIds ?? [],
            questionProblems: screen.questionProblems,
            answeringQuestions: screen.answeringQuestions,
            pendingSurfaces: screen.pendingSurfaceIds,
            canPress: screen.canPress,
            onApprove: { [screen] requestId, approved in screen.approve(requestId, approved) },
            onAnswer: { [screen] requestId, answers in screen.answer(requestId, answers) },
            onOpenSession: { [router] id in router.push(.session(id: id)) },
            onSurfaceInput: { [screen] surfaceId, node, value in screen.surfaceInput(surfaceId, node: node, value) },
            onSurfacePress: { [screen] surfaceId, node in Task { await screen.press(surfaceId, node: node) } },
            onConnectorLink: { [screen] url, origin in screen.connectorLink = ConnectorLink(url: url, origin: origin) }
        )
    }

    /// Scroll to the approval or question that is holding the turn, once the
    /// model has found it.
    private func jumpToCurrentRequest() async {
        if let id = await screen.findCurrentRequest() { scroller.reveal(id) }
    }

    // MARK: under the transcript

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if archived {
                ArchivedNote(at: state?.archivedAt) {
                    router.reset()
                }
            } else if parentDriven {
                SubSessionNote(closed: state?.closed == true)
            } else {
                if !screen.subSessionApprovals.isEmpty {
                    SubSessionApprovals(
                        gates: screen.subSessionApprovals,
                        onDecide: { [screen] gate, approved in screen.approveSubSession(gate, approved) },
                        onOpen: { [router] id in router.push(.session(id: id)) }
                    )
                }
                if let sendError = screen.sendError { ErrorText(sendError) }
                if let jumpNotice = screen.jumpNotice { BodyText(jumpNotice, size: 13, color: Palette.mutedForeground) }
                if let photosHeld = screen.photosHeld { BodyText(photosHeld, size: 13, color: Palette.mutedForeground) }
                Composer(
                    text: $screen.draft,
                    placeholder: screen.composerPlaceholder,
                    action: screen.composerAction,
                    onAction: { Task { await screen.send() } },
                    busy: screen.sending,
                    disabled: screen.draftIsEmpty || !screen.uploadingFiles.isEmpty,
                    running: screen.running,
                    onStop: screen.stop,
                    stopping: state?.stopRequested ?? false,
                    options: turnOptions,
                    models: screen.models,
                    routed: screen.routed,
                    facets: screen.facets,
                    images: ComposerImages(
                        pending: screen.pendingImages,
                        error: screen.imageError,
                        onAdd: { added, problem in withAnimation { screen.addImages(added, problem: problem) } },
                        onRemove: { key in withAnimation { screen.removeImage(key) } }
                    ),
                    files: ComposerFiles(
                        pending: screen.pendingFiles,
                        uploading: screen.uploadingFiles,
                        error: screen.fileError,
                        room: screen.fileRoom,
                        onPick: { picked in
                            Task { await screen.attachFile(name: picked.name, file: picked.url, size: picked.size, temporary: true) }
                        },
                        onRefuse: { problem in screen.refuseFile(problem) },
                        onRemove: { path in withAnimation { screen.removeFile(path) } }
                    ),
                    commands: ComposerCommands(list: screen.commands, onNeeded: screen.loadCommands),
                    mentions: screen.content
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 10)
        // The same measure as the transcript above it, so the two share an edge.
        .readingWidth()
    }

    // MARK: the bar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Button { sheet = .context } label: {
                VStack(spacing: 2) {
                    Text(title).font(AppFont.sansMedium(15, relativeTo: .headline)).foregroundStyle(Palette.foreground)
                    Text(subtitle).font(AppFont.sans(13, relativeTo: .subheadline)).foregroundStyle(Palette.mutedForeground)
                }
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 2)
            }
            // A bar gives glass to the buttons at its edges but not to the one in
            // its centre, so the title asks for the system's glass button itself.
            .modifier(TitleCapsule())
            .accessibilityLabel("\(title). \(subtitle). \(archived ? "archived · read-only. " : "")Session settings")
            .accessibilityIdentifier("session.title")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button { sheet = .usage } label: {
                // A picture, not a view: the system only stands an item in a
                // vertical bar when its icon is an image.
                Label { Text("Session usage") } icon: { ContextRingImage(percent: contextPercent) }
            }
            .accessibilityLabel(
                contextPercent.map { "\($0)% of context used. Session usage" } ?? "Context usage not reported yet. Session usage"
            )
            // Anchored to the ring, wherever the bar has put it.
            .popover(isPresented: usagePopover) {
                usageSheet.frame(width: 380, height: 520)
            }
        }
        // The ring shows how full the context is; when a bar runs short of room
        // it is the item to keep.
        .keptVisible()
        optionsMenu
    }

    /// Everything else the session can do. Where the system has an overflow menu
    /// of its own (iOS 27) these go into it, so there is one place to look and
    /// it is the same place in every app; before that, a menu of ours.
    @ToolbarContentBuilder private var optionsMenu: some ToolbarContent {
        if #available(iOS 27.0, *) {
            ToolbarOverflowMenu { menuItems }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu { menuItems } label: { Label("Session options", systemImage: "ellipsis.circle") }
            }
        }
    }

    @ViewBuilder private var menuItems: some View {
        // What the composer's status line used to lead to: the approval or
        // question the turn is waiting on.
        if screen.waiting {
            Button { Task { await jumpToCurrentRequest() } } label: {
                Label("Go to current request", systemImage: "arrow.up.message")
            }
            .disabled(screen.jumpSearching)
        }
        if !archived {
            Button { sheet = .terminal } label: { Label("Open terminal", systemImage: "terminal") }
        }
        Button { sheet = .context } label: { Label("Session settings", systemImage: "slider.horizontal.3") }
        Button { sheet = .switcher } label: { Label("Switch session", systemImage: "bubble.left.and.bubble.right") }
        Button { sheet = .usage } label: { Label("Session usage", systemImage: "chart.bar") }
    }

    // MARK: sheets

    /// The session's dials: what it is running as, and the way to change that.
    private var turnOptions: Binding<TurnOptions> {
        Binding(get: { screen.turnOptions }, set: { screen.apply($0) })
    }

    private var dials: TurnDials { screen.dials }

    /// Everything about the session that is not the conversation: what it runs
    /// as, what it works on, how full it is, and the ways out of it.
    ///
    /// The model and the turn's dials are here rather than on the composer
    /// because they belong to the session, not to the next message.
    private var contextSheet: some View {
        let dials = self.dials
        let status = TranscriptLayout.statusLine(state) ?? ""
        return AppSheet(title: "Session", detents: [.large]) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(AppFont.sansMedium(22)).foregroundStyle(Palette.foreground)
                HStack(spacing: 8) {
                    StatusDot(running: screen.running)
                    Mono(archived ? "archived · read-only" : status.lowercased())
                    if let handle = state?.chatHandle, !handle.isEmpty {
                        Mono("· @\(handle)").textSelection(.enabled)
                    }
                }
            }
            .padding(.bottom, 4)

            if let dialError = screen.dialError { ErrorText(dialError) }
            if !archived, !parentDriven {
                PanelSection(label: "runs as") {
                    NavigationLink {
                        ChoicePage(title: "Model") { done in
                            ModelPicker(options: turnOptions, models: screen.models, onPicked: done)
                        }
                    } label: { PanelRow(icon: "cpu", title: "Model", value: dials.modelLabel) }
                    PanelDivider()
                    NavigationLink { thinkingPage } label: {
                        PanelRow(icon: "sparkles", title: "Thinking", value: dials.thinkingLabel)
                    }
                    PanelDivider()
                    NavigationLink { approvalsPage } label: {
                        PanelRow(icon: "shield", title: "Approvals", value: dials.approvalLabel)
                    }
                    if !screen.facets.isEmpty {
                        PanelDivider()
                        NavigationLink { facetPage } label: {
                            PanelRow(icon: "bot", title: "Facet", value: turnOptions.wrappedValue.facet ?? "Default")
                        }
                    }
                }
                .buttonStyle(.plain)
            }

            PanelSection(label: "context") {
                VStack(alignment: .leading, spacing: 8) {
                    if let usage = state?.lastUsage, usage.contextWindowTokens > 0 {
                        ContextBar(percent: contextPercent ?? 0)
                        Mono("\(contextPercent ?? 0)% of \(usage.contextWindowTokens.formatted()) tokens on the last request")
                    } else {
                        Mono("No request yet.")
                    }
                }
                .padding(14)
                PanelDivider()
                Button { sheet = .usage } label: {
                    PanelRow(
                        icon: "chart-bar", title: "Usage",
                        value: state.flatMap { SessionSpend.panel($0.usage) }
                    )
                }
                PanelDivider()
                Button {
                    sheet = nil
                    router.push(.reviews(sessionId: sessionId))
                } label: { PanelRow(icon: "git-pull-request", title: "Code reviews") }
            }
            .buttonStyle(.plain)

            // A sub-session's are its parent's, shown read-only.
            if !archived { SessionConnectorsSection(sessionId: sessionId) }

            // What is being modelled, once there is something: live, as the web's
            // workspace column shows it.
            if let scenePanel {
                ScenePanelSection(panel: scenePanel) { scene in
                    sheet = nil
                    router.show(.studio(sessionId: sessionId, sceneId: scene.id, path: nil))
                }
            }

            PanelSection(label: "workspace") {
                let names = state?.repoNames ?? []
                if names.isEmpty, (screen.repoDetails ?? []).isEmpty {
                    Mono("No repositories.").padding(14)
                }
                if let details = screen.repoDetails {
                    ForEach(Array(details.enumerated()), id: \.element.repo) { index, repo in
                        if index > 0 { PanelDivider() }
                        workspaceRow(repo.repo, detail: repo.line, ci: repo.sandboxDown != true && repo.notARepository != true)
                    }
                } else {
                    ForEach(Array(names.enumerated()), id: \.element) { index, name in
                        if index > 0 { PanelDivider() }
                        workspaceRow(name, detail: screen.repoError ?? "loading…")
                    }
                }
            }
            if !archived {
                HStack(spacing: 8) {
                    AppField(placeholder: "Add a repository URL", text: $screen.repoUrl, keyboard: .URL)
                    AppButton("Add", busy: screen.addingRepo, disabled: screen.repoUrl.trimmingCharacters(in: .whitespaces).isEmpty) {
                        Task { await screen.addRepository() }
                    }
                }
                if let repoMessage = screen.repoMessage { BodyText(repoMessage, size: 13) }
            }

            PanelSection {
                if !archived {
                    Button { sheet = .terminal } label: { PanelRow(icon: "terminal", title: "Open terminal") }
                    PanelDivider()
                }
                Button { sheet = .switcher } label: {
                    PanelRow(icon: "message-square", title: "Switch session")
                }
            }
            .buttonStyle(.plain)
        }
        .task(id: screen.repoMessage) { await screen.loadWorkspace() }
        // Polled only while the panel is open: a few small rows, which wake nothing.
        .task(id: sessionId) {
            let panel: ScenePanelModel
            if let scenePanel, scenePanel.sessionId == sessionId {
                panel = scenePanel
            } else {
                panel = ScenePanelModel(sessionId: sessionId, seam: { [app] in app.seam })
                scenePanel = panel
            }
            await panel.run()
        }
    }

    /// A repository of the workspace; `ci` adds the way to its CI across its
    /// linked mirrors (`LinkedCiPage`).
    private func workspaceRow(_ name: String, detail: String, ci: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "folder").font(.system(size: 15)).foregroundStyle(Palette.mutedForeground).frame(width: 24).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(AppFont.sans(15)).foregroundStyle(Palette.foreground).textSelection(.enabled)
                Mono(detail).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            if ci {
                // A client session's root is the one repository, asked for without a name.
                NavigationLink {
                    LinkedCiPage(sessionId: sessionId, repo: state?.clientWorkspace != nil ? nil : name)
                } label: {
                    HStack(spacing: 4) {
                        Mono("CI", size: 12, color: Palette.foreground)
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.mutedForeground)
                    }
                    .frame(minHeight: 32)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("CI for \(name)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var thinkingPage: some View {
        let caps = dials.caps
        let offered = offeredLevels(caps)
        return ChoicePage(title: "Thinking") { done in
            SheetGroup(
                options: [SheetOption(key: "auto", label: "Auto", description: "Whatever the model does by default")]
                    + offered.map { SheetOption(key: levelKey($0), label: levelLabel($0, caps)) },
                selected: dials.shownThinking.map(levelKey) ?? "auto"
            ) { key in
                var next = turnOptions.wrappedValue
                next.thinking = offered.first { levelKey($0) == key }
                turnOptions.wrappedValue = next
                done()
            }
        }
    }

    private var approvalsPage: some View {
        ChoicePage(title: "Approvals") { done in
            SheetGroup(
                options: ApprovalChoice.all.map { SheetOption(key: $0.key, label: $0.label, description: $0.description) },
                selected: ApprovalChoice.all.first { $0.value == turnOptions.wrappedValue.approval }?.key ?? "dangerous"
            ) { key in
                var next = turnOptions.wrappedValue
                next.approval = ApprovalChoice.all.first { $0.key == key }?.value ?? .dangerous
                turnOptions.wrappedValue = next
                done()
            }
        }
    }

    private var facetPage: some View {
        ChoicePage(title: "Facet") { done in
            SheetGroup(
                options: [SheetOption(key: "", label: "Default")]
                    + screen.facets.map { SheetOption(key: $0.name, label: $0.name, description: $0.description) },
                selected: turnOptions.wrappedValue.facet ?? ""
            ) { key in
                var next = turnOptions.wrappedValue
                next.facet = key.isEmpty ? nil : key
                turnOptions.wrappedValue = next
                done()
            }
        }
    }

    private var usageSheet: some View {
        AppSheet(title: "Session usage") {
            if let state {
                AppButton("Open reviews", variant: .ghost) {
                    sheet = nil
                    router.push(.reviews(sessionId: sessionId))
                }

                Meta("context")
                if let usage = state.lastUsage, usage.contextWindowTokens > 0 {
                    ContextBar(percent: contextPercent ?? 0)
                    Mono("last request used \(contextPercent ?? 0)% of \(usage.contextWindowTokens.formatted()) tokens")
                } else {
                    Mono("No request yet.")
                }

                Meta("this session")
                if state.usage.models.isEmpty, state.usage.apiValue == nil {
                    Mono("Nothing spent yet.")
                } else {
                    ForEach(state.usage.models, id: \.model) { usage in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                BodyText(usage.model).lineLimit(1)
                                Mono("\(usage.completions) calls")
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                // New tokens, not the full footprint: the prefix is
                                // re-read on every step and would read as consumption
                                // it is not.
                                Mono("\(usage.newTokens.formatted()) tokens", size: 12.5, color: Palette.foreground)
                                if let figure = SessionSpend.model(usage, basisKnown: state.usage.basisKnown) { Mono(figure) }
                            }
                        }
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .topBorder()
                        .accessibilityElement(children: .combine)
                    }
                }
                // API spend is owed; plan usage is what the plan absorbed, at API
                // prices. Side by side, never summed.
                ForEach(Array(SessionSpend.lines(state.usage).enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Mono(line.figure, size: 12.5, color: Palette.foreground, semibold: true)
                        Hint(line.meaning)
                    }
                    .accessibilityElement(children: .combine)
                }

                if let handle = state.chatHandle, !handle.isEmpty {
                    Meta("agent handle")
                    Mono("@\(handle)", size: 12.5, color: Palette.foreground).textSelection(.enabled)
                }
            }
        }
    }

    private var switcherSheet: some View {
        let visible = screen.visibleDirectory
        return AppSheet(title: "Sessions", detents: [.large]) {
            if let directoryError = screen.directoryError { Mono(directoryError, color: Palette.destructive) }
            AppField(placeholder: "Search sessions", text: $screen.directoryQuery)
            if screen.directory == nil { Skeleton(rows: 3) }
            if let directory = screen.directory, directory.isEmpty { Hint("No sessions yet.") }
            if let visible, visible.isEmpty, !screen.directoryQuery.trimmingCharacters(in: .whitespaces).isEmpty { Hint("No matching sessions.") }
            ForEach(visible ?? []) { session in
                Button { switchTo(session.id) } label: {
                    HStack(spacing: 10) {
                        StatusDot(running: session.status == .running)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(session.title)
                                .font(session.id == sessionId ? AppFont.sansMedium(14) : AppFont.sans(14))
                                .foregroundStyle(Palette.foreground)
                                .lineLimit(1)
                            Mono([Captions.workspaceLabel(session), Captions.ago(session.updatedAt)].compactMap { $0 }.joined(separator: " · "), size: 11)
                        }
                        Spacer(minLength: 0)
                        if session.id == sessionId {
                            Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.primary)
                        }
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .topBorder()
            }
        }
        .task { await screen.loadDirectory() }
    }

    // MARK: navigation

    private func switchTo(_ id: String) {
        sheet = nil
        guard id != sessionId else { return }
        // Replace, not push: switching sessions is not going deeper.
        router.pop()
        router.push(.session(id: id))
    }
}

/// How much of the model's window the last request filled, as a ring: emerald,
/// then amber from 70%, then red from 90%.
struct ContextRing: View {
    let percent: Int?
    var size: CGFloat = 24
    /// Say the figure inside the ring, where there is nowhere else to say it.
    var showsNumber = false

    static func tone(_ percent: Int) -> Color {
        percent >= 90 ? Palette.destructive : percent >= 70 ? Status.running : Palette.primary
    }

    var body: some View {
        let value = percent ?? 0
        ZStack {
            Circle().stroke(Palette.mutedForeground.opacity(0.28), lineWidth: 3)
            // No arc at all when there is nothing to show: a sliver at zero reads
            // as "a little", which is not what unknown means.
            if value > 0 {
                Circle()
                    .trim(from: 0, to: CGFloat(min(100, value)) / 100)
                    .stroke(ContextRing.tone(value), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if showsNumber, let percent {
                Text(String(min(100, percent)))
                    .font(.system(size: size * 0.36, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.foreground)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(width: size, height: size)
    }
}

private struct ContextBar: View {
    let percent: Int

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.mutedForeground.opacity(0.2))
                Capsule().fill(ContextRing.tone(percent)).frame(width: proxy.size.width * CGFloat(min(100, max(0, percent))) / 100)
            }
        }
        .frame(height: 6)
    }
}

private struct ArchivedNote: View {
    let at: String?
    let onNewSession: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Archived\(at.map { " \(SettingsLogic.stamp($0))" } ?? "") after a long stretch without activity. It is read-only now — its sandbox won't start again — but it stays searchable until you delete it.")
                .font(AppFont.sans(13))
                .foregroundStyle(Palette.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
            AppButton("Start a new session", variant: .ghost, action: onNewSession)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: Radius.xl)
    }
}

/// A sub-session stopped at a gate, carried up from its own screen: the person
/// is here, so this is where they decide it. The same card the transcript
/// draws — what would run, then the two answers — capped in height so a long
/// diff scrolls inside it instead of pushing the composer off the screen.
private struct SubSessionApprovals: View {
    let gates: [SubSessionApproval]
    let onDecide: (SubSessionApproval, Bool) -> Void
    let onOpen: (String) -> Void

    @State private var contentHeight: CGFloat = 0
    private let cap: CGFloat = 340

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(gates, id: \.requestId) { gate in
                    let tint = Tint.color(gate.color) ?? Status.subagent
                    VStack(alignment: .trailing, spacing: 0) {
                        ApprovalCard(
                            approval: gate.item,
                            pending: true,
                            who: (gate.handle, tint),
                            onDecide: { onDecide(gate, $0) }
                        )
                        Button("Open \(gate.handle)") { onOpen(gate.subSessionId) }
                            .font(AppFont.sans(12))
                            .foregroundStyle(Palette.mutedForeground)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(contentHeight, 1), cap))
        .accessibilityLabel("Sub-session approvals")
    }
}

private struct SubSessionNote: View {
    let closed: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Fork(color: Status.subagent)
            Text("This is a sub-session: its prompts come from the agent in its parent session\(closed ? ", which has set it aside for now" : ""). Watch it work and approve what it asks — the conversation is the parent's.")
                .font(AppFont.sans(13))
                .foregroundStyle(Palette.mutedForeground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: Radius.xl)
    }
}

/// The system's glass capsule button from iOS 26; before it, the same capsule
/// in material, as the app's other floating surfaces fall back.
private struct TitleCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass).buttonBorderShape(.capsule)
        } else {
            content
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.border, lineWidth: 1))
        }
    }
}

/// The context ring as an image, with the percentage inside it.
private struct ContextRingImage: View {
    let percent: Int?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    var body: some View {
        let renderer = ImageRenderer(
            content: ContextRing(percent: percent, size: 26, showsNumber: true)
                .padding(2)
                .environment(\.colorScheme, scheme)
        )
        renderer.scale = scale
        return Group {
            if let image = renderer.uiImage {
                Image(uiImage: image).renderingMode(.original)
            } else {
                Image(systemName: "chart.pie")
            }
        }
    }
}
#endif
