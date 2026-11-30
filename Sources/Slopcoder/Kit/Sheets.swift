#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// A sheet with a title and a Done: the platform's own, at a height that fits.
struct AppSheet<Content: View>: View {
    let title: String
    var detents: Set<PresentationDetent> = [.medium, .large]
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14, content: content)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Palette.background)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { ConfirmBarButton("Done") { dismiss() } }
            }
        }
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
    }
}

/// One line of a picker.
struct SheetOption: Identifiable, Hashable {
    var key: String
    var label: String
    var description: String?
    var kind: GitServiceKind?
    var showsMark = false

    var id: String { key }
}

/// Pick one of a few, with a line of explanation under each.
struct SheetGroup: View {
    var label: String?
    let options: [SheetOption]
    let selected: String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let label { Meta(label) }
            VStack(spacing: 0) {
                ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                    Button {
                        Haptics.select()
                        onSelect(option.key)
                    } label: {
                        OptionRow(option: option, checked: option.key == selected)
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .top) { if index > 0 { Palette.border.frame(height: 1) } }
                }
            }
            .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg))
            .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Palette.border, lineWidth: 1))
        }
    }
}

/// Pick any number.
struct SheetMultiGroup: View {
    var label: String?
    let options: [SheetOption]
    let selected: [String]
    var empty = ""
    let onToggle: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let label { Meta(label) }
            if options.isEmpty {
                if !empty.isEmpty { Hint(empty) }
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                        Button {
                            Haptics.select()
                            onToggle(option.key)
                        } label: {
                            OptionRow(option: option, checked: selected.contains(option.key))
                        }
                        .buttonStyle(.plain)
                        .overlay(alignment: .top) { if index > 0 { Palette.border.frame(height: 1) } }
                    }
                }
                .background(Palette.card, in: RoundedRectangle(cornerRadius: Radius.lg))
                .overlay(RoundedRectangle(cornerRadius: Radius.lg).strokeBorder(Palette.border, lineWidth: 1))
            }
        }
    }
}

private struct OptionRow: View {
    let option: SheetOption
    let checked: Bool

    var body: some View {
        HStack(spacing: 10) {
            if option.showsMark {
                GitMark(kind: option.kind, size: 16, color: option.kind == nil ? Palette.mutedForeground : Palette.foreground)
            }
            VStack(alignment: .leading, spacing: 2) {
                BodyText(option.label).lineLimit(1)
                if let description = option.description, !description.isEmpty {
                    Text(description).font(AppFont.sans(12)).foregroundStyle(Palette.mutedForeground).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            if checked {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Palette.primary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

/// A short row of mutually exclusive choices, where each is a word.
struct SheetSegments: View {
    let label: String
    let options: [SheetOption]
    let selected: String
    let onSelect: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Meta(label)
            Picker(label, selection: Binding(get: { selected }, set: { onSelect($0) })) {
                ForEach(options) { option in Text(option.label).tag(option.key) }
            }
            .pickerStyle(.segmented)
        }
    }
}

// MARK: - panels

/// The two sizes a panel comes in. One set of rows, so the session panel and
/// the Settings hub are the same language at two sizes rather than two kits.
///
/// `.panel` is the session panel's: dense, inside a sheet, with a small mono
/// heading and a bordered card. `.grouped` is Settings': rows about 56 points
/// tall, a 17-point title, a sentence-case heading and a filled card without
/// a border, as iOS's own grouped lists are.
struct PanelStyle: Equatable, Sendable {
    var rowHeight: CGFloat
    var iconSize: CGFloat
    var iconColumn: CGFloat
    var titleSize: CGFloat
    var valueSize: CGFloat
    var inset: CGFloat
    var gap: CGFloat
    var grouped: Bool

    // Kubai's solid icons fill their 16-grid box, where a line symbol at a
    // font size left air round itself, so the box is the size: 18 points
    // beside a 15-point title, 22 beside a 17-point one, each in its column.
    static let panel = PanelStyle(rowHeight: 48, iconSize: 18, iconColumn: 24, titleSize: 15, valueSize: 14, inset: 14, gap: 12, grouped: false)
    static let grouped = PanelStyle(rowHeight: 56, iconSize: 22, iconColumn: 28, titleSize: 17, valueSize: 16, inset: 16, gap: 14, grouped: true)

    /// Where a row's words start: a divider starts there too.
    var textLeading: CGFloat { inset + iconColumn + gap }
    var cornerRadius: CGFloat { grouped ? Radius.grouped : Radius.xl }
}

private struct PanelStyleKey: EnvironmentKey {
    static let defaultValue = PanelStyle.panel
}

extension EnvironmentValues {
    /// Set by the `PanelSection` a row is in, so a row and its dividers agree.
    var panelStyle: PanelStyle {
        get { self[PanelStyleKey.self] }
        set { self[PanelStyleKey.self] = newValue }
    }
}

/// A group of rows on one card, with an optional heading over it and, when
/// grouped, an optional note under it about the rows above.
struct PanelSection<Content: View>: View {
    var label: String?
    var footer: String?
    var style = PanelStyle.panel
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: style.grouped ? 8 : 7) {
            if let label {
                if style.grouped {
                    Text(label)
                        .font(AppFont.sans(16, relativeTo: .body))
                        .foregroundStyle(Palette.mutedForeground)
                        .padding(.horizontal, style.inset)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Meta(label).padding(.leading, 4)
                }
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .environment(\.panelStyle, style)
                .background(style.grouped ? Palette.groupedCard : Palette.card, in: shape)
                // A row's pressed or open-beside fill stops at the rounded corners.
                .clipShape(shape)
                .overlay { if !style.grouped { shape.strokeBorder(Palette.border, lineWidth: 1) } }
            if let footer {
                Text(footer)
                    .font(AppFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(Palette.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, style.inset)
            }
        }
    }
}

/// What sits at a row's trailing edge.
enum PanelAccessory {
    case none
    /// It pushes a page.
    case chevron
    /// It opens an inline choice.
    case menu
}

/// One line of a panel: an icon from the set (by its Kubai name), what it is,
/// what it is set to, and — when it leads somewhere — a chevron. The chevrons
/// are the platform's navigation affordance, not icons, and stay SF Symbols.
struct PanelRow: View {
    var icon: String
    let title: String
    var value: String?
    var accessory = PanelAccessory.chevron
    var tint: Color = Palette.mutedForeground
    var titleColor: Color = Palette.foreground
    var monoValue = false
    @Environment(\.panelStyle) private var style

    init(
        icon: String, title: String, value: String? = nil, accessory: PanelAccessory = .chevron,
        tint: Color = Palette.mutedForeground, titleColor: Color = Palette.foreground, monoValue: Bool = false
    ) {
        self.icon = icon
        self.title = title
        self.value = value
        self.accessory = accessory
        self.tint = tint
        self.titleColor = titleColor
        self.monoValue = monoValue
    }

    var body: some View {
        HStack(spacing: style.gap) {
            PanelIconView(icon: icon, tint: tint)
            Text(title)
                .font(AppFont.sans(style.titleSize))
                .foregroundStyle(titleColor)
                .lineLimit(style.grouped ? 2 : 1)
            Spacer(minLength: 8)
            if let value {
                Text(value)
                    .font(monoValue ? AppFont.mono(style.valueSize - 2) : AppFont.sans(style.valueSize))
                    .foregroundStyle(Palette.mutedForeground)
                    .lineLimit(1)
            }
            switch accessory {
            case .none:
                EmptyView()
            case .chevron:
                Image(systemName: "chevron.right")
                    .font(.system(size: style.grouped ? 14 : 12, weight: .semibold))
                    .foregroundStyle(Palette.mutedForeground.opacity(0.7))
                    .accessibilityHidden(true)
            case .menu:
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: style.grouped ? 13 : 11, weight: .semibold))
                    .foregroundStyle(Palette.mutedForeground.opacity(0.7))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, style.inset)
        .padding(.vertical, style.grouped ? 8 : 0)
        .frame(minHeight: style.rowHeight)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// A row's leading icon, in its fixed-width column so every title lines up.
struct PanelIconView: View {
    let icon: String
    var tint: Color = Palette.mutedForeground
    @Environment(\.panelStyle) private var style

    var body: some View {
        KubaiIcon(icon, size: style.iconSize)
            .foregroundStyle(tint)
        .frame(width: style.iconColumn)
        .accessibilityHidden(true)
    }
}

/// A row with a switch at its end. The whole row is the switch's label, so
/// VoiceOver reads one element: the title and whether it is on.
struct PanelToggleRow: View {
    let icon: String
    let title: String
    @Binding var isOn: Bool
    @Environment(\.panelStyle) private var style

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: style.gap) {
                PanelIconView(icon: icon)
                Text(title).font(AppFont.sans(style.titleSize)).foregroundStyle(Palette.foreground)
            }
        }
        .tint(Palette.primary)
        .padding(.horizontal, style.inset)
        .padding(.vertical, style.grouped ? 8 : 0)
        .frame(minHeight: style.rowHeight)
    }
}

/// A fact too long for the trailing edge — a server's URL — read in full under
/// its title, and selectable.
struct PanelDetailRow: View {
    let icon: String
    let title: String
    let value: String
    var mono = false
    @Environment(\.panelStyle) private var style

    var body: some View {
        HStack(alignment: .top, spacing: style.gap) {
            // Level with the title's line, not the middle of the two.
            PanelIconView(icon: icon).frame(minHeight: style.titleSize * 1.3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(AppFont.sans(style.titleSize)).foregroundStyle(Palette.foreground)
                Text(value)
                    .font(mono ? AppFont.mono(style.valueSize - 3) : AppFont.sans(style.valueSize - 1))
                    .foregroundStyle(Palette.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, style.inset)
        .padding(.vertical, 11)
        .frame(minHeight: style.rowHeight)
        .accessibilityElement(children: .combine)
    }
}

/// The hairline between two rows of a panel, starting where the words do.
struct PanelDivider: View {
    @Environment(\.panelStyle) private var style

    var body: some View {
        Palette.border.frame(height: 1).padding(.leading, style.textLeading)
    }
}

/// A row of a panel that does something: the row dims while pressed.
struct PanelButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Palette.foreground.opacity(configuration.isPressed ? 0.08 : 0))
    }
}

/// A page pushed inside a sheet to pick one of a few: pick, and it goes back.
struct ChoicePage<Content: View>: View {
    let title: String
    @ViewBuilder var content: (_ done: @escaping () -> Void) -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) { content { dismiss() } }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.background)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Whether the server is there, said once at the top of a page.
///
/// "You are offline" and "this page is a few seconds stale" deserve different
/// words. The second is held back for a moment: every reconnect after a screen
/// sleep would otherwise flash it.
struct ConnectionBanner: View {
    var onRetry: (() -> Void)?
    @Environment(ConnectionStatus.self) private var connection
    @State private var lingering = false
    @State private var asked = false

    private static let liveGraceNs: UInt64 = 2_500_000_000

    var body: some View {
        let down = !connection.reachable
        Group {
            if down || (!connection.live && lingering) {
                let tint = down ? Palette.destructive : Palette.mutedForeground
                Button {
                    if down { onRetry?() } else { asked.toggle() }
                } label: {
                    VStack(spacing: 4) {
                        HStack(spacing: 8) {
                            Mono(down ? "Cannot reach slopcoder" : "Reconnecting to live updates…", size: 11.5, color: tint)
                            if down, onRetry != nil {
                                Text("retry").font(AppFont.mono(11.5)).underline().foregroundStyle(tint)
                            }
                        }
                        // The phone has no console; this is the only account of a
                        // connection that never arrives.
                        if asked, !down {
                            Mono(connection.reason ?? "no error reported — the handshake has not finished", size: 10.5, color: tint)
                                .multilineTextAlignment(.center)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 16)
                    .background(tint.opacity(down ? 0.14 : 0.10), in: RoundedRectangle(cornerRadius: Radius.md))
                }
                .buttonStyle(.plain)
            }
        }
        .task(id: connection.live) {
            if connection.live {
                lingering = false
                asked = false
                return
            }
            try? await Task.sleep(nanoseconds: ConnectionBanner.liveGraceNs)
            if !Task.isCancelled { lingering = true }
        }
    }
}
#endif
