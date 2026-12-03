// What the Settings hub lists, in what groups, and the appearance choice it
// offers. The symbols and the drawing are the app's; which pages exist, which
// card they sit in and who may see them is decided here, where it is tested.

import Foundation

/// One card of the hub: a heading in sentence case and the pages under it.
public struct SettingsGroup: Hashable, Sendable {
    public var title: String
    public var pages: [SettingsPage]

    public init(title: String, pages: [SettingsPage]) {
        self.title = title
        self.pages = pages
    }
}

public enum SettingsHub {
    /// The cards between the account and the appearance, top to bottom.
    ///
    /// Usage first: it is the page people open most. Storage sits beside it,
    /// for admins only — anyone else, and an older server that cannot say who
    /// is an admin, gets no row rather than one that leads to a refusal.
    ///
    /// Connectors replaces the git part of Connections, MCP servers and
    /// Channels; Models keeps the providers. A server known to lack the page
    /// (`connectors` answered 404) gets the old three rows instead. Until that
    /// is known the new rows show: the Connectors page itself falls back.
    public static func groups(isAdmin: Bool, connectors: ConnectorSupport = .unknown) -> [SettingsGroup] {
        let legacy = connectors == .legacy
        return [
            SettingsGroup(title: "Monitoring", pages: isAdmin ? [.usage, .storage] : [.usage]),
            SettingsGroup(title: "Models and tools", pages: legacy ? [.connections, .mcp, .nodes] : [.models, .connectors, .nodes]),
            SettingsGroup(title: "The agent", pages: [.facets, .hooks, .memory, .skills]),
            SettingsGroup(title: "Workspace", pages: [.terminal, .gitIdentity]),
            SettingsGroup(title: "Access", pages: legacy ? [.channels, .apiKeys] : [.apiKeys]),
        ]
    }

    /// A page's name: its row's title and its navigation bar's.
    public static func title(_ page: SettingsPage) -> String {
        switch page {
        case .usage: return "Usage"
        case .storage: return "Storage"
        case .connectors: return "Connectors"
        case .models: return "Models"
        case .connections: return "Connections"
        case .mcp: return "MCP servers"
        case .nodes: return "Remote nodes"
        case .terminal: return "Terminal"
        case .gitIdentity: return "Git identity"
        case .facets: return "Facets"
        case .hooks: return "Hooks"
        case .memory: return "Memory"
        case .skills: return "Skills"
        case .channels: return "Channels"
        case .apiKeys: return "API keys"
        }
    }

    /// The page's icon, by its name in the Kubai set (`KubaiIcons`).
    public static func icon(_ page: SettingsPage) -> String {
        switch page {
        case .usage: return "chart-bar"
        case .storage: return "hard-drive"
        case .connectors: return "plug"
        case .models: return "sparkles"
        case .connections: return "link"
        case .mcp: return "plug"
        case .nodes: return "server-rack"
        case .facets: return "bot"
        case .hooks: return "workflow"
        case .memory: return "notebook"
        case .skills: return "graduation-cap"
        case .terminal: return "terminal"
        case .gitIdentity: return "id-card"
        case .channels: return "messages-square"
        case .apiKeys: return "key"
        }
    }

    /// Whether the hub should show the Storage row, from what `me` answered:
    /// nil is an older server, or one that could not be asked.
    public static func showsStorage(_ me: CurrentUser?) -> Bool { me?.isAdmin == true }
}

/// Light, dark, or whatever the system is set to. Stored by its raw value, so
/// the strings are a contract with every install that has chosen one.
public enum AppearanceMode: String, CaseIterable, Hashable, Sendable {
    case light, dark, system

    public static let storageKey = "appearance.mode"
    /// An install from before the choice follows the system, as it always did.
    public static let fallback = AppearanceMode.system

    public init(stored: String?) {
        self = stored.flatMap(AppearanceMode.init(rawValue:)) ?? AppearanceMode.fallback
    }

    public var label: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        case .system: return "System"
        }
    }
}
