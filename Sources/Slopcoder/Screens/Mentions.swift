#if canImport(UIKit)
import SlopcoderCore
import SwiftUI
import UIKit

// Content mentions (docs/content.md in the slopcoder repo): the composer's `@`
// menu, the chips a sent message's tokens are drawn as, and the sheet a chip
// opens. Every word a connector or the server supplied goes through
// `ContentWords.plain` and is drawn with `Text(verbatim:)`-style plain strings,
// one line: never markdown, never a link, never a remote image.

/// A connector's mark: the git bitmaps for git definitions, else a Kubai icon.
struct ContentConnectorIcon: View {
    let definitionKey: String
    var size: CGFloat = 14

    var body: some View {
        if ConnectorWords.isGitDefinition(definitionKey) {
            GitMark(kind: definitionKey == "github" ? .gitHub : definitionKey == "forgejo" ? .forgejo : nil, size: size)
        } else {
            KubaiIcon(ContentWords.definitionIcon(definitionKey), size: size).foregroundStyle(Palette.mutedForeground)
        }
    }
}

/// What `@que` offers: the server's rows, then its notes, muted.
struct MentionMenu: View {
    let content: ContentComposer
    /// A turn is running: a send is a steer, which turns no connector on.
    var running = false
    let onPick: (ContentSuggestion) -> Void

    var body: some View {
        if content.isOpen {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(content.rows, id: \.ref) { row in
                        let words = ContentWords.row(row, running: running)
                        Button { onPick(row) } label: {
                            HStack(alignment: .top, spacing: 10) {
                                ContentConnectorIcon(definitionKey: row.definitionKey, size: 15).padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(words.title).font(AppFont.sans(14)).foregroundStyle(Palette.foreground).lineLimit(1)
                                    if !words.detail.isEmpty {
                                        Text(words.detail).font(AppFont.sans(12)).foregroundStyle(Palette.mutedForeground).lineLimit(1)
                                    }
                                    if let turnsOn = words.turnsOn {
                                        Text(turnsOn).font(AppFont.sans(12)).foregroundStyle(Status.running).lineLimit(1)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel([words.title, words.detail, words.turnsOn ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
                    }
                    ForEach(Array(content.notes.enumerated()), id: \.offset) { _, note in
                        Text(ContentWords.note(note)).font(AppFont.sans(12)).foregroundStyle(Palette.mutedForeground).lineLimit(2)
                            .padding(.horizontal, 14).padding(.vertical, 4)
                    }
                    if let problem = content.problem {
                        Text(problem).font(AppFont.sans(12)).foregroundStyle(Palette.mutedForeground).lineLimit(2)
                            .padding(.horizontal, 14).padding(.vertical, 4)
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            .glassSurface(cornerRadius: Radius.xl)
        }
    }
}

/// A mention a chip was tapped for.
struct TappedMention: Identifiable {
    let mention: ContentMention
    var id: String { "\(mention.start):\(mention.ref)" }
}

/// A user message with its tokens drawn as chips: `@label` with the kind's icon.
/// A chip is tappable through an in-app URL that carries only its position in
/// the message, handled here and never opened; nothing is built from the label
/// or the ref.
struct MentionText: View {
    let text: String
    var font: Font = AppFont.sans(Reading.userSize)
    var size: CGFloat = Reading.userSize
    let onTap: (ContentMention) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale

    static let scheme = "slopcoder-mention"

    var body: some View {
        let pieces = ContentWords.pieces(text)
        let mentions = pieces.compactMap { piece -> ContentMention? in
            if case .mention(let mention) = piece { return mention }
            return nil
        }
        composed(pieces, mentions: mentions)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == Self.scheme, let index = Int(url.host ?? ""), mentions.indices.contains(index) else {
                    return .discarded
                }
                onTap(mentions[index])
                return .handled
            })
    }

    private func composed(_ pieces: [ContentPiece], mentions: [ContentMention]) -> Text {
        var out = Text("")
        var index = 0
        for piece in pieces {
            switch piece {
            case .text(let plain):
                out = out + Text(verbatim: plain).font(font)
            case .mention(let mention):
                let kind = ContentRefs.parse(mention.ref)?.kind ?? ContentKind(rawValue: "")
                let icon = KubaiIcon.image(ContentWords.kindIcon(kind), size: size - 2, scale: displayScale, dark: scheme == .dark)
                var chip = AttributedString(" " + ContentWords.chip(mention) + " ")
                chip.font = AppFont.sansMedium(size)
                chip.foregroundColor = Palette.primary
                chip.backgroundColor = Palette.primary.opacity(0.12)
                chip.link = URL(string: "\(Self.scheme)://\(index)")
                out = out + Text(icon).foregroundStyle(Palette.primary) + Text(chip)
                index += 1
            }
        }
        return out
    }
}

/// What a chip is, asked of the server when the sheet opens.
struct MentionSheet: View {
    let sessionId: String
    let mention: ContentMention

    @Environment(AppModel.self) private var model
    @State private var answer: ContentResolution?
    @State private var failure: String?

    var body: some View {
        AppSheet(title: ContentWords.chip(mention)) {
            if let answer {
                switch answer {
                case .item(let view):
                    let detail = ContentWords.detail(view, label: mention.label)
                    HStack(alignment: .top, spacing: 10) {
                        ContentConnectorIcon(definitionKey: view.definitionKey, size: 18).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(detail.title).font(AppFont.sansMedium(16)).foregroundStyle(Palette.foreground).lineLimit(2)
                            Text(detail.kind).font(AppFont.sans(13)).foregroundStyle(Palette.mutedForeground).lineLimit(1)
                            if let subtitle = detail.subtitle {
                                Text(subtitle).font(AppFont.sans(13)).foregroundStyle(Palette.mutedForeground).lineLimit(2)
                            }
                        }
                    }
                    if let problem = detail.problem {
                        Text(problem).font(AppFont.sans(13)).foregroundStyle(Palette.mutedForeground).lineLimit(4)
                    }
                    if let host = detail.webHost, let url = detail.webUrl {
                        Button {
                            // The system browser, after this tap; never the app's router.
                            UIApplication.shared.open(url)
                        } label: {
                            HStack(spacing: 6) {
                                KubaiIcon("link", size: 14)
                                Text("Open on \(host)").font(AppFont.sans(14)).lineLimit(1)
                            }
                            .foregroundStyle(Palette.primary)
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                    }
                case .gone:
                    BodyText(ContentWords.gone, size: 13, color: Palette.mutedForeground)
                case .refused(let sentence):
                    Text(sentence).font(AppFont.sans(13)).foregroundStyle(Palette.mutedForeground).lineLimit(4)
                }
            } else if let failure {
                ErrorText(failure)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            Mono(mention.ref, size: 11).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
        }
        .task {
            guard let seam = model.seam else {
                failure = "Not signed in."
                return
            }
            do {
                answer = try await seam.resolveContent(sessionId, ref: mention.ref)
            } catch is CancellationError {
            } catch {
                failure = describe(error)
            }
        }
    }
}
#endif
