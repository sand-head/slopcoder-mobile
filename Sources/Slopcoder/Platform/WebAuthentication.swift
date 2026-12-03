#if canImport(UIKit)
import AuthenticationServices
import SlopcoderCore
import UIKit

/// The connector sign-in page: `ASWebAuthenticationSession` on the server's
/// `beginUrl`, waiting for the `slopcoder` scheme, in an ephemeral browser
/// session (no cookies shared with Safari, none kept). Cancelling the calling
/// task closes the page. The URL it opens carries a single-use ticket; it is
/// never logged here.
struct SystemWebAuthenticator: WebAuthenticator {
    @MainActor func authenticate(url: URL, callbackScheme: String) async throws -> URL {
        let anchor = PresentationAnchor()
        let box = SessionBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { returned, error in
                    if let returned {
                        continuation.resume(returning: returned)
                    } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                        continuation.resume(throwing: WebAuthenticationCancelled())
                    } else {
                        continuation.resume(throwing: error ?? WebAuthenticationCancelled())
                    }
                }
                session.prefersEphemeralWebBrowserSession = true
                session.presentationContextProvider = anchor
                box.session = session
                if Task.isCancelled || !session.start() {
                    session.cancel()
                    // `cancel` calls the handler with `canceledLogin` once started;
                    // a session that never started is answered here.
                    if box.started == false { continuation.resume(throwing: WebAuthenticationCancelled()) }
                    return
                }
                box.started = true
            }
        } onCancel: {
            Task { @MainActor in box.session?.cancel() }
        }
    }
}

@MainActor
private final class SessionBox: @unchecked Sendable {
    var session: ASWebAuthenticationSession?
    var started = false
}

/// The key window, for the sign-in sheet to present over.
private final class PresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }
}
#endif
