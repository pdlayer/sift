import Security
import SwiftUI
import WebKit

enum YouTubeCookieScope {
    static func allows(_ url: URL) -> Bool {
        guard let rawHost = url.host?.lowercased() else { return false }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        func matches(_ domain: String) -> Bool {
            host == domain || host.hasSuffix("." + domain)
        }
        return matches("youtube.com") || matches("googlevideo.com")
    }
}

@MainActor
final class YouTubeAuthManager: ObservableObject {
    static let shared = YouTubeAuthManager()

    @Published private(set) var isSignedIn = false
    @Published private(set) var cookieHeader: String?

    private let keychainService = "com.pdlayer.sift.youtube"
    private let keychainAccount = "cookies"

    private let legacyCookieFileURL: URL = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Sift/yt-cookies.txt")
    }()

    private init() {
        migrateLegacyFileIfNeeded()
        loadFromKeychain()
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
        if hasAuth {
            let header = ytCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
            isSignedIn = true
            cookieHeader = header
            saveToKeychain(header)
            return true
        }
        return isSignedIn
    }

    func signOut() async {
        let dataStore = WKWebsiteDataStore.default()
        let records = await dataStore.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let ytRecords = records.filter { rec in
            let name = rec.displayName.lowercased()
            return name.contains("youtube") || name.contains("google")
        }
        await dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: ytRecords)
        deleteFromKeychain()
        try? FileManager.default.removeItem(at: legacyCookieFileURL)
        isSignedIn = false
        cookieHeader = nil
    }

    private func migrateLegacyFileIfNeeded() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacyCookieFileURL.path) else { return }
        if let text = try? String(contentsOf: legacyCookieFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            saveToKeychain(text)
        }
        try? fm.removeItem(at: legacyCookieFileURL)
    }

    private func loadFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let text = String(data: data, encoding: .utf8),
              !text.isEmpty else {
            return
        }
        cookieHeader = text
        isSignedIn = true
    }

    private func saveToKeychain(_ header: String) {
        guard let data = header.data(using: .utf8) else { return }
        deleteFromKeychain()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private func deleteFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

struct YouTubeLoginSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var auth = YouTubeAuthManager.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("youtube.login.title"))
                        .font(.headline)
                    Text(L("youtube.login.subtitle"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(L("youtube.login.done")) {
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
