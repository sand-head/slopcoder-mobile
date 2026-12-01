// The treemap the storage browser draws — WinDirStat's view of a directory:
// each child a rectangle whose area is its share of the bytes, and each child
// directory's own children nested inside it, so the big thing two levels down
// is visible without a tap.
//
// The layout is squarified (Bruls, Huizing and van Wijk, "Squarified
// Treemaps", 2000): items, largest first, are laid in rows along the shorter
// side of what is left, a row growing while that keeps its worst aspect ratio
// from getting worse. It is deterministic and order-stable — equal sizes keep
// the order they came in — so the same answer always draws the same picture.
//
// A phone has room for a few hundred legible rectangles, not the thousands two
// levels of sixty can make. Below `minArea` a sibling is not drawn on its own:
// it and every smaller sibling are folded into one `rest` tile, drawn as a
// plain patch of its parent's shade. With areas at least `minArea` and none
// overlapping within a level, a level can draw no more than area / minArea
// tiles, and each parent at most one fold — that bound is tested. A tile
// thinner than `minSide` is not drawn at all: its parent shows through.

import Foundation

public struct TreemapRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var area: Double { width * height }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    public func contains(_ px: Double, _ py: Double) -> Bool {
        px >= x && px < maxX && py >= y && py < maxY
    }

    /// Smaller by `by` on every side, never below nothing.
    public func inset(_ by: Double) -> TreemapRect {
        let dx = min(by, width / 2), dy = min(by, height / 2)
        return TreemapRect(x: x + dx, y: y + dy, width: max(0, width - 2 * dx), height: max(0, height - 2 * dy))
    }

    /// Whether `inner` lies inside, to rounding.
    public func encloses(_ inner: TreemapRect, tolerance: Double = 1e-6) -> Bool {
        inner.x >= x - tolerance && inner.y >= y - tolerance && inner.maxX <= maxX + tolerance && inner.maxY <= maxY + tolerance
    }
}

/// One rectangle to draw.
public struct TreemapTile: Equatable, Sendable {
    public var rect: TreemapRect
    /// 1: a child of the directory shown; 2: a grandchild.
    public var depth: Int
    /// Index of the child of the directory shown this tile belongs to (itself, at depth 1).
    public var top: Int
    /// Index among its parent's children; nil for a fold of the small ones.
    public var index: Int?
    /// How many siblings a fold stands for.
    public var folded: Int
    /// Room for a name: at depth 1 the band across its top, at depth 2 the tile itself.
    public var labelled: Bool
    public var bytes: Int
}

public enum Treemap {
    /// Below this many square points a sibling is folded with the smaller ones.
    public static let minArea: Double = 64
    /// A tile thinner than this is a sliver, not a rectangle: it is not drawn,
    /// and its parent's shade shows where it would be. A real workspace makes
    /// them — `.git` at 80% with `objects` 99% of it leaves `index` a strip a
    /// point and a half wide — whatever its area.
    public static let minSide: Double = 2
    /// A directory's tile keeps this much of its border round its children.
    public static let inset: Double = 1.5
    /// The band at the top of a labelled directory tile, for its name.
    public static let labelBand: Double = 16
    /// The least a tile needs to carry a name.
    public static let labelWidth: Double = 44
    public static let labelHeight: Double = 16
    /// A child directory's children are only nested when it is at least this big.
    public static let nestSide: Double = 20

    // MARK: squarified

    /// Rectangles for `sizes` (any order; non-negative) filling `rect`, area in
    /// proportion. A result per size, in the order given. Zero sizes, a zero
    /// total or a degenerate rectangle give zero-sized rectangles, never NaN.
    public static func squarify(_ sizes: [Double], in rect: TreemapRect) -> [TreemapRect] {
        var out = [TreemapRect](repeating: TreemapRect(x: rect.x, y: rect.y, width: 0, height: 0), count: sizes.count)
        let clean = sizes.map { $0.isFinite && $0 > 0 ? $0 : 0 }
        let total = clean.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite else { return out }
        // Largest first; ties keep their order, so the layout is stable.
        let order = clean.indices.filter { clean[$0] > 0 }.sorted { clean[$0] != clean[$1] ? clean[$0] > clean[$1] : $0 < $1 }
        let scale = rect.area / total
        var areas = order.map { clean[$0] * scale }
        var free = rect
        var start = 0
        while start < order.count {
            let side = min(free.width, free.height)
            var end = start + 1
            var best = worst(areas[start..<end], side: side)
            while end < order.count {
                let next = worst(areas[start...end], side: side)
                if next > best { break }
                best = next
                end += 1
            }
            // The last row takes whatever is left, so rounding cannot leave a gap.
            if end == order.count {
                let rest = free.area
                let sum = areas[start..<end].reduce(0, +)
                if sum > 0 { for i in start..<end { areas[i] *= rest / sum } }
            }
            free = place(areas[start..<end], indices: Array(order[start..<end]), in: free, into: &out)
            start = end
        }
        return out
    }

    /// The worst aspect ratio of a row of `areas` laid along a side of `side`.
    private static func worst(_ areas: ArraySlice<Double>, side: Double) -> Double {
        let sum = areas.reduce(0, +)
        guard sum > 0, side > 0, let biggest = areas.max(), let smallest = areas.min(), smallest > 0 else { return .infinity }
        let s2 = side * side, sum2 = sum * sum
        return max(s2 * biggest / sum2, sum2 / (s2 * smallest))
    }

    /// Lays one row along the shorter side of `free`; answers what is left.
    private static func place(_ areas: ArraySlice<Double>, indices: [Int], in free: TreemapRect, into out: inout [TreemapRect]) -> TreemapRect {
        let sum = areas.reduce(0, +)
        if free.width >= free.height {
            // A column at the left, as tall as the space.
            let width = free.height > 0 ? min(free.width, sum / free.height) : 0
            var y = free.y
            for (k, area) in areas.enumerated() {
                let h = width > 0 ? area / width : 0
                out[indices[k]] = TreemapRect(x: free.x, y: y, width: width, height: k == areas.count - 1 ? max(0, free.maxY - y) : h)
                y += h
            }
            return TreemapRect(x: free.x + width, y: free.y, width: max(0, free.width - width), height: free.height)
        } else {
            let height = free.width > 0 ? min(free.height, sum / free.width) : 0
            var x = free.x
            for (k, area) in areas.enumerated() {
                let w = height > 0 ? area / height : 0
                out[indices[k]] = TreemapRect(x: x, y: free.y, width: k == areas.count - 1 ? max(0, free.maxX - x) : w, height: height)
                x += w
            }
            return TreemapRect(x: free.x, y: free.y + height, width: free.width, height: max(0, free.height - height))
        }
    }

    // MARK: nested

    /// Indices of `sizes` (largest first, as given) drawn on their own in an
    /// area of `area`, and how many of the smallest are folded into one.
    static func keep(_ sizes: [Int], area: Double) -> (kept: [Int], folded: [Int]) {
        let total = Double(sizes.reduce(0, +))
        guard total > 0, area > 0 else { return ([], []) }
        let order = sizes.indices.filter { sizes[$0] > 0 }.sorted { sizes[$0] != sizes[$1] ? sizes[$0] > sizes[$1] : $0 < $1 }
        var kept: [Int] = []
        var folded: [Int] = []
        for i in order {
            if folded.isEmpty, Double(sizes[i]) / total * area >= minArea { kept.append(i) } else { folded.append(i) }
        }
        // A fold of one is the one itself.
        if folded.count == 1 { kept.append(folded.removeFirst()) }
        return (kept, folded)
    }

    /// The tiles for a directory's children (depth 1) and theirs (depth 2), in `rect`.
    public static func layout(_ node: StorageNode, in rect: TreemapRect) -> [TreemapTile] {
        guard let children = node.children, !children.isEmpty else { return [] }
        var tiles: [TreemapTile] = []
        for tile in level(children.map(\.bytes), in: rect, depth: 1, top: nil) {
            tiles.append(tile)
            guard let index = tile.index, children[index].isDirectory, let grand = children[index].children, !grand.isEmpty,
                  tile.rect.width >= nestSide, tile.rect.height >= nestSide else { continue }
            var inner = tile.rect.inset(inset)
            if tile.labelled {
                inner = TreemapRect(x: inner.x, y: inner.y + labelBand, width: inner.width, height: max(0, inner.height - labelBand))
            }
            guard inner.width > 0, inner.height > 0 else { continue }
            tiles.append(contentsOf: level(grand.map(\.bytes), in: inner, depth: 2, top: index))
        }
        return tiles
    }

    private static func level(_ sizes: [Int], in rect: TreemapRect, depth: Int, top: Int?) -> [TreemapTile] {
        let (kept, folded) = keep(sizes, area: rect.area)
        let foldBytes = folded.reduce(0) { $0 + sizes[$1] }
        var shapes = kept.map { Double(sizes[$0]) }
        if !folded.isEmpty { shapes.append(Double(foldBytes)) }
        let rects = squarify(shapes, in: rect)
        var tiles: [TreemapTile] = []
        for (k, r) in rects.enumerated() where min(r.width, r.height) >= minSide {
            let isFold = k == kept.count
            let index = isFold ? nil : kept[k]
            let labelled = !isFold && r.width >= labelWidth && r.height >= (depth == 1 ? labelHeight + nestSide : labelHeight)
            tiles.append(TreemapTile(
                rect: r, depth: depth, top: top ?? index ?? -1, index: index, folded: isFold ? folded.count : 0,
                labelled: labelled, bytes: isFold ? foldBytes : sizes[index ?? 0]
            ))
        }
        return tiles
    }

    // MARK: hit-testing

    /// The deepest tile under a point, or nil.
    public static func hit(_ tiles: [TreemapTile], x: Double, y: Double) -> TreemapTile? {
        tiles.filter { $0.rect.contains(x, y) }.max { $0.depth < $1.depth }
    }

    /// What a tap at a point means for the directory shown: the child it falls
    /// in — a grandchild's tap is its parent's, which is the tile that opens.
    public static func child(at x: Double, _ y: Double, in tiles: [TreemapTile]) -> Int? {
        guard let tile = hit(tiles, x: x, y: y), tile.top >= 0 else { return nil }
        return tile.top
    }
}
