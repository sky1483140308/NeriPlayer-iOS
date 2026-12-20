import SwiftUI
import WebKit

/// 网易云网页登录（对齐安卓原版 `NeteaseWebLoginActivity`：https://music.163.com/m/login）
///
/// 网易云 2026-12 起直接拦截明文验证码登录接口（`/api/login/cellphone` 返回 401 ENC），
/// 加密 weapi 登录也会返回 8821「请切换其他登录方式」。安卓原版因此改用 WebView 网页登录：
/// 用户在网易云自己的 H5 页面里用手机号+验证码、一键登录等方式完成验证，登录成功后
/// H5 会写入 `MUSIC_U` Cookie，这里读取 WKWebsiteDataStore 中的 Cookie 回传给 App。
struct NeteaseWebLoginView: UIViewRepresentable {
    var reloadToken: Int = 0
    var onCookie: (String) -> Void
    @Binding var isLoading: Bool
    @Binding var loadError: String?

    static let loginURLString = "https://music.163.com/m/login"
    static let webUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        web.allowsBackForwardNavigationGestures = true
        web.customUserAgent = Self.webUA
        web.backgroundColor = .clear
        web.isOpaque = false

        context.coordinator.attach(webView: web)
        context.coordinator.startPolling()
        context.coordinator.loadLogin(in: web)
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastReloadToken = reloadToken
            context.coordinator.loadLogin(in: uiView)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    // MARK: - Coordinator
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: NeteaseWebLoginView
        weak var webView: WKWebView?
        var lastReloadToken = 0
        private var timer: Timer?
        private var reportedCookies = Set<String>()

        init(_ parent: NeteaseWebLoginView) {
            self.parent = parent
            self.lastReloadToken = parent.reloadToken
        }

        func attach(webView: WKWebView) {
            self.webView = webView
        }

        func startPolling() {
            timer?.invalidate()
            let t = Timer(timeInterval: 1.3, repeats: true) { [weak self] _ in
                self?.checkCookies()
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }

        func stop() {
            timer?.invalidate()
            timer = nil
        }

        func loadLogin(in webView: WKWebView) {
            parent.isLoading = true
            parent.loadError = nil
            guard let url = URL(string: NeteaseWebLoginView.loginURLString) else { return }
            webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        }

        func checkCookies() {
            guard let web = webView else { return }
            let store = web.configuration.websiteDataStore.httpCookieStore
            store.getAllCookies { [weak self] cookies in
                guard let self else { return }
                guard let cookie = Self.buildLoginCookie(from: cookies) else { return }
                DispatchQueue.main.async {
                    guard !self.reportedCookies.contains(cookie) else { return }
                    self.reportedCookies.insert(cookie)
                    self.parent.onCookie(cookie)
                }
            }
        }

        /// 把网易云相关域名的 Cookie 拼成 `k=v; ...`，只有存在非空 MUSIC_U 时才算登录成功
        static func buildLoginCookie(from cookies: [HTTPCookie]) -> String? {
            var map: [String: String] = [:]
            for c in cookies {
                let domain = c.domain.lowercased()
                guard domain.contains("163.com") || domain.contains("126.net") || domain.contains("163yun.com") else { continue }
                guard !c.name.isEmpty, !c.value.isEmpty else { continue }
                // 优先保留 music.163.com 域下的同名 Cookie
                if let existing = map[c.name], c.domain.contains("music.163.com") && !existing.isEmpty {
                    map[c.name] = c.value
                } else if map[c.name] == nil {
                    map[c.name] = c.value
                }
            }
            guard let musicU = map["MUSIC_U"], !musicU.isEmpty else { return nil }
            return map.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
        }

        /// 手动检查一次（用户点击「已登录？点此检测」按钮）
        func checkNow() {
            checkCookies()
        }

        // MARK: WKNavigationDelegate
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = true
                self.parent.loadError = nil
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            DispatchQueue.main.async {
                self.parent.isLoading = false
            }
            checkCookies()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            reportLoadFailure(error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            reportLoadFailure(error)
        }

        private func reportLoadFailure(_ error: Error) {
            let ns = error as NSError
            if ns.domain == NSURLErrorDomain
                && (ns.code == NSURLErrorCancelled || ns.code == NSURLErrorUnsupportedURL) {
                // 忽略取消与 App 跳转 scheme（如 orpheus://）；Cookie 轮询仍会继续检测登录态
                DispatchQueue.main.async { self.parent.isLoading = false }
                return
            }
            DispatchQueue.main.async {
                self.parent.isLoading = false
                self.parent.loadError = "网页加载失败：\(error.localizedDescription)"
            }
        }

        // MARK: WKUIDelegate
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            // 登录页里 target=_blank 的链接直接在当前 WebView 打开
            if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
                webView.load(URLRequest(url: url))
            }
            return nil
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
            completionHandler()
        }
    }
}

// MARK: - Cookie reader（供「手动检测」和清理使用）
enum NeteaseWebCookieReader {
    /// 读取 WKWebView 中现有的网易云登录 Cookie（没有 MUSIC_U 时返回 nil）
    static func readLoginCookie() async -> String? {
        await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: NeteaseWebLoginView.Coordinator.buildLoginCookie(from: cookies))
            }
        }
    }

    /// 清除 WKWebView 的网易云网页登录状态（切换账号时使用）
    static func clearWebLoginData(completion: @escaping () -> Void = {}) {
        let store = WKWebsiteDataStore.default()
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        store.removeData(ofTypes: types, modifiedSince: Date(timeIntervalSince1970: 0)) {
            DispatchQueue.main.async { completion() }
        }
    }
}
