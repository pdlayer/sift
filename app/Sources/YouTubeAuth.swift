import SwiftUI
import WebKit

@MainActor
final class YouTubeAuthManager: ObservableObject {
    static let shared = YouTubeAuthManager()

    @Published private(set) var isSignedIn = false
    @Published private(set) var cookieHeader: String?

    private init() {
        Task { await refreshCookies() }
    }

    @discardableResult
    func refreshCookies() async -> Bool {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let allCookies = await store.allCookies()
        let ytCookies = allCookies.filter { cookie in
            let d = cookie.domain.lowercased()
            return d.contains("youtube.com") || d.contains("google.com")
        }
        let hasAuth = ytCookies.contains { $0.name == "SAPISID" || $0.name == "LOGIN_INFO" || $0.name == "__Secure-3PAPISID" }
        isSignedIn = hasAuth
        if hasAuth {
            cookieHeader = ytCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        } else {
            cookieHeader = nil
        }
        return hasAuth
    }

    func signOut() async {
        let dataStore = WKWebsiteDataStore.default()
        let records = await dataStore.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let ytRecords = records.filter { rec in
            let name = rec.displayName.lowercased()
            return name.contains("youtube") || name.contains("google")
        }
        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: ytRecords)
        isSignedIn = false
        cookieHeader = nil
    }
}

struct YouTubeLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = YouTubeAuthManager.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Вход в YouTube")
                        .font(.headline)
                    Text("Cookies хранятся локально в системном WebKit и используются только для запросов к YouTube.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Готово") {
                    Task {
                        await auth.refreshCookies()
                        dismiss()
                    }
                }
                .glassButton(prominent: true)
            }
            .padding(16)

            Divider()

            YouTubeWebView {
                dismiss()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 560, height: 640)
    }
}

private struct YouTubeWebView: NSViewRepresentable {
    let onSignedIn: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onSignedIn: onSignedIn)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        if let url = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F") {
            view.load(URLRequest(url: url))
        }
        return view
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onSignedIn: () -> Void
        private var finished = false

        init(onSignedIn: @escaping () -> Void) {
            self.onSignedIn = onSignedIn
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !finished,
                  let host = webView.url?.host?.lowercased(),
                  host.contains("youtube.com") else {
                return
            }
            Task { @MainActor in
                if await YouTubeAuthManager.shared.refreshCookies(), !self.finished {
                    self.finished = true
                    self.onSignedIn()
                }
            }
        }
    }
}
