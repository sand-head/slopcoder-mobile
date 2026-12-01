// The storage browser: the tree's contract, names and paths, the treemap's
// layout and hit-testing, its colours, the model's states and polling, the
// routes, and the stub's trees. The decoding reads JSON composed from the
// contract (`Fixtures/storage-tree.composed.json`); the server's recorded
// trees are still to come.

import Foundation
import Testing
@testable import SlopcoderCore

private func composedTree() throws -> StorageTree {
    try Wire.decode(StorageTree.self, from: fixture("storage-tree.composed.json"))
}

private func composedBody() -> String {
    (try? String(decoding: fixture("storage-tree.composed.json"), as: UTF8.self)) ?? ""
}

@Suite struct StorageTreeContractTests {
    @Test func readsTheComposedTree() throws {
        let tree = try composedTree()
        #expect(tree.rootId == "r:home/0193a1b2-0000-7000-8000-00000000a0a0")
        #expect(tree.rootLabel == "Ada Lovelace" && tree.path == "projects" && !tree.measuring && tree.problem == nil)
        let node = try #require(tree.node)
        #expect(node.bytes == 10_000 && node.files == 120)
        let children = try #require(node.children)
        #expect(children.map(\.name) == ["renderer", "dump.tar", "line\nbreak.txt", "current", "empty", "pipe", "17 smaller items"])
        #expect(children.map(\.kind.rawValue) == ["dir", "file", "file", "link", "dir", "fifo", "other"])
        // Every level sums to its parent.
        #expect(children.reduce(0) { $0 + $1.bytes } == node.bytes)
        // Not expanded here, an empty folder, and a file, told apart.
        #expect(children[0].children?[0].children == nil)
        #expect(children[4].children == [])
        #expect(children[1].children == nil)
    }

    @Test func survivesWhatItDidNotExpect() throws {
        let odd = try Wire.decode(StorageTree.self, from: Data(#"{"measuring":true,"node":{"kind":7,"bytes":-3,"children":[{"name":5}]}}"#.utf8))
        #expect(odd.measuring && odd.rootId == "" && odd.measuredAt == nil)
        #expect(odd.node?.kind.rawValue == "" && odd.node?.bytes == 0)
        #expect(odd.node?.children == [StorageNode(name: "", kind: StorageNodeKind(rawValue: ""), bytes: 0, files: 0)])
        let item = try Wire.decode(StorageItem.self, from: Data(#"{"label":"Ada","bytes":1,"rootId":"r1"}"#.utf8))
        #expect(item.rootId == "r1")
        #expect(try Wire.decode(StorageItem.self, from: Data(#"{"label":"Ada","rootId":""}"#.utf8)).rootId == nil)
    }

    @Test func asksForAFolderWithItsNamesEncodedWhole() async throws {
        let transport = FakeTransport(.json(200, composedBody()), .json(403, ""), .json(404, ""), .json(400, #"{"value":"The path has an empty segment."}"#), .json(400, "<html>"), .json(200, "nope"))
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        guard case .tree(let tree) = try await seam.storageTree(root: "r:home/a b", path: "src/a&b=c?#d/ü") else {
            Issue.record("no tree")
            return
        }
        #expect(tree.path == "projects")
        #expect(transport.url(0) == "https://s/api/seam/admin/storage/tree?root=r%3Ahome%2Fa%20b&path=src%2Fa%26b%3Dc%3F%23d%2F%C3%BC&refresh=false")
        #expect(try await seam.storageTree(root: "r", path: "", refresh: true) == .notAdmin)
        #expect(transport.url(1) == "https://s/api/seam/admin/storage/tree?root=r&path=&refresh=true")
        #expect(try await seam.storageTree(root: "r", path: "") == .missing)
        #expect(try await seam.storageTree(root: "r", path: "a") == .refused("The path has an empty segment."))
        #expect(try await seam.storageTree(root: "r", path: "a") == .refused("The server refused this folder's path."))
        await #expect(throws: SeamError.self) { try await seam.storageTree(root: "r", path: "") }
    }
}

@Suite struct StorageNameTests {
    @Test func showsANameAsOneSafeLine() {
        #expect(StorageNames.display("src") == "src")
        #expect(StorageNames.display("line\nbreak\ttab") == "line␊break␉tab")
        #expect(StorageNames.display("a\u{7F}b\u{85}c") == "a␡b\u{FFFD}c")
        // Nothing in a name can turn the text around it, or hide part of itself.
        #expect(StorageNames.display("invoice\u{202E}gpj.exe") == "invoice\u{FFFD}gpj.exe")
        #expect(StorageNames.display("a\u{2066}b\u{2069}\u{200F}") == "a\u{FFFD}b\u{FFFD}\u{FFFD}")
        #expect(StorageNames.display("") == "(no name)")
        #expect(StorageNames.display("   ") == "(3 spaces)")
        #expect(StorageNames.display(" lead ") == "␠lead␠")
        // Ordinary text of any script stays itself.
        #expect(StorageNames.display("日本語 مرحبا") == "日本語 مرحبا")
    }

    @Test func cutsALongNameInTheMiddleKeepingItsEnd() {
        let long = String(repeating: "a", count: 200) + ".tar.gz"
        let shown = StorageNames.display(long)
        #expect(shown.count == StorageNames.maxShown)
        #expect(shown.hasSuffix("aaa.tar.gz") && shown.contains("…"))
        #expect(StorageNames.middleCut("abcdefghij", max: 5) == "ab…ij")
        #expect(StorageNames.middleCut("abcdef", max: 6) == "abcdef")
    }

    @Test func buildsPathsOnlyFromNames() {
        let top = StoragePath()
        #expect(top.wire == "" && top.isRoot)
        let deeper = top.appending("projects")?.appending("my file.txt")
        #expect(deeper?.wire == "projects/my file.txt")
        // A name that cannot be sent back unambiguously does not open.
        for bad in ["", ".", "..", "a/b", "nul\u{0}"] { #expect(top.appending(bad) == nil, "\(bad)") }
        #expect(StoragePath(wire: "/a//b/").segments == ["a", "b"])
        let crumbs = StoragePath(["projects", "line\nbreak"]).crumbs(rootLabel: "Ada")
        #expect(crumbs.map(\.label) == ["Ada", "projects", "line␊break"])
        #expect(crumbs.map(\.path.wire) == ["", "projects", "projects/line\nbreak"])
        #expect(StoragePath().crumbs(rootLabel: "").map(\.label) == ["Workspace"])
    }

    @Test func saysWhatEachThingIs() throws {
        let node = try #require(try composedTree().node)
        let children = try #require(node.children)
        #expect(children.map(StorageTreeWords.opens) == [true, false, false, false, true, false, false])
        #expect(children.map(StorageTreeWords.icon) == ["folder", "file", "file", "link", "folder", "circle-help", "shapes"])
        #expect(StorageTreeWords.files(children[0]) == "100 files")
        #expect(StorageTreeWords.files(children[1]) == nil)
        #expect(StorageTreeWords.files(children[6]) == "18 files")
        #expect(StorageTreeWords.files(StorageNode(kind: .directory, files: 1)) == "1 file")
        #expect(StorageTreeWords.grouped(1_204_311) == "1,204,311")
        #expect(StorageTreeWords.grouped(999) == "999")
        #expect(StorageTreeWords.summary(node) == "10 KB · 120 files")
        #expect(StorageTreeWords.spoken(children[0], of: node) == "renderer, folder, 6 KB, 60% of this folder, 100 files")
        #expect(StorageTreeWords.spoken(children[3], of: node) == "current, symbolic link, not followed, 0 bytes, 0% of this folder")
        #expect(StorageTreeWords.mapSummary(node) == "Treemap. Largest: renderer, 6 KB, 60%; dump.tar, 2 KB, 25%; 17 smaller items, 1000 bytes, 10%; 4 more in the list below.")
        #expect(StorageTreeWords.mapSummary(StorageNode(kind: .directory, children: [])) == "Treemap: empty.")
        #expect(StorageTreeWords.notOpenable(children[1]) == "A file: nothing to open.")
        #expect(StorageTreeWords.notOpenable(children[6]) == "The smaller items here, folded together by the server.")
    }

    @Test func saysWhenItWasScanned() throws {
        var tree = try composedTree()
        let noon = TimeContext.fixed("2026-12-01T09:12:00Z")
        #expect(StorageTreeWords.scanned(tree, in: noon) == "scanned 12m ago")
        tree.measuring = true
        #expect(StorageTreeWords.scanned(tree, in: noon) == "scanning again · last scanned 12m ago")
        #expect(StorageTreeWords.scanned(StorageTree(measuring: true), in: noon) == "scanning now")
    }

    /// Volume and container names are noise on a phone; words are not.
    @Test func dropsMachineNamesFromTheReport() {
        #expect(!StorageTreeWords.showsDetail("slopcoder-home-0193a1b200007000800000000000a0a0"))
        #expect(!StorageTreeWords.showsDetail("slopcoder-ws-0193a1b21111700080000000000000dd"))
        #expect(StorageTreeWords.showsDetail("Ada Lovelace"))
        #expect(StorageTreeWords.showsDetail("AgentEvents · about 1,204,311 rows"))
        #expect(StorageTreeWords.showsDetail("used by 2 containers, shares layers with other images"))
        #expect(!StorageTreeWords.showsDetail(nil) && !StorageTreeWords.showsDetail(""))
    }
}

@Suite struct TreemapTests {
    let box = TreemapRect(x: 10, y: 20, width: 300, height: 200)

    private func valid(_ r: TreemapRect) -> Bool {
        [r.x, r.y, r.width, r.height].allSatisfy(\.isFinite) && r.width >= 0 && r.height >= 0
    }

    @Test func fillsTheRectangleInProportion() {
        let sizes: [Double] = [6, 6, 4, 3, 2, 2, 1]
        let rects = Treemap.squarify(sizes, in: box)
        #expect(rects.count == sizes.count)
        let total = sizes.reduce(0, +)
        for (size, rect) in zip(sizes, rects) {
            #expect(valid(rect) && box.encloses(rect))
            #expect(abs(rect.area - size / total * box.area) < box.area * 1e-9)
        }
        // Nothing overlaps.
        for i in rects.indices {
            for j in rects.indices where j > i {
                let a = rects[i], b = rects[j]
                let overlap = max(0, min(a.maxX, b.maxX) - max(a.x, b.x)) * max(0, min(a.maxY, b.maxY) - max(a.y, b.y))
                #expect(overlap < 1e-6, "\(i) \(j)")
            }
        }
        #expect(abs(rects.map(\.area).reduce(0, +) - box.area) < 1e-6)
        // The paper's example (6 6 4 3 2 2 1 in 6×4) keeps every aspect ratio under 3.
        for rect in Treemap.squarify(sizes, in: TreemapRect(x: 0, y: 0, width: 6, height: 4)) {
            #expect(max(rect.width / rect.height, rect.height / rect.width) < 3)
        }
    }

    @Test func isDeterministicAndKeepsTheOrderGiven() {
        let sizes: [Double] = [1, 5, 5, 3]
        #expect(Treemap.squarify(sizes, in: box) == Treemap.squarify(sizes, in: box))
        let rects = Treemap.squarify(sizes, in: box)
        // Results come back in the order given; equal sizes are laid out in that order.
        #expect(rects[1].area == rects[2].area)
        #expect(rects[1].x < rects[2].x || rects[1].y < rects[2].y)
    }

    @Test func neverMakesNaNOrNegatives() {
        for sizes: [Double] in [[], [0], [0, 0], [5], [5, 0, 0], [.nan, 3], [-4, 4], [1e-300, 1]] {
            for rect in [box, TreemapRect(x: 0, y: 0, width: 0, height: 100), TreemapRect(x: 0, y: 0, width: 50, height: 0)] {
                let out = Treemap.squarify(sizes, in: rect)
                #expect(out.count == sizes.count)
                #expect(out.allSatisfy(valid), "\(sizes) in \(rect)")
            }
        }
        // A single item is the whole rectangle; zero bytes are nothing.
        #expect(Treemap.squarify([7], in: box) == [box])
        #expect(Treemap.squarify([7, 0], in: box)[1].area == 0)
    }

    @Test func nestsGrandchildrenInsideTheirParent() throws {
        let node = try #require(try composedTree().node)
        let tiles = Treemap.layout(node, in: box)
        let top = tiles.filter { $0.depth == 1 }
        let grand = tiles.filter { $0.depth == 2 }
        // Zero-byte children draw nothing; the rest, at depth 1, in proportion.
        #expect(top.compactMap(\.index) == [0, 1, 6, 2])
        for tile in top { #expect(abs(tile.rect.area - Double(tile.bytes) / 10_000 * box.area) < 1e-6) }
        // renderer's children sit inside it, below its label band, inset.
        let renderer = try #require(top.first { $0.index == 0 })
        #expect(renderer.labelled)
        #expect(!grand.isEmpty && grand.allSatisfy { $0.top == 0 })
        for tile in grand {
            #expect(renderer.rect.inset(Treemap.inset).encloses(tile.rect))
            #expect(tile.rect.y >= renderer.rect.y + Treemap.inset + Treemap.labelBand - 1e-9)
        }
        // A file has nothing nested in it.
        #expect(!tiles.contains { $0.depth == 2 && $0.top == 1 })
        #expect(Treemap.layout(StorageNode(kind: .directory, children: []), in: box).isEmpty)
        #expect(Treemap.layout(StorageNode(kind: .directory, bytes: 0, children: [StorageNode(kind: .directory)]), in: box).isEmpty)
        #expect(Treemap.layout(node, in: TreemapRect(x: 0, y: 0, width: 0, height: 0)).isEmpty)
    }

    /// Two levels of sixty in a phone-sized map: tiny siblings fold, and what
    /// is drawn stays within area / minArea per level plus one fold per parent.
    @Test func capsWhatIsDrawn() {
        let grand = (0..<60).map { StorageNode(name: "g\($0)", kind: .file, bytes: 1_000 - $0 * 10, files: 1) }
        let children = (0..<61).map { i in
            StorageNode(name: "d\(i)", kind: .directory, bytes: grand.reduce(0) { $0 + $1.bytes }, files: 60, children: grand)
        }
        let node = StorageNode(name: "", kind: .directory, bytes: children.reduce(0) { $0 + $1.bytes }, files: 3_660, children: children)
        let phone = TreemapRect(x: 0, y: 0, width: 360, height: 280)
        let tiles = Treemap.layout(node, in: phone)
        let bound = Int(2 * phone.area / Treemap.minArea) + 62
        #expect(tiles.count <= bound)
        #expect(tiles.count < 60 * 61)
        #expect(tiles.allSatisfy { phone.encloses($0.rect) && $0.rect.width > 0 && $0.rect.height > 0 })
        // Every kept tile is at least the minimum; each parent folds at most once.
        for tile in tiles where tile.index != nil { #expect(tile.rect.area >= Treemap.minArea - 1e-6 || tile.depth == 1) }
        let folds = Dictionary(grouping: tiles.filter { $0.index == nil }, by: { "\($0.depth)/\($0.top)" })
        #expect(folds.values.allSatisfy { $0.count == 1 })
        #expect(tiles.contains { $0.index == nil && $0.folded > 1 })
        // Labels only where they fit.
        for tile in tiles where tile.labelled { #expect(tile.rect.width >= Treemap.labelWidth && tile.rect.height >= Treemap.labelHeight) }
    }

    @Test func aTapOpensTheChildItFallsIn() throws {
        let node = try #require(try composedTree().node)
        let tiles = Treemap.layout(node, in: box)
        let renderer = try #require(tiles.first { $0.depth == 1 && $0.index == 0 })
        let modules = try #require(tiles.first { $0.depth == 2 && $0.index == 0 })
        // A grandchild's tap is its parent's.
        #expect(Treemap.hit(tiles, x: modules.rect.x + 1, y: modules.rect.y + 1) == modules)
        #expect(Treemap.child(at: modules.rect.x + 1, modules.rect.y + 1, in: tiles) == 0)
        // The parent's own band is the parent.
        #expect(Treemap.child(at: renderer.rect.x + 2, renderer.rect.y + 2, in: tiles) == 0)
        let dump = try #require(tiles.first { $0.depth == 1 && $0.index == 1 })
        #expect(Treemap.child(at: dump.rect.x + 1, dump.rect.y + 1, in: tiles) == 1)
        #expect(Treemap.child(at: -5, -5, in: tiles) == nil)
        #expect(Treemap.child(at: box.maxX, box.maxY, in: tiles) == nil)
    }
}

@Suite struct TreemapColorTests {
    @Test func colourFollowsSizeRankAndNeverCycles() throws {
        // By size, not by position: the server's fold may come last whatever its size, and is grey.
        let node = try #require(try composedTree().node)
        #expect(TreemapColors.slots(for: node.children ?? []) == [0, 1, 2, 3, 4, 5, nil])
        let eight = (0..<8).map { StorageNode(name: "\($0)", kind: .directory, bytes: 100 - $0) }
        #expect(TreemapColors.slots(for: eight) == [0, 1, 2, 3, 4, 5, nil, nil])
        #expect(TreemapColors.slots(for: [StorageNode(bytes: 1), StorageNode(bytes: 5)]) == [1, 0])
        #expect((0..<8).map { TreemapColors.slot(rank: $0, kind: .directory) } == [0, 1, 2, 3, 4, 5, nil, nil])
        #expect(TreemapColors.slot(rank: 0, kind: .other) == nil)
        // The slots are the app's series colours, in their order.
        #expect(TreemapColors.slots.first?.light == "#257de0")
    }

    /// A name drawn on any tile — every slot and the grey, at every shade, by
    /// day and by night — has at least 4.5:1 contrast.
    @Test func namesOnEveryTileAreLegible() {
        for dark in [false, true] {
            for slot in [nil] + (0..<6).map(Optional.some) {
                for (depth, index) in [(1, 0), (2, 0), (2, 1)] {
                    let fill = TreemapColors.fill(slot: slot, dark: dark, depth: depth, index: index)
                    let ratio = TreemapColors.contrast(TreemapColors.ink(on: fill), fill)
                    #expect(ratio >= 4.5, "\(fill) \(dark) \(String(describing: slot))")
                }
            }
        }
        #expect(abs(TreemapColors.contrast("#000000", "#ffffff") - 21) < 1e-9)
        #expect(TreemapColors.mix("#ffffff", over: "#000000", 0.5) == "#808080")
        #expect(TreemapColors.ink(on: "#ffffff") == "#000000")
        #expect(TreemapColors.ink(on: "#17171d") == "#ffffff")
    }

    /// Neighbouring grandchildren never share a shade.
    @Test func siblingsAlternate() {
        #expect(TreemapColors.fill(slot: 0, dark: false, depth: 2, index: 0) != TreemapColors.fill(slot: 0, dark: false, depth: 2, index: 1))
    }
}

@MainActor
@Suite struct StorageTreeModelTests {
    private func model(_ transport: RoutedTransport, path: StoragePath = StoragePath(["projects"])) -> StorageTreeModel {
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        return StorageTreeModel(seam: { seam }, rootId: "r1", path: path, sleep: { _ in })
    }

    @Test func movesThroughItsStates() async throws {
        let body = composedBody()
        let ok = model(RoutedTransport { _ in (200, body) })
        #expect(ok.phase == .loading)
        await ok.load()
        #expect(ok.phase == .scanned)
        #expect(ok.destination(0) == StoragePath(["projects", "renderer"]))
        #expect(ok.destination(1) == nil)
        #expect(ok.destination(99) == nil)

        let notAdmin = model(RoutedTransport { _ in (403, "") })
        await notAdmin.load()
        #expect(notAdmin.phase == .notAdmin)
        let gone = model(RoutedTransport { _ in (404, "") }, path: StoragePath())
        await gone.load()
        #expect(gone.phase == .gone)
        #expect(gone.phase.sentence == "This workspace is no longer on the server.")
        let offline = model(RoutedTransport { _ in (-1, "") })
        await offline.load()
        #expect(offline.phase == .failed("Could not reach slopcoder."))

        let partial = body.replacingOccurrences(of: #""problem": null"#, with: #""problem": "Permission denied: node_modules/.cache""#)
        let part = model(RoutedTransport { _ in (200, partial) })
        await part.load()
        #expect(part.phase == .partial("Permission denied: node_modules/.cache"))
        #expect(part.phase.sentence == "Part of this folder could not be scanned. Permission denied: node_modules/.cache")

        let nothing = model(RoutedTransport { _ in (200, #"{"rootId":"r1","path":"","measuring":false,"problem":"The volume is gone.","node":null}"#) })
        await nothing.load()
        #expect(nothing.phase == .problem("The volume is gone."))

        let empty = model(RoutedTransport { _ in (200, #"{"rootId":"r1","path":"","measuredAt":"2026-12-01T09:00:00Z","node":{"name":"","kind":"dir","children":[]}}"#) })
        await empty.load()
        #expect(empty.phase == .empty)
        #expect(empty.phase.sentence == "This folder is empty.")
    }

    /// The first ask scans; the page polls until it is done, and a rescan keeps the old listing.
    @Test func pollsWhileTheRootIsScanned() async throws {
        let done = composedBody()
        let asks = Locked(0)
        let transport = RoutedTransport { request in
            let n = asks.withLock { $0 += 1; return $0 }
            if request.url.contains("refresh=true") {
                return (200, done.replacingOccurrences(of: #""measuring": false"#, with: #""measuring": true"#))
            }
            return (200, n < 3 ? #"{"rootId":"r1","path":"projects","measuring":true,"node":null}"# : done)
        }
        let model = model(transport)
        await model.load()
        #expect(model.phase == .scanningFirst)
        #expect(model.phase.sentence?.hasPrefix("Waiting for the server to scan this workspace. A large one can take a while") == true)
        #expect(model.polls)
        await model.watch()
        #expect(model.phase == .scanned && !model.polls)
        #expect(transport.count(containing: "refresh=false") == 3)
        await model.rescan()
        #expect(model.phase == .rescanning)
        #expect(model.node?.bytes == 10_000)
    }

    @Test func dropsASelectionThatNoLongerPoints() async throws {
        let body = composedBody()
        let transport = RoutedTransport { _ in (200, body) }
        let model = model(transport)
        await model.load()
        model.selected = 6
        await model.load()
        #expect(model.selected == 6)
        transport.route { _ in (200, #"{"rootId":"r1","path":"projects","node":{"name":"projects","kind":"dir","children":[]}}"#) }
        await model.load()
        #expect(model.selected == nil)
    }
}

@MainActor
@Suite struct StorageTreeRouteTests {
    /// Each level is pushed over Storage; Back walks up a level at a time; a
    /// breadcrumb cuts the stack to the level it names.
    @Test func browsingStacksAndBackWalksUp() {
        let router = Router()
        #expect(router.open(url: URL(string: "slopcoder://settings/storage")!))
        let top = StoragePath()
        router.browse(rootId: "r1", path: top)
        var path = top
        for level in 0..<20 {
            path = path.appending("d\(level)")!
            router.browse(rootId: "r1", path: path)
        }
        #expect(router.settings.count == 22)
        #expect(router.settings.first == .settings(.storage))
        router.pop()
        #expect(router.settings.last == .storageTree(rootId: "r1", path: StoragePath((0..<19).map { "d\($0)" })))
        // A crumb to a level on the stack is going back to it.
        router.browse(rootId: "r1", path: StoragePath(["d0", "d1"]))
        #expect(router.settings.count == 4)
        router.pop()
        router.pop()
        router.pop()
        #expect(router.settings == [.settings(.storage)])
        // The same names under another root are another folder.
        router.browse(rootId: "r1", path: StoragePath(["x"]))
        router.browse(rootId: "r2", path: StoragePath(["x"]))
        #expect(router.settings.count == 3)
        // Beside the hub, picking another page replaces the lot.
        router.select(.settings(.memory))
        #expect(router.settings == [.settings(.memory)])
    }
}

@MainActor
@Suite struct StubStorageTreeTests {
    let server = StubServer()

    @Test func theStubOpensDrillsDownAndComesBack() async throws {
        let seam = Seam(baseUrl: StubMode.credential.server, apiKey: StubMode.credential.apiKey, transport: server)
        guard case .report(let report) = try await seam.storage(), case .report(let measured) = try await seam.storage() else {
            Issue.record("no report")
            return
        }
        _ = report
        let shared = try #require(measured.categories.first)
        let home = try #require(shared.items.first { $0.rootId != nil })
        #expect(home.rootId == StubWorld.homeRoot)
        #expect(shared.items.filter { $0.rootId == nil }.count == 2)
        let sessions = try #require(measured.categories.first { $0.key == "session-workspaces" })
        #expect(sessions.items.contains { $0.rootId == StubWorld.sessionRoot })

        let top = StorageTreeModel(seam: { seam }, rootId: StubWorld.homeRoot, path: StoragePath(), sleep: { _ in })
        await top.load()
        #expect(top.phase == .scanningFirst)
        await top.watch()
        #expect(top.phase == .scanned)
        let children = top.children
        #expect(children.first?.name == "projects" || children.first?.name == "big-dump.tar")
        let projects = try #require(children.firstIndex { $0.name == "projects" })
        let down = try #require(top.destination(projects))
        // Every level sums to its parent, as the server's does.
        #expect(children.reduce(0) { $0 + $1.bytes } == top.node?.bytes)

        let level = StorageTreeModel(seam: { seam }, rootId: StubWorld.homeRoot, path: down, sleep: { _ in })
        await level.load()
        #expect(level.phase == .scanned)
        let slopcoder = try #require(level.children.firstIndex { $0.name == "slopcoder" })
        // Two levels deep: slopcoder's children are here, theirs are not.
        #expect(level.children[slopcoder].children?.isEmpty == false)
        #expect(level.children[slopcoder].children?.allSatisfy { $0.children == nil } == true)
        let deeper = StorageTreeModel(seam: { seam }, rootId: StubWorld.homeRoot, path: try #require(level.destination(slopcoder)), sleep: { _ in })
        await deeper.load()
        #expect(deeper.children.contains { $0.kind == .link })
        let scratch = StorageTreeModel(seam: { seam }, rootId: StubWorld.homeRoot, path: StoragePath(["projects", "scratch"]), sleep: { _ in })
        await scratch.load()
        #expect(scratch.phase == .empty)
        let cache = StorageTreeModel(seam: { seam }, rootId: StubWorld.homeRoot, path: StoragePath([".cache"]), sleep: { _ in })
        await cache.load()
        #expect(cache.children.contains { $0.kind == .other })
        let nowhere = StorageTreeModel(seam: { seam }, rootId: "no-such-root", path: StoragePath(), sleep: { _ in })
        await nowhere.load()
        #expect(nowhere.phase == .gone)
        // As the server: kept size without contents, a folder not in the scan, a malformed path.
        let archive = StorageTreeModel(seam: { seam }, rootId: StubWorld.homeRoot, path: StoragePath(["archive"]), sleep: { _ in })
        await archive.load()
        #expect(archive.phase == .notKept("This folder's contents were not kept: the scan reached its limit of 100,000 entries."))
        let vanished = StorageTreeModel(seam: { seam }, rootId: StubWorld.homeRoot, path: StoragePath(["projects", "gone"]), sleep: { _ in })
        await vanished.load()
        #expect(vanished.phase == .notInScan)
        #expect(try await seam.storageTree(root: StubWorld.homeRoot, path: "projects//x") == .refused("The path has an empty segment."))
        #expect(try await seam.storageTree(root: StubWorld.homeRoot, path: "../x") == .refused("The path may not contain . or .. segments."))
        // The odd name is data: shown safely, and it does not open.
        #expect(top.children.contains { StorageNames.display($0.name) == "line␊break\u{FFFD}txt.exe" })
    }
}

// MARK: - the server's own output

/// `Fixtures/storage-tree.recorded.json` and `storage-tree-measuring.recorded.json`
/// are copies of the slopcoder repo's `tests/fixtures/storage-tree*.json`,
/// written by its serializer; their values are pinned here.
@Suite struct StorageTreeRecordedTests {
    private func recorded() throws -> StorageTree {
        try Wire.decode(StorageTree.self, from: fixture("storage-tree.recorded.json"))
    }

    private func sums(_ node: StorageNode, _ where: String) {
        guard let children = node.children, !children.isEmpty else { return }
        #expect(children.reduce(0) { $0 + $1.bytes } == node.bytes, "\(`where`) bytes")
        #expect(children.reduce(0) { $0 + $1.files } == node.files, "\(`where`) files")
        // Biggest first, the fold wherever it is.
        let listed = children.filter { $0.kind != .other }.map(\.bytes)
        #expect(listed == listed.sorted(by: >), "\(`where`) order")
        for child in children { sums(child, "\(`where`)/\(child.name)") }
    }

    @Test func readsTheRecordedTree() throws {
        let tree = try recorded()
        #expect(tree.rootId == "ws:0193a1b2111170008000000000000001")
        #expect(tree.rootLabel == "Port the renderer to WebGPU")
        #expect(tree.path == "" && tree.measuredAt == "2026-12-01T10:05:00+00:00" && !tree.measuring && tree.problem == nil)
        let node = try #require(tree.node)
        #expect(node.name == "" && node.kind == .directory && node.bytes == 527_796_834 && node.files == 89)
        let children = try #require(node.children)
        #expect(children.map(\.name) == [".git", "node_modules", "dist", "package-lock.json", "src", "README.md", "package.json", ".env.example", "home", "tmp"])
        #expect(children.map(\.bytes) == [423_838_072, 101_548_288, 1_905_850, 412_993, 85_218, 4_310, 1_877, 211, 15, 0])
        #expect(children.map(\.kind.rawValue) == ["dir", "dir", "dir", "file", "dir", "file", "file", "file", "link", "dir"])
        // An empty folder, a file, a link: [] and no children, told apart.
        #expect(children[9].children == [] && children[9].files == 0)
        #expect(children[3].children == nil && children[8].children == nil && children[8].files == 1)
        // Two levels deep, `null` below.
        let git = try #require(children[0].children)
        #expect(git.map(\.name) == ["objects", "index", "config", "refs", "HEAD"])
        #expect(git.allSatisfy { $0.children == nil })
        #expect(git[0].bytes == 421_433_344)
        // node_modules: 60 listed and the fold, last.
        let modules = try #require(children[1].children)
        #expect(modules.count == 61)
        #expect(modules.last == StorageNode(name: "12 smaller items", kind: .other, bytes: 761_856, files: 12))
        #expect(modules.prefix(3).map(\.name) == ["three", "typescript", "@esbuild"])
        // The server guarantees every expanded level sums to its parent; hold it to that.
        sums(node, "")
    }

    @Test func readsTheFirstAsk() throws {
        let first = try Wire.decode(StorageTree.self, from: fixture("storage-tree-measuring.recorded.json"))
        #expect(first == StorageTree(rootId: "ws:0193a1b2111170008000000000000001", rootLabel: "Port the renderer to WebGPU", path: "", measuring: true))
    }

    @Test func saysWhatTheRecordedFolderHolds() throws {
        let node = try #require(try recorded().node)
        let children = try #require(node.children)
        #expect(StorageTreeWords.summary(node) == "503.3 MB · 89 files")
        #expect(children.map { StorageTreeWords.opens($0) } == [true, true, true, false, true, false, false, false, false, true])
        #expect(children.map(\.bytes).map { StorageShare.percent($0, of: node.bytes) } == ["80%", "19%", "<1%", "<1%", "<1%", "<1%", "<1%", "<1%", "<1%", "0%"])
        #expect(StorageTreeWords.spoken(children[0], of: node) == ".git, folder, 404.2 MB, 80% of this folder, 6 files")
        #expect(StorageTreeWords.spoken(children[8], of: node) == "home, symbolic link, not followed, 15 bytes, <1% of this folder")
        #expect(StorageTreeWords.mapSummary(node) == "Treemap. Largest: .git, 404.2 MB, 80%; node_modules, 96.8 MB, 19%; dist, 1.8 MB, <1%; 7 more in the list below.")
        #expect(TreemapColors.slots(for: children) == [0, 1, 2, 3, 4, 5, nil, nil, nil, nil])
        #expect(StorageTreeWords.scanned(try recorded(), in: TimeContext.fixed("2026-12-01T10:20:00Z")) == "scanned 15m ago")
    }

    /// The real proportions on a phone's map: `.git` 80%, ten children over
    /// nine orders of magnitude down to an empty folder.
    @Test func laysOutTheRecordedTopLevel() throws {
        let node = try #require(try recorded().node)
        let children = try #require(node.children)
        let map = TreemapRect(x: 0, y: 0, width: 358, height: 300)
        let tiles = Treemap.layout(node, in: map)
        let top = tiles.filter { $0.depth == 1 }
        // Drawn on their own: .git, node_modules, dist, package-lock.json; the
        // five under 64 square points (src down to the link) fold into one; the
        // empty folder draws nothing.
        #expect(top.compactMap(\.index) == [0, 1, 2, 3])
        let fold = try #require(top.first { $0.index == nil })
        #expect(fold.folded == 5 && fold.bytes == 85_218 + 4_310 + 1_877 + 211 + 15)
        // In proportion, inside the map, nothing overlapping, the whole map used.
        for tile in top {
            #expect(map.encloses(tile.rect))
            #expect(abs(tile.rect.area - Double(tile.bytes) / Double(node.bytes) * map.area) < 1e-6)
        }
        #expect(abs(top.map(\.rect.area).reduce(0, +) - map.area) < 1e-6)
        // Named where a name fits: the two big folders and three of node_modules' children; objects inside .git.
        let labelled = tiles.filter(\.labelled).map { tile in
            tile.depth == 1 ? children[tile.index!].name : children[tile.top].children![tile.index!].name
        }
        #expect(labelled == [".git", "objects", "node_modules", "three", "typescript"])
        // `.git` is all `objects`: index, a point and a half wide beside it, is a sliver and not drawn.
        let inGit = tiles.filter { $0.depth == 2 && $0.top == 0 }
        #expect(inGit.compactMap(\.index) == [0])
        // node_modules keeps its ten largest and the server's fold, and folds its other fifty.
        let inModules = tiles.filter { $0.depth == 2 && $0.top == 1 }
        #expect(inModules.compactMap(\.index).count == 11)
        #expect(inModules.contains { $0.index == 60 })
        #expect(inModules.first { $0.index == nil }?.folded == 50)
        #expect(tiles.count == 18)
        #expect(tiles.allSatisfy { min($0.rect.width, $0.rect.height) >= Treemap.minSide })
        // A child the answer did not expand (anything under node_modules) is a leaf.
        #expect(!tiles.contains { $0.depth > 2 })
    }
}

@MainActor
@Suite struct StorageTreeStateTests {
    private func model(_ transport: RoutedTransport, _ path: StoragePath) -> StorageTreeModel {
        let seam = Seam(baseUrl: "https://s", apiKey: "k", transport: transport)
        return StorageTreeModel(seam: { seam }, rootId: "ws:0193a1b2111170008000000000000001", path: path, sleep: { _ in })
    }

    private var recordedBody: String { (try? String(decoding: fixture("storage-tree.recorded.json"), as: UTF8.self)) ?? "" }

    /// The two 404s: at the top the workspace is gone; below it the folder is not in the scan.
    @Test func tellsTheTwo404sApart() async {
        let top = model(RoutedTransport { _ in (404, "") }, StoragePath())
        await top.load()
        #expect(top.phase == .gone)
        let deep = model(RoutedTransport { _ in (404, "") }, StoragePath((0..<20).map { "d\($0)" }))
        await deep.load()
        #expect(deep.phase == .notInScan)
        #expect(deep.phase.sentence == "This folder is not in the latest scan: it may have been deleted or folded into smaller items since. Go up a level, or scan the workspace again from its top.")
        #expect(!deep.polls)
        // A folder that answered and then went in a rescan says the same, not "gone".
        let body = recordedBody
        let transport = RoutedTransport { _ in (200, body) }
        let inside = model(transport, StoragePath([".git"]))
        await inside.load()
        transport.route { _ in (404, "") }
        await inside.load()
        #expect(inside.phase == .notInScan)
    }

    @Test func showsTheServersRefusal() async {
        let refused = model(RoutedTransport { _ in (400, #"{"value":"The path may not contain . or .. segments."}"#) }, StoragePath(["a"]))
        await refused.load()
        #expect(refused.phase == .refused("The path may not contain . or .. segments."))
        #expect(refused.phase.sentence == "The path may not contain . or .. segments.")
    }

    /// The server kept the folder's size, not its contents: say so, not "empty".
    @Test func aFolderWhoseContentsWereNotKept() async {
        let answer = #"{"rootId":"r","path":"big","measuredAt":"2026-12-01T10:05:00+00:00","measuring":false,"problem":"This folder's contents were not kept: the scan reached its limit of 100,000 entries.","node":{"name":"big","kind":"dir","bytes":800000000,"files":4000,"children":null}}"#
        let model = model(RoutedTransport { _ in (200, answer) }, StoragePath(["big"]))
        await model.load()
        #expect(model.phase == .notKept("This folder's contents were not kept: the scan reached its limit of 100,000 entries."))
        #expect(model.node.map(StorageTreeWords.summary) == "762.9 MB · 4,000 files")
        let unsaid = #"{"rootId":"r","path":"big","node":{"name":"big","kind":"dir","bytes":1,"files":1,"children":null}}"#
        let quiet = self.model(RoutedTransport { _ in (200, unsaid) }, StoragePath(["big"]))
        await quiet.load()
        #expect(quiet.phase == .notKept("The server did not keep what is in this folder."))
    }

    /// Scans queue two at a time: "measuring" can last, and nothing promises progress.
    @Test func aQueuedScanWaitsQuietly() async {
        let measuring = (try? String(decoding: fixture("storage-tree-measuring.recorded.json"), as: UTF8.self)) ?? ""
        let model = model(RoutedTransport { _ in (200, measuring) }, StoragePath())
        await model.load()
        #expect(model.phase == .scanningFirst)
        #expect(model.phase.sentence == "Waiting for the server to scan this workspace. A large one can take a while, and other scans may be ahead of it; the page checks again by itself.")
        #expect(model.polls)
    }

    /// The server forgot the scan while the page was open, and starts again:
    /// what is on screen stays, as in a rescan, until the new scan is done.
    @Test func aScanDroppedWhileThePageWasOpen() async throws {
        let body = recordedBody
        let measuring = (try? String(decoding: fixture("storage-tree-measuring.recorded.json"), as: UTF8.self)) ?? ""
        let transport = RoutedTransport { _ in (200, body) }
        let model = model(transport, StoragePath())
        await model.load()
        #expect(model.phase == .scanned)
        transport.route { _ in (200, measuring) }
        await model.load()
        #expect(model.phase == .rescanning)
        #expect(model.node?.bytes == 527_796_834)
        #expect(StorageTreeWords.scanned(try #require(model.tree), in: TimeContext.fixed("2026-12-01T11:05:00Z")) == "scanning again · last scanned 1h ago")
        #expect(model.polls)
        transport.route { _ in (200, body) }
        await model.watch()
        #expect(model.phase == .scanned && !model.polls)
        // Coming back to a root whose scan was dropped, with nothing on screen, is the first scan.
        let fresh = self.model(RoutedTransport { _ in (200, measuring) }, StoragePath())
        await fresh.load()
        #expect(fresh.phase == .scanningFirst)
    }
}

@Suite struct StoragePathRuleTests {
    /// The server's `StoragePath.Parse`, as written in slopcoder: what it refuses with a 400.
    private func serverRefuses(_ path: String) -> Bool { StubWorld.storagePathRefusal(path) != nil }

    /// The names the builder refuses are exactly those that would make the
    /// server refuse the path — plus a name holding `/`, which the server would
    /// read as two folders — so a refusal happens here, in words, unsent.
    @Test func refusesExactlyWhatTheServerWould() {
        let base = StoragePath(["a", "b"])
        let names = ["", ".", "..", "x\u{0}y", "\u{0}", "ok", "...", ".hidden", "a b", "line\nbreak", "\u{FFFD}bad", "日本", "x/y", "/x", "x/"]
        for name in names {
            let refusedHere = base.refusal(name) != nil
            let joined = (base.segments + [name]).joined(separator: "/")
            let expected = serverRefuses(joined) || name.contains("/")
            #expect(refusedHere == expected, "\(name.debugDescription)")
        }
        // At the top, the same.
        // At the top, the same — and an empty name, which would ask for the root itself.
        for name in ["", ".", "..", "ok"] { #expect((StoragePath().refusal(name) != nil) == (serverRefuses(name) || name.isEmpty)) }
        // A name containing U+FFFD is opened: the server may 404 it, which reads as "not in the latest scan".
        #expect(base.appending("\u{FFFD}bad") != nil)
    }

    /// 4,096 characters, counted as the server counts them (UTF-16).
    @Test func aPathTooLongIsRefusedBeforeItIsSent() {
        // 4,094 + "/" + "b" is 4,096, the most the server reads; one more is too many.
        #expect(StoragePath([String(repeating: "a", count: 4_094)]).appending("b") != nil)
        #expect(StoragePath([String(repeating: "a", count: 4_095)]).appending("b") == nil)
        #expect(!serverRefuses(String(repeating: "a", count: 4_096)) && serverRefuses(String(repeating: "a", count: 4_097)))
        // Counted in UTF-16 units: 2,047 emoji are 4,094 of them.
        #expect(StoragePath([String(repeating: "😀", count: 2_047)]).appending("b") != nil)
        #expect(StoragePath([String(repeating: "😀", count: 2_048)]).appending("b") == nil)
        #expect(StoragePath().refusal(String(repeating: "a", count: 4_097))
            == "This folder's path is longer than the server reads (4,096 characters), so it cannot be opened.")
        #expect(StorageTreeWords.notOpenable(StorageNode(name: "..", kind: .directory)) == "This folder's name cannot be sent back to the server, so it cannot be opened.")
        #expect(StorageTreeWords.notOpenable(StorageNode(name: String(repeating: "a", count: 4_097), kind: .directory))
            == "This folder's path is longer than the server reads (4,096 characters), so it cannot be opened.")
    }
}
