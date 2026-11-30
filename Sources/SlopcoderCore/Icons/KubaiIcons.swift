// The icon set the web and the phone share: Kubai Icons (MIT), two-tone solid
// icons on a 16 grid. The art is the web's sprite, copied byte for byte into
// assets/icons/kubai/ and embedded as drawing instructions by
// scripts/embed-kubai-icons.py (BundledKubaiIcons.swift). This file is what the
// app asks: whether a name is in the set, and what to draw for it.
//
// Two tones, as `KubaiIcon.razor.css` paints them on the web. `ink` is the
// foreground colour. `body` is the light tone: on the web the foreground mixed
// 40% with white in light mode and 55% with the page in dark. The phone draws it
// as the foreground at that opacity (`bodyOpacity`), which over the page is the
// same colour, and lets the foreground style tint both.

import Foundation

/// Which of an icon's two tones a shape is painted in.
public enum IconPaint: Sendable, Hashable {
    case ink
    case body
}

public enum IconLineCap: Sendable, Hashable { case butt, round, square }
public enum IconLineJoin: Sendable, Hashable { case miter, round, bevel }

/// A shape a mask knocks out of what it covers: the duotone style's gap
/// between a part and the parts behind it.
public struct IconCut: Sendable, Hashable {
    public var path: String
    public var fills: Bool
    /// Stroke width, or 0 for none.
    public var stroke: Double
    public var cap: IconLineCap
    public var join: IconLineJoin

    public init(path: String, fills: Bool, stroke: Double, cap: IconLineCap, join: IconLineJoin) {
        self.path = path
        self.fills = fills
        self.stroke = stroke
        self.cap = cap
        self.join = join
    }
}

/// A group of the sprite: drawn through its transform, inside its clip, with
/// its cuts knocked out of it.
public struct IconGroup: Sendable, Hashable {
    /// a b c d e f, as SVG's matrix(); nil for none.
    public var transform: [Double]?
    /// Paths whose union is the clip; empty for none.
    public var clip: [String]
    public var cuts: [IconCut]
    public var ops: [IconOp]

    public init(transform: [Double]?, clip: [String], cuts: [IconCut], ops: [IconOp]) {
        self.transform = transform
        self.clip = clip
        self.cuts = cuts
        self.ops = ops
    }
}

/// One thing an icon draws, in paint order.
public indirect enum IconOp: Sendable, Hashable {
    case fill(IconPaint, String)
    case stroke(IconPaint, String, width: Double, cap: IconLineCap, join: IconLineJoin)
    case group(IconGroup)
}

public enum KubaiIcons {
    /// The grid every symbol is drawn on.
    public static let gridSize: Double = 16

    /// Every name in the set, in the sprite's order.
    public static let names: [String] = table.map(\.name)

    private static let byName: [String: [IconOp]] = Dictionary(table.map { ($0.name, $0.ops) }, uniquingKeysWith: { a, _ in a })

    /// What to draw for `name`, or nil for a name the set does not have — which
    /// draws nothing, and which a test over every name the app uses catches.
    public static func drawing(_ name: String) -> [IconOp]? { byName[name] }

    public static func contains(_ name: String) -> Bool { byName[name] != nil }

    /// The light tone's opacity over the page, in light and dark appearance (the web's 40% and 55%).
    public static func bodyOpacity(dark: Bool) -> Double { dark ? 0.55 : 0.40 }

    /// FNV-1a 64, the hash the generator records of the sprite it read.
    public static func fnv1a64(_ data: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}
