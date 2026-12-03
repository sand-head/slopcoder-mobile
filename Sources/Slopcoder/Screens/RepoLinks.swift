#if canImport(UIKit)
import SlopcoderCore
import SwiftUI

// Repo links on screen: the session's offer to link a mirror (over the
// transcript), the linked-CI page (from the session panel's workspace rows),
// and the Connections page's list of links. Logic in `RepoLinksModel.swift`,
// words in `RepoLinkWords`.

extension LinkedCiTone {
    /// Green for a pass only; amber for anything not known to have passed.
    var color: Color {
        switch self {
        case .pass: return Status.ok
        case .fail: return Palette.destructive
        case .pending: return Palette.warning
        case .none: return Palette.mutedForeground
        }
    }

    var icon: String { RepoLinkWords.icon(self) }
}

// MARK: - the session's offer

/// Unlinked mirrors of the session's repositories: "Link for CI", "Not now",
/// "Never". One without a connection to its host says which to add and offers
/// only "Not now": the server refuses both a link and a dismissal for it.
struct RepoLinkBanner: View {
    @Bindable var offers: RepoLinkOffers
    @Environment(ConnectionStatus.self) private var connection

    var body: some View {
        let visible = offers.visible
        // Offline, a link could not be made: nothing is offered.
        if connection.reachable, !visible.isEmpty || !offers.shownNotes.isEmpty || offers.notice != nil {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(visible) { offer in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(offer.text)
                            .font(AppFont.sans(13.5))
                            .foregroundStyle(Palette.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 8) {
                            if offer.canLink {
                                AppButton("Link for CI", variant: .outline, busy: offers.busy) {
                                    Task { await offers.link(offer) }
                                }
                            }
                            AppButton("Not now", variant: .ghost, disabled: offers.busy) { offers.notNow(offer) }
                            if offer.canDismiss {
                                AppButton("Never", variant: .ghost, disabled: offers.busy) { Task { await offers.never(offer) } }
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
                ForEach(offers.shownNotes, id: \.self) { note in
                    Mono(note, size: 11)
                }
                if let error = offers.error { ErrorText(error) }
                if let notice = offers.notice { Note(text: notice, ok: true) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.card.opacity(0.96), in: RoundedRectangle(cornerRadius: Radius.md))
            .overlay(RoundedRectangle(cornerRadius: Radius.md).strokeBorder(Palette.border))
            .task(id: offers.notice) {
                guard offers.notice != nil else { return }
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if !Task.isCancelled { offers.notice = nil }
            }
        }
    }
}

// MARK: - linked CI

/// One commit's CI across a session repository and its linked mirrors: the
/// verdict over the counted hosts, then every host — counted or not — with
/// what it said. The commit is the code host's default-branch head, which is
/// what the server reads without a SHA. Not mirrored yet and unavailable are
/// drawn amber, never green.
struct LinkedCiPage: View {
    let sessionId: String
    /// The session directory; nil for a session's only repository or a client session's root.
    let repo: String?
    @Environment(AppModel.self) private var app
    @State private var kept = Kept<LinkedCiModel>()

    var body: some View {
        let app = self.app
        LinkedCiView(ci: kept.model { LinkedCiModel(sessionId: sessionId, repo: repo, seam: { app.seam }) })
    }
}

private struct LinkedCiView: View {
    @Bindable var ci: LinkedCiModel
    @Environment(AppModel.self) private var app

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let status = ci.status {
                    verdict(status)
                    ForEach(Array(status.hosts.enumerated()), id: \.offset) { _, host in
                        hostCard(host)
                    }
                    // Free text from the server ("not written: …" included), shown as given.
                    if let writeBack = status.writeBack, !writeBack.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Meta("write-back")
                            BodyText(writeBack, size: 13, color: Palette.mutedForeground)
                        }
                    }
                    // An older server still keeps repo links on its Connections page.
                    Hint("Change what counts, or unlink, under Settings › \(app.connectorSupport == .legacy ? "Connections" : "Connectors").")
                } else if ci.loading {
                    ProgressView().frame(maxWidth: .infinity)
                }
                if let error = ci.error { ErrorText(error) }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Palette.background)
        .navigationTitle(ci.repo.map { "CI · \($0)" } ?? "CI")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await ci.load() }
        .task { await ci.load() }
    }

    private func verdict(_ status: LinkedCiStatus) -> some View {
        let tone = RepoLinkWords.verdictTone(status)
        let shown = RepoLinkWords.shownVerdict(status)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                KubaiIcon(tone.icon, size: 20).foregroundStyle(tone.color)
                Text(RepoLinkWords.answerTitle(shown)).font(AppFont.sansMedium(20)).foregroundStyle(tone.color)
            }
            .accessibilityElement(children: .combine)
            Mono("\(status.repo) · \(RepoLinkWords.shortSha(status.sha)) · default branch head").textSelection(.enabled)
            Hint(RepoLinkWords.countedLine(status))
        }
    }

    private func hostCard(_ host: LinkedCiHost) -> some View {
        let tone = RepoLinkWords.hostTone(host)
        return PanelSection(label: host.host) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    KubaiIcon(tone.icon, size: 16).foregroundStyle(tone.color)
                    BodyText(RepoLinkWords.hostTitle(host), size: 15, color: tone.color, medium: true)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                Mono("\(host.repo) · \(RepoLinkWords.hostMeta(host))")
                if let detail = host.detail, !detail.isEmpty { BodyText(detail, size: 13, color: Palette.mutedForeground) }
                if let mirror = host.mirror {
                    Mono(RepoLinkWords.mirrorLine(mirror))
                    if let lastError = mirror.lastError, !lastError.isEmpty { ErrorText(lastError) }
                }
                ForEach(Array(host.runs.enumerated()), id: \.offset) { _, run in
                    line(RepoLinkWords.runLine(run), tone: RepoLinkWords.runTone(run), url: run.webUrl)
                }
                ForEach(Array((host.statuses + host.checks).enumerated()), id: \.offset) { _, check in
                    line(RepoLinkWords.checkLine(check), tone: nil, url: check.webUrl)
                }
                ForEach(Array(host.deployments.enumerated()), id: \.offset) { _, deployment in
                    line(RepoLinkWords.deploymentLine(deployment), tone: nil, url: deployment.environmentUrl ?? deployment.logUrl)
                }
                if host.runs.isEmpty, host.statuses.isEmpty, host.checks.isEmpty, host.state == .read {
                    Mono("No runs or checks for this commit.")
                }
            }
            .padding(14)
        }
    }

    @ViewBuilder
    private func line(_ text: String, tone: LinkedCiTone?, url: String?) -> some View {
        let label = HStack(alignment: .top, spacing: 6) {
            if let tone { KubaiIcon(tone.icon, size: 12).foregroundStyle(tone.color).padding(.top, 1) }
            Text(text).font(AppFont.mono(12)).foregroundStyle(Palette.foreground).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        // The server nulls anything but an absolute http(s) URL; this holds it too.
        if let destination = RepoLinkWords.openable(url) {
            Link(destination: destination) { label }
        } else {
            label
        }
    }
}

// MARK: - Connections

/// The confirmed links (a git connector's page, or Connections on an older server): what each counts toward a
/// commit's CI verdict, whether the verdict is written back to the code host,
/// and unlink — which asks first. Links are made from a session's offer.
struct RepoLinksSection: View {
    @Bindable var list: RepoLinksList
    @State private var confirmation: Confirmation?

    var body: some View {
        SettingsSection(label: "repo links", count: list.links?.count) {
            if list.links?.isEmpty == true {
                Hint(RepoLinkWords.emptyLinks).padding(.vertical, 8)
            }
            ForEach(list.links ?? []) { link in
                row(link)
            }
            if let error = list.error { Note(text: error, ok: false).padding(.top, 8) }
            if let notice = list.notice { Note(text: notice, ok: true).padding(.top, 8) }
        }
        .confirms($confirmation)
        .task { await list.load() }
    }

    private func row(_ link: RepoLinkSummary) -> some View {
        ListRow(
            title: RepoLinkWords.linkName(link),
            subtitle: RepoLinkWords.linkMeta(link),
            tag: link.problem == nil ? nil : "can't use",
            tagTone: .warn,
            warn: link.problem,
            disabled: list.busy,
            menu: [RowAction(title: "Unlink", symbol: "trash", destructive: true) { unlink(link) }]
        ) {
            VStack(alignment: .leading, spacing: 6) {
                Menu {
                    ForEach(RepoLinkWords.countOptions(link), id: \.counts) { option in
                        Button {
                            Task { await list.setCounts(link, option.counts) }
                        } label: {
                            if option.counts == link.ciCounts { Label(option.label, systemImage: "checkmark") } else { Text(option.label) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(RepoLinkWords.countsLabel(link.ciCounts, link)).font(AppFont.mono(12))
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Palette.foreground)
                }
                .disabled(list.busy)
                .accessibilityLabel("What counts toward the CI verdict: \(RepoLinkWords.countsLabel(link.ciCounts, link))")
                SwitchRow(
                    label: "Write back",
                    detail: RepoLinkWords.writeBackUnavailable(link) ?? RepoLinkWords.writeBackLine(link),
                    isOn: Binding(get: { link.writeBack }, set: { on in Task { await list.setWriteBack(link, on) } }),
                    // Turning it off is always allowed, even where it couldn't be turned on.
                    disabled: list.busy || (!link.writeBackAvailable && !link.writeBack)
                )
            }
            .padding(.top, 4)
        }
    }

    private func unlink(_ link: RepoLinkSummary) {
        confirmation = Confirmation(
            title: "Unlink this mirror?",
            message: RepoLinkWords.unlinkQuestion(link),
            action: "Unlink"
        ) {
            Task { await list.unlink(link) }
        }
    }
}
#endif
