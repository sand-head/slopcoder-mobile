#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

// The Connectors page (docs/connectors-page.md in the slopcoder repo): one
// list for git services, channels and MCP servers. What it says and allows is
// `ConnectorWords`; its data is `ConnectorsModel` and `ConnectorDetailModel`;
// the phone sign-in is `ConnectorOAuthFlow`. A server without the page
// (`connectors` answers 404) gets the old Connections, MCP servers and
// Channels pages instead.

// MARK: - colours

extension ConnectorTone {
    var color: Color {
        switch self {
        case .ok: return Status.ok
        case .quiet: return Palette.mutedForeground
        case .warn: return Palette.warning
        case .error: return Palette.destructive
        }
    }
}

// MARK: - sign-in

/// Runs browser sign-ins for a screen and says how they ended.
@MainActor
@Observable
final class ConnectorSignIn {
    let flow: ConnectorOAuthFlow
    var notice: Notice?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(app: AppModel) {
        flow = ConnectorOAuthFlow(
            seam: { app.seam }, authenticator: app.webAuthenticator, server: app.auth.credential?.server, feedback: .haptics
        )
    }

    var running: Bool { flow.phase.isRunning }

    /// Starts one; `done` gets the account once it is connected.
    func start(_ target: StartConnectorOAuthRequest, done: @escaping @MainActor (String?) -> Void) {
        guard !running else { return }
        task = Task {
            switch await flow.run(target) {
            case .done(_, let account): done(account)
            case .failed(_, let title, let message): notice = Notice(title: title, message: message)
            case .webOnly(let hint): notice = Notice(title: "Sign in on the web", message: hint)
            default: break
            }
        }
    }

    func cancel() { task?.cancel() }

    var progress: String? {
        switch flow.phase {
        case .starting: return "Starting the sign-in…"
        case .browsing: return "Waiting for the sign-in page…"
        case .completing: return "Finishing…"
        default: return nil
        }
    }
}

private struct SignInProgress: View {
    let signIn: ConnectorSignIn

    var body: some View {
        if let progress = signIn.progress {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(Palette.mutedForeground)
                Mono(progress)
                Spacer()
                Button("Cancel") { signIn.cancel() }.font(AppFont.sans(13))
            }
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - the page

struct ConnectorsScreen: View {
    @Environment(AppModel.self) private var app
    @State private var kept = Kept<ConnectorsModel>()
    @State private var signInKept = Kept<ConnectorSignIn>()

    var body: some View {
        let app = self.app
        ConnectorsView(
            model: kept.model { ConnectorsModel(seam: { app.seam }, feedback: .haptics) },
            signIn: signInKept.model { ConnectorSignIn(app: app) }
        )
    }
}

/// Which sheet the page has open.
private enum ConnectorsSheet: Identifiable {
    case directory
    case token(ConnectorDirectoryEntry, ConnectorSummary?)
    case tangled(ConnectorDirectoryEntry, ConnectorSummary?)

    var id: String {
        switch self {
        case .directory: return "directory"
        case .token(let entry, let connector): return "token:\(entry.id):\(connector?.id ?? "")"
        case .tangled(let entry, let connector): return "tangled:\(entry.id):\(connector?.id ?? "")"
        }
    }
}

private struct ConnectorsView: View {
    @Bindable var model: ConnectorsModel
    let signIn: ConnectorSignIn
    @Environment(AppModel.self) private var app
    @State private var sheet: ConnectorsSheet?
    @State private var confirmation: Confirmation?

    var body: some View {
        Group {
            if model.support == .legacy {
                LegacyConnectorsPage()
            } else {
                page
            }
        }
        .navigationTitle("Connectors")
        .task {
            await model.load()
            if model.support != .unknown { app.connectorSupport = model.support }
        }
    }

    private var page: some View {
        SettingsScroll(error: model.error, loading: !model.loaded && model.error == nil, onRefresh: model.load) {
            SignInProgress(signIn: signIn)
            if let notice = model.notice { Note(text: notice, ok: true) }
            let attention = model.attention
            if !attention.isEmpty {
                SettingsSection(label: "needs attention", count: attention.count) {
                    ForEach(attention) { row in attentionRow(row) }
                }
            }
            SettingsSection(label: "connected", count: model.connectors.count) {
                if model.connectors.isEmpty { Hint("Nothing connected yet — add one below.").padding(.vertical, 8) }
                ForEach(model.connectors) { connector in connectorRow(connector) }
            }
            SettingsSection(label: "add") {
                VStack(alignment: .leading, spacing: 10) {
                    AppButton("Add a connector", variant: .outline) { sheet = .directory }
                    Hint(ConnectorWords.directoryFooter)
                }
                .padding(.top, 10)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                BarButton("Add a connector", systemImage: "plus") { sheet = .directory }
            }
        }
        .confirms($confirmation)
        .tells(Binding(get: { signIn.notice }, set: { signIn.notice = $0 }))
        .sheet(item: $sheet, onDismiss: { Task { await model.load() } }) { which in
            switch which {
            case .directory:
                ConnectorDirectorySheet(model: model, signIn: signIn)
            case .token(let entry, let connector):
                GitTokenEditor(entry: entry, connector: connector) { outcome in model.notice = outcome.note }
            case .tangled(let entry, let connector):
                TangledEditor(entry: entry, connector: connector) { note in model.notice = note }
            }
        }
    }

    private func attentionRow(_ row: ConnectorAttentionRow) -> some View {
        let tone = ConnectorWords.tone(row.item.severity)
        return ListRow(
            title: row.connector.displayName,
            subtitle: row.item.message,
            tag: row.item.severity.shown.rawValue,
            tagTone: tone == .error ? .warn : .muted,
            onTap: { app.router.show(.connector(id: row.connector.id)) }
        ) {
            if let action = row.action {
                AppButton(ConnectorWords.actionTitle(action), variant: .outline, disabled: signIn.running) { run(action, row) }
                    .padding(.top, 4)
            }
        }
    }

    private func connectorRow(_ connector: ConnectorSummary) -> some View {
        ListRow(
            title: connector.displayName,
            subtitle: ConnectorWords.subtitle(connector),
            switchValue: connector.enabled,
            onSwitch: { on in Task { await model.setEnabled(connector.id, on) } },
            dimmed: !connector.enabled,
            chevron: true,
            menu: [
                RowAction(title: "Open", symbol: "chevron.right") { app.router.show(.connector(id: connector.id)) },
                RowAction(title: "Disconnect", symbol: "trash", destructive: true) { askToDisconnect(connector) },
            ],
            onTap: { app.router.show(.connector(id: connector.id)) }
        ) {
            ConnectorHealthLine(health: connector.health)
            ConnectorChips(connector: connector)
            ForEach(ConnectorWords.notes(connector), id: \.self) { note in Hint(note) }
        }
        .accessibilityHint("Available to sessions switch")
    }

    private func entry(for connector: ConnectorSummary) -> ConnectorDirectoryEntry? {
        model.directory.first { $0.key == connector.definitionKey && $0.publishedId == connector.publishedId }
            ?? model.directory.first { $0.key == connector.definitionKey }
    }

    private func run(_ action: ConnectorAction, _ row: ConnectorAttentionRow) {
        let connector = row.connector
        switch action {
        case .reconnect:
            reconnect(connector)
        case .replaceToken:
            if let entry = entry(for: connector) { sheet = .token(entry, connector) }
        case .openRoutine:
            if let routine = row.item.routineId { app.router.show(.routine(id: routine, run: nil)) }
        case .test:
            Task {
                _ = try? await app.seam?.testConnector(connector.id)
                await model.load()
            }
        default:
            // Review tools, Pair: on the connector's own page.
            app.router.show(.connector(id: connector.id))
        }
    }

    /// A browser sign-in again, or the secret form for a connector that signs in with one.
    private func reconnect(_ connector: ConnectorSummary) {
        switch connector.credential {
        case .token:
            if let entry = entry(for: connector) { sheet = .token(entry, connector) }
        case .appPassword:
            if let entry = entry(for: connector) { sheet = .tangled(entry, connector) }
        default:
            signIn.start(ConnectorsModel.reconnectTarget(connector)) { account in Task { await model.signedIn(account) } }
        }
    }

    private func askToDisconnect(_ connector: ConnectorSummary) {
        confirmation = Confirmation(
            title: "Disconnect \(connector.displayName)?",
            message: "Sessions and routines lose what it gives them. Its sign-in is deleted from the server.",
            action: "Disconnect"
        ) {
            Task { _ = await model.disconnect(connector.id) }
        }
    }
}

/// An older server: the pages the Connectors page replaced.
private struct LegacyConnectorsPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        SettingsScroll {
            Hint("This server is from before the Connectors page. Git services, MCP servers and channels have their own pages here.")
            SettingsSection(label: "pages") {
                ForEach([SettingsPage.connections, .mcp, .channels], id: \.self) { page in
                    ListRow(title: SettingsHub.title(page), chevron: true, onTap: { app.router.show(.settings(page)) })
                }
            }
        }
    }
}

/// The health line: the server's message, coloured by its severity.
struct ConnectorHealthLine: View {
    let health: ConnectorHealth

    var body: some View {
        let tone = ConnectorWords.healthTone(health)
        HStack(spacing: 6) {
            KubaiIcon(ConnectorWords.healthIcon(health), size: 13)
            Text(ConnectorWords.healthLine(health))
                .font(AppFont.sans(12.5))
                .foregroundStyle(tone.color)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Capability chips: unavailable ones muted, none of them links.
struct ConnectorChips: View {
    let connector: ConnectorSummary

    var body: some View {
        let chips = ConnectorWords.chips(connector)
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(chips, id: \.key) { chip in
                        Chip(ConnectorWords.chipText(chip), color: chip.available ? Palette.foreground : Palette.mutedForeground)
                            .opacity(chip.available ? 1 : 0.55)
                            .accessibilityLabel(chip.available ? ConnectorWords.chipText(chip) : "\(ConnectorWords.chipText(chip)), coming later")
                    }
                }
            }
            .padding(.top, 2)
        }
    }
}

// MARK: - the directory

private struct ConnectorDirectorySheet: View {
    let model: ConnectorsModel
    let signIn: ConnectorSignIn
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    SignInProgress(signIn: signIn)
                    ForEach(model.groups, id: \.title) { group in
                        SettingsSection(label: group.title.lowercased()) {
                            ForEach(group.entries) { entry in
                                NavigationLink {
                                    ConnectorEntryPage(entry: entry, model: model, signIn: signIn) { dismiss() }
                                } label: {
                                    ListRow(title: entry.label, subtitle: entry.description, chevron: true, onTap: nil)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    Hint(ConnectorWords.directoryFooter)
                }
                .padding(20)
            }
            .background(Palette.background)
            .navigationTitle("Add a connector")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CancelBarButton { dismiss() } }
            }
        }
    }
}

/// One directory entry: its ways in, each available or saying why not.
private struct ConnectorEntryPage: View {
    let entry: ConnectorDirectoryEntry
    let model: ConnectorsModel
    let signIn: ConnectorSignIn
    let finished: () -> Void

    private enum Form: Identifiable {
        case token, tangled, channel, mcp(stdio: Bool)
        var id: String {
            switch self {
            case .token: return "token"
            case .tangled: return "tangled"
            case .channel: return "channel"
            case .mcp(let stdio): return "mcp:\(stdio)"
            }
        }
    }

    @State private var form: Form?
    @State private var instance = ""
    @State private var handle = ""
    @State private var connecting = false
    @State private var connectError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !entry.description.isEmpty { Hint(entry.description) }
                SignInProgress(signIn: signIn)
                if let way = ConnectorWords.publishedConnect(entry) {
                    publishedBlock(way)
                } else {
                    ForEach(ConnectorWords.methods(entry), id: \.method) { method in methodBlock(method) }
                }
            }
            .padding(20)
        }
        .background(Palette.background)
        .navigationTitle(entry.label)
        .navigationBarTitleDisplayMode(.inline)
        .tells(Binding(get: { signIn.notice }, set: { signIn.notice = $0 }))
        .sheet(item: $form) { which in
            switch which {
            case .token:
                GitTokenEditor(entry: entry) { outcome in done(outcome.note) }
            case .tangled:
                TangledEditor(entry: entry) { note in done(note) }
            case .channel:
                ChannelEditor(
                    channel: nil, kind: entry.legacyKind.map(ChannelKind.init(rawValue:)),
                    destination: .connector(definitionKey: entry.key, replacing: nil)
                ) { done("Connected.") }
            case .mcp(let stdio):
                McpConnectorEditor(entry: entry, stdio: stdio, signIn: signIn) { note in done(note) }
            }
        }
    }

    /// A published connector: one button, the admin's URL and secrets.
    @ViewBuilder private func publishedBlock(_ way: PublishedConnect) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AppButton(ConnectorWords.publishedTitle(way), busy: connecting, disabled: signIn.running || connecting) {
                if way == .signIn { signInPublished() } else { Task { await connectPublished() } }
            }
            if let connectError { ErrorText(connectError) }
            ForEach(entry.signIn.methods.filter { !$0.available }, id: \.method) { method in
                if let why = ConnectorWords.unavailable(method) { Hint(why) }
            }
        }
    }

    private func signInPublished() {
        signIn.start(ConnectorsModel.target(entry)) { account in
            Task { await model.signedIn(account) }
            finished()
        }
    }

    private func connectPublished() async {
        connecting = true
        defer { connecting = false }
        connectError = nil
        let made = await model.connectPublished(entry)
        if made.signInRequired { return signInPublished() }
        if let why = made.error, !why.isEmpty { return connectError = why }
        finished()
    }

    private func done(_ note: String) {
        model.notice = note
        Task { await model.load() }
        finished()
    }

    @ViewBuilder private func methodBlock(_ method: ConnectorSignInMethod) -> some View {
        let title = ConnectorWords.methodTitle(method.method, entry: entry)
        VStack(alignment: .leading, spacing: 8) {
            if let why = ConnectorWords.unavailable(method) {
                AppButton(title, variant: .outline, disabled: true) {}
                Hint(why)
            } else {
                switch method.method {
                case .oAuth:
                    if entry.family != .mcp, entry.signIn.instance == .optional || entry.signIn.instance == .required {
                        FormField(
                            label: entry.signIn.instance == .required ? "instance" : "instance · optional", text: $instance,
                            placeholder: entry.signIn.defaultInstance ?? "https://git.example.com", mono: true, keyboard: .URL
                        )
                    }
                    AppButton(title, disabled: signIn.running || (entry.signIn.instance == .required && instance.jsTrim.isEmpty)) {
                        signIn.start(ConnectorsModel.target(entry, instance: instance)) { account in
                            Task { await model.signedIn(account) }
                            finished()
                        }
                    }
                case .atprotoOAuth:
                    FormField(label: "handle", text: $handle, placeholder: "alice.bsky.social", mono: true)
                    AppButton(title, disabled: signIn.running || handle.jsTrim.isEmpty) {
                        signIn.start(ConnectorsModel.target(entry, handle: handle)) { account in
                            Task { await model.signedIn(account) }
                            finished()
                        }
                    }
                case .token:
                    AppButton(title, variant: .outline) { form = .token }
                case .appPassword:
                    AppButton(title, variant: .outline) { form = .tangled }
                case .channelForm:
                    AppButton(title, variant: .outline) { form = .channel }
                case .mcpUrl:
                    AppButton(title) { form = .mcp(stdio: false) }
                case .stdio:
                    AppButton(title, variant: .outline) { form = .mcp(stdio: true) }
                default:
                    EmptyView()
                }
            }
        }
    }
}

// MARK: - a custom MCP connector

/// URL first; "Advanced" runs a command in the session sandbox. A server that
/// asks for sign-in turns the button into Sign in. Secret values are typed
/// here only: never shown back, never kept past the sheet.
struct McpConnectorEditor: View {
    let entry: ConnectorDirectoryEntry?
    /// Editing an existing one: its id and settings.
    var connector: ConnectorSummary?
    var settings: McpConnectorSettings?
    let signIn: ConnectorSignIn
    let onDone: (String) -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var url = ""
    @State private var stdio: Bool
    @State private var command = ""
    @State private var args = ""
    @State private var privateNetwork = false
    @State private var secrets = ""
    @State private var removing: Set<String> = []
    @State private var needsSignIn = false
    @State private var saving = false
    @State private var error: String?

    init(
        entry: ConnectorDirectoryEntry?, stdio: Bool = false, connector: ConnectorSummary? = nil, settings: McpConnectorSettings? = nil,
        signIn: ConnectorSignIn, onDone: @escaping (String) -> Void
    ) {
        self.entry = entry
        self.connector = connector
        self.settings = settings
        self.signIn = signIn
        self.onDone = onDone
        _stdio = State(initialValue: settings.map { $0.transport == .stdio } ?? stdio)
        _name = State(initialValue: connector?.displayName ?? "")
        _url = State(initialValue: settings?.url ?? "")
        _command = State(initialValue: settings?.command ?? "")
        _args = State(initialValue: settings?.args.joined(separator: "\n") ?? "")
        _privateNetwork = State(initialValue: settings?.allowPrivateNetwork ?? false)
    }

    private var editing: Bool { connector != nil }
    /// The server keeps a signed-in connector on the URL it signed in to.
    private var urlLocked: Bool { connector?.credential == .oAuth }

    var body: some View {
        EditorSheet(
            title: editing ? "Edit \(connector?.displayName ?? "")" : "Add an MCP server",
            confirm: needsSignIn ? "Sign in" : editing ? "Save" : "Add",
            ready: !saving && !signIn.running && (stdio ? !command.jsTrim.isEmpty : !url.jsTrim.isEmpty),
            dirty: !secrets.isEmpty || (!editing && (!url.isEmpty || !command.isEmpty)), error: error,
            onConfirm: { Task { await confirm() } }
        ) {
            FormField(label: "name · optional", text: $name, placeholder: "Docs", capitalization: .words, editable: !saving)
            if !stdio {
                FormField(
                    label: "url", text: $url, placeholder: "https://mcp.example.com/mcp",
                    hint: urlLocked ? "Signed in to this server: add a new connector for another URL." : nil,
                    mono: true, keyboard: .URL, editable: !saving && !needsSignIn && !urlLocked
                )
                SwitchRow(label: "Allow private network", detail: "For a server on your own network (10.x, 192.168.x, localhost).", isOn: $privateNetwork, disabled: saving)
            }
            if !editing {
                SwitchRow(label: "Advanced: run a command in the session sandbox", isOn: $stdio, disabled: saving || needsSignIn)
            }
            if stdio {
                FormField(label: "command", text: $command, placeholder: "npx", mono: true, editable: !saving)
                CodeBox(label: "arguments (one per line)", text: $args, placeholder: "-y\n@modelcontextprotocol/server-filesystem", minHeight: 90, editable: !saving)
            }
            CodeBox(
                label: stdio ? "environment variables (KEY=value per line)" : "headers (Name=value per line)",
                text: $secrets, placeholder: "API_TOKEN=…", minHeight: 90, editable: !saving
            )
            if let stored = settings?.secretNames, !stored.isEmpty {
                Meta("stored values")
                Hint("Values are never shown. New lines above replace them all; or remove single ones here.")
                ForEach(stored, id: \.self) { secretName in
                    SwitchRow(
                        label: "Remove \(secretName)",
                        isOn: Binding(get: { removing.contains(secretName) }, set: { on in if on { removing.insert(secretName) } else { removing.remove(secretName) } }),
                        disabled: saving || !secrets.jsTrim.isEmpty
                    )
                }
            }
            if needsSignIn { Hint("This server asks for sign-in. Sign in to finish adding it.") }
            SignInProgress(signIn: signIn)
        }
        .onDisappear { secrets = "" }
    }

    private var draft: McpConnectorDraft? {
        let parsed = SettingsLogic.parseSecrets(secrets)
        if let refused = parsed.error {
            error = refused
            return nil
        }
        let typed = parsed.secrets.isEmpty ? nil : parsed.secrets
        return McpConnectorDraft(
            transport: stdio ? .stdio : .http, url: stdio || (urlLocked && url == settings?.url) ? nil : url.jsTrim, command: stdio ? command.jsTrim : nil,
            args: stdio ? SettingsLogic.splitLines(args) : nil, secrets: typed,
            allowPrivateNetwork: stdio ? nil : privateNetwork,
            // A removal goes alone: never with a whole new map.
            removeSecrets: typed == nil && !removing.isEmpty ? removing.sorted() : nil
        )
    }

    private func confirm() async {
        guard let seam = app.seam, !saving else { return }
        if needsSignIn, let entry {
            signIn.start(ConnectorsModel.target(entry, mcpUrl: url, allowPrivateNetwork: privateNetwork)) { account in
                onDone(account.map { "Connected \($0)." } ?? "Connected.")
                dismiss()
            }
            return
        }
        guard let draft else { return }
        saving = true
        defer { saving = false }
        error = nil
        do {
            let trimmedName = name.jsTrim
            if let connector {
                let why = try await seam.updateConnector(
                    connector.id, UpdateConnectorRequest(displayName: trimmedName.isEmpty ? nil : trimmedName, mcp: draft)
                )
                if let why { return fail(why) }
            } else if let entry {
                let made = try await seam.createConnector(CreateConnectorRequest(
                    definitionKey: entry.key, displayName: trimmedName.isEmpty ? nil : trimmedName, mcp: draft
                ))
                if made.signInRequired {
                    Haptics.select()
                    needsSignIn = true
                    return
                }
                if let why = made.error { return fail(why) }
            }
            secrets = ""
            Haptics.confirm()
            onDone(editing ? "Saved." : "Connected.")
            dismiss()
        } catch {
            fail(problemText(error))
        }
    }

    private func fail(_ why: String) {
        Haptics.error()
        error = why
    }
}

// MARK: - one connector

struct ConnectorDetailScreen: View {
    let connectorId: String
    @Environment(AppModel.self) private var app
    @State private var kept = Kept<ConnectorDetailModel>()
    @State private var signInKept = Kept<ConnectorSignIn>()

    var body: some View {
        let app = self.app
        let id = connectorId
        ConnectorDetailView(
            model: kept.model { ConnectorDetailModel(connectorId: id, seam: { app.seam }, feedback: .haptics) },
            signIn: signInKept.model { ConnectorSignIn(app: app) }
        )
    }
}

private enum DetailSheet: Identifiable {
    case rename, token(ConnectorDirectoryEntry), tangled(ConnectorDirectoryEntry), channel(ChannelSummary), mcp

    var id: String {
        switch self {
        case .rename: return "rename"
        case .token: return "token"
        case .tangled: return "tangled"
        case .channel: return "channel"
        case .mcp: return "mcp"
        }
    }
}

private struct ConnectorDetailView: View {
    @Bindable var model: ConnectorDetailModel
    let signIn: ConnectorSignIn
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: DetailSheet?
    @State private var confirmation: Confirmation?
    @State private var newName = ""
    @State private var pairingCode = ""
    @State private var directory: [ConnectorDirectoryEntry] = []
    @State private var repoLinks = Kept<RepoLinksList>()

    var body: some View {
        SettingsScroll(error: model.error, loading: !model.loaded, onRefresh: model.load) {
            if model.gone {
                Hint("This connector is gone.")
            } else if let detail = model.detail {
                content(detail)
            }
        }
        .navigationTitle(model.summary?.displayName ?? "Connector")
        .confirms($confirmation)
        .tells(Binding(get: { signIn.notice }, set: { signIn.notice = $0 }))
        .task {
            await model.load()
            directory = (try? await app.seam?.connectorDirectory()) ?? []
        }
        .sheet(item: $sheet, onDismiss: { Task { await model.load() } }) { which in
            switch which {
            case .rename:
                EditorSheet(title: "Rename", confirm: "Save", ready: !newName.jsTrim.isEmpty && !model.busy, dirty: newName != model.summary?.displayName,
                            error: model.error, onConfirm: { Task { if await model.rename(newName) { sheet = nil } } }) {
                    FormField(label: "name", text: $newName, capitalization: .words)
                }
            case .token(let entry):
                GitTokenEditor(entry: entry, connector: model.summary) { outcome in model.notice = outcome.note }
            case .tangled(let entry):
                TangledEditor(entry: entry, connector: model.summary) { note in model.notice = note }
            case .channel(let channel):
                ChannelEditor(
                    channel: channel, destination: .connector(definitionKey: model.summary?.definitionKey ?? "", replacing: model.connectorId)
                ) { model.notice = "Saved." }
            case .mcp:
                McpConnectorEditor(
                    entry: entry, connector: model.summary, settings: model.detail?.settings.mcp, signIn: signIn
                ) { note in model.notice = note }
            }
        }
    }

    private var entry: ConnectorDirectoryEntry? {
        guard let summary = model.summary else { return nil }
        return directory.first { $0.key == summary.definitionKey && $0.publishedId == summary.publishedId }
            ?? directory.first { $0.key == summary.definitionKey }
    }

    @ViewBuilder private func content(_ detail: ConnectorDetail) -> some View {
        let connector = detail.connector
        SignInProgress(signIn: signIn)
        if let notice = model.notice { Note(text: notice, ok: true) }

        SettingsSection(label: "health") {
            VStack(alignment: .leading, spacing: 6) {
                if !ConnectorWords.subtitle(connector).isEmpty { Mono(ConnectorWords.subtitle(connector)) }
                if let health = model.health { ConnectorHealthLine(health: health) }
                if let count = model.tested?.toolCount { Mono("\(count) tools listed") }
                ForEach(ConnectorWords.notes(connector, besides: detail.suggestedPreset == nil ? [] : [.suggestedPreset]), id: \.self) { note in
                    Hint(note)
                }
                ForEach(Array(connector.attention.enumerated()), id: \.offset) { _, item in
                    if item.severity.shown != .info {
                        Text(item.message).font(AppFont.sans(12.5)).foregroundStyle(ConnectorWords.tone(item.severity).color)
                    }
                }
                HStack(spacing: 8) {
                    if ConnectorWords.knowsFamily(connector), connector.family != .channel {
                        AppButton("Reconnect", variant: .outline, disabled: signIn.running) { reconnect(connector) }
                    }
                    AppButton("Test", variant: .outline, busy: model.busy) { Task { await model.test() } }
                    AppButton("Rename", variant: .ghost) {
                        newName = connector.displayName
                        sheet = .rename
                    }
                }
                .padding(.top, 6)
            }
            .padding(.vertical, 10)
        }

        SettingsSection(label: "defaults") {
            SwitchRow(
                label: "Available to sessions", detail: "Off: no session or routine can use it.",
                isOn: Binding(get: { connector.enabled }, set: { on in Task { await model.setEnabled(on) } }), disabled: model.busy
            )
            if connector.sessionSwitch.offersSwitch {
                SwitchRow(
                    label: "On in new sessions",
                    isOn: Binding(get: { connector.onByDefault }, set: { on in Task { await model.setOnByDefault(on) } }), disabled: model.busy
                )
            }
            if let mcp = detail.settings.mcp {
                SwitchRow(
                    label: "Show interactive results from this connector",
                    detail: "Its surfaces appear in the transcript under a line that says whose they are.",
                    isOn: Binding(get: { mcp.showSurfaces }, set: { on in Task { await model.setShowSurfaces(on) } }), disabled: model.busy
                )
            }
        }

        if let suggested = detail.suggestedPreset, suggested.isKnown {
            SettingsSection(label: "suggested") {
                VStack(alignment: .leading, spacing: 8) {
                    BodyText(ConnectorWords.suggestionLine(suggested), size: 13.5)
                    Hint(ConnectorWords.presetDetail(suggested))
                    HStack(spacing: 8) {
                        AppButton("Apply \(ConnectorWords.presetTitle(suggested))", variant: .outline, disabled: model.busy) {
                            Task { await model.applySuggestedPreset() }
                        }
                        AppButton("Dismiss", variant: .ghost, disabled: model.busy) { Task { await model.dismissSuggestedPreset() } }
                    }
                }
                .padding(.vertical, 10)
            }
        }

        if !ConnectorWords.chips(connector).isEmpty {
            SettingsSection(label: "capabilities") { ConnectorChips(connector: connector).padding(.vertical, 8) }
        }

        if !detail.tools.isEmpty { toolsSection(detail) }

        if !detail.prompts.isEmpty {
            SettingsSection(label: "prompts", count: detail.prompts.count) {
                ForEach(detail.prompts, id: \.name) { prompt in
                    ListRow(
                        title: prompt.command.isEmpty ? prompt.name : prompt.command,
                        subtitle: [ConnectorWords.secondaryTitle(prompt.title, name: prompt.name), prompt.description, prompt.arguments.isEmpty ? nil : prompt.arguments.map { $0.required ? $0.name : "\($0.name)?" }.joined(separator: " ")]
                            .compactMap { $0 }.joined(separator: " · ")
                    )
                }
            }
        }

        familySettings(detail)

        if !detail.usedBy.isEmpty {
            SettingsSection(label: "used by", count: detail.usedBy.count) {
                ForEach(detail.usedBy, id: \.routineId) { routine in
                    ListRow(title: routine.name, chevron: true, onTap: { app.router.show(.routine(id: routine.routineId, run: nil)) })
                }
            }
        }

        AppButton("Disconnect", variant: .destructive) {
            confirmation = Confirmation(
                title: "Disconnect \(connector.displayName)?",
                message: "Sessions and routines lose what it gives them. Its sign-in is deleted from the server.",
                action: "Disconnect"
            ) {
                Task { if await model.disconnect() { dismiss() } }
            }
        }
        .padding(.top, 8)
    }

    private func reconnect(_ connector: ConnectorSummary) {
        switch connector.credential {
        case .token:
            if let entry { sheet = .token(entry) }
        case .appPassword:
            if let entry { sheet = .tangled(entry) }
        default:
            signIn.start(ConnectorsModel.reconnectTarget(connector)) { account in
                model.notice = account.map { "Reconnected \($0)." } ?? "Reconnected."
                Task { await model.load() }
            }
        }
    }

    private func toolsSection(_ detail: ConnectorDetail) -> some View {
        SettingsSection(label: "tools", count: detail.tools.filter { !$0.removed }.count) {
            // Presets are for an MCP connector's tools (the server refuses them elsewhere).
            if detail.connector.family == .mcp, detail.tools.contains(where: { $0.kindSource != .builtin }) {
                Menu {
                    ForEach(ConnectorWords.presets, id: \.self) { preset in
                        Button { Task { await model.applyPreset(preset) } } label: {
                            Text(ConnectorWords.presetTitle(preset))
                            Text(ConnectorWords.presetDetail(preset))
                        }
                    }
                } label: {
                    Mono("Presets…", size: 13, color: Palette.primary).padding(.vertical, 8)
                }
                .disabled(model.busy)
            }
            if detail.tools.contains(where: \.new) {
                HStack {
                    Hint("New tools are marked. Change one, apply a preset, or mark them reviewed as they are.")
                    Spacer()
                    AppButton("Mark reviewed", variant: .outline, disabled: model.busy) { Task { await model.markToolsReviewed() } }
                }
                .padding(.vertical, 6)
            }
            ForEach(model.tools) { tool in toolRow(tool) }
        }
    }

    private func toolRow(_ tool: ConnectorTool) -> some View {
        let readOnly = ConnectorWords.isReadOnly(tool)
        var menu: [RowAction] = []
        if ConnectorWords.canSetPermission(tool) {
            for permission in ConnectorWords.permissions where permission != tool.permission {
                menu.append(RowAction(title: ConnectorWords.permissionLabel(permission)) { Task { await model.setPermission(tool, permission) } })
            }
        }
        for choice in ConnectorWords.kindChoices(tool) where !(choice.kind == tool.kind && tool.kindSource == .owner) {
            menu.append(RowAction(title: choice.label) { Task { await model.setKind(tool, choice.kind) } })
        }
        return ListRow(
            // The real name leads; the server's title only follows it.
            title: tool.name,
            subtitle: [ConnectorWords.kindLabel(tool), "\(ConnectorWords.permissionLabel(tool.permission)) — \(ConnectorWords.behaviourLine(tool.behaviour))"]
                .joined(separator: " · "),
            tag: tool.removed ? "removed" : ConnectorWords.newBadge(tool),
            tagTone: tool.new ? .ok : .muted,
            disabled: readOnly,
            dimmed: tool.removed,
            menu: menu
        ) {
            if let title = ConnectorWords.secondaryTitle(tool.title, name: tool.name) {
                Text(title).font(AppFont.sans(12.5)).foregroundStyle(Palette.foreground.opacity(0.8)).lineLimit(1)
            }
            if !tool.description.isEmpty { Hint(tool.description) }
            if let note = ConnectorWords.globalNote(tool) { Hint(note) }
            if readOnly, !tool.removed { Hint("This build can't change this tool; the web page can.") }
        }
    }

    @ViewBuilder private func familySettings(_ detail: ConnectorDetail) -> some View {
        if let git = detail.settings.git {
            SettingsSection(label: "repositories") {
                if !git.forgeCapabilities.isEmpty {
                    Mono(git.forgeCapabilities.joined(separator: " · ")).padding(.vertical, 8)
                }
                let app = self.app
                RepoLinksSection(list: repoLinks.model { RepoLinksList(seam: { app.seam }, feedback: .haptics) })
            }
        }
        if let channel = detail.settings.channel { pairing(detail, channel) }
        if let mcp = detail.settings.mcp {
            SettingsSection(label: "transport") {
                VStack(alignment: .leading, spacing: 6) {
                    Mono(mcp.transport == .stdio ? "stdio · in the session sandbox" : "HTTP")
                    if let url = mcp.url { Mono(url, color: Palette.foreground).textSelection(.enabled) }
                    if let command = mcp.command { Mono(([command] + mcp.args).joined(separator: " "), color: Palette.foreground) }
                    if !mcp.secretNames.isEmpty { Mono("stored: \(mcp.secretNames.joined(separator: ", "))") }
                    if let resources = detail.resourceCount { Mono("\(resources) resources (Content, coming later)") }
                    AppButton("Edit", variant: .outline) { sheet = .mcp }
                }
                .padding(.vertical, 10)
            }
        }
    }

    private func pairing(_ detail: ConnectorDetail, _ channel: ChannelConnectorSettings) -> some View {
        SettingsSection(label: "pairing") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(channel.pendingPairings, id: \.code) { pending in
                    HStack {
                        Mono("\(pending.peerId) · code \(pending.code)", color: Palette.foreground)
                        Spacer()
                        AppButton("Pair", variant: .outline, disabled: model.busy) { Task { _ = await model.pair(pending.code) } }
                    }
                }
                HStack(spacing: 8) {
                    AppField(placeholder: "pairing code", text: $pairingCode, keyboard: .numberPad)
                    AppButton("Pair", disabled: pairingCode.jsTrim.isEmpty || model.busy) {
                        Task { if await model.pair(pairingCode) { pairingCode = "" } }
                    }
                }
                ForEach(channel.pairedPeers, id: \.self) { peer in
                    ListRow(title: peer, menu: [RowAction(title: "Unpair", destructive: true) { Task { await model.unpair(peer) } }])
                }
                AppButton("Edit settings", variant: .outline) {
                    let summary = detail.connector
                    sheet = .channel(ChannelSummary(
                        id: summary.id, kind: ConnectorWords.channelKind(summary) ?? .telegram, displayName: summary.displayName,
                        enabled: summary.enabled, hasSecret: channel.hasSecret, settings: channel.settings, pairedPeers: channel.pairedPeers
                    ))
                }
            }
            .padding(.vertical, 10)
        }
    }
}

// MARK: - a session's connectors

/// The session sheet's Connectors section: a switch per connector, an MCP
/// connector's tools, the Refresh tools note, and the warning when many are on.
/// Not drawn for a server without the switches.
struct SessionConnectorsSection: View {
    let sessionId: String
    @Environment(AppModel.self) private var app
    @State private var kept = Kept<SessionConnectorsModel>()

    var body: some View {
        let app = self.app
        let id = sessionId
        SessionConnectorsView(model: kept.model { SessionConnectorsModel(sessionId: id, seam: { app.seam }, feedback: .haptics) })
    }
}

private struct SessionConnectorsView: View {
    @Bindable var model: SessionConnectorsModel
    @State private var open: Set<String> = []

    var body: some View {
        Group {
            if model.shown {
                PanelSection(label: "connectors") {
                    VStack(alignment: .leading, spacing: 10) {
                        if model.state?.legacy == true { Hint(ConnectorWords.legacyNote) }
                        if let warning = model.warning { Text(warning).font(AppFont.sans(12.5)).foregroundStyle(Palette.warning) }
                        if let error = model.error { ErrorText(error) }
                        if model.readOnly { Hint(ConnectorWords.readOnlySessionNote) }
                        if model.rows.isEmpty, model.fixedRows.isEmpty { Mono("No connectors for sessions.") }
                        ForEach(model.rows) { row in connectorRow(row) }
                        ForEach(model.fixedRows) { row in
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 2) {
                                    BodyText(row.displayName, medium: true)
                                    ConnectorHealthLine(health: row.health)
                                }
                                Spacer()
                                Mono(ConnectorWords.fixedRowLine(row))
                            }
                            .accessibilityElement(children: .combine)
                        }
                        if model.needsRefresh, !model.readOnly {
                            Hint(ConnectorWords.pendingNote)
                            AppButton("Refresh tools", variant: .outline, busy: model.refreshing) { Task { await model.refreshTools() } }
                        }
                    }
                    .padding(14)
                }
            }
        }
        .task { await model.load() }
    }

    @ViewBuilder private func connectorRow(_ row: SessionConnector) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { row.on }, set: { on in Task { await model.setOn(row.connectorId, on) } })) {
                VStack(alignment: .leading, spacing: 2) {
                    BodyText(row.displayName, medium: true)
                    if let detail = ConnectorWords.sessionSwitchDetail(row) {
                        Text(detail).font(AppFont.sans(12.5)).foregroundStyle(Palette.mutedForeground)
                    }
                    ConnectorHealthLine(health: row.health)
                    if row.on, !row.toolsPending.isEmpty { Mono("added: \(row.toolsPending.joined(separator: ", "))", color: Palette.warning) }
                }
            }
            .tint(Palette.primary)
            .disabled(model.busy)
            let chatTools = ConnectorWords.chatSessionTools(row.definitionKey)
            if row.on, chatTools.count > 1 {
                // Built-in tools: one name across every connector, permission set
                // per name on the Connectors page; here only on or off.
                Button {
                    if open.contains(row.connectorId) { open.remove(row.connectorId) } else { open.insert(row.connectorId) }
                } label: {
                    Mono(ConnectorWords.toolsButton(row), color: Palette.primary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(open.contains(row.connectorId) ? "Shown" : "Hidden")
                if open.contains(row.connectorId) {
                    ForEach(chatTools, id: \.self) { name in
                        Toggle(isOn: Binding(
                            get: { !row.toolsOff.contains(name) },
                            set: { on in Task { await model.setTool(row.connectorId, tool: name, on: on) } }
                        )) {
                            Mono(name, color: Palette.foreground)
                        }
                        .tint(Palette.primary)
                        .disabled(model.busy)
                        .padding(.leading, 12)
                        .accessibilityLabel("\(name) in this session")
                    }
                }
            }
            if row.on, row.definitionKey == "mcp" {
                Button {
                    if open.contains(row.connectorId) { open.remove(row.connectorId) } else {
                        open.insert(row.connectorId)
                        Task { await model.loadTools(row.connectorId) }
                    }
                } label: {
                    Mono(open.contains(row.connectorId) ? "Hide tools" : "Tools…", color: Palette.primary)
                }
                .buttonStyle(.plain)
                if open.contains(row.connectorId) {
                    ForEach(model.tools[row.connectorId] ?? [], id: \.name) { tool in
                        Toggle(isOn: Binding(
                            get: { !row.toolsOff.contains(tool.name) },
                            set: { on in Task { await model.setTool(row.connectorId, tool: tool.name, on: on) } }
                        )) {
                            Mono(tool.name, color: Palette.foreground)
                        }
                        .tint(Palette.primary)
                        .padding(.leading, 12)
                    }
                    if !row.toolsOff.isEmpty {
                        Button { Task { await model.allToolsOn(row.connectorId) } } label: { Mono("Every tool on", color: Palette.primary) }
                            .buttonStyle(.plain)
                            .padding(.leading, 12)
                    }
                }
            }
        }
    }
}

// MARK: - a routine's grants

/// The routine editor's Connectors section: a grant per connector, each
/// opening the tools to allow. Unresolved tools block saving (the editor says so).
struct RoutineGrantsSection: View {
    @Bindable var editor: RoutineEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Meta("connectors")
            if editor.grants.isEmpty { Hint("This routine uses no connector. Add one to let its runs use that connector's tools.") }
            ForEach(editor.grants) { grant in
                NavigationLink {
                    RoutineGrantScreen(editor: editor, connectorId: grant.connectorId)
                } label: {
                    grantRow(grant)
                }
                .buttonStyle(.plain)
            }
            if !editor.ungranted.isEmpty {
                Menu {
                    ForEach(editor.ungranted) { connector in
                        Button(connector.displayName) { Task { await editor.addGrant(connector.id) } }
                    }
                } label: {
                    Mono("+ Add a connector", color: Palette.primary).frame(minHeight: 36)
                }
            }
            if editor.grants.contains(where: \.needsReview) {
                AppButton("Mark grants reviewed", variant: .outline) { editor.markReviewed() }
                Hint("Saving sends them as they stand, which clears the Review badge.")
            }
        }
    }

    private func grantRow(_ grant: RoutineConnectorGrant) -> some View {
        let item = editor.checkItem(grant.connectorId)
        let undecided = item?.unresolved.count ?? editor.undecided(grant.connectorId).count
        let allowed = grant.tools.values.filter { $0 == .allow }.count
        return ListRow(
            title: editor.grantName(grant.connectorId),
            subtitle: "\(allowed) allowed" + (undecided > 0 ? " · \(undecided) undecided" : ""),
            tag: grant.needsReview || item?.needsReview == true ? ConnectorWords.reviewBadge : grant.grantedBy == .agent ? "agent" : nil,
            tagTone: .warn,
            warn: item?.problem,
            chevron: true
        )
    }
}

private struct RoutineGrantScreen: View {
    @Bindable var editor: RoutineEditorModel
    let connectorId: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let grant = editor.grant(connectorId)
        let item = editor.checkItem(connectorId)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let item { ConnectorHealthLine(health: item.health) }
                if let problem = item?.problem { Text(problem).font(AppFont.sans(13)).foregroundStyle(Palette.warning) }
                if let note = ConnectorWords.chatGrantNote(editor.definitionKey(connectorId)) {
                    Hint(note)
                } else if grant?.grantedBy == .agent {
                    Hint(ConnectorWords.agentGrantNote)
                }
                // A chat grant has one decision; its row is the whole choice.
                if !editor.undecided(connectorId).isEmpty, !editor.isChatGrant(connectorId) {
                    AppButton("Allow reads, not the rest", variant: .outline) { Task { await editor.decideRest(connectorId) } }
                }
                ForEach(editor.grantToolList(connectorId), id: \.name) { tool in
                    GrantToolRow(editor: editor, connectorId: connectorId, tool: tool)
                }
                if let removed = item?.removed, !removed.isEmpty {
                    Hint("No longer on the server: \(removed.joined(separator: ", ")).")
                }
                AppButton("Remove this grant", variant: .destructive) {
                    Task {
                        await editor.removeGrant(connectorId)
                        dismiss()
                    }
                }
            }
            .padding(20)
        }
        .background(Palette.background)
        .navigationTitle(editor.grantName(connectorId))
        .navigationBarTitleDisplayMode(.inline)
        .task { await editor.loadGrantTools(connectorId) }
    }
}
/// One tool in a grant: allowed or not, or not yet decided.
private struct GrantToolRow: View {
    let editor: RoutineEditorModel
    let connectorId: String
    let tool: ConnectorTool

    var body: some View {
        let decision: RoutineToolDecision? = editor.grant(connectorId)?.tools[tool.name]
        let selected: String = decision.map { $0 == .allow ? "allow" : "never" } ?? ""
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Mono(tool.name, size: 13, color: Palette.foreground)
                Spacer()
                if decision == nil { Chip("undecided", color: Palette.warning) }
            }
            if let note = ConnectorWords.grantToolNote(editor.grant(connectorId), tool: tool.name) {
                Text(note).font(AppFont.sans(12.5)).foregroundStyle(Palette.mutedForeground)
            }
            SheetSegments(label: ConnectorWords.kindLabel(tool), options: Self.options, selected: selected) { key in
                Task { await editor.decide(connectorId, tool: tool.name, RoutineToolDecision(rawValue: key)) }
            }
        }
        .padding(.vertical, 6)
    }

    private static let options = [SheetOption(key: "allow", label: "Allowed"), SheetOption(key: "never", label: "Not allowed")]
}
#endif
