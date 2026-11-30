#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// What a drawn surface can do: write an input through its binding, press a
/// button, say which field has the keyboard. Handed down the node views in the
/// environment, so a component reaches it without every container passing it on.
struct SurfaceDriver {
    var surfaceId = ""
    /// The row the surface stands in, for the list to keep a focused field in view.
    var rowId = ""
    /// Inputs take typing and buttons take presses: online, the session can be
    /// pressed on, and no press is on its way.
    var interactive = false
    /// A press is on its way.
    var sending = false
    var write: @MainActor (A2UINodeID, JSONValue) -> Void = { _, _ in }
    var press: @MainActor (A2UINodeID) -> Void = { _ in }
    /// A field took the keyboard (its span in the row, top to bottom) or gave it up.
    var focus: @MainActor (ClosedRange<Double>?) -> Void = { _ in }
}

private struct SurfaceDriverKey: EnvironmentKey {
    static let defaultValue = SurfaceDriver()
}

/// Inside a Button: text draws as one plain run in the colour the button
/// gives it, not as prose with colours of its own (implementation guide §4).
private struct SurfaceInlineKey: EnvironmentKey {
    static let defaultValue = false
}

private struct InsideToolCardKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var insideToolCard: Bool {
        get { self[InsideToolCardKey.self] }
        set { self[InsideToolCardKey.self] = newValue }
    }

    var surfaceDriver: SurfaceDriver {
        get { self[SurfaceDriverKey.self] }
        set { self[SurfaceDriverKey.self] = newValue }
    }

    var surfaceInline: Bool {
        get { self[SurfaceInlineKey.self] }
        set { self[SurfaceInlineKey.self] = newValue }
    }
}

/// An A2UI surface in the transcript: the agent's form, choice or panel,
/// drawn natively, with where the last press stands beneath it.
struct SurfaceRow: View {
    let rowId: String
    let item: SurfaceItem
    /// A `render_ui` call is waiting on this surface.
    var waiting = false
    /// Presses can go anywhere: the session takes them (online is checked here).
    var canPress = true
    var onInput: @MainActor (String, A2UINodeID, JSONValue) -> Void = { _, _, _ in }
    var onPress: @MainActor (String, A2UINodeID) -> Void = { _, _ in }
    var onFocus: @MainActor (String, ClosedRange<Double>?) -> Void = { _, _ in }

    nonisolated static let space = "surfaceRow"

    @Environment(ConnectionStatus.self) private var connection

    var body: some View {
        switch item.status {
        case .unavailable:
            // Deleted, or a server that cannot say what it was: nothing to draw.
            EmptyView()
        case .loading:
            HStack(spacing: 8) {
                ProgressView().tint(Palette.mutedForeground)
                Mono("Loading \(item.surfaceId)…", size: 11)
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .combine)
        case .ready:
            if let tree = item.tree, let root = tree.root {
                content(tree, root)
            }
        }
    }

    private func content(_ tree: A2UIResolvedSurface, _ root: A2UINodeID) -> some View {
        let surfaceId = item.surfaceId
        let rowId = self.rowId
        let online = connection.reachable
        let driver = SurfaceDriver(
            surfaceId: surfaceId, rowId: rowId, interactive: canPress && online && !item.press.sending,
            sending: item.press.sending,
            write: { id, value in onInput(surfaceId, id, value) },
            press: { id in onPress(surfaceId, id) },
            focus: { span in onFocus(rowId, span) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            // Not the agent's: a press is the person's authorization, so whose
            // button it is must be seen before it is pressed.
            if let origin = item.origin {
                HStack(spacing: 6) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.mutedForeground)
                    Meta(origin.caption)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Shown by MCP server \(origin.server), tool \(origin.tool), not by the agent")
            }
            if waiting {
                HStack(spacing: 6) {
                    Diamond(color: Status.running)
                    Mono("The agent is waiting for you here", size: 11, color: Status.running)
                }
                .accessibilityElement(children: .combine)
            }
            A2UINodeView(id: root, tree: tree)
                .environment(\.surfaceDriver, driver)
                .disabled(!canPress)
            if let notice = item.press.notice {
                HStack(spacing: 6) {
                    if item.press.sending { ProgressView().controlSize(.mini).tint(Palette.mutedForeground) }
                    Text(notice)
                        .font(AppFont.sans(12, relativeTo: .caption))
                        .foregroundStyle(item.press.failed ? Palette.destructive : Palette.mutedForeground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
            } else if !online, canPress {
                Mono("Offline: this can be pressed once you are back online.", size: 11)
            }
        }
        .padding(.vertical, 6)
        .coordinateSpace(.named(SurfaceRow.space))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Surface \(surfaceId)")
    }
}

/// A press, as the user's own turn: where a typed message would stand.
struct SurfaceActionRow: View {
    let action: SurfaceActionItem

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "hand.tap")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.mutedForeground)
            VStack(alignment: .trailing, spacing: 2) {
                Text(action.line)
                    .font(AppFont.sans(Reading.userSize - 2))
                    .foregroundStyle(Palette.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if let origin = action.origin { Meta(origin.caption) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .background(Palette.userBubble, in: RoundedRectangle(cornerRadius: Radius.lg))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("You \(action.line)" + (action.origin.map { ", on a surface shown by MCP server \($0.server), tool \($0.tool)" } ?? ""))
    }
}
#endif
