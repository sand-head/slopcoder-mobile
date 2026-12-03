// The icon set: the path reader it is drawn through, the table generated from
// the sprite (and that it is the sprite in the repository), the licence that
// travels with it, and every name the app asks for.

import Foundation
import Testing
@testable import SlopcoderCore

private let root = PackagingTests.root

private func read(_ path: String) throws -> Data { try Data(contentsOf: root.appendingPathComponent(path)) }

@Suite struct SVGPathTests {
    @Test func readsAbsoluteAndRelativeCommands() throws {
        #expect(try SVGPath.parse("M1 2L3 4H5V6Z") == [.move(1, 2), .line(3, 4), .line(5, 4), .line(5, 6), .close])
        #expect(try SVGPath.parse("m1 2l3 4h5v6z") == [.move(1, 2), .line(4, 6), .line(9, 6), .line(9, 12), .close])
        // Pairs after a move are lines, relative after a relative move.
        #expect(try SVGPath.parse("M1 1 2 2 3 3") == [.move(1, 1), .line(2, 2), .line(3, 3)])
        #expect(try SVGPath.parse("m1 1 2 2") == [.move(1, 1), .line(3, 3)])
        // After Z the pen is back at the start, and a relative move counts from there.
        #expect(try SVGPath.parse("M2 2h4v4zm1 1h1") == [.move(2, 2), .line(6, 2), .line(6, 6), .close, .move(3, 3), .line(4, 3)])
    }

    @Test func readsNumbersAsTerselyAsSVGWritesThem() throws {
        #expect(try SVGPath.parse("M.63.63l-.5-1.5e1") == [.move(0.63, 0.63), .line(0.13, -14.37)])
        #expect(try SVGPath.parse("M1-2,3 4") == [.move(1, -2), .line(3, 4)])
        #expect(try SVGPath.parse("M1e2 1E-1") == [.move(100, 0.1)])
        #expect(throws: SVGPathError.self) { try SVGPath.parse("1 2") }
        #expect(throws: SVGPathError.self) { try SVGPath.parse("M1") }
        #expect(throws: SVGPathError.self) { try SVGPath.parse("M0 0X1") }
    }

    @Test func reflectsTheShorthandCurves() throws {
        #expect(try SVGPath.parse("M0 0C1 1 2 1 3 0S5-1 6 0") == [
            .move(0, 0), .cubic(1, 1, 2, 1, 3, 0), .cubic(4, -1, 5, -1, 6, 0),
        ])
        #expect(try SVGPath.parse("M0 0c1 1 2 1 3 0s2-1 3 0") == [
            .move(0, 0), .cubic(1, 1, 2, 1, 3, 0), .cubic(4, -1, 5, -1, 6, 0),
        ])
        // S after something that is not a cubic starts at the pen.
        #expect(try SVGPath.parse("M0 0S1 1 2 0") == [.move(0, 0), .cubic(0, 0, 1, 1, 2, 0)])
        #expect(try SVGPath.parse("M0 0Q1 1 2 0T4 0") == [.move(0, 0), .quad(1, 1, 2, 0), .quad(3, -1, 4, 0)])
        #expect(try SVGPath.parse("M0 0q1 1 2 0t2 0") == [.move(0, 0), .quad(1, 1, 2, 0), .quad(3, -1, 4, 0)])
    }

    /// End points of every cubic an arc became.
    private func ends(_ segments: [SVGPathSegment]) -> [(Double, Double)] {
        segments.compactMap { if case .cubic(_, _, _, _, let x, let y) = $0 { return (x, y) } else { return nil } }
    }

    private func close(_ a: (Double, Double), _ b: (Double, Double)) -> Bool { abs(a.0 - b.0) < 1e-9 && abs(a.1 - b.1) < 1e-9 }

    @Test func turnsArcsIntoCubics() throws {
        // A half circle of radius 1 from (0,0) to (2,0): two quarter turns, through (1,-1) or (1,1).
        let up = try SVGPath.parse("M0 0A1 1 0 0 1 2 0")
        #expect(up.count == 3)
        #expect(close(ends(up)[0], (1, -1)) && close(ends(up)[1], (2, 0)))
        let down = try SVGPath.parse("M0 0a1 1 0 0 0 2 0")
        #expect(close(ends(down)[0], (1, 1)))
        // The quarter-turn control points sit 4/3·tan(π/8) along the tangents.
        if case .cubic(let x1, let y1, _, _, _, _) = up[1] {
            #expect(abs(x1 - 0) < 1e-9 && abs(y1 + 0.5522847498) < 1e-6)
        }
        // A full circle as SVG writes it — two half arcs — and the flags run together.
        let circle = try SVGPath.parse("M1 6.75a5.75 5.75 0 1 1 11.5 0 5.75 5.75 0 1 1-11.5 0Z")
        #expect(ends(circle).count == 4)
        #expect(close(ends(circle).last!, (1, 6.75)))
        #expect(try SVGPath.parse("M0 0a1 1 0 012 0") == SVGPath.parse("M0 0a1 1 0 0 1 2 0"))
        // Radii too small grow to fit; zero radii are a line; no distance is nothing.
        #expect(close(ends(try SVGPath.parse("M0 0A.1 .1 0 0 1 4 0")).last!, (4, 0)))
        #expect(try SVGPath.parse("M0 0A0 1 0 0 1 4 0") == [.move(0, 0), .line(4, 0)])
        #expect(try SVGPath.parse("M1 1A1 1 0 0 1 1 1") == [.move(1, 1)])
    }
}

@Suite struct KubaiIconSetTests {
    /// The table is the sprite in the repository: its symbols, in its order,
    /// and the bytes it was read from. Re-copy the sprite, run the generator.
    @Test func theTableIsTheSprite() throws {
        let sprite = try read("assets/icons/kubai/sprite.svg")
        #expect(KubaiIcons.fnv1a64(sprite) == KubaiIcons.spriteHash, "run scripts/embed-kubai-icons.py")
        let text = String(decoding: sprite, as: UTF8.self)
        let ids = try Regex(#"<symbol id="kubai-([a-z0-9-]+)" viewBox="0 0 16 16">"#)
        let names = text.matches(of: ids).map { String($0.output[1].substring ?? "") }
        #expect(names == KubaiIcons.names)
        #expect(names.count == 59)
        #expect(Set(names).count == names.count)
        #expect(KubaiIcons.fnv1a64(Data("a".utf8)) == 0xaf63_dc4c_8601_ec8c)
    }

    /// Every path in the set reads, and every icon is two-tone, as the style requires.
    @Test func everyIconDrawsInBothTones() throws {
        func walk(_ ops: [IconOp], _ visit: (String) throws -> Void, _ tones: inout Set<IconPaint>) rethrows {
            for op in ops {
                switch op {
                case .fill(let paint, let d):
                    tones.insert(paint)
                    try visit(d)
                case .stroke(let paint, let d, let width, _, _):
                    tones.insert(paint)
                    #expect(width > 0)
                    try visit(d)
                case .group(let group):
                    for d in group.clip { try visit(d) }
                    for cut in group.cuts {
                        #expect(cut.fills || cut.stroke > 0)
                        try visit(cut.path)
                    }
                    if let m = group.transform { #expect(m.count == 6) }
                    try walk(group.ops, visit, &tones)
                }
            }
        }
        for name in KubaiIcons.names {
            let ops = try #require(KubaiIcons.drawing(name))
            var tones = Set<IconPaint>()
            try walk(ops, { d in
                let segments = try SVGPath.parse(d)
                #expect(!segments.isEmpty, "\(name)")
                guard case .move = segments.first else { Issue.record("\(name): a path that does not start with a move"); return }
            }, &tones)
            #expect(tones == [.ink, .body], "\(name)")
        }
        #expect(KubaiIcons.drawing("no-such-icon") == nil)
        #expect(KubaiIcons.bodyOpacity(dark: false) == 0.40)
        #expect(KubaiIcons.bodyOpacity(dark: true) == 0.55)
    }

    /// MIT asks for the notice to travel with the copies: beside the sprite,
    /// and in the app's bundle.
    @Test func theLicenceTravelsWithTheIcons() throws {
        let licence = try read("assets/icons/kubai/LICENSE")
        #expect(String(decoding: licence, as: UTF8.self).hasPrefix("MIT License"))
        #expect(try read("Sources/Slopcoder/Resources/Licenses/Kubai-Icons-LICENSE.txt") == licence)
        // The web's second set is not the phone's.
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("assets/icons/lucide").path))
    }

    /// Every icon name the app asks for is in the set: a misspelt name fails
    /// here instead of drawing a blank on a phone.
    @Test func everyNameTheAppUsesIsInTheSet() throws {
        var used: [String: String] = [:]
        let sources = root.appendingPathComponent("Sources/Slopcoder")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        // Literal names passed to the icon view, its image, the bar button and the panel rows.
        let call = try Regex(#"(?:KubaiIcon(?:\.image)?\(|KubaiBarButton\([^)]*icon: |\bicon: )"([a-z0-9-]+)""#)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            for match in text.matches(of: call) { used[String(match.output[1].substring ?? "")] = file.lastPathComponent }
        }
        #expect(used.count >= 20, "\(used.keys.sorted())")
        // Names the core chooses.
        for page in SettingsPage.allCases { used[SettingsHub.icon(page)] = "SettingsHub" }
        for phase: StorageModel.Phase in [.loading, .notAdmin, .unsupported, .unmeasured, .measuringFirst, .measuringAgain, .measured, .failed("x")] {
            used[phase.icon] = "StorageModel.Phase"
        }
        for kind in ["dir", "file", "link", "other", "fifo"] {
            used[StorageTreeWords.icon(StorageNode(kind: StorageNodeKind(rawValue: kind)))] = "StorageTreeWords"
        }
        for phase: StorageTreeModel.Phase in [.loading, .notAdmin, .gone, .scanningFirst, .rescanning, .scanned, .partial("x"), .problem("x"), .failed("x"), .empty] {
            used[phase.icon] = "StorageTreeModel.Phase"
        }
        for fullness: StorageWords.Fullness in [.comfortable, .filling, .nearlyFull, .full] { used[StorageWords.icon(fullness)] = "StorageWords" }
        for tone: LinkedCiTone in [.pass, .fail, .pending, .none] { used[RepoLinkWords.icon(tone)] = "RepoLinkWords" }
        for (state, severity) in [("ok", "info"), ("listening", "info"), ("unchecked", "info"), ("off", "info"), ("noRenewal", "warning"),
                                  ("error", "error"), ("melting", "loud")] {
            let health = ConnectorHealth(state: ConnectorHealthState(rawValue: state), severity: ConnectorSeverity(rawValue: severity))
            used[ConnectorWords.healthIcon(health)] = "ConnectorWords"
        }
        let missing = used.filter { !KubaiIcons.contains($0.key) }.map { "\($0.key) (\($0.value))" }.sorted()
        #expect(missing.isEmpty, "\(missing)")
    }

    /// One icon per concept: a page's row and the session panel agree.
    @Test func aConceptHasOneIcon() {
        #expect(SettingsHub.icon(.usage) == "chart-bar")
        #expect(SettingsHub.icon(.facets) == "bot")
        #expect(SettingsHub.icon(.terminal) == "terminal")
        #expect(StorageWords.icon(.full) == StorageModel.Phase.failed("x").icon)
    }
}
