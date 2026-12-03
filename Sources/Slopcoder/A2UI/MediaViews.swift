#if canImport(UIKit)
import AVKit
import SlopcoderCore
import SwiftUI

// Pictures, video and sound in a surface. Every address goes through the
// catalog's media rules (`SurfaceMedia`) and `Media.resolve`, so the device's
// key rides only to the server it belongs to, and pictures load through
// `ImageLoader`, a few at a time.

struct SurfaceImage: View {
    let node: A2UINode
    @Environment(AppModel.self) private var model
    @Environment(AuthStore.self) private var auth
    @Environment(\.connectorSurface) private var connector
    @Environment(\.surfaceSession) private var surfaceSession
    @State private var image: UIImage?
    @State private var failed = false

    private var size: (width: CGFloat?, height: CGFloat?, round: Bool) {
        switch node.string("variant") {
        case "icon": return (24, 24, false)
        case "avatar": return (40, 40, true)
        case "smallFeature": return (100, 100, false)
        case "largeFeature": return (nil, 400, false)
        case "header": return (nil, 200, false)
        default: return (nil, 200, false)
        }
    }

    private var contentMode: ContentMode {
        switch node.string("fit") {
        case "cover", "fill": return .fill
        default: return node.string("variant") == "header" ? .fill : .fit
        }
    }

    var body: some View {
        let label = node.text("description")
        let server = auth.credential?.server
        // A connector's surface: only the server's own route, never a remote URL.
        let decided: ConnectorImage? = connector.map { _ in SurfaceMedia.connectorImage(node.text("url"), baseUrl: server, sessionId: surfaceSession) }
        let source: MediaSource? = if let decided {
            if case .load(let source) = decided { source } else { nil }
        } else {
            SurfaceMedia.source(node.text("url"), baseUrl: server)
        }
        let size = self.size
        Group {
            if let decided, source == nil {
                ConnectorImagePlaceholder(image: decided, height: min(size.height ?? 120, 120))
                    .frame(width: size.width ?? nil)
                    .frame(maxWidth: size.width == nil ? .infinity : nil)
            } else if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .frame(width: size.width, height: size.height)
                    .frame(maxWidth: size.width == nil ? .infinity : nil)
                    .clipShape(size.round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: Radius.md)))
            } else {
                RoundedRectangle(cornerRadius: size.round ? 20 : Radius.md)
                    .fill(Palette.muted.opacity(0.35))
                    .frame(width: size.width ?? nil, height: min(size.height ?? 120, 120))
                    .frame(maxWidth: size.width == nil ? .infinity : nil)
                    .overlay {
                        if failed || source == nil {
                            Image(systemName: "photo").foregroundStyle(Palette.mutedForeground)
                        } else {
                            ProgressView().tint(Palette.mutedForeground)
                        }
                    }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label.isEmpty ? "Image" : label)
        .accessibilityAddTraits(.isImage)
        .task(id: source?.uri) {
            image = nil
            failed = false
            guard let source else { return }
            do {
                image = try await ImageLoader.shared.image(source, headers: model.seam?.authHeaders ?? [:])
            } catch is CancellationError {
                return
            } catch {
                failed = true
            }
        }
    }
}

/// What a connector surface's image is drawn as when it isn't fetched: the
/// server's placeholder (naming the host it couldn't fetch), or blocked.
struct ConnectorImagePlaceholder: View {
    let image: ConnectorImage
    let height: CGFloat

    var body: some View {
        let words: String = switch image {
        case .placeholder(let host?): "Image from \(host) not shown"
        case .placeholder(nil): "Image not shown"
        default: "Image blocked: not from this server"
        }
        RoundedRectangle(cornerRadius: Radius.md)
            .strokeBorder(Palette.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            .frame(height: height)
            .overlay {
                VStack(spacing: 4) {
                    Image(systemName: "photo").foregroundStyle(Palette.mutedForeground)
                    Mono(words, size: 11)
                }
                .padding(8)
            }
            .accessibilityLabel(words)
    }
}

/// A video: its poster, and the system player once asked for.
struct SurfaceVideo: View {
    let node: A2UINode
    @Environment(AppModel.self) private var model
    @Environment(AuthStore.self) private var auth
    @Environment(\.connectorSurface) private var connector
    @State private var player: AVPlayer?

    var body: some View {
        let source = connector == nil ? SurfaceMedia.stream(node.text("url"), baseUrl: auth.credential?.server) : nil
        Group {
            if let player {
                VideoPlayer(player: player)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.md))
                    .onDisappear { player.pause() }
            } else if let source, let url = URL(string: source.uri) {
                Button {
                    let headers = source.authed ? (model.seam?.authHeaders ?? [:]) : [:]
                    let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
                    let next = AVPlayer(playerItem: AVPlayerItem(asset: asset))
                    player = next
                    next.play()
                } label: {
                    ZStack {
                        RoundedRectangle(cornerRadius: Radius.md).fill(Palette.muted.opacity(0.35))
                        Image(systemName: "play.circle.fill").font(.system(size: 40)).foregroundStyle(Palette.foreground)
                    }
                    .frame(maxWidth: .infinity)
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Play video")
            } else {
                Placeholder(text: "video", label: "A video that cannot be played here")
            }
        }
    }
}

struct SurfaceAudio: View {
    let node: A2UINode
    @Environment(AppModel.self) private var model
    @Environment(AuthStore.self) private var auth
    @Environment(\.connectorSurface) private var connector

    var body: some View {
        if connector == nil, let source = SurfaceMedia.stream(node.text("url"), baseUrl: auth.credential?.server) {
            InlineAudio(
                url: source.uri,
                headers: source.authed ? (model.seam?.authHeaders ?? [:]) : [:],
                title: node.text("description").isEmpty ? "Audio" : node.text("description")
            )
        } else {
            Placeholder(text: "audio", label: "A sound that cannot be played here")
        }
    }
}
#endif
