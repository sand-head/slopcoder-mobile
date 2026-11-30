#if canImport(UIKit)
import SlopcoderCore
import SwiftUI
import UIKit

/// An icon from the set the web and the phone share (Kubai Icons; see
/// `KubaiIcons` in the core), by its web name, in the current foreground style.
///
/// Vector art, drawn on the device at exactly the size and scale it is shown:
/// crisp at any size, with no 1x/2x/3x files. It is drawn into a template
/// image — so `foregroundStyle` tints it as it tints text, a destructive row's
/// red included — in two tones as the web draws them: the ink at full
/// strength, and the light body at the web's 40% (light) or 55% (dark) of it.
/// A name the set lacks draws nothing; a test over every name the app uses
/// fails first.
///
/// Decorative: it is hidden from VoiceOver, because whatever it sits beside
/// already says what it means.
struct KubaiIcon: View {
    let name: String
    var size: CGFloat = 18

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    init(_ name: String, size: CGFloat = 18) {
        self.name = name
        self.size = size
    }

    var body: some View {
        KubaiIcon.image(name, size: size, scale: displayScale, dark: scheme == .dark)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// The icon as an `Image`, for where only an image will do: a bar button's
    /// label, a menu's.
    static func image(_ name: String, size: CGFloat, scale: CGFloat, dark: Bool) -> Image {
        guard let image = KubaiRenderer.image(name, size: size, scale: scale, dark: dark) else {
            return Image(uiImage: UIImage())
        }
        return Image(uiImage: image).renderingMode(.template)
    }
}

/// An action in a bar with an icon from the set: `BarButton`'s shape — a title
/// and an image, so the system can stand it on its side — with Kubai art.
struct KubaiBarButton: View {
    let title: String
    let icon: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    init(_ title: String, icon: String, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label { Text(title) } icon: { KubaiIcon.image(icon, size: 20, scale: displayScale, dark: scheme == .dark) }
        }
    }
}

/// Draws an icon's instructions into a template image. The body tone is drawn
/// into a layer of its own and laid down at its opacity once, so where two
/// body shapes meet the tone does not double; the ink goes over it.
@MainActor
enum KubaiRenderer {
    private static var cache: [String: UIImage] = [:]
    private static var paths: [String: CGPath] = [:]

    static func image(_ name: String, size: CGFloat, scale: CGFloat, dark: Bool) -> UIImage? {
        let key = "\(name)|\(size)|\(scale)|\(dark)"
        if let hit = cache[key] { return hit }
        guard let ops = KubaiIcons.drawing(name), size > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(1, scale)
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
            let cg = context.cgContext
            let unit = size / CGFloat(KubaiIcons.gridSize)
            cg.scaleBy(x: unit, y: unit)
            cg.setFillColor(UIColor.black.cgColor)
            cg.setStrokeColor(UIColor.black.cgColor)
            cg.saveGState()
            cg.setAlpha(CGFloat(KubaiIcons.bodyOpacity(dark: dark)))
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            draw(ops, tone: .body, in: cg)
            cg.endTransparencyLayer()
            cg.restoreGState()
            draw(ops, tone: .ink, in: cg)
        }.withRenderingMode(.alwaysTemplate)
        cache[key] = image
        return image
    }

    private static func draw(_ ops: [IconOp], tone: IconPaint, in cg: CGContext) {
        for op in ops {
            switch op {
            case .fill(let paint, let data):
                guard paint == tone, let path = path(data) else { continue }
                cg.addPath(path)
                cg.fillPath()
            case .stroke(let paint, let data, let width, let cap, let join):
                guard paint == tone, let path = path(data) else { continue }
                stroke(path, width: width, cap: cap, join: join, in: cg)
            case .group(let group):
                guard contains(group.ops, tone) else { continue }
                cg.saveGState()
                if let m = group.transform, m.count == 6 {
                    cg.concatenate(CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5]))
                }
                let clip = group.clip.compactMap(path)
                if !clip.isEmpty {
                    for piece in clip { cg.addPath(piece) }
                    cg.clip()
                }
                if group.cuts.isEmpty {
                    draw(group.ops, tone: tone, in: cg)
                } else {
                    // The mask's black shapes, knocked out of what the group drew.
                    cg.beginTransparencyLayer(auxiliaryInfo: nil)
                    draw(group.ops, tone: tone, in: cg)
                    cg.setBlendMode(.destinationOut)
                    for cut in group.cuts {
                        guard let path = path(cut.path) else { continue }
                        if cut.fills {
                            cg.addPath(path)
                            cg.fillPath()
                        }
                        if cut.stroke > 0 { stroke(path, width: cut.stroke, cap: cut.cap, join: cut.join, in: cg) }
                    }
                    cg.endTransparencyLayer()
                }
                cg.restoreGState()
            }
        }
    }

    private static func contains(_ ops: [IconOp], _ tone: IconPaint) -> Bool {
        ops.contains { op in
            switch op {
            case .fill(let paint, _), .stroke(let paint, _, _, _, _): return paint == tone
            case .group(let group): return contains(group.ops, tone)
            }
        }
    }

    private static func stroke(_ path: CGPath, width: Double, cap: IconLineCap, join: IconLineJoin, in cg: CGContext) {
        cg.setLineWidth(width)
        cg.setLineCap(cap == .round ? .round : cap == .square ? .square : .butt)
        cg.setLineJoin(join == .round ? .round : join == .bevel ? .bevel : .miter)
        cg.addPath(path)
        cg.strokePath()
    }

    private static func path(_ data: String) -> CGPath? {
        if let hit = paths[data] { return hit }
        guard let segments = try? SVGPath.parse(data) else { return nil }
        let path = CGMutablePath()
        for segment in segments {
            switch segment {
            case .move(let x, let y): path.move(to: CGPoint(x: x, y: y))
            case .line(let x, let y): path.addLine(to: CGPoint(x: x, y: y))
            case .quad(let cx, let cy, let x, let y): path.addQuadCurve(to: CGPoint(x: x, y: y), control: CGPoint(x: cx, y: cy))
            case .cubic(let c1x, let c1y, let c2x, let c2y, let x, let y):
                path.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: c1x, y: c1y), control2: CGPoint(x: c2x, y: c2y))
            case .close: path.closeSubpath()
            }
        }
        paths[data] = path
        return path
    }
}
#endif
