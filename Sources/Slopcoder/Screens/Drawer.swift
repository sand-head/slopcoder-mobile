#if canImport(UIKit)
import SlopcoderCore
import SwiftUI
import UIKit

/// How the sidebar stands in for the tab bar, if it does.
enum DrawerLayout: Equatable {
    /// A tab bar: compact in either direction.
    case none
    /// Taller than wide: slid over the page from the bar's sidebar button.
    case overlay
    /// Wider than tall: beside the page, until it is hidden.
    case docked
}

/// The sidebar that stands in for the tab bar on a window regular both ways.
///
/// An iPad, and the inner display of an iPhone Duo, which is laid out as one. A list
/// beside a session leaves each too narrow to read there, and a tab bar along
/// the top takes a row from both. So, as in Claude on the same display, the
/// page has a column of its own — the list, and what it opens pushed over it —
/// and the pages are reached from a sidebar: beside the page in landscape, and
/// slid over it from the leading edge in portrait.
///
/// Present in the environment exactly when the window is laid out that way;
/// everything that changes with it asks for it as an optional.
@MainActor
@Observable
final class Drawer {
    /// Showing: over the page, or beside it.
    var isOpen = false
    /// Beside the page rather than over it.
    private(set) var docked = false

    /// A new layout: docked, it shows; over the page, it waits to be asked.
    func settle(docked: Bool) {
        self.docked = docked
        isOpen = docked
    }

    /// Whether the bar needs a button to show it: it is not already beside the page.
    var wantsButton: Bool { !(docked && isOpen) }

    func toggle() {
        if !isOpen {
            // A keyboard left up would sit over the sidebar.
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        isOpen.toggle()
    }

    func close() { isOpen = false }
}

extension View {
    /// The sidebar button, at the leading end of the bar, where there is a sidebar.
    func drawerButton() -> some View { modifier(DrawerButton()) }

    /// A tab's root page hides the tab bar where the sidebar stands in for it.
    func drawerHidesTabBar() -> some View { modifier(DrawerHidesTabBar()) }

    /// A tab's root title. With a tab bar: large, under the bar. With a sidebar:
    /// the sidebar button and then the title, large, at the leading end of the
    /// bar — one row, as Claude has it on the same display. The system's own
    /// title cannot be that: on iOS 26 a title in the bar takes the leading end
    /// and moves the leading items to the trailing one.
    func pageTitle(_ title: String) -> some View { modifier(PageTitle(title: title)) }
}

/// Shows the sidebar. Neutral, as the bar's other buttons are, not the accent.
private struct DrawerToggle: View {
    let drawer: Drawer

    var body: some View {
        BarButton("Show sidebar", systemImage: "sidebar.leading") { withAnimation(.snappy) { drawer.toggle() } }
            .tint(Palette.foreground)
            .accessibilityIdentifier("drawer.toggle")
    }
}

private struct DrawerButton: ViewModifier {
    @Environment(Drawer.self) private var drawer: Drawer?

    func body(content: Content) -> some View {
        content.toolbar {
            if let drawer, drawer.wantsButton {
                ToolbarItem(placement: .topBarLeading) { DrawerToggle(drawer: drawer) }
            }
        }
    }
}

private struct DrawerHidesTabBar: ViewModifier {
    @Environment(Drawer.self) private var drawer: Drawer?

    func body(content: Content) -> some View {
        content.toolbar(drawer == nil ? .automatic : .hidden, for: .tabBar)
    }
}

private struct PageTitle: ViewModifier {
    let title: String
    @Environment(Drawer.self) private var drawer: Drawer?

    // One shape either way, with only values and toolbar items changing, so a
    // page that turns or folds keeps what is in it.
    func body(content: Content) -> some View {
        content
            // Still the page's name: the back button's, VoiceOver's, the app switcher's.
            .navigationTitle(title)
            .toolbarTitleDisplayMode(drawer == nil ? .large : .inline)
            .toolbar {
                if let drawer {
                    // An empty centre in place of the bar's own title, which the
                    // leading one below stands in for.
                    ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                    if drawer.wantsButton {
                        ToolbarItem(placement: .topBarLeading) { DrawerToggle(drawer: drawer) }
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        Text(title)
                            .font(AppFont.sansMedium(28, relativeTo: .title))
                            .foregroundStyle(Palette.foreground)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.leading, 4)
                            .accessibilityAddTraits(.isHeader)
                    }
                    .bareInBar()
                }
            }
    }
}

private extension ToolbarItem {
    /// Words, not a button: no glass behind them (iOS 26).
    @ToolbarContentBuilder
    func bareInBar() -> some ToolbarContent {
        if #available(iOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
    }
}

/// The sidebar itself, and the scrim it lays over the page.
struct DrawerOverlay: View {
    @Bindable var drawer: Drawer

    var body: some View {
        ZStack(alignment: .leading) {
            if drawer.isOpen {
                Color.black.opacity(0.5)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.snappy) { drawer.close() } }
                    .accessibilityLabel("Close sidebar")
                    .accessibilityAddTraits(.isButton)
                    .transition(.opacity)
                DrawerPanel(drawer: drawer)
                    .transition(.move(edge: .leading))
            }
        }
    }
}

/// The sidebar's page list: over the page, or docked beside it.
struct DrawerPanel: View {
    let drawer: Drawer

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(RoutineAlert.self) private var alert

    /// Wide enough for a page's name and a badge, never most of the window.
    private static let width: CGFloat = 320

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    item(.sessions, "Sessions", .sessions)
                    item(.routines, "Routines", .routines, badged: alert.anyFailed)
                    item(.artifacts, "Artifacts", .artifacts)
                    item(.settings, "Settings", .settings)
                    if let recents = app.recents { RecentList(recents: recents, onOpen: dismissIfOver) }
                }
                .padding(.horizontal, 12)
                .padding(.top, 12)
                // Room to scroll the last row clear of the new-session button.
                .padding(.bottom, 72)
            }
            // The button floats over the list's end, as Claude's does.
            .overlay(alignment: .bottom) { footer }
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar.ignoresSafeArea())
        .overlay(alignment: .trailing) {
            Rectangle().fill(Palette.border).frame(width: 1).ignoresSafeArea()
        }
        .accessibilityAddTraits(drawer.docked ? [] : .isModal)
        .accessibilityAction(.escape) { if !drawer.docked { close() } }
        .gesture(
            // Swiped back the way it came.
            DragGesture(minimumDistance: 24).onEnded { drag in
                if drag.translation.width < -60, abs(drag.translation.width) > abs(drag.translation.height) { close() }
            }
        )
    }

    private var header: some View {
        HStack {
            Brand(height: 22)
            Spacer()
            Button { close() } label: {
                Image(systemName: "sidebar.leading")
                    .font(.system(size: 17, weight: .regular))
                    .frame(width: 24, height: 24)
            }
            .modifier(GlassCircle())
            .accessibilityLabel("Hide sidebar")
            .accessibilityIdentifier("drawer.hide")
        }
        .padding(.leading, 20)
        .padding(.trailing, 14)
        .padding(.top, 6)
        .frame(minHeight: 52)
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button {
                router.startNewSession()
                dismissIfOver()
            } label: {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Palette.background)
                    .frame(width: 52, height: 52)
                    .background(Palette.foreground, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("New session")
            .accessibilityIdentifier("drawer.newSession")
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    private func item(_ tab: AppTab, _ title: String, _ glyph: Glyph, badged: Bool = false) -> some View {
        let selected = router.tab == tab
        return Button {
            router.choose(tab)
            dismissIfOver()
        } label: {
            HStack(spacing: 12) {
                GlyphMark(glyph: glyph, size: 22, color: Palette.foreground)
                Text(title)
                    .font(AppFont.sans(17, relativeTo: .body))
                    .foregroundStyle(Palette.foreground)
                Spacer(minLength: 0)
                if badged {
                    Circle().fill(Palette.destructive).frame(width: 8, height: 8)
                        .accessibilityLabel("A run failed")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: Radius.xl)
                    .fill(Palette.muted)
                    .opacity(selected ? 1 : 0)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("drawer.\(title.lowercased())")
    }

    private func close() {
        withAnimation(.snappy) { drawer.close() }
    }

    /// Having gone somewhere: over the page, step out of its way; beside it, stay.
    private func dismissIfOver() {
        if !drawer.docked { close() }
    }
}

/// The latest sessions, under the pages: one tap back into whatever you were
/// just in. Read while the sidebar is on screen, and kept current by the
/// registry push the sessions page listens for.
private struct RecentList: View {
    let recents: RecentSessions
    let onOpen: () -> Void

    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Recents")
                    .font(AppFont.sans(15, relativeTo: .subheadline))
                    .foregroundStyle(Palette.mutedForeground)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    router.startNewSession()
                    onOpen()
                } label: {
                    HStack(spacing: 4) {
                        Text("View all")
                        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                    }
                    .font(AppFont.sans(15, relativeTo: .subheadline))
                    .foregroundStyle(Palette.mutedForeground)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("All sessions")
            }
            .padding(.horizontal, 14)
            .padding(.top, 20)

            ForEach(recents.sessions ?? []) { session in
                row(session)
            }
        }
        .task { await recents.opened() }
        .onDisappear { recents.close() }
    }

    private func row(_ session: SessionSummary) -> some View {
        let open = router.tab == .sessions && router.selection(on: .sessions) == .session(id: session.id)
        let activity = SessionActivity(session)
        return Button {
            router.tab = .sessions
            router.select(.session(id: session.id))
            onOpen()
        } label: {
            HStack(spacing: 12) {
                ActivityDot(activity: activity)
                    .frame(width: 22)
                Text(session.title)
                    .font(AppFont.sans(16, relativeTo: .body))
                    .foregroundStyle(Palette.foreground)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: Radius.xl)
                    .fill(Palette.muted)
                    .opacity(open ? 1 : 0)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(session.title), \(activity.label.lowercased())")
        .accessibilityAddTraits(open ? .isSelected : [])
    }
}

/// A round glass button on iOS 26, as the bar's own are; a plain disc before.
private struct GlassCircle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            content
                .buttonStyle(.plain)
                .padding(10)
                .background(Palette.muted, in: Circle())
        }
    }
}
#endif
