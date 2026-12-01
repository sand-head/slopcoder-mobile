#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

/// What slopcoder takes up on the server, for an admin.
///
/// The disk first, when the server can read it, because a disk that runs out
/// takes everything down with it and this page is how anyone finds out in
/// time: how full it is, what is free, and — impossible to miss — when it is
/// nearly full. Then the total and its breakdown, the shared agent workspaces
/// by owner, and every other part with its largest things. Every figure and
/// sentence is the core's (`StorageWords`), and what state the page is in is
/// `StorageModel.phase`.
struct StoragePage: View {
    @Environment(AppModel.self) private var app
    @State private var kept = Kept<StorageModel>()

    var body: some View {
        let app = self.app
        StorageView(screen: kept.model { StorageModel(seam: { app.seam }) })
    }
}

private struct StorageView: View {
    let screen: StorageModel

    var body: some View {
        let phase = screen.phase
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                ConnectionBanner(onRetry: { Task { await screen.load() } })
                switch phase {
                case .loading:
                    Skeleton(rows: 3, height: 56)
                case .measured, .measuringAgain:
                    if let report = screen.report { StorageContent(screen: screen, report: report) }
                default:
                    // The server reads the disk on every request, so how full it
                    // is shows before the first measurement has anything.
                    if let report = screen.report { DiskSection(report: report) }
                    StateCard(phase: phase, busy: screen.refreshing) {
                        Task { phase == .unmeasured ? await screen.refresh() : await screen.load() }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
            .readingWidth()
        }
        .pageBackground()
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if offersRefresh(phase) {
                ToolbarItem(placement: .primaryAction) {
                    KubaiBarButton("Measure again", icon: "rotate-cw") { Task { await screen.refresh() } }
                        .disabled(screen.refreshing || screen.polls)
                }
            }
        }
        // A pull asks for a new measurement, as the button does: the figures
        // on screen are already the latest the server has.
        .refreshable { if offersRefresh(phase) { await screen.refresh() } else { await screen.load() } }
        .task { await screen.load() }
        // Only while the page is on screen: SwiftUI cancels this when it goes,
        // and starts it again when a measurement begins.
        .task(id: screen.polls) { if screen.polls { await screen.watch() } }
    }

    private func offersRefresh(_ phase: StorageModel.Phase) -> Bool {
        switch phase {
        case .measured, .measuringAgain, .unmeasured, .measuringFirst: return true
        default: return false
        }
    }
}

/// A page with nothing to show yet, or nothing it may: a sentence, never an error code.
private struct StateCard: View {
    let phase: StorageModel.Phase
    let busy: Bool
    let action: () -> Void

    var body: some View {
        PanelSection(style: .grouped) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    if phase == .measuringFirst {
                        ProgressView().padding(.top, 2)
                    } else {
                        KubaiIcon(phase.icon, size: 22).foregroundStyle(tint)
                    }
                    Text(phase.sentence ?? "")
                        .font(AppFont.sans(16))
                        .foregroundStyle(isFailure ? Palette.destructive : Palette.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let actionTitle {
                    AppButton(actionTitle, variant: .outline, action: action).disabled(busy)
                }
            }
            .padding(PanelStyle.grouped.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    private var isFailure: Bool {
        if case .failed = phase { return true }
        return false
    }

    private var tint: Color { isFailure ? Palette.destructive : Palette.mutedForeground }

    private var actionTitle: String? {
        switch phase {
        case .unmeasured: return "Measure now"
        case .failed: return "Try again"
        default: return nil
        }
    }
}

private struct StorageContent: View {
    let screen: StorageModel
    let report: StorageReport

    var body: some View {
        // Re-worded each minute, so "measured 5m ago" keeps time.
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            measuredLine(TimeContext(now: timeline.date))
        }
        DiskSection(report: report)
        TotalCard(report: report)
        // The shared workspaces first, wherever the server put them; then the
        // rest in its order, each in the colour the breakdown gave it.
        ForEach(Array(report.categories.enumerated()), id: \.offset) { index, category in
            if category.isSharedWorkspaces {
                SharedWorkspacesCard(category: category, slot: StorageWords.slot(report, at: index))
            }
        }
        ForEach(Array(report.categories.enumerated()), id: \.offset) { index, category in
            if !category.isSharedWorkspaces {
                CategoryCard(category: category, slot: StorageWords.slot(report, at: index))
            }
        }
    }

    private func measuredLine(_ context: TimeContext) -> some View {
        HStack(spacing: 8) {
            if report.measuring { ProgressView().controlSize(.small) }
            Mono(StorageWords.measured(report, in: context), size: 12)
            Spacer(minLength: 8)
            if let trouble = screen.trouble {
                Mono("could not ask again", size: 12, color: Palette.destructive)
                    .accessibilityLabel("Could not ask again: \(trouble)")
            }
        }
        .padding(.horizontal, PanelStyle.grouped.inset)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - the disk

extension StorageWords.Fullness {
    /// The plan-limit meter's tones, so "nearly full" reads as a plan about to run out does.
    var color: Color {
        switch self {
        case .comfortable: return LimitTone.comfortable
        case .filling: return LimitTone.tight
        case .nearlyFull: return LimitTone.serious
        case .full: return LimitTone.exhausted
        }
    }
}

/// The disk's card, or — when the server could not read the disk — its reason
/// in the same place, so the lead section never just goes missing.
private struct DiskSection: View {
    let report: StorageReport

    var body: some View {
        if let disk = report.disk {
            // Before anything is measured slopcoder's share is not known, and
            // the meter says so rather than drawing it as nothing.
            DiskCard(disk: disk, slopcoderBytes: report.measuredAt == nil && report.categories.isEmpty ? nil : report.totalBytes)
        } else if let missing = StorageWords.diskMissing(report) {
            PanelSection(label: "Disk", style: .grouped) {
                HStack(alignment: .top, spacing: 12) {
                    KubaiIcon("circle-help", size: 22).foregroundStyle(Palette.mutedForeground)
                    Text(missing)
                        .font(AppFont.sans(15))
                        .foregroundStyle(Palette.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .padding(PanelStyle.grouped.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

private struct DiskCard: View {
    let disk: StorageDisk
    /// Nil until something has been measured.
    let slopcoderBytes: Int?

    var body: some View {
        let fullness = StorageWords.fullness(disk)
        let tone = fullness.color
        let meter = StorageWords.meter(disk, slopcoderBytes: slopcoderBytes ?? 0)
        PanelSection(label: "Disk", style: .grouped) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    KubaiIcon(StorageWords.icon(fullness), size: 20).foregroundStyle(tone)
                    Text(StorageWords.diskHeadline(disk))
                        .font(AppFont.sansMedium(26, relativeTo: .title2))
                        .foregroundStyle(fullness == .comfortable ? Palette.foreground : tone)
                    Spacer(minLength: 8)
                    if !disk.label.isEmpty { Mono(disk.label, size: 11.5).lineLimit(1).truncationMode(.middle) }
                }
                BodyText(StorageWords.diskSummary(disk), size: 16)
                // slopcoder's part, everything else that is used, then what is free.
                GeometryReader { proxy in
                    HStack(spacing: 2) {
                        segment(tone, meter.slopcoder, proxy.size.width)
                        segment(tone.opacity(0.4), meter.otherUsed, proxy.size.width)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 10)
                    .background(tone.opacity(0.14), in: Capsule())
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                HStack(spacing: 14) {
                    if slopcoderBytes != nil { key(tone, "slopcoder") }
                    key(tone.opacity(0.4), slopcoderBytes == nil ? "used" : "other files")
                    key(tone.opacity(0.14), "free")
                }
                Text(StorageWords.diskUse(disk, slopcoderBytes: slopcoderBytes))
                    .font(AppFont.sans(13, relativeTo: .footnote))
                    .foregroundStyle(Palette.mutedForeground)
                if let warning = StorageWords.diskWarning(disk) {
                    Text(warning)
                        .font(AppFont.sans(15))
                        .foregroundStyle(tone)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tone.opacity(0.12), in: RoundedRectangle(cornerRadius: Radius.lg, style: .continuous))
                }
            }
            .padding(PanelStyle.grouped.inset)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(StorageWords.diskAccessibility(disk, slopcoderBytes: slopcoderBytes))
        }
    }

    @ViewBuilder private func segment(_ color: Color, _ share: Double, _ width: CGFloat) -> some View {
        if share > 0 { Rectangle().fill(color).frame(width: max(3, width * share)) }
    }

    private func key(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Mono(label, size: 11)
        }
    }
}

// MARK: - the total

private struct TotalCard: View {
    let report: StorageReport

    var body: some View {
        let slices = StorageWords.slices(report)
        let ranked = StorageWords.ranked(report)
        PanelSection(label: "Slopcoder’s data", style: .grouped) {
            VStack(alignment: .leading, spacing: 12) {
                Text(StorageWords.total(report))
                    .font(AppFont.sansMedium(26, relativeTo: .title2))
                    .foregroundStyle(Palette.foreground)
                    .accessibilityLabel("Slopcoder uses \(StorageWords.total(report))")
                if !slices.isEmpty {
                    // In the server's order, so a category keeps its place and colour.
                    GeometryReader { proxy in
                        HStack(spacing: 2) {
                            ForEach(slices) { slice in
                                Rectangle()
                                    .fill(SeriesPalette.color(slice.slot))
                                    .frame(width: max(2, (proxy.size.width - CGFloat(slices.count - 1) * 2) * slice.share))
                            }
                            Spacer(minLength: 0)
                        }
                        .clipShape(Capsule())
                    }
                    .frame(height: 10)
                    .accessibilityHidden(true)
                }
            }
            .padding(PanelStyle.grouped.inset)
            ForEach(ranked) { slice in
                PanelDivider()
                HStack(spacing: PanelStyle.grouped.gap) {
                    Circle().fill(SeriesPalette.color(slice.slot)).frame(width: 10, height: 10)
                        .frame(width: PanelStyle.grouped.iconColumn)
                    Text(slice.label).font(AppFont.sans(16)).foregroundStyle(Palette.foreground).lineLimit(2)
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Mono(slice.size, size: 13, color: Palette.foreground)
                        Mono(slice.percent, size: 11.5)
                    }
                }
                .padding(.horizontal, PanelStyle.grouped.inset)
                .frame(minHeight: 52)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(StorageWords.accessibility(slice, problem: report.categories.first { $0.key == slice.key }?.problem))
            }
        }
    }
}

// MARK: - the parts

/// The shared agent workspaces: each owner's home, largest first.
private struct SharedWorkspacesCard: View {
    let category: StorageCategory
    let slot: Int?

    var body: some View {
        PanelSection(label: category.label.isEmpty ? "Shared workspaces" : category.label, footer: category.description, style: .grouped) {
            HStack(spacing: PanelStyle.grouped.gap) {
                PanelIconView(icon: "users", tint: SeriesPalette.color(slot))
                BodyText(StorageWords.sharedSummary(category), size: 16)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, PanelStyle.grouped.inset)
            .frame(minHeight: 52)
            .accessibilityElement(children: .combine)
            if let problem = category.problem {
                PanelDivider()
                ProblemLine(problem: problem)
            }
            ItemRows(items: category.items, total: category.bytes, slot: slot)
        }
    }
}

/// Any other part, drawn from what the server says about it.
private struct CategoryCard: View {
    let category: StorageCategory
    let slot: Int?
    @State private var open = false

    var body: some View {
        PanelSection(style: .grouped) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { open.toggle() }
            } label: {
                HStack(spacing: PanelStyle.grouped.gap) {
                    Circle().fill(SeriesPalette.color(slot)).frame(width: 10, height: 10).frame(width: PanelStyle.grouped.iconColumn)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(category.label.isEmpty ? "Unnamed" : category.label).font(AppFont.sans(17)).foregroundStyle(Palette.foreground)
                        if let description = category.description {
                            Text(description).font(AppFont.sans(13, relativeTo: .footnote)).foregroundStyle(Palette.mutedForeground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    Mono(ByteSize.format(category.bytes, approximate: category.approximate), size: 13, color: Palette.foreground)
                    if !category.items.isEmpty {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Palette.mutedForeground.opacity(0.7))
                            .rotationEffect(.degrees(open ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, PanelStyle.grouped.inset)
                .padding(.vertical, 10)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(PanelButtonStyle())
            .disabled(category.items.isEmpty)
            .accessibilityElement(children: .combine)
            .accessibilityValue(category.items.isEmpty ? "" : open ? "showing its largest" : "collapsed")
            if let problem = category.problem {
                PanelDivider()
                ProblemLine(problem: problem)
            }
            if open {
                ItemRows(items: category.items, total: category.bytes, slot: slot)
            }
        }
    }
}

/// The largest things inside a part, biggest first, each with a bar against the part.
/// One the server can browse — an owner's shared home, a session's workspace —
/// opens it (`StorageBrowserScreen`); the rest are read-only rows.
private struct ItemRows: View {
    let items: [StorageItem]
    let total: Int
    let slot: Int?
    @Environment(AppModel.self) private var app

    var body: some View {
        let largest = max(1, items.map(\.bytes).max() ?? 1)
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            PanelDivider()
            if let root = item.rootId {
                Button { app.router.browse(rootId: root, path: StoragePath()) } label: {
                    row(item, largest: largest, opens: true)
                }
                .buttonStyle(PanelButtonStyle())
                .accessibilityHint("Browses its folders")
            } else {
                row(item, largest: largest, opens: false)
            }
        }
    }

    private func row(_ item: StorageItem, largest: Int, opens: Bool) -> some View {
        // A volume or container id is noise on a phone; the browser's header names the row.
        let detail = StorageTreeWords.showsDetail(item.detail) ? item.detail : nil
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.label.isEmpty ? "Unnamed" : item.label).font(AppFont.sans(15)).foregroundStyle(Palette.foreground).lineLimit(2)
                if let detail { Mono(detail, size: 11.5).lineLimit(1).truncationMode(.middle) }
                GeometryReader { proxy in
                    Capsule().fill(SeriesPalette.color(slot))
                        .frame(width: item.bytes > 0 ? max(3, proxy.size.width * CGFloat(item.bytes) / CGFloat(largest)) : 0)
                }
                .frame(height: 4)
                .accessibilityHidden(true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Mono(ByteSize.format(item.bytes), size: 12.5, color: Palette.foreground)
                Mono(StorageShare.percent(item.bytes, of: total), size: 11)
            }
            if opens {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.mutedForeground.opacity(0.7))
                    .accessibilityHidden(true)
            }
        }
        .padding(.leading, PanelStyle.grouped.textLeading)
        .padding(.trailing, PanelStyle.grouped.inset)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.label)\(detail.map { ", \($0)" } ?? ""), \(ByteSize.format(item.bytes)), \(StorageShare.percent(item.bytes, of: total))")
    }
}

private struct ProblemLine: View {
    let problem: String

    var body: some View {
        HStack(alignment: .top, spacing: PanelStyle.grouped.gap) {
            KubaiIcon("triangle-alert", size: 18)
                .foregroundStyle(Palette.warning)
                .frame(width: PanelStyle.grouped.iconColumn)
            Text(StorageWords.problemLine(problem))
                .font(AppFont.sans(14))
                .foregroundStyle(Palette.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, PanelStyle.grouped.inset)
        .padding(.vertical, 10)
    }
}
#endif
