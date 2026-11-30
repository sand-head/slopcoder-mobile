#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

// The Studio: a session's 3D scenes, to look at rather than to read about.
// The web's third workbench (`SessionStudio.razor`), on a phone: the viewport,
// the timeline of every revision under it, and below that the numbers for
// whatever is selected and the outliner of what is in the scene. In a wide
// window the outliner and the inspector stand either side of the viewport, as
// they do on the web.
//
// What it does — following the newest revision, stepping back, restoring — is
// `StudioModel`'s. Nothing here edits a scene except Restore, which goes
// through the engine on the server and comes back as a new revision.

struct StudioScreen: View {
    let sessionId: String
    var sceneId: String?
    var scenePath: String?

    @Environment(AppModel.self) private var app
    @State private var model: StudioModel?

    var body: some View {
        Group {
            if let model {
                StudioBody(model: model)
            } else {
                Color.clear
            }
        }
        .pageBackground()
        .navigationBarTitleDisplayMode(.inline)
        // Polled only while the screen is up: leaving it ends the task.
        .task {
            let current = model ?? StudioModel(sessionId: sessionId, sceneId: sceneId, scenePath: scenePath, seam: { [app] in app.seam })
            model = current
            await current.run()
        }
    }
}

private struct StudioBody: View {
    let model: StudioModel
    @State private var shading = SceneShading.lit
    @State private var grid = true
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    /// The narrowest window the three columns fit in.
    private static let wide: CGFloat = 900
    /// The height of the controls and the timeline under the viewport.
    private static let chrome: CGFloat = 146

    var body: some View {
        Group {
            if model.loading {
                StudioNote(title: "Loading…", hint: nil)
            } else if let scene = model.scene {
                GeometryReader { proxy in
                    if proxy.size.width >= StudioBody.wide {
                        HStack(spacing: 0) {
                            side { Outliner(model: model) }.frame(width: 250)
                            Palette.border.frame(width: 1)
                            stage(scene).frame(maxWidth: .infinity, maxHeight: .infinity)
                            Palette.border.frame(width: 1)
                            side { Inspector(model: model) }.frame(width: 290)
                        }
                    } else if proxy.size.width > proxy.size.height * 1.2 {
                        // A phone on its side: too short to stack, so the numbers go beside the view.
                        HStack(spacing: 0) {
                            stage(scene).frame(maxWidth: .infinity, maxHeight: .infinity)
                            Palette.border.frame(width: 1)
                            side {
                                Inspector(model: model)
                                Outliner(model: model)
                            }
                            .frame(width: min(320, proxy.size.width * 0.4))
                        }
                    } else {
                        VStack(spacing: 0) {
                            stage(scene).frame(height: max(300, min(proxy.size.height * 0.62, proxy.size.width * 0.95 + StudioBody.chrome)))
                            Palette.border.frame(height: 1)
                            side {
                                Inspector(model: model)
                                Outliner(model: model)
                            }
                        }
                    }
                }
            } else {
                StudioNote(
                    title: "No scenes yet.",
                    hint: "A scene appears here when this session, or a modeler sub-session of it, opens one."
                )
            }
        }
        .navigationTitle(model.scene?.name ?? "Studio")
        .toolbar {
            if model.scenes.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Scene", selection: Binding(
                            get: { model.scene?.id ?? "" },
                            set: { id in Task { await model.pickScene(id) } }
                        )) {
                            ForEach(model.scenes) { Text($0.name).tag($0.id) }
                        }
                    } label: {
                        Label { Text("Scene") } icon: { KubaiIcon.image("cube", size: 20, scale: displayScale, dark: scheme == .dark) }
                    }
                }
            }
        }
    }

    private func side(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22, content: content)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The viewport, with what can be done to the view under it and the timeline under that.
    private func stage(_ scene: SceneSummary) -> some View {
        VStack(spacing: 0) {
            SceneViewport(
                stage: model.stage,
                label: "3D view of \(scene.name), revision \(model.revision)",
                onPick: { model.select($0) }
            ) {
                SceneThumbnail(sceneId: scene.id, revision: model.revision)
            }
            .overlay(alignment: .top) { notices(scene) }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            controls
            Timeline(model: model, scene: scene)
        }
        .onChange(of: shading, initial: true) { _, next in model.stage.setShading(next) }
        .onChange(of: grid, initial: true) { _, next in model.stage.setGrid(next) }
    }

    @ViewBuilder private func notices(_ scene: SceneSummary) -> some View {
        VStack(spacing: 8) {
            if !model.atHead {
                HStack(spacing: 10) {
                    Mono("Revision \(model.revision) of \(scene.headRevision)", color: Palette.foreground)
                    Spacer(minLength: 0)
                    Button {
                        Task { await model.restore() }
                    } label: {
                        Text(model.restoring ? "Restoring…" : "Restore").font(AppFont.sansMedium(13)).foregroundStyle(Palette.primary)
                            .frame(minHeight: 32)
                    }
                    .disabled(model.restoring)
                    .accessibilityLabel("Restore revision \(model.revision)")
                    .accessibilityHint("Makes this revision the newest again, as a new revision")
                    Button {
                        Task { await model.follow() }
                    } label: {
                        Text("Latest").font(AppFont.sans(13)).foregroundStyle(Palette.mutedForeground).frame(minHeight: 32)
                    }
                    .accessibilityLabel("Back to the latest revision")
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Palette.border, lineWidth: 1))
                .accessibilityElement(children: .contain)
            }
            if let error = model.error {
                Button { model.dismissError() } label: {
                    ErrorText(error)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg))
                        .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Palette.destructive.opacity(0.5), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Dismisses this message")
            }
        }
        .padding(10)
        .frame(maxWidth: 520)
    }

    /// What the web keeps in the Studio's header: a view to snap to, how
    /// surfaces are shaded, the ground grid, and whether to follow the newest
    /// revision.
    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Segments(label: "View") {
                    ForEach([SceneView.front, .right, .top, .iso], id: \.self) { view in
                        SegmentButton(text: view.rawValue, on: false) { model.stage.setView(view) }
                            .accessibilityLabel("\(view.rawValue) view")
                    }
                }
                Segments(label: "Shading") {
                    ForEach(SceneShading.allCases, id: \.self) { mode in
                        SegmentButton(text: mode.label, on: shading == mode) { shading = mode }
                            .accessibilityLabel("\(mode.label) shading")
                    }
                }
                Segments(label: nil) {
                    SegmentButton(text: "grid", on: grid) { grid.toggle() }
                        .accessibilityLabel("Ground grid")
                }
                Segments(label: nil) {
                    SegmentButton(text: "live", on: model.following, dot: model.following) {
                        if model.following { model.pause() } else { Task { await model.follow() } }
                    }
                    .accessibilityLabel("Follow the newest revision as it is made")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Palette.background)
        .topBorder()
    }
}

private struct StudioNote: View {
    let title: String
    let hint: String?

    var body: some View {
        VStack(spacing: 8) {
            BodyText(title, color: Palette.mutedForeground)
            if let hint { Hint(hint).multilineTextAlignment(.center) }
        }
        .padding(32)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - controls

private struct Segments<Content: View>: View {
    let label: String?
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 0, content: content)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.md))
            .clipShape(RoundedRectangle(cornerRadius: Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Palette.border, lineWidth: 1))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label ?? "")
    }
}

private struct SegmentButton: View {
    let text: String
    let on: Bool
    var dot = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if dot { StatusDot(running: true, size: 6) }
                Text(text).font(AppFont.mono(12)).foregroundStyle(on ? Palette.foreground : Palette.mutedForeground)
            }
            .padding(.horizontal, 11)
            .frame(minHeight: 34)
            .background(on ? Palette.muted : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - timeline

/// Every revision, oldest first, each with the engine's own picture of it.
private struct Timeline: View {
    let model: StudioModel
    let scene: SceneSummary

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(model.revisions) { revision in
                        let current = revision.number == model.revision
                        Button {
                            Task { await model.show(revision: revision.number) }
                        } label: {
                            VStack(spacing: 3) {
                                SceneThumbnail(sceneId: scene.id, revision: revision.number)
                                    .frame(width: 72, height: 54)
                                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm))
                                HStack(spacing: 4) {
                                    Mono("\(revision.number)", size: 11, color: current ? Palette.foreground : Palette.mutedForeground, semibold: current)
                                    Mono(StudioWords.author(revision.author), size: 10.5).lineLimit(1)
                                }
                                .frame(width: 72)
                            }
                            .padding(4)
                            .background(current ? Palette.muted : Color.clear, in: RoundedRectangle(cornerRadius: Radius.md))
                            .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(current ? Palette.primary : Color.clear, lineWidth: 1.5))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(revision.number)
                        .accessibilityLabel("Revision \(revision.number), \(StudioWords.author(revision.author))\(revision.summary.isEmpty ? "" : ", \(revision.summary)")")
                        .accessibilityAddTraits(current ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(height: 96)
            .background(Palette.background)
            .topBorder()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Revisions")
            // The timeline grows at its far end; the revision on screen stays in sight.
            .onChange(of: model.revision, initial: true) { _, number in
                withAnimation(.easeInOut(duration: 0.2)) { reader.scrollTo(number, anchor: .center) }
            }
            .onChange(of: model.revisions.count) { _, _ in
                reader.scrollTo(model.revision, anchor: .center)
            }
        }
    }
}

enum StudioWords {
    /// "agent", "user", or the start of a sub-session's id: enough to tell two apart.
    static func author(_ author: String) -> String {
        author.count == 36 && author.filter({ $0 == "-" }).count == 4 ? String(author.prefix(8)) : author
    }
}

// MARK: - outliner

/// What is in the scene, parents over their children.
private struct Outliner: View {
    let model: StudioModel

    var body: some View {
        let rows = model.info.tree
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Meta("objects")
                Mono("\(model.info.objects.count)")
            }
            if rows.isEmpty {
                Hint("The scene is empty at this revision.")
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        let object = row.object
                        let on = object.name == model.selected
                        Button { model.toggle(object.name) } label: {
                            HStack(spacing: 8) {
                                // A mesh, or an empty that only places its children.
                                Group {
                                    if object.hasGeometry { KubaiIcon("cube", size: 14) } else { KubaiIcon("target", size: 14) }
                                }
                                .foregroundStyle(Palette.mutedForeground)
                                .frame(width: 16)
                                Text(object.name).font(AppFont.mono(13)).foregroundStyle(Palette.foreground).lineLimit(1)
                                Spacer(minLength: 0)
                                if !object.problems.isEmpty {
                                    KubaiIcon("triangle-alert", size: 13).foregroundStyle(Palette.warning)
                                }
                            }
                            .opacity(object.visible ? 1 : 0.5)
                            .padding(.leading, 8 + CGFloat(min(row.depth, 8)) * 14)
                            .padding(.trailing, 8)
                            .frame(minHeight: 38)
                            .background(on ? Palette.muted : Color.clear, in: RoundedRectangle(cornerRadius: Radius.sm))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            "\(object.name)\(object.hasGeometry ? "" : ", empty")\(object.visible ? "" : ", hidden")"
                                + (object.problems.isEmpty ? "" : ", \(object.problems.count) problem\(object.problems.count == 1 ? "" : "s")")
                        )
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
    }
}

// MARK: - inspector

/// The numbers for whatever is selected, or for the scene; and the revision on screen.
private struct Inspector: View {
    let model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let picked = model.selectedObject {
                object(picked)
            } else {
                scene
            }
            if let detail = model.detail { revision(detail) }
        }
    }

    @ViewBuilder private func object(_ picked: SceneObjectInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(picked.name).font(AppFont.sansMedium(17)).foregroundStyle(Palette.foreground).textSelection(.enabled)
            VStack(alignment: .leading, spacing: 6) {
                if picked.hasGeometry {
                    Fact("size", SceneManifestInfo.dimensions(picked.size))
                    Fact("centre", SceneManifestInfo.triple(picked.center))
                }
                Fact("position", SceneManifestInfo.triple(picked.position))
                Fact("rotation", "\(SceneManifestInfo.triple(picked.rotationEuler))°")
                Fact("scale", SceneManifestInfo.triple(picked.scale))
                if let parent = picked.parent, !parent.isEmpty { Fact("parent", parent) }
                if picked.hasGeometry {
                    Fact("mesh", "\(SceneManifestInfo.count(picked.vertices)) verts · \(SceneManifestInfo.count(picked.faces)) faces · \(SceneManifestInfo.count(picked.triangles)) tris")
                }
                if let material = picked.materialName, !material.isEmpty {
                    let hex = picked.materialHex ?? ""
                    FactRow(label: "material") {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                if !hex.isEmpty {
                                    RoundedRectangle(cornerRadius: 3).fill(Color(css: hex)).frame(width: 12, height: 12)
                                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Palette.border, lineWidth: 1))
                                        .accessibilityHidden(true)
                                }
                                Mono(material, color: Palette.foreground)
                            }
                            Mono("\(hex.isEmpty ? "" : "\(hex) · ")metal \(SceneManifestInfo.metres(picked.metallic)) · rough \(SceneManifestInfo.metres(picked.roughness))")
                        }
                    }
                } else {
                    Fact("material", "none (default grey)", dim: true)
                }
                if !picked.visible { Fact("visible", "hidden") }
            }
            if !picked.problems.isEmpty {
                Meta("problems").padding(.top, 6)
                ForEach(picked.problems, id: \.self) { problem in
                    Text(problem).font(AppFont.sans(13)).foregroundStyle(Palette.warning).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var scene: some View {
        let info = model.info
        VStack(alignment: .leading, spacing: 8) {
            Text(info.name.isEmpty ? (model.scene?.name ?? "") : info.name)
                .font(AppFont.sansMedium(17)).foregroundStyle(Palette.foreground)
            if let path = model.scene?.path { Mono(path).lineLimit(1).truncationMode(.head).textSelection(.enabled) }
            VStack(alignment: .leading, spacing: 6) {
                Fact("size", SceneManifestInfo.dimensions(info.size))
                Fact("contents", SceneManifestInfo.contents(objects: info.objects.count, triangles: info.triangles))
                Fact("units", "metres, Z up")
            }
            let flagged = info.flagged
            if !flagged.isEmpty {
                Meta("problems").padding(.top, 6)
                ForEach(flagged) { item in
                    Button { model.select(item.name) } label: {
                        (Text(item.name).font(AppFont.mono(13)).foregroundColor(Palette.foreground).underline()
                            + Text(": \(item.problems.joined(separator: "; "))").font(AppFont.sans(13)).foregroundColor(Palette.warning))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Selects this object")
                }
            }
        }
    }

    @ViewBuilder private func revision(_ detail: SceneRevisionDetail) -> some View {
        let revision = detail.revision
        VStack(alignment: .leading, spacing: 6) {
            Meta("revision \(revision.number)")
            let made = revision.createdAt.isEmpty ? "" : " · \(Captions.ago(revision.createdAt))"
            Mono("\(StudioWords.author(revision.author)) · \(revision.kind)\(made)", color: Palette.foreground)
            if !revision.summary.isEmpty {
                Text(revision.summary).font(AppFont.sans(13)).foregroundStyle(Palette.foreground).fixedSize(horizontal: false, vertical: true)
            }
            if let script = detail.script, !script.isEmpty { Script(text: script) }
        }
    }
}

private struct Fact: View {
    let label: String
    let value: String
    var dim = false

    init(_ label: String, _ value: String, dim: Bool = false) {
        self.label = label
        self.value = value
        self.dim = dim
    }

    var body: some View {
        FactRow(label: label) {
            Mono(value, color: dim ? Palette.mutedForeground : Palette.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FactRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Mono(label).frame(width: 68, alignment: .leading)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The script behind a revision, behind a tap: it is long, and most looks do not want it.
private struct Script: View {
    let text: String
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Chevron(open: open)
                    Mono("script")
                }
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Expanded" : "Collapsed")
            if open {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(text).font(AppFont.mono(12)).foregroundStyle(Palette.foreground).textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: true)
                        .padding(10)
                }
                .background(Palette.muted.opacity(0.5), in: RoundedRectangle(cornerRadius: Radius.md))
                .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Palette.border, lineWidth: 1))
            }
        }
    }
}

// MARK: - the session panel's scene

/// The session panel's window onto what is being modelled (the web's
/// `ScenePanel`): it appears once the session, or a modeler sub-session of it,
/// has made a scene, and shows that scene's newest revision as it changes.
/// Looked at here, turned in the Studio.
struct ScenePanelSection: View {
    /// Polled by whoever shows the panel, for as long as it is shown; a
    /// section with no scene draws nothing, and nothing cannot poll.
    let panel: ScenePanelModel
    let onOpen: (SceneSummary) -> Void

    var body: some View {
        if let scene = panel.current {
            PanelSection(label: "scene") {
                SceneViewport(stage: panel.stage, interactive: false, label: "3D view of \(scene.name), revision \(scene.headRevision)") {
                    SceneThumbnail(sceneId: scene.id, revision: scene.headRevision)
                }
                .frame(height: 200)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: Radius.xl, topTrailingRadius: Radius.xl, style: .continuous))
                Palette.border.frame(height: 1)
                if panel.scenes.count > 1 {
                    Menu {
                        Picker("Scene", selection: Binding(
                            get: { scene.id },
                            set: { id in Task { await panel.pick(id) } }
                        )) {
                            ForEach(panel.scenes) { Text("\($0.name) · \($0.path)").tag($0.id) }
                        }
                    } label: {
                        PanelRow(icon: "layers", title: "Scene", value: scene.name)
                    }
                    PanelDivider()
                }
                Button { onOpen(scene) } label: {
                    PanelRow(
                        icon: "cube", title: "Open studio",
                        value: "rev \(scene.headRevision) · \(SceneManifestInfo.contents(objects: scene.objects, triangles: scene.triangles))"
                    )
                }
                .accessibilityLabel("Open studio for \(scene.name)")
            }
            .buttonStyle(.plain)
        }
    }
}
#endif
