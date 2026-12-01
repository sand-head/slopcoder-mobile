#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// One directory of a browsable workspace — an owner's shared home, or a
/// session's workspace — pushed over the Storage page, and again for each
/// folder opened in it, so Back walks up the tree.
///
/// A treemap first, as WinDirStat draws one: the folder's children as
/// rectangles by size, and each child folder's own children inside it, so the
/// big thing two levels down is visible at a glance. Tapping a folder in it
/// opens that folder — tapping inside one of its children opens the folder it
/// sits in, where that child is one more tap away. Under the map, the same
/// children as a list, which is everything the map says in words: the map is
/// one VoiceOver element that names the largest few. Everything decidable —
/// the layout, the colours, the names, what opens, the states — is the
/// core's (`Treemap`, `TreemapColors`, `StorageNames`, `StorageTreeModel`).
struct StorageBrowserScreen: View {
    let rootId: String
    let path: StoragePath
    @Environment(AppModel.self) private var app
    @State private var kept = Kept<StorageTreeModel>()

    var body: some View {
        let app = self.app
        StorageBrowserView(screen: kept.model { StorageTreeModel(seam: { app.seam }, rootId: rootId, path: path) })
    }
}

private struct StorageBrowserView: View {
    let screen: StorageTreeModel
    @Environment(AppModel.self) private var app

    var body: some View {
        let phase = screen.phase
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ConnectionBanner(onRetry: { Task { await screen.load() } })
                    BrowserHeader(screen: screen) { crumb in app.router.browse(rootId: screen.rootId, path: crumb) }
                    switch phase {
                    case .loading:
                        Skeleton(rows: 3, height: 56)
                    case .scanned, .rescanning, .partial, .empty:
                        if case .partial = phase { StateLine(phase: phase) }
                        if let node = screen.node, !(node.children ?? []).isEmpty {
                            BrowserMap(screen: screen, node: node, open: open) { index in
                                withAnimation(.easeInOut(duration: 0.2)) { reader.scrollTo(index, anchor: .center) }
                            }
                            BrowserList(screen: screen, node: node, open: open)
                        } else if screen.node?.children == nil {
                            // Rescanning a folder whose contents the last scan did not keep.
                            StateLine(phase: .notKept(screen.tree?.problem ?? "The server did not keep what is in this folder."))
                        } else {
                            StateLine(phase: .empty)
                        }
                    case .notInScan:
                        // Never a dead end twenty levels down: up one, or to the top, where a rescan is.
                        StateLine(phase: phase)
                        WaysOut(
                            up: { app.router.browse(rootId: screen.rootId, path: screen.path.parent) },
                            top: screen.path.segments.count > 1 ? { app.router.browse(rootId: screen.rootId, path: StoragePath()) } : nil
                        )
                    default:
                        StateLine(phase: phase) { Task { await screen.load() } }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .readingWidth()
            }
        }
        .pageBackground()
        .navigationTitle(screen.path.segments.last.map(StorageNames.display) ?? (screen.tree?.rootLabel.isEmpty == false ? screen.tree!.rootLabel : "Workspace"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if phase != .notAdmin, phase != .gone, phase != .notInScan {
                ToolbarItem(placement: .primaryAction) {
                    KubaiBarButton("Scan again", icon: "rotate-cw") { Task { await screen.rescan() } }
                        .disabled(screen.refreshing || screen.polls)
                }
            }
        }
        .refreshable { await screen.rescan() }
        .task { await screen.load() }
        // Only while the page is on screen, and only while the root is being scanned.
        .task(id: screen.polls) { if screen.polls { await screen.watch() } }
    }

    private func open(_ index: Int) {
        guard let destination = screen.destination(index) else { return }
        Haptics.select()
        app.router.browse(rootId: screen.rootId, path: destination)
    }
}

/// What this is, where in it, how big, and when it was scanned.
private struct BrowserHeader: View {
    let screen: StorageTreeModel
    let jump: (StoragePath) -> Void

    var body: some View {
        let tree = screen.tree
        let crumbs = screen.path.crumbs(rootLabel: tree?.rootLabel ?? "")
        PanelSection(style: .grouped) {
            VStack(alignment: .leading, spacing: 10) {
                // The path, every folder on it a way back up; it scrolls
                // sideways where it is longer than a phone, and starts at its end.
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                                if index > 0 {
                                    Text("/").font(AppFont.mono(13)).foregroundStyle(Palette.mutedForeground).accessibilityHidden(true)
                                }
                                if index == crumbs.count - 1 {
                                    Text(crumb.label).font(AppFont.sansMedium(15)).foregroundStyle(Palette.foreground)
                                        .lineLimit(1)
                                        .accessibilityAddTraits(.isHeader)
                                } else {
                                    Button { jump(crumb.path) } label: {
                                        Text(crumb.label).font(AppFont.sans(15)).foregroundStyle(Palette.primary).lineLimit(1)
                                            .frame(minHeight: 32)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityHint("Goes up to this folder")
                                }
                            }
                        }
                        .id("crumbs")
                        .padding(.vertical, 2)
                    }
                    .onAppear { reader.scrollTo("crumbs", anchor: .trailing) }
                }
                if let node = screen.node {
                    Text(StorageTreeWords.summary(node))
                        .font(AppFont.sansMedium(22, relativeTo: .title3))
                        .foregroundStyle(Palette.foreground)
                }
                if let tree {
                    TimelineView(.periodic(from: .now, by: 60)) { timeline in
                        HStack(spacing: 8) {
                            if tree.measuring { ProgressView().controlSize(.small) }
                            Mono(StorageTreeWords.scanned(tree, in: TimeContext(now: timeline.date)), size: 12)
                            Spacer(minLength: 8)
                            if let trouble = screen.trouble {
                                Mono("could not ask again", size: 12, color: Palette.destructive)
                                    .accessibilityLabel("Could not ask again: \(trouble)")
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .padding(PanelStyle.grouped.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The ways back from a folder the latest scan does not have.
private struct WaysOut: View {
    let up: () -> Void
    var top: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            AppButton("Up a level", variant: .outline, action: up)
            if let top { AppButton("Top of the workspace", variant: .outline, action: top) }
        }
    }
}

/// A state's sentence, in a card, with a retry where one helps.
private struct StateLine: View {
    let phase: StorageTreeModel.Phase
    var retry: (() -> Void)?

    var body: some View {
        PanelSection(style: .grouped) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    if phase == .scanningFirst {
                        ProgressView().padding(.top, 2)
                    } else {
                        KubaiIcon(phase.icon, size: 22).foregroundStyle(warning ? Palette.warning : Palette.mutedForeground)
                    }
                    Text(phase.sentence ?? "")
                        .font(AppFont.sans(16))
                        .foregroundStyle(Palette.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let retry, case .failed = phase {
                    AppButton("Try again", variant: .outline, action: retry)
                }
            }
            .padding(PanelStyle.grouped.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var warning: Bool {
        switch phase {
        case .partial, .problem, .failed, .refused, .notKept: return true
        default: return false
        }
    }
}

// MARK: - the map

/// The treemap, drawn in one pass: every tile is a filled rectangle, not a view.
private struct BrowserMap: View {
    let screen: StorageTreeModel
    let node: StorageNode
    let open: (Int) -> Void
    let reveal: (Int) -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let children = node.children ?? []
        let slots = TreemapColors.slots(for: children)
        let dark = scheme == .dark
        GeometryReader { proxy in
            let rect = TreemapRect(x: 0, y: 0, width: Double(proxy.size.width), height: Double(proxy.size.height))
            let tiles = Treemap.layout(node, in: rect)
            Canvas { context, _ in
                for tile in tiles {
                    let slot = tile.top >= 0 ? slots[tile.top] : nil
                    let fill = TreemapColors.fill(slot: slot, dark: dark, depth: tile.depth, index: tile.index)
                    let frame = CGRect(x: tile.rect.x, y: tile.rect.y, width: tile.rect.width, height: tile.rect.height)
                    context.fill(Path(frame), with: .color(Color(css: fill)))
                    // A hairline of the ground between neighbours, so equal shades still part.
                    context.stroke(Path(frame), with: .color(Color(css: dark ? TreemapColors.ground.dark : TreemapColors.ground.light)), lineWidth: 0.5)
                    if tile.labelled, let index = tile.index {
                        let name = tile.depth == 1 ? children[index].name : (children[tile.top].children?[index].name ?? "")
                        label(name, in: frame, ink: TreemapColors.ink(on: fill), context: &context)
                    }
                }
                // The selection, ringed in ink over everything.
                if let selected = screen.selected, let tile = tiles.first(where: { $0.depth == 1 && $0.index == selected }) {
                    let frame = CGRect(x: tile.rect.x, y: tile.rect.y, width: tile.rect.width, height: tile.rect.height).insetBy(dx: 1, dy: 1)
                    context.stroke(Path(frame), with: .color(Palette.foreground), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let index = Treemap.child(at: Double(location.x), Double(location.y), in: tiles) else { return }
                screen.selected = index
                if screen.destination(index) != nil {
                    open(index)
                } else {
                    Haptics.select()
                    reveal(index)
                }
            }
        }
        .frame(height: 300)
        .clipShape(RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(StorageTreeWords.mapSummary(node))
        .accessibilityHint("The list below has every item.")
    }

    private func label(_ name: String, in frame: CGRect, ink: String, context: inout GraphicsContext) {
        // One line, cut in the middle to what the tile can hold.
        let room = max(3, Int((frame.width - 8) / 6.6))
        let text = Text(StorageNames.middleCut(StorageNames.display(name), max: room))
            .font(AppFont.sansMedium(11))
            .foregroundStyle(Color(css: ink))
        var clipped = context
        clipped.clip(to: Path(frame.insetBy(dx: 2, dy: 1)))
        clipped.draw(clipped.resolve(text), at: CGPoint(x: frame.minX + 4, y: frame.minY + 2), anchor: .topLeading)
    }
}

// MARK: - the list

private struct BrowserList: View {
    let screen: StorageTreeModel
    let node: StorageNode
    let open: (Int) -> Void

    var body: some View {
        let children = node.children ?? []
        let slots = TreemapColors.slots(for: children)
        PanelSection(label: "\(children.count) item\(children.count == 1 ? "" : "s"), biggest first", style: .grouped) {
            ForEach(Array(children.enumerated()), id: \.offset) { index, child in
                if index > 0 { PanelDivider() }
                let opens = screen.destination(index) != nil
                Button {
                    screen.selected = index
                    if opens { open(index) } else { Haptics.select() }
                } label: {
                    BrowserRow(child: child, parent: node, slot: slots[index], opens: opens, selected: screen.selected == index, path: screen.path)
                }
                .buttonStyle(PanelButtonStyle())
                .id(index)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(StorageTreeWords.spoken(child, of: node))
                .accessibilityHint(opens ? "Opens the folder" : StorageTreeWords.notOpenable(child, under: screen.path))
                .accessibilityAddTraits(screen.selected == index ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}

private struct BrowserRow: View {
    let child: StorageNode
    let parent: StorageNode
    let slot: Int?
    let opens: Bool
    let selected: Bool
    let path: StoragePath

    var body: some View {
        let style = PanelStyle.grouped
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: style.gap) {
                PanelIconView(icon: StorageTreeWords.icon(child), tint: SeriesPalette.color(slot))
                VStack(alignment: .leading, spacing: 2) {
                    Text(StorageNames.display(child.name))
                        .font(AppFont.sans(16))
                        .foregroundStyle(Palette.foreground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let files = StorageTreeWords.files(child) { Mono(files, size: 11.5) }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Mono(ByteSize.format(child.bytes), size: 13, color: Palette.foreground)
                    Mono(StorageShare.percent(child.bytes, of: parent.bytes), size: 11.5)
                }
                if opens {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.mutedForeground.opacity(0.7))
                        .accessibilityHidden(true)
                }
            }
            // Its share of this folder.
            GeometryReader { proxy in
                Capsule().fill(SeriesPalette.color(slot))
                    .frame(width: child.bytes > 0 ? max(3, proxy.size.width * StorageShare.fraction(child.bytes, of: parent.bytes)) : 0)
            }
            .frame(height: 4)
            .padding(.leading, style.iconColumn + style.gap)
            if selected, !opens {
                Text(StorageTreeWords.notOpenable(child, under: path))
                    .font(AppFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(Palette.mutedForeground)
                    .padding(.leading, style.iconColumn + style.gap)
            }
        }
        .padding(.horizontal, style.inset)
        .padding(.vertical, 10)
        .frame(minHeight: style.rowHeight)
        .background(selected ? Palette.foreground.opacity(0.08) : Color.clear)
        .contentShape(Rectangle())
    }
}
#endif
