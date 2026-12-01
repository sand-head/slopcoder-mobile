// What the storage browser says and how it reads names and paths.
//
// A name in a workspace is whatever an agent or a build wrote: any length, any
// character — a newline, a control code, a right-to-left override, a slash in
// a name that should not have one. On screen it is data: one line, nothing in
// it acts on the text around it, and a name too long to show is cut in the
// middle so its extension survives. Sent back, a path is only ever the names
// of the directories walked through, joined with `/` — never parsed out of
// something the server said — and a name that could not be sent back that way
// unambiguously (empty, `.`, `..`, or holding a `/` or NUL) cannot be opened.

import Foundation

public enum StorageNames {
    /// The longest name the browser lays out; longer ones are cut in the middle
    /// first, so a hostile name cannot cost a layout pass its length.
    public static let maxShown = 120

    /// A name as one safe line.
    ///
    /// Control characters (C0, DEL, C1) become their visible pictures — a
    /// newline reads `␊`, a tab `␉` — and the invisible characters that steer
    /// the text around them (bidirectional overrides, embeddings and isolates,
    /// the line and paragraph separators, zero-width joiners at either end)
    /// become `�`, so a name cannot reverse or hide part of itself. An empty
    /// name, or one only of spaces, says so in words; leading and trailing
    /// spaces show as `␠`.
    public static func display(_ name: String) -> String {
        if name.isEmpty { return "(no name)" }
        var scalars = String.UnicodeScalarView()
        for scalar in name.unicodeScalars {
            switch scalar.value {
            case 0x00...0x1F: scalars.append(UnicodeScalar(0x2400 + scalar.value)!)
            case 0x7F: scalars.append("\u{2421}")
            case 0x80...0x9F, 0x2028, 0x2029, 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C, 0xFEFF:
                scalars.append("\u{FFFD}")
            default: scalars.append(scalar)
            }
        }
        var text = String(scalars)
        if text.allSatisfy({ $0 == " " }) { return "(\(text.count) space\(text.count == 1 ? "" : "s"))" }
        let lead = text.prefix { $0 == " " }.count
        let trail = text.reversed().prefix { $0 == " " }.count
        if lead > 0 || trail > 0 {
            text = String(repeating: "␠", count: lead) + text.dropFirst(lead).dropLast(trail) + String(repeating: "␠", count: trail)
        }
        return middleCut(text, max: maxShown)
    }

    /// `text` at most `max` characters, cut in the middle with `…`, keeping
    /// more of the end than the start (where an extension is) when it is cut.
    public static func middleCut(_ text: String, max: Int) -> String {
        guard text.count > max, max >= 3 else { return text }
        let keep = max - 1
        let tail = keep / 2 + keep % 2
        let head = keep - tail
        return "\(text.prefix(head))…\(text.suffix(tail))"
    }

    /// Whether a node's name can be sent back as a path segment.
    public static func isSegment(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.unicodeScalars.contains("\u{0}")
    }
}

/// A path under a root: the names of the directories walked through.
public struct StoragePath: Hashable, Sendable {
    public var segments: [String]

    public init(_ segments: [String] = []) { self.segments = segments }

    /// Reads the server's own path back into its segments (only ever to put a
    /// breadcrumb on screen for the answer it came with).
    public init(wire: String) {
        segments = wire.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// What the server is sent: the segments joined with `/`, `""` for the top.
    public var wire: String { segments.joined(separator: "/") }

    public var isRoot: Bool { segments.isEmpty }

    /// The longest path the server reads, in UTF-16 units as it counts them
    /// (`StoragePath.MaxLength`); a longer one is a 400.
    public static let maxLength = 4096

    /// Why `name` cannot be opened from here, in words, or nil when it can.
    /// The server refuses an absolute path, an empty segment, `.` or `..`, a
    /// NUL and anything over 4,096 characters; joining names can only make the
    /// first four from a name that is one of them, so those are refused here
    /// before anything is sent — and a name holding a `/` too, which the server
    /// would read as two folders.
    public func refusal(_ name: String) -> String? {
        if !StorageNames.isSegment(name) { return "This folder's name cannot be sent back to the server, so it cannot be opened." }
        if StoragePath(segments + [name]).wire.utf16.count > StoragePath.maxLength {
            return "This folder's path is longer than the server reads (4,096 characters), so it cannot be opened."
        }
        return nil
    }

    /// One level down, or nil when it cannot be opened (see `refusal`).
    public func appending(_ name: String) -> StoragePath? {
        refusal(name) == nil ? StoragePath(segments + [name]) : nil
    }

    /// One level up; the top stays the top.
    public var parent: StoragePath { StoragePath(Array(segments.dropLast())) }

    /// The breadcrumb: the root, then each directory on the way, each with the path it opens.
    public func crumbs(rootLabel: String) -> [(label: String, path: StoragePath)] {
        var out: [(String, StoragePath)] = [(rootLabel.isEmpty ? "Workspace" : rootLabel, StoragePath())]
        for i in segments.indices { out.append((StorageNames.display(segments[i]), StoragePath(Array(segments[...i])))) }
        return out
    }
}

public enum StorageTreeWords {
    /// Whether a node opens: a directory whose name can be sent back.
    public static func opens(_ node: StorageNode) -> Bool {
        node.isDirectory && StorageNames.isSegment(node.name)
    }

    /// The Kubai icon for what a node is.
    public static func icon(_ node: StorageNode) -> String {
        switch node.kind {
        case .directory: return "folder"
        case .file: return "file"
        case .link: return "link"
        case .other: return "shapes"
        default: return "circle-help"
        }
    }

    /// "Folder", "file", "symbolic link", "smaller items", for VoiceOver.
    public static func kindWord(_ node: StorageNode) -> String {
        switch node.kind {
        case .directory: return "folder"
        case .file: return "file"
        case .link: return "symbolic link, not followed"
        case .other: return "smaller items, folded"
        default: return "special file"
        }
    }

    /// "1,204 files", "1 file", for a directory; nil for anything else.
    public static func files(_ node: StorageNode) -> String? {
        guard node.isDirectory || node.kind == .other else { return nil }
        return node.files == 1 ? "1 file" : "\(grouped(node.files)) files"
    }

    /// 1204311 as "1,204,311", the same in every locale, as the server writes counts.
    public static func grouped(_ value: Int) -> String {
        let digits = String(abs(value))
        var out = ""
        for (i, c) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(c)
        }
        return value < 0 ? "-" + out : out
    }

    /// "1.2 GB · 4,812 files", the header's line for the directory shown.
    public static func summary(_ node: StorageNode) -> String {
        [ByteSize.format(node.bytes), files(node)].compactMap { $0 }.joined(separator: " · ")
    }

    /// One row of the list for VoiceOver: name, what it is, size, share, files.
    public static func spoken(_ child: StorageNode, of parent: StorageNode) -> String {
        var parts = [StorageNames.display(child.name), kindWord(child), ByteSize.format(child.bytes),
                     "\(StorageShare.percent(child.bytes, of: parent.bytes)) of this folder"]
        if child.isDirectory, let files = files(child) { parts.append(files) }
        return parts.joined(separator: ", ")
    }

    /// The map as one VoiceOver element: its largest few, and that the list has the rest.
    public static func mapSummary(_ node: StorageNode, top: Int = 3) -> String {
        guard let children = node.children, !children.isEmpty else { return "Treemap: empty." }
        let largest = children.enumerated().sorted { $0.element.bytes != $1.element.bytes ? $0.element.bytes > $1.element.bytes : $0.offset < $1.offset }
        let shown = largest.prefix(top).map(\.element).map {
            "\(StorageNames.display($0.name)), \(ByteSize.format($0.bytes)), \(StorageShare.percent($0.bytes, of: node.bytes))"
        }
        let more = children.count > top ? "; \(children.count - top) more in the list below" : ""
        return "Treemap. Largest: \(shown.joined(separator: "; "))\(more)."
    }

    /// When the root was scanned, and whether a scan is running.
    public static func scanned(_ tree: StorageTree, in context: TimeContext = .current) -> String {
        guard let at = tree.measuredAt else { return tree.measuring ? "scanning now" : "not scanned yet" }
        let ago = Captions.ago(at, in: context)
        return tree.measuring ? "scanning again · last scanned \(ago)" : "scanned \(ago)"
    }

    /// What a tap on something that does not open says, for a child of the folder at `path`.
    public static func notOpenable(_ node: StorageNode, under path: StoragePath = StoragePath()) -> String {
        switch node.kind {
        case .file: return "A file: nothing to open."
        case .link: return "A symbolic link: not followed."
        case .other: return "The smaller items here, folded together by the server."
        case .directory: return path.refusal(node.name) ?? "A folder."
        default: return "Not a folder: nothing to open."
        }
    }

    /// A report item's detail, when it is worth a line on a phone. A long
    /// machine name — a volume or container id — is not: it truncates into
    /// noise, and the browser's header names what the row is.
    public static func showsDetail(_ detail: String?) -> Bool {
        guard let detail, !detail.isEmpty else { return false }
        if detail.count >= 24, !detail.contains(" "), detail.range(of: "[0-9a-f]{16,}", options: .regularExpression) != nil { return false }
        return true
    }
}

// MARK: - colour

/// The treemap's colours: one hue per child of the directory shown, by size
/// rank — the six series slots, then the neutral grey — and its children in
/// shades of it, so the nesting reads. Each slot comes in the hex the app's
/// `SeriesPalette` draws, so the contrast of a name drawn on it can be checked
/// here.
public enum TreemapColors {
    /// `SeriesPalette.slots`, light then dark, in slot order; and its grey.
    public static let slots: [(light: String, dark: String)] = [
        ("#257de0", "#338ced"), ("#f47230", "#e76624"), ("#00b894", "#00a888"),
        ("#f2a600", "#d28e05"), ("#ee7fac", "#e24d8b"), ("#008a17", "#0aac23"),
    ]
    public static let other = (light: "#a9a5b3", dark: "#69656f")

    /// The ground the map is drawn on: the grouped card, light and dark.
    public static let ground = (light: "#f3f2f6", dark: "#222229")

    /// A child's slot by its rank among the directory's children: the first six
    /// get the six, everything after and the server's fold get the grey (nil).
    public static func slot(rank: Int, kind: StorageNodeKind) -> Int? {
        kind == .other || rank >= slots.count || rank < 0 ? nil : rank
    }

    /// Each child's slot, by its rank in size among its siblings (ties keep
    /// their order); the server's fold is grey wherever it ranks, and takes no slot.
    public static func slots(for children: [StorageNode]) -> [Int?] {
        let ranked = children.indices.filter { children[$0].kind != .other }
            .sorted { children[$0].bytes != children[$1].bytes ? children[$0].bytes > children[$1].bytes : $0 < $1 }
        var out = [Int?](repeating: nil, count: children.count)
        for (rank, index) in ranked.enumerated() { out[index] = slot(rank: rank, kind: children[index].kind) }
        return out
    }

    /// How much of the slot a tile is, over the ground: a directory's band is
    /// the slot at 45%, its children alternate between full and 78%, so two
    /// neighbours never share a shade.
    public static func strength(depth: Int, index: Int?) -> Double {
        if depth <= 1 { return 0.45 }
        return (index ?? 1) % 2 == 0 ? 1.0 : 0.78
    }

    /// The fill of a tile: the slot at `strength` over the ground.
    public static func fill(slot: Int?, dark: Bool, depth: Int, index: Int?) -> String {
        let base = slot.map { dark ? slots[$0].dark : slots[$0].light } ?? (dark ? other.dark : other.light)
        return mix(base, over: dark ? ground.dark : ground.light, strength(depth: depth, index: index))
    }

    /// The ink for a name on `fill`: black or white, whichever has more
    /// contrast — at least 4.58:1 against any colour, past WCAG AA's 4.5.
    public static func ink(on fill: String) -> String {
        contrast("#000000", fill) >= contrast("#ffffff", fill) ? "#000000" : "#ffffff"
    }

    // MARK: arithmetic

    static func rgb(_ hex: String) -> (Double, Double, Double) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt32(digits, radix: 16) ?? 0
        return (Double((value >> 16) & 0xff) / 255, Double((value >> 8) & 0xff) / 255, Double(value & 0xff) / 255)
    }

    static func hex(_ c: (Double, Double, Double)) -> String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(c.0), byte(c.1), byte(c.2))
    }

    /// `top` at `alpha` over `bottom`, in sRGB as a screen composites it.
    public static func mix(_ top: String, over bottom: String, _ alpha: Double) -> String {
        let a = rgb(top), b = rgb(bottom)
        return hex((a.0 * alpha + b.0 * (1 - alpha), a.1 * alpha + b.1 * (1 - alpha), a.2 * alpha + b.2 * (1 - alpha)))
    }

    /// WCAG relative luminance.
    public static func luminance(_ hex: String) -> Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let (r, g, b) = rgb(hex)
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG contrast ratio, 1…21.
    public static func contrast(_ a: String, _ b: String) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}
