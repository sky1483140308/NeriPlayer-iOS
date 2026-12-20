import Foundation
import Combine

/// Bilibili 账号状态（Cookie 持久化到 UserDefaults）。
/// 对齐原版：扫码登录 generate/poll（passport-login/web/qrcode）、手动粘贴 Cookie、退出登录。
@MainActor
final class BilibiliAuth: ObservableObject {
    @Published private(set) var isLoggedIn = false
    @Published private(set) var uname: String?
    @Published private(set) var mid: Int64?
    @Published private(set) var faceUrl: String?
    @Published private(set) var savedCookieCount = 0

    private let storeKey = "bili_auth_cookies"
    private let session: URLSession
    private var cookies: [String: String] = [:]
    /// 设备指纹请求去重：多个并发请求同时缺 buvid3 时只发一次 spi
    private var fingerprintTask: Task<Void, Never>?

    init() {
        self.session = URLSession.shared
        loadFromDisk()
    }

    var cookieHeader: String? {
        guard !cookies.isEmpty else { return nil }
        return cookies.keys.sorted().map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ")
    }

    var hasSession: Bool { !(cookies["SESSDATA"] ?? "").isEmpty }

    private func loadFromDisk() {
        if let data = UserDefaults.standard.data(forKey: storeKey),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            cookies = dict
        }
        isLoggedIn = hasSession
        savedCookieCount = cookies.count
        if isLoggedIn {
            Task { await refreshProfile() }
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(cookies) {
            UserDefaults.standard.set(data, forKey: storeKey)
        }
        savedCookieCount = cookies.count
    }

    func mergeCookies(_ new: [String: String]) {
        for (k, v) in new where !k.isEmpty && !v.isEmpty {
            cookies[k] = v
        }
        persist()
    }

    /// 导入粘贴的 Cookie（JSON 或 `k=v; k2=v2` 形式）。成功返回 nil，失败返回错误文案。
    func importRaw(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "请粘贴 Cookie" }
        var parsed: [String: String] = [:]
        if text.hasPrefix("{"), let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for (k, v) in obj {
                if let s = v as? String, !s.isEmpty { parsed[k] = s }
            }
        } else {
            var body = text
            if body.lowercased().hasPrefix("cookie:") {
                body = String(body.dropFirst(7))
            }
            body = body.replacingOccurrences(of: "\n", with: ";")
            for pair in body.split(separator: ";") {
                let p = pair.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let idx = p.firstIndex(of: "=") else { continue }
                let k = p[..<idx].trimmingCharacters(in: .whitespaces)
                let v = p[p.index(after: idx)...].trimmingCharacters(in: .whitespaces)
                if !k.isEmpty, !v.isEmpty {
                    parsed[String(k)] = String(v)
                }
            }
        }
        if parsed.isEmpty, text.count > 10, !text.contains("="), !text.contains("{") {
            // 只粘贴了 SESSDATA 的值
            parsed["SESSDATA"] = text
        }
        guard !(parsed["SESSDATA"] ?? "").isEmpty else {
            return "缺少 SESSDATA，无法登录 B站"
        }
        mergeCookies(parsed)
        isLoggedIn = hasSession
        Task { await refreshProfile() }
        return nil
    }

    func logout() {
        cookies = [:]
        persist()
        isLoggedIn = false
        uname = nil
        mid = nil
        faceUrl = nil
    }

    /// 扫码登录成功后写入 Cookie 并验证。
    func applyLoginCookies(_ new: [String: String]) async -> String? {
        guard !(new["SESSDATA"] ?? "").isEmpty else {
            return "登录响应里没有拿到 SESSDATA"
        }
        mergeCookies(new)
        await ensureFingerprintCookies()
        await refreshProfile()
        return isLoggedIn ? nil : "Cookie 校验失败，请重新扫码或检查 Cookie"
    }

    /// 匿名设备指纹（buvid3/buvid4），降低 B站风控概率。
    /// 并发去重：换源时 3 组搜索并发触发时只请求一次 spi。
    func ensureFingerprintCookies() async {
        if !(cookies["buvid3"] ?? "").isEmpty { return }
        if let running = fingerprintTask {
            await running.value
            return
        }
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.fetchFingerprintCookies()
        }
        fingerprintTask = task
        await task.value
        fingerprintTask = nil
    }

    private func fetchFingerprintCookies() async {
        if !(cookies["buvid3"] ?? "").isEmpty { return }
        guard let url = URL(string: "https://api.bilibili.com/x/frontend/finger/spi") else { return }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        guard let (data, _) = try? await session.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = json["data"] as? [String: Any] else { return }
        var extra: [String: String] = [:]
        if let b3 = d["b_3"] as? String, !b3.isEmpty { extra["buvid3"] = b3 }
        if let b4 = d["b_4"] as? String, !b4.isEmpty { extra["buvid4"] = b4 }
        if !extra.isEmpty { mergeCookies(extra) }
    }

    /// 调用 nav 接口校验 Cookie 并刷新昵称/UID/头像。
    func refreshProfile() async {
        guard hasSession else {
            isLoggedIn = false
            return
        }
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else { return }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        if let ck = cookieHeader { req.setValue(ck, forHTTPHeaderField: "Cookie") }
        guard let (data, _) = try? await session.data(for: req),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let d = json["data"] as? [String: Any] else { return }
        let login = (d["isLogin"] as? Bool) ?? false
        if login {
            isLoggedIn = true
            uname = d["uname"] as? String
            mid = (d["mid"] as? NSNumber)?.int64Value
            faceUrl = d["face"] as? String
        } else {
            isLoggedIn = false
            uname = nil
            mid = nil
            faceUrl = nil
        }
    }
}

// MARK: - QR Login
struct BiliQRSession {
    let key: String
    let url: String
}

enum BiliQRPollState {
    case waitingScan
    case scanned
    case expired
    case success(cookies: [String: String])
    case failed(String)
}

/// 对齐原版 BiliQrLoginClient：
/// GET https://passport.bilibili.com/x/passport-login/web/qrcode/generate
/// GET https://passport.bilibili.com/x/passport-login/web/qrcode/poll?qrcode_key=...
@MainActor
final class BiliQRLoginClient {
    private let session: URLSession
    private static let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    init(session: URLSession = .shared) {
        self.session = session
    }

    func generate() async throws -> BiliQRSession {
        guard let url = URL(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/generate") else {
            throw BiliError.badURL
        }
        var req = URLRequest(url: url)
        req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://passport.bilibili.com/login", forHTTPHeaderField: "Referer")
        let (data, _) = try await session.data(for: req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BiliError.badResponse
        }
        let code = (json["code"] as? Int) ?? -1
        if code != 0 {
            throw BiliError.server((json["message"] as? String) ?? "二维码生成失败（\(code)）")
        }
        guard let d = json["data"] as? [String: Any],
              let key = d["qrcode_key"] as? String, !key.isEmpty,
              let link = d["url"] as? String, !link.isEmpty else {
            throw BiliError.badResponse
        }
        return BiliQRSession(key: key, url: link)
    }

    func poll(key: String) async throws -> BiliQRPollState {
        guard var comps = URLComponents(string: "https://passport.bilibili.com/x/passport-login/web/qrcode/poll") else {
            throw BiliError.badURL
        }
        comps.queryItems = [URLQueryItem(name: "qrcode_key", value: key)]
        guard let url = comps.url else { throw BiliError.badURL }
        var req = URLRequest(url: url)
        req.setValue(Self.webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://passport.bilibili.com/login", forHTTPHeaderField: "Referer")
        let (data, response) = try await session.data(for: req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BiliError.badResponse
        }
        let rootCode = (json["code"] as? Int) ?? -1
        if rootCode != 0 {
            return .failed((json["message"] as? String) ?? "轮询失败（\(rootCode)）")
        }
        let d = json["data"] as? [String: Any] ?? [:]
        let code = (d["code"] as? Int) ?? -1
        switch code {
        case 86101:
            return .waitingScan
        case 86090:
            return .scanned
        case 86038:
            return .expired
        case 0:
            var cookies: [String: String] = [:]
            if let http = response as? HTTPURLResponse {
                for (key, value) in http.allHeaderFields {
                    if String(describing: key).lowercased() == "set-cookie" {
                        parseSetCookieHeader(String(describing: value), into: &cookies)
                    }
                }
            }
            // data.url 兜底：https://...crossDomain?DedeUserID=...&SESSDATA=...&bili_jct=...
            if let returnUrl = d["url"] as? String, !returnUrl.isEmpty,
               let comps2 = URLComponents(string: returnUrl), let items = comps2.queryItems {
                let wanted: Set<String> = ["SESSDATA", "bili_jct", "DedeUserID", "DedeUserID__ckMd5", "sid", "bili_ticket", "buvid3"]
                for item in items where wanted.contains(item.name) {
                    if let v = item.value, !v.isEmpty { cookies[item.name] = v }
                }
            }
            if (cookies["SESSDATA"] ?? "").isEmpty {
                return .failed("登录成功但未拿到 SESSDATA，请重试或手动粘贴 Cookie")
            }
            return .success(cookies: cookies)
        default:
            return .failed((d["message"] as? String) ?? "未知状态（\(code)）")
        }
    }

    private func parseSetCookieHeader(_ header: String, into cookies: inout [String: String]) {
        for part in splitMergedSetCookie(header) {
            let first = part.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? part
            guard let eq = first.firstIndex(of: "=") else { continue }
            let name = first[..<eq].trimmingCharacters(in: .whitespaces)
            let value = first[first.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !value.isEmpty { cookies[name] = value }
        }
    }

    /// URLSession 可能把多条 Set-Cookie 用 ", " 合并，需要按 ", name=" 切分。
    private func splitMergedSetCookie(_ header: String) -> [String] {
        var result: [String] = []
        var current = ""
        let chars = Array(header)
        var i = 0
        while i < chars.count {
            if chars[i] == ",", i + 1 < chars.count, chars[i + 1] == " " {
                var j = i + 2
                var name = ""
                while j < chars.count, chars[j] != "=", chars[j] != ";", chars[j] != ",", chars[j] != " " {
                    name.append(chars[j])
                    j += 1
                }
                if j < chars.count, chars[j] == "=", !name.isEmpty {
                    result.append(current)
                    current = ""
                    i += 2
                    continue
                }
            }
            current.append(chars[i])
            i += 1
        }
        if !current.isEmpty { result.append(current) }
        return result
    }
}
