#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

// The transcript catalog (`urn:slopcoder:a2ui:catalog:transcript:v1`): the
// components tool cards are drawn with, and agents may use in their own
// surfaces. What the old per-block tool card view drew, moved here and read
// from nodes. Each draws sensibly outside a `ToolCard` too.
//
// Host concerns are not the surface's: an approval card opened in full
// (`toolCardForceOpen`), routes built from ids through `Router`, and images
// fetched with the device's key, all come from the environment.

private struct ToolCardForceOpenKey: EnvironmentKey {
    static let defaultValue = false
}

/// Whether the `ToolCard` being drawn shows its hidden blocks: `nil` outside
/// any card, where a `Details` simply shows what it holds.
private struct ToolCardOpenKey: EnvironmentKey {
    static let defaultValue: Bool? = nil
}

/// The enclosing card's chips ("182 lines", "from 40"), which a read's peek
/// sheet repeats: host context, not part of the surface.
private struct ToolCardPeekFacetsKey: EnvironmentKey {
    static let defaultValue: [String] = []
}

extension EnvironmentValues {
    /// Everything shown: a call held at an approval gate, where a body behind a
    /// chevron is a body nobody read.
    var toolCardForceOpen: Bool {
        get { self[ToolCardForceOpenKey.self] }
        set { self[ToolCardForceOpenKey.self] = newValue }
    }

    var toolCardOpen: Bool? {
        get { self[ToolCardOpenKey.self] }
        set { self[ToolCardOpenKey.self] = newValue }
    }

    var toolCardPeekFacets: [String] {
        get { self[ToolCardPeekFacetsKey.self] }
        set { self[ToolCardPeekFacetsKey.self] = newValue }
    }
}

/// A tool call, as its card: the adapter's surface, resolved (cached on the
/// adapter's text) and drawn by the surface renderer. State is data, so a call
/// that finishes keeps the nodes it was drawn with, and whatever they hold.
struct ToolCardSurfaceView: View {
    let card: ToolCard
    let state: ToolCardState
    var forceOpen = false

    var body: some View {
        if let tree = ToolCardSurfaces.shared.tree(card, state: state), let root = tree.root {
            A2UINodeView(id: root, tree: tree)
                .environment(\.toolCardForceOpen, forceOpen)
                .environment(\.toolCardPeekFacets, card.peek?.facets ?? [])
        }
    }
}

extension A2UINode {
    /// A node of the transcript catalog, by type.
    var isTranscriptComponent: Bool { catalogId == ToolCardSurface.catalogId }
}

/// The transcript catalog's components, by type.
struct TranscriptComponent: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface

    var body: some View {
        switch node.type {
        case "ToolCard": ToolCardNode(node: node, tree: tree)
        case "Chip": ChipNode(node: node)
        case "Details": DetailsNode(node: node, tree: tree)
        case "PlainText": PlainTextNode(node: node)
        case "Code": CodeNode(node: node)
        case "Diff": DiffNode(node: node)
        case "EntryList": EntryListNode(node: node)
        case "Pairs": PairsNode(node: node)
        case "Artifact": ArtifactNode(node: node)
        case "SceneRender": SceneRenderNode(node: node)
        case "ToolImage": ToolImageNode(node: node)
        default: Placeholder(text: node.type.map { "[\($0)]" } ?? "[?]", label: "A component this app does not draw")
        }
    }
}

// MARK: - ToolCard, Chip, Details

private struct ToolCardNode: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface
    @Environment(\.toolCardForceOpen) private var forceOpen
    @State private var tapped = false

    private var state: ToolCardState {
        ToolCardState(rawValue: node.string("state") ?? "") ?? .running
    }

    var body: some View {
        let children = node.children("children")
        // The chevron opens the card when anything waits behind it.
        let hidden = children.contains { tree.nodes[$0]?.type == "Details" }
        let expanded = tapped || forceOpen
        VStack(alignment: .leading, spacing: 0) {
            if hidden {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { tapped.toggle() }
                } label: {
                    head(expanded: expanded, chevron: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibleName)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            } else {
                head(expanded: expanded, chevron: false)
                    .accessibilityElement(children: .combine)
            }
            if !children.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(children, id: \.self) { child in
                        A2UINodeView(id: child, tree: tree)
                    }
                }
                .environment(\.toolCardOpen, expanded)
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            }
        }
        .environment(\.insideToolCard, true)
    }

    private var accessibleName: String {
        let title = node.text("title")
        if !title.isEmpty { return title }
        return "\(node.text("verb")) \(node.text("subject"))".trimmingCharacters(in: .whitespaces)
    }

    private func head(expanded: Bool, chevron: Bool) -> some View {
        let title = node.text("title")
        let subject = node.text("subject")
        let style = node.string("subjectStyle") ?? "plain"
        return HStack(spacing: RowMetrics.gap) {
            mark.frame(width: RowMetrics.gutter)
            // A description, where the caller wrote one, says more on one line
            // than a verb and a command cut off at the screen's edge.
            if !title.isEmpty {
                Text(title).font(AppFont.sansMedium(12.5)).foregroundStyle(Palette.foreground).lineLimit(1)
                    .accessibilityHint("\(node.text("verb")) \(subject)")
            } else {
                Text(node.text("verb"))
                    .font(AppFont.sansMedium(12.5))
                    .foregroundStyle(Palette.foreground)
                    .lineLimit(1)
                    .fixedSize()
                if !subject.isEmpty {
                    Text(subject)
                        .font(style == "plain" ? AppFont.sans(12.5) : AppFont.mono(12))
                        .foregroundStyle(Palette.foreground)
                        .lineLimit(1)
                        // A path's tail is the part that tells files apart.
                        .truncationMode(style == "path" ? .head : .tail)
                }
            }
            HStack(spacing: 4) {
                ForEach(node.children("facets"), id: \.self) { facet in A2UINodeView(id: facet, tree: tree) }
            }
            .layoutPriority(-1)
            Spacer(minLength: 0)
            if chevron { Chevron(open: expanded) }
        }
        .padding(.vertical, RowMetrics.paddingVertical)
        .padding(.horizontal, RowMetrics.paddingHorizontal)
        .frame(minHeight: RowMetrics.minHeight)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var mark: some View {
        switch state {
        case .failed:
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.destructive)
                .accessibilityLabel("Failed")
        case .pending:
            Diamond(color: Status.running).accessibilityLabel("Waiting for approval")
        case .running:
            Dot(color: Status.running, size: RowMetrics.dot).accessibilityLabel("Running")
        case .ok:
            Dot(color: Status.ok, size: RowMetrics.dot).accessibilityLabel("Done")
        }
    }
}

/// A short fact in a header: `+3`, `exit 1`, `12 matches`.
private struct ChipNode: View {
    let node: A2UINode

    var body: some View {
        let text = node.text("text")
        let tone = node.string("tone")
        let color = tone == "positive" ? Status.ok : tone == "negative" ? Palette.destructive : Palette.mutedForeground
        Text(text)
            .font(AppFont.mono(10.5, relativeTo: .caption2))
            .foregroundStyle(color)
            .lineLimit(1)
            .truncationMode(.middle)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(color.opacity(tone == "positive" ? 0.16 : 0.14), in: RoundedRectangle(cornerRadius: 4))
            // No fixed size: a chip can be a branch name as easily as "+3", and
            // one that refuses to shrink pushes the card past the screen's edge.
    }
}

/// What a card shows only while it is open; outside a card, just its children.
private struct DetailsNode: View {
    let node: A2UINode
    let tree: A2UIResolvedSurface
    @Environment(\.toolCardOpen) private var open

    var body: some View {
        if open ?? true {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(node.children("children"), id: \.self) { child in A2UINodeView(id: child, tree: tree) }
            }
        }
    }
}

// MARK: - text, code, lists

/// A block's caption, in small capitals.
private struct BlockLabel: View {
    let node: A2UINode

    var body: some View {
        let label = node.text("label")
        if !label.isEmpty { Meta(label) }
    }
}

/// The box a block's text sits in, capped so a long output scrolls in place.
private struct BlockBox<Content: View>: View {
    var error = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        ScrollView {
            content().padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .background(error ? Palette.destructive.opacity(0.05) : Palette.muted.opacity(0.3), in: RoundedRectangle(cornerRadius: Radius.md))
        .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(error ? Palette.destructive.opacity(0.3) : Palette.border, lineWidth: 1))
    }
}

private struct PlainTextNode: View {
    let node: A2UINode

    var body: some View {
        let tone = node.string("tone")
        VStack(alignment: .leading, spacing: 3) {
            BlockLabel(node: node)
            BlockBox(error: tone == "error") {
                LinkedText(
                    text: node.text("text"),
                    color: tone == "error" ? Palette.destructive : tone == "muted" ? Palette.mutedForeground : Palette.foreground
                )
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct CodeNode: View {
    let node: A2UINode

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            BlockLabel(node: node)
            if node.bool("peek") == true {
                FilePeekCard(title: node.text("title").isEmpty ? "File" : node.text("title"), text: node.text("text"))
            } else {
                BlockBox {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(node.text("text")).font(AppFont.mono(11.5)).foregroundStyle(Palette.foreground).lineSpacing(3).textSelection(.enabled)
                    }
                }
            }
        }
    }
}

private struct EntryListNode: View {
    let node: A2UINode

    var body: some View {
        let entries = node.json("entries")?.array ?? []
        VStack(alignment: .leading, spacing: 3) {
            BlockLabel(node: node)
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        // Truncated rather than held at full width: a long path must
                        // not widen the card it is in.
                        LinkedText(text: A2UINumberText.interpolated(entry["text"]), font: AppFont.mono(12))
                            .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                        let detail = A2UINumberText.interpolated(entry["detail"])
                        if !detail.isEmpty {
                            LinkedText(text: detail, font: AppFont.mono(12), color: Palette.mutedForeground).lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}

private struct PairsNode: View {
    let node: A2UINode

    var body: some View {
        let pairs = node.json("pairs")?.array ?? []
        VStack(alignment: .leading, spacing: 3) {
            BlockLabel(node: node)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Mono(A2UINumberText.interpolated(pair["key"])).frame(minWidth: 68, alignment: .leading)
                        Text(A2UINumberText.interpolated(pair["value"])).font(AppFont.sans(12.5)).foregroundStyle(Palette.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

// MARK: - Diff

private struct DiffNode: View {
    let node: A2UINode

    var body: some View {
        let lines: [DiffLine] = (node.json("lines")?.array ?? []).map { line in
            let kind: DiffKind = switch line["kind"].string {
            case "add": .add
            case "remove": .remove
            case "hunk": .hunk
            default: .context
            }
            return DiffLine(kind, A2UINumberText.interpolated(line["text"]), oldNumber: line["oldLine"].int, newNumber: line["newLine"].int)
        }
        VStack(alignment: .leading, spacing: 3) {
            BlockLabel(node: node)
            DiffView(lines: lines)
        }
    }
}

/// A diff: its first lines, and the rest on request.
struct DiffView: View {
    let lines: [DiffLine]
    @State private var full = false

    static let preview = 12

    var body: some View {
        let shown = full ? lines : Array(lines.prefix(DiffView.preview))
        let numbered = lines.contains { $0.oldNumber != nil || $0.newNumber != nil }
        VStack(alignment: .leading, spacing: 4) {
            // Sideways scrolling, not wrapping: a wrapped diff line reads as two.
            ScrollView(.horizontal, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, line in DiffRow(line: line, numbered: numbered) }
                }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            }
            .background(Palette.muted.opacity(0.3))
            .clipShape(RoundedRectangle(cornerRadius: Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Palette.border, lineWidth: 1))

            if lines.count > DiffView.preview, !full {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { full = true }
                } label: {
                    Mono("show \(lines.count - DiffView.preview) more lines")
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct DiffRow: View {
    let line: DiffLine
    let numbered: Bool

    var body: some View {
        let added = line.kind == .add
        let removed = line.kind == .remove
        let color = added ? Status.ok : removed ? Palette.destructive : line.kind == .hunk ? Palette.mutedForeground : Palette.foreground
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if numbered {
                Text((added ? line.newNumber : line.oldNumber).map(String.init) ?? "")
                    .font(AppFont.mono(11))
                    .foregroundStyle(Palette.mutedForeground)
                    .frame(width: 34, alignment: .trailing)
            }
            // The sign, not just the tint: red and green alone are not a diff to everyone.
            Text(added ? "+" : removed ? "-" : " ")
                .font(AppFont.mono(11.5))
                .foregroundStyle(color)
                .frame(width: 14, alignment: .trailing)
                .padding(.trailing, 4)
            Text(line.text).font(AppFont.mono(11.5)).foregroundStyle(color).fixedSize()
        }
        .padding(.trailing, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(added ? Status.ok.opacity(0.1) : removed ? Palette.destructive.opacity(0.1) : Color.clear)
    }
}

// MARK: - resources

/// A published artifact, as the thing itself: its name, its kind, and a tap
/// that opens it. A picture or a sound is shown inline beneath.
private struct ArtifactNode: View {
    let node: A2UINode
    @Environment(Router.self) private var router

    var body: some View {
        let name = node.text("name")
        let kind = node.text("kind")
        let size = node.text("size")
        let artifactId = node.text("artifactId").isEmpty ? nil : node.text("artifactId")
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if let artifactId { router.show(.artifact(id: artifactId, version: nil)) }
            } label: {
                HStack(spacing: 10) {
                    GlyphMark(glyph: .artifacts, size: 15, color: Palette.primary)
                        .frame(width: 30, height: 30)
                        .background(Palette.primary.opacity(0.16), in: RoundedRectangle(cornerRadius: Radius.sm))
                    VStack(alignment: .leading, spacing: 1) {
                        Mono(name, size: 12.5, color: Palette.foreground).lineLimit(1)
                        Meta(size.isEmpty ? kind : "\(kind) · \(size)")
                    }
                    Spacer(minLength: 0)
                    if artifactId != nil {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Palette.mutedForeground)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 9)
                .background(Palette.muted.opacity(0.35), in: RoundedRectangle(cornerRadius: Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Palette.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(artifactId == nil)
            .accessibilityLabel("\(name), \(kind)\(size.isEmpty ? "" : ", \(size)")")

            if let artifactId { ArtifactMedia(artifactId: artifactId, name: name, kind: kind) }
        }
    }
}

/// An artifact's picture or sound, under its card.
///
/// The card carries a name and a kind, not a content type, so a binary
/// artifact has to be asked about — once it is on screen, once per artifact, and
/// never more than two at a time (`ArtifactInfoCache`).
struct ArtifactMedia: View {
    let artifactId: String
    let name: String
    let kind: String

    private enum Lookup {
        case waiting
        case ready(ArtifactInfoCache.Known)
        case failed
    }

    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @State private var lookup = Lookup.waiting
    @State private var attempt = 0

    var body: some View {
        if Media.mightBeMedia(kind: kind), let seam = model.seam {
            Group {
                switch lookup {
                case .waiting:
                    EmptyView()
                case .failed:
                    note("Could not check this artifact. Tap to try again.") {
                        lookup = .waiting
                        attempt += 1
                    }
                case .ready(.gone):
                    note("This artifact no longer exists.", action: nil)
                case .ready(.summary(let info)):
                    media(info, seam: seam)
                }
            }
            .task(id: attempt) {
                guard let cache = model.artifactInfo else { return }
                do {
                    lookup = .ready(try await cache.info(artifactId))
                } catch is CancellationError {
                    return
                } catch {
                    lookup = .failed
                }
            }
        }
    }

    @ViewBuilder private func media(_ info: ArtifactSummary, seam: Seam) -> some View {
        let open = { router.show(.artifact(id: artifactId, version: nil)) }
        if Media.isImage(info.contentType) {
            if info.size > Media.maxInlineImageBytes {
                note("Image, \(Media.megabytes(info.size)) - too large to preview here. Open it to view.", action: open)
            } else {
                InlineImage(
                    source: MediaSource(uri: seam.artifactRawUrl(artifactId), authed: true),
                    label: "Image artifact: \(info.title.isEmpty ? name : info.title). Opens full screen.",
                    onTap: open
                )
            }
        } else if Media.isAudio(info.contentType) {
            InlineAudio(url: seam.artifactRawUrl(artifactId), headers: seam.authHeaders, title: info.title.isEmpty ? name : info.title)
        } else if Media.isVideo(info.contentType) {
            note("Video, \(Media.megabytes(info.size)) - opens on the artifact's page.", action: open)
        }
    }

    @ViewBuilder private func note(_ text: String, action: (() -> Void)?) -> some View {
        if let action {
            Button(action: action) { Mono(text, size: 11) }.buttonStyle(.plain)
        } else {
            Mono(text, size: 11)
        }
    }
}

private struct SceneRenderNode: View {
    let node: A2UINode
    @Environment(Router.self) private var router

    var body: some View {
        let scene = node.text("scene")
        let revision = node.number("revision").map { Int($0) }
        let renderId = node.text("renderId")
        VStack(alignment: .leading, spacing: 4) {
            // What the agent was shown, as it was shown it: a picture rather
            // than a live view, because a transcript is a record.
            if !renderId.isEmpty {
                KeptImage(
                    kind: .scene, id: renderId,
                    label: "Render of \(scene)\(revision.map { " at revision \($0)" } ?? ""). Opens full screen."
                )
            }
            HStack(spacing: 8) {
                Mono(revision.map { "\(scene) · rev \($0)" } ?? scene, size: 10.5).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
                // The scene itself, in whichever session this card is in. A card
                // drawn outside any session offers no way there.
                if !scene.isEmpty, let sessionId = router.currentSessionId {
                    Button {
                        router.show(.studio(sessionId: sessionId, sceneId: nil, path: scene))
                    } label: {
                        Text("Open studio").font(AppFont.sans(Reading.summarySize)).foregroundStyle(Palette.mutedForeground)
                            .frame(minHeight: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open studio for \(scene)")
                }
            }
        }
    }
}

private struct ToolImageNode: View {
    let node: A2UINode

    var body: some View {
        let mediaType = node.text("mediaType")
        let size = node.text("size")
        let description = node.text("description")
        VStack(alignment: .leading, spacing: 4) {
            KeptImage(
                kind: .tool, id: node.text("imageId"),
                label: "\(description.isEmpty ? "Image a tool returned" : description), \(mediaType)\(size.isEmpty ? "" : ", \(size)"). Opens full screen."
            )
            Mono(size.isEmpty ? mediaType : "\(mediaType) · \(size)", size: 10.5).lineLimit(1)
        }
    }
}

/// The opening of a file read, and a tap that opens the whole of it.
struct FilePeekCard: View {
    let title: String
    let text: String
    @Environment(\.toolCardPeekFacets) private var facets
    @State private var open = false

    var body: some View {
        let preview = FilePeekPreview.preview(text)
        let lines = FilePeekPreview.lineCount(text)
        VStack(alignment: .leading, spacing: 4) {
            Button { open = true } label: {
                Text(preview.text)
                    .font(AppFont.mono(11.5))
                    .foregroundStyle(Palette.foreground)
                    .lineSpacing(3)
                    .lineLimit(FilePeekPreview.previewLines)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Palette.muted.opacity(0.3), in: RoundedRectangle(cornerRadius: Radius.md))
                    .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Preview of \(title)")
            .accessibilityHint("Opens the whole read")

            Button { open = true } label: {
                Mono(preview.cut ? "open all \(lines) lines >" : "open >", size: 11)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(title), \(lines) \(lines == 1 ? "line" : "lines")")
        }
        .sheet(isPresented: $open) {
            AppSheet(title: title, detents: [.large]) {
                if !facets.isEmpty { Mono(facets.joined(separator: " · "), size: 11) }
                ScrollView(.horizontal) {
                    Text(text)
                        .font(AppFont.mono(11.5))
                        .foregroundStyle(Palette.foreground)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .padding(10)
                        .accessibilityLabel("Contents of \(title)")
                }
                .background(Palette.muted.opacity(0.3), in: RoundedRectangle(cornerRadius: Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Palette.border, lineWidth: 1))
            }
        }
    }
}
#endif
