#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// Content cut to a few lines' height, faded where it is cut, with a control
/// under it (or, cut from the top, over it) that shows the rest in place.
///
/// Never a scroll view: the transcript scrolls, and a scroller inside it would
/// catch the finger. The cut is a frame and a clip, so opening it is the row
/// growing — which the row reports itself, through the same `onGeometryChange`
/// in `HostedEntry` that a tool card opening goes through, and the list lays
/// out again with the reader's place kept. Whether it is open is this view's
/// state, inside the row's hosted view, which the list keeps for as long as
/// the row is in the transcript: scrolled away and back, it is as it was left.
///
/// The row is the right height on its first layout, before anything has been
/// measured. Closed, the content sits in a `maxHeight` frame at the cap's
/// limit, so the very first pass is the smaller of its own height and the
/// limit. Measuring it only decides whether the fade and the control show, and
/// when they do the content gives up exactly the control's height
/// (`TranscriptCap.cutContentHeight`), so the total stays at the limit and the
/// list's measurement stays true. Nothing here animates except a tap.
///
/// The cap is in lines (`TranscriptCap`), times a line height that scales with
/// Dynamic Type, so it is the same number of lines at every text size. The cut
/// text is still all there for VoiceOver, which reads it whole; the control
/// says that it is cut.
struct Capped<Content: View>: View {
    let cap: TranscriptCap
    /// Cut from the top, keeping the newest end in view.
    var fromEnd = false
    @ViewBuilder var content: () -> Content

    @ScaledMetric private var lineHeight: CGFloat
    /// The control's exact height: the content gives up this much to it.
    @ScaledMetric(relativeTo: .footnote) private var controlHeight: CGFloat = 32
    /// The content's own height, once a layout has reported it.
    @State private var natural: CGFloat?
    @State private var open = false

    /// `lineHeight` is one line of what is inside at the default text size.
    init(
        _ cap: TranscriptCap, lineHeight: CGFloat, relativeTo style: Font.TextStyle = .body,
        fromEnd: Bool = false, @ViewBuilder content: @escaping () -> Content
    ) {
        self.cap = cap
        self.fromEnd = fromEnd
        self.content = content
        _lineHeight = ScaledMetric(wrappedValue: lineHeight, relativeTo: style)
    }

    var body: some View {
        let line = Double(lineHeight)
        let cut = natural.map { cap.cuts(natural: Double($0), lineHeight: line) } ?? false
        let closed = cut && !open
        // Closed and not yet known to be cut, the limit itself; known to be cut,
        // the limit less the control. Open, nothing.
        let clamp: CGFloat? = open ? nil : CGFloat(
            cut ? cap.cutContentHeight(lineHeight: line, controlHeight: Double(controlHeight)) : cap.limit(lineHeight: line)
        )
        VStack(alignment: .leading, spacing: 0) {
            if fromEnd, cut { control }
            content()
                .fixedSize(horizontal: false, vertical: true)
                // Its whole height, whatever the frame below shows of it.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { natural = $0 }
                // Cut from the top, the newest end stays in view.
                .frame(maxHeight: clamp, alignment: fromEnd ? .bottom : .top)
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipped()
                // A fade rather than a hard edge, so a cut cannot be mistaken for
                // the end; a mask, so it fades into whatever is behind.
                .mask {
                    if closed {
                        LinearGradient(
                            stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.78), .init(color: .clear, location: 1)],
                            startPoint: fromEnd ? .bottom : .top, endPoint: fromEnd ? .top : .bottom
                        )
                    } else {
                        Color.black
                    }
                }
            if !fromEnd, cut { control }
        }
    }

    private var control: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { open.toggle() }
        } label: {
            HStack(spacing: 4) {
                Text(cap.control(open: open))
                    .font(AppFont.sansMedium(Reading.summarySize, relativeTo: .footnote))
                // Open from the top, the arrow points at what it shows.
                Image(systemName: open != fromEnd ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .foregroundStyle(Palette.primary)
            // Exactly, not at least: it takes the height the content gave up.
            .frame(height: controlHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(cap.accessibilityHint(open: open))
    }
}
#endif
