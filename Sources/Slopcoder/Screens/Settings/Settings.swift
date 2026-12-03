#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// The settings hub, laid out as iOS's own grouped settings are (and Claude's
/// after them): who is signed in and to what, then a card per part of the
/// workspace with a sentence-case heading, then the appearance, then the way
/// out. Which pages sit in which card is `SettingsHub`, in the core.
struct SettingsScreen: View {
    @Environment(AppModel.self) private var model
    @State private var counts: [SettingsPage: String] = [:]
    @State private var serverVersion: String?
    /// Who `me` says is signed in; nil on a server that cannot say, which hides Storage.
    @State private var me: CurrentUser?
    @State private var confirmation: Confirmation?
    @AppStorage(Night.oledKey) private var oledBlack = false
    @AppStorage(AppearanceMode.storageKey) private var appearance = AppearanceMode.fallback.rawValue

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                account
                ForEach(SettingsHub.groups(isAdmin: SettingsHub.showsStorage(me), connectors: model.connectorSupport), id: \.title) { group in
                    PanelSection(label: group.title, style: .grouped) {
                        ForEach(Array(group.pages.enumerated()), id: \.element) { index, page in
                            if index > 0 { PanelDivider() }
                            pageRow(page)
                        }
                    }
                }
                appearanceSection
                PanelSection(style: .grouped) {
                    Button { askToSignOut() } label: {
                        PanelRow(
                            icon: "log-out", title: "Sign out", accessory: .none,
                            tint: Palette.destructive, titleColor: Palette.destructive
                        )
                    }
                    .buttonStyle(PanelButtonStyle())
                    .accessibilityIdentifier("settings.signOut")
                }
                VStack(alignment: .leading, spacing: 8) {
                    Brand(height: 13)
                    Meta("version \(AppInfo.label)")
                }
                .opacity(0.7)
                .padding(.horizontal, PanelStyle.grouped.inset)
                .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .readingWidth()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .pageBackground()
        .pageTitle("Settings")
        .confirms($confirmation)
        .task { await load() }
        .onAppear { Task { await load() } }
        // The counts beside each row change on the pages they lead to.
        .onChange(of: model.router.settings) { _, _ in Task { await load() } }
    }

    private var account: some View {
        PanelSection(label: "Account", style: .grouped) {
            PanelRow(icon: "user-round", title: "Signed in as", value: model.auth.credential?.userName ?? "—", accessory: .none)
            PanelDivider()
            PanelDetailRow(icon: "server", title: "Server", value: model.auth.credential?.server ?? "—", mono: true)
            PanelDivider()
            PanelRow(icon: "info", title: "Server version", value: serverVersion ?? "—", accessory: .none, monoValue: true)
            PanelDivider()
            PanelRow(icon: "smartphone", title: "This device", value: "iPhone (slopcoder)", accessory: .none)
        }
    }

    private func pageRow(_ page: SettingsPage) -> some View {
        Button { model.router.select(.settings(page)) } label: {
            PanelRow(icon: SettingsHub.icon(page), title: SettingsHub.title(page), value: counts[page])
        }
        .buttonStyle(PanelButtonStyle())
        // Beside the page it opened, in a wide window, the row stays marked.
        .openBeside(model.router.selection(on: .settings) == .settings(page), flush: true)
        .accessibilityIdentifier("settings.\(page.rawValue)")
    }

    private var appearanceSection: some View {
        PanelSection(
            label: "Appearance",
            footer: "OLED black: in dark mode, true-black backgrounds that switch an OLED screen’s pixels off. It changes nothing in light mode.",
            style: .grouped
        ) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    AppearanceThumbnail(mode: mode, chosen: AppearanceMode(stored: appearance) == mode) {
                        Haptics.select()
                        appearance = mode.rawValue
                    }
                }
            }
            .padding(.horizontal, PanelStyle.grouped.inset)
            .padding(.vertical, 16)
            PanelDivider()
            PanelToggleRow(icon: "moon", title: "OLED black", isOn: $oledBlack)
        }
    }

    private func askToSignOut() {
        confirmation = Confirmation(
            title: "Sign out?",
            message: "This device’s key is dropped. It stays listed under API keys on the server until you revoke it there.",
            action: "Sign out"
        ) {
            Task { await model.auth.signOut() }
        }
    }

    /// Each count is read on its own: one that fails leaves its row bare rather
    /// than taking the page down.
    private func load() async {
        guard let seam = model.seam else { return }
        async let version = try? seam.serverProtocol()?.version
        async let user = try? seam.currentUser()
        async let connections = try? seam.connections()
        async let git = try? seam.gitConnections()
        async let nodes = try? seam.nodes()
        async let facets = try? seam.facets()
        async let skills = try? seam.skills()
        async let channels = try? seam.channels()
        // Whether the Connectors page is here: a 404 is an older server, which gets the old rows.
        async let connectors = Result { try await seam.connectorList() }

        serverVersion = await version
        // A failed ask keeps what an earlier one said rather than hiding a row.
        if let user = await user { me = user }
        if let models = await connections {
            let accounts = await git ?? []
            counts[.connections] = accounts.isEmpty ? String(models.count) : "\(models.count) · \(accounts.count) git"
        }
        if let nodes = await nodes { counts[.nodes] = String(nodes.count) }
        if let facets = await facets { counts[.facets] = String(facets.count) }
        if let skills = await skills { counts[.skills] = String(skills.count) }
        if let channels = await channels { counts[.channels] = String(channels.count) }
        switch await connectors {
        case .success(let list?):
            model.connectorSupport = .connectors
            counts[.connectors] = String(list.count)
            if let models = await connections { counts[.models] = String(models.count) }
        case .success(nil):
            model.connectorSupport = .legacy
        case .failure:
            break
        }
    }
}

/// One of Light, Dark and System: a small page in that look — two lines of
/// grey text and an accent dot — with its name under it. System is the two
/// halves, split corner to corner. Drawn in fixed colours, not the palette's
/// dynamic ones, so Light looks light while the app is dark.
private struct AppearanceThumbnail: View {
    let mode: AppearanceMode
    let chosen: Bool
    let action: () -> Void

    private static let day = Ink(ground: Color(css: "#ffffff"), line: Color(css: "#d9d6df"), dot: Color(css: "#007a55"))
    private static let night = Ink(ground: Color(css: "#17171d"), line: Color(css: "#3d3a45"), dot: Color(css: "#00bc7d"))

    private struct Ink {
        let ground: Color
        let line: Color
        let dot: Color
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                ZStack {
                    switch mode {
                    case .light: page(Self.day)
                    case .dark: page(Self.night)
                    case .system:
                        page(Self.day)
                        page(Self.night).clipShape(Diagonal())
                    }
                }
                .frame(height: 66)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Palette.border, lineWidth: 1))
                // The ring stands off the thumbnail, so it reads as a choice and
                // not as the thumbnail's own edge.
                .padding(3)
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(Palette.primary, lineWidth: 2)
                        .opacity(chosen ? 1 : 0)
                )
                Text(mode.label)
                    .font(AppFont.sans(15))
                    .foregroundStyle(chosen ? Palette.primary : Palette.foreground)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode == .system ? "System appearance" : "\(mode.label) appearance")
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }

    private func page(_ ink: Ink) -> some View {
        ZStack(alignment: .bottomTrailing) {
            ink.ground
            VStack(alignment: .leading, spacing: 6) {
                Capsule().fill(ink.line).frame(width: 38, height: 5)
                Capsule().fill(ink.line).frame(width: 26, height: 5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(10)
            Circle().fill(ink.dot).frame(width: 10, height: 10).padding(9)
        }
    }
}

/// The lower-right half of a rectangle, corner to corner.
private struct Diagonal: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The page a hub row leads to.
struct SettingsPageView: View {
    let page: SettingsPage

    var body: some View {
        switch page {
        case .usage: UsageScreen()
        case .storage: StoragePage()
        case .connectors: ConnectorsScreen()
        case .models: ConnectionsPage(gitPart: false)
        case .connections: ConnectionsPage()
        case .mcp: McpServersPage()
        case .nodes: RemoteNodesPage()
        case .terminal: TerminalPrefsPage()
        case .gitIdentity: GitIdentityPage()
        case .facets: FacetsPage()
        case .hooks: HooksPage()
        case .memory: MemoryPage()
        case .skills: SkillsPage()
        case .channels: ChannelsPage()
        case .apiKeys: ApiKeysPage()
        }
    }
}
#endif
