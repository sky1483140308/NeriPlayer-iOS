import Foundation
import Combine
import CommonCrypto

// MARK: - YouTube Music 音源
/// 对齐原版 NeriPlayer 的 YouTube Music 支持：
/// - 搜索：InnerTube `music.youtube.com/youtubei/v1/search`（WEB_REMIX 客户端，游客可用）
/// - 播放：`youtubei/v1/player` 多客户端轮询（IOS / ANDROID_VR / WEB_REMIX / ANDROID / TVHTML5 / WEB_CREATOR），
///   解析 `streamingData.adaptiveFormats` 音频流，优先 AVPlayer 原生支持的 audio/mp4（m4a/AAC）
/// - 登录：WebView 打开 Google/YouTube 登录页读取 Cookie（SAPISID 等），也支持手动粘贴 Cookie；
///   InnerTube 请求自动附带 Cookie、SAPISIDHASH 授权头与 visitorData。
@MainActor
final class YouTubeMusicAPI: ObservableObject {
    static let shared = YouTubeMusicAPI()

    @Published private(set) var isLoggedIn = false
    @Published private(set) var savedCookieCount = 0

    private let session = URLSession.shared
    private let cookieStoreKey = "yt_auth_cookies"
    private let visitorStoreKey = "yt_visitor_data"
    private var cookies: [String: String] = [:]
    private var visitorData: String = ""

    static let webRemixVersion = "1.20260403.09.00"
    static let webRemixUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/146.0.0.0 Safari/537.36"
    static let originMusic = "https://music.youtube.com"
    static let originWeb = "https://www.youtube.com"

    /// 登录 Cookie 判定：至少包含一个 Google 账号会话字段
    private static let loginCookieNames: Set<String> = [
        "SAPISID", "__Secure-3PAPISID", "__Secure-1PAPISID",
        "SID", "__Secure-1PSID", "__Secure-3PSID", "HSID", "SSID", "APISID"
    ]

    private init() {
        loadFromDisk()
    }

    // MARK: - Auth state
    var cookieHeader: String? {
        guard !cookies.isEmpty else { return nil }
        return cookies.keys.sorted().map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ")
    }

    var hasLoginCookies: Bool {
        cookies.contains { Self.loginCookieNames.contains($0.key) && !$0.value.isEmpty }
    }

    private func loadFromDisk() {
        if let data = UserDefaults.standard.data(forKey: cookieStoreKey),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) {
            cookies = dict
        }
        visitorData = UserDefaults.standard.string(forKey: visitorStoreKey) ?? ""
        isLoggedIn = hasLoginCookies
        savedCookieCount = cookies.count
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(cookies) {
            UserDefaults.standard.set(data, forKey: cookieStoreKey)
        }
        savedCookieCount = cookies.count
        isLoggedIn = hasLoginCookies
    }

    func mergeCookies(_ new: [String: String]) {
        for (k, v) in new where !k.isEmpty && !v.isEmpty {
            cookies[k] = v
        }
        persist()
    }

    func logout() {
        cookies = [:]
        persist()
        isLoggedIn = false
    }

    /// 导入粘贴的 Cookie（支持 `k=v; k2=v2`、JSON 或 `Cookie:` 前缀）。成功返回 nil，失败返回错误文案。
    func importRaw(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "请粘贴 YouTube Cookie" }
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
        let merged = cookies.merging(parsed) { _, new in new }
        let hasAuth = merged.contains { Self.loginCookieNames.contains($0.key) && !$0.value.isEmpty }
        guard hasAuth else {
            return "缺少登录 Cookie（需包含 SAPISID / __Secure-3PSID / SID 等字段）"
        }
        mergeCookies(parsed)
        return nil
    }

    private func saveVisitorData(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != visitorData else { return }
        visitorData = trimmed
        UserDefaults.standard.set(trimmed, forKey: visitorStoreKey)
    }

    // MARK: - Search
    /// 搜索 YouTube Music 歌曲（WEB_REMIX，游客可用）。
    func search(keyword: String) async throws -> [YouTubeTrack] {
        let q = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        let url = URL(string: "\(Self.originMusic)/youtubei/v1/search?prettyPrint=false&alt=json")!
        var client: [String: Any] = [
            "clientName": "WEB_REMIX",
            "clientVersion": Self.webRemixVersion,
            "hl": "zh-CN",
            "gl": "US"
        ]
        if !visitorData.isEmpty { client["visitorData"] = visitorData }
        let body: [String: Any] = [
            "context": ["client": client],
            "query": q,
            "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"
        ]
        let request = try Self.makeRequest(url: url, body: body,
                                           clientId: "67", clientVersion: Self.webRemixVersion,
                                           userAgent: Self.webRemixUA, origin: Self.originMusic,
                                           withAuth: isLoggedIn, cookies: cookies, visitorData: visitorData)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status >= 200, status < 300 else {
            throw YouTubeError.server("YouTube 搜索接口 HTTP \(status)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeError.badResponse
        }
        if let ctx = json["responseContext"] as? [String: Any],
           let vd = ctx["visitorData"] as? String, !vd.isEmpty {
            saveVisitorData(vd)
        }
        return Self.parseSearchTracks(from: json)
    }

    // MARK: - Player / audio stream
    private struct PlayerProfile {
        let clientName: String
        let clientId: String
        let clientVersion: String
        let userAgent: String
        let platform: String?
        let osName: String?
        let osVersion: String?
        let deviceMake: String?
        let deviceModel: String?
        let androidSdk: Int?
        let supportsAuth: Bool
        let useMusicOrigin: Bool
    }

    /// 按成功率从高到低排列的客户端配置（与原版多客户端回退思路一致；
    /// ANDROID_VR / VISIONOS 无需 PO Token 也无需登录，优先尝试）
    private static let playerProfiles: [PlayerProfile] = [
        PlayerProfile(clientName: "ANDROID_VR", clientId: "28", clientVersion: "1.65.10",
                      userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
                      platform: "MOBILE", osName: "Android", osVersion: "12L",
                      deviceMake: "Oculus", deviceModel: "Quest 3", androidSdk: 32,
                      supportsAuth: false, useMusicOrigin: false),
        PlayerProfile(clientName: "IOS", clientId: "5", clientVersion: "20.10.4",
                      userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
                      platform: "MOBILE", osName: "iPhone OS", osVersion: "18.3.2.22D82",
                      deviceMake: "Apple", deviceModel: "iPhone16,2", androidSdk: nil,
                      supportsAuth: true, useMusicOrigin: false),
        PlayerProfile(clientName: "VISIONOS", clientId: "101", clientVersion: "0.1",
                      userAgent: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
                      platform: "MOBILE", osName: "visionOS", osVersion: "1.3.21O771",
                      deviceMake: "Apple", deviceModel: "RealityDevice14,1", androidSdk: nil,
                      supportsAuth: false, useMusicOrigin: false),
        PlayerProfile(clientName: "WEB_REMIX", clientId: "67", clientVersion: YouTubeMusicAPI.webRemixVersion,
                      userAgent: YouTubeMusicAPI.webRemixUA, platform: "DESKTOP", osName: "Windows", osVersion: "10.0",
                      deviceMake: nil, deviceModel: nil, androidSdk: nil,
                      supportsAuth: true, useMusicOrigin: true),
        PlayerProfile(clientName: "ANDROID", clientId: "3", clientVersion: "19.44.38",
                      userAgent: "com.google.android.youtube/19.44.38 (Linux; U; Android 14; en_US) gzip",
                      platform: "MOBILE", osName: "Android", osVersion: "14",
                      deviceMake: "Google", deviceModel: "Pixel 8", androidSdk: 34,
                      supportsAuth: true, useMusicOrigin: false),
        PlayerProfile(clientName: "WEB_CREATOR", clientId: "62", clientVersion: "1.20260114.05.00",
                      userAgent: YouTubeMusicAPI.webRemixUA, platform: "DESKTOP", osName: "Windows", osVersion: "10.0",
                      deviceMake: nil, deviceModel: nil, androidSdk: nil,
                      supportsAuth: true, useMusicOrigin: false),
        PlayerProfile(clientName: "TVHTML5", clientId: "7", clientVersion: "7.20260114.12.00",
                      userAgent: "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)",
                      platform: "TV", osName: nil, osVersion: nil,
                      deviceMake: nil, deviceModel: nil, androidSdk: nil,
                      supportsAuth: true, useMusicOrigin: false)
    ]

    /// 解析视频音频流：多客户端依次尝试，返回 AVPlayer 可播放的音频地址。
    func resolveAudio(videoId: String) async throws -> (url: String, mime: String) {
        let vid = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vid.isEmpty else { throw YouTubeError.badURL }
        var lastReason = ""
        let startedAt = Date()
        for profile in Self.playerProfiles {
            if Task.isCancelled { throw CancellationError() }
            // 多客户端回退总时长上限，避免网络受限时等待过久
            if Date().timeIntervalSince(startedAt) > 16 { break }
            do {
                let result = try await requestPlayer(videoId: vid, profile: profile)
                if let stream = Self.extractAudioURL(from: result) {
                    return stream
                }
                let status = result["playabilityStatus"] as? [String: Any]
                let reason = (status?["reason"] as? String) ?? (status?["status"] as? String) ?? "未返回音频流"
                lastReason = reason
            } catch let err as YouTubeError {
                lastReason = err.localizedDescription
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastReason = error.localizedDescription
                let ns = error as NSError
                if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorNotConnectedToInternet {
                    break
                }
            }
        }
        if lastReason.contains("LOGIN_REQUIRED") || lastReason.contains("登录") || lastReason.contains("bot")
            || lastReason.contains("Sign in") || lastReason.contains("机器人") {
            throw YouTubeError.loginRequired("YouTube 要求登录或人机验证：请先在「探索 → YouTube」登录账号，或切换网络重试")
        }
        throw YouTubeError.playbackUnavailable("YouTube 未返回可用音频流：\(lastReason.isEmpty ? "可能需要登录、会员或地区受限" : lastReason)")
    }

    private func requestPlayer(videoId: String, profile: PlayerProfile) async throws -> [String: Any] {
        let origin = profile.useMusicOrigin ? Self.originMusic : Self.originWeb
        let url = URL(string: "\(origin)/youtubei/v1/player?prettyPrint=false")!
        var client: [String: Any] = [
            "clientName": profile.clientName,
            "clientVersion": profile.clientVersion,
            "hl": "zh-CN",
            "gl": "US",
            "utcOffsetMinutes": 480
        ]
        if let p = profile.platform { client["platform"] = p }
        if let os = profile.osName, !os.isEmpty { client["osName"] = os }
        if let ver = profile.osVersion, !ver.isEmpty { client["osVersion"] = ver }
        if let dm = profile.deviceMake { client["deviceMake"] = dm }
        if let dm = profile.deviceModel { client["deviceModel"] = dm }
        if let sdk = profile.androidSdk { client["androidSdkVersion"] = sdk }
        if !visitorData.isEmpty { client["visitorData"] = visitorData }
        if profile.clientName == "ANDROID_VR" { client["userAgent"] = profile.userAgent }
        let body: [String: Any] = [
            "context": ["client": client],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true
        ]
        let withAuth = profile.supportsAuth && isLoggedIn
        let request = try Self.makeRequest(url: url, body: body,
                                           clientId: profile.clientId, clientVersion: profile.clientVersion,
                                           userAgent: profile.userAgent, origin: origin,
                                           withAuth: withAuth, cookies: cookies, visitorData: visitorData)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status >= 200, status < 300 else {
            throw YouTubeError.server("HTTP \(status)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeError.badResponse
        }
        if let ctx = json["responseContext"] as? [String: Any],
           let vd = ctx["visitorData"] as? String, !vd.isEmpty {
            saveVisitorData(vd)
        }
        return json
    }

    // MARK: - Request building
    private static func makeRequest(url: URL, body: [String: Any],
                                    clientId: String, clientVersion: String, userAgent: String,
                                    origin: String, withAuth: Bool,
                                    cookies: [String: String], visitorData: String) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(origin + "/", forHTTPHeaderField: "Referer")
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue(clientId, forHTTPHeaderField: "X-YouTube-Client-Name")
        request.setValue(clientVersion, forHTTPHeaderField: "X-YouTube-Client-Version")
        if !visitorData.isEmpty {
            request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }
        if withAuth {
            if !cookies.isEmpty {
                let header = cookies.keys.sorted().map { "\($0)=\(cookies[$0] ?? "")" }.joined(separator: "; ")
                request.setValue(header, forHTTPHeaderField: "Cookie")
            }
            if let auth = sapisidAuthorization(cookies: cookies, origin: origin) {
                request.setValue(auth, forHTTPHeaderField: "Authorization")
                request.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
            }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
        return request
    }

    nonisolated private static func sapisidAuthorization(cookies: [String: String], origin: String) -> String? {
        let sapisid = cookies["SAPISID"] ?? cookies["__Secure-3PAPISID"] ?? ""
        guard !sapisid.isEmpty else { return nil }
        let ts = String(Int(Date().timeIntervalSince1970))
        let digest = sha1Hex("\(ts) \(sapisid) \(origin)")
        return "SAPISIDHASH \(ts)_\(digest)"
    }

    nonisolated private static func sha1Hex(_ input: String) -> String {
        let bytes = Array(input.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA1_DIGEST_LENGTH))
        var mutable = bytes
        CC_SHA1(&mutable, CC_LONG(bytes.count), &digest)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 通过 YouTube oEmbed 解析单个视频的标题 / 作者 / 封面（用于链接解析播放）。
    func fetchVideoInfo(videoId: String) async throws -> YouTubeTrack {
        let vid = videoId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vid.isEmpty else { throw YouTubeError.badURL }
        guard var comps = URLComponents(string: "https://www.youtube.com/oembed") else {
            throw YouTubeError.badURL
        }
        comps.queryItems = [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(vid)"),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = comps.url else { throw YouTubeError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 12
        request.setValue(Self.webRemixUA, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw YouTubeError.server("视频信息解析失败（HTTP \(status)）") }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let title = json["title"] as? String, !title.isEmpty else {
            throw YouTubeError.badResponse
        }
        let author = (json["author_name"] as? String) ?? "YouTube Music"
        let thumb = json["thumbnail_url"] as? String
        return YouTubeTrack(videoId: vid, title: title, artist: author,
                            album: nil, durationSeconds: nil, coverUrl: thumb)
    }

    // MARK: - Parsing
    nonisolated static func collectRenderers(_ node: Any, rendererKey: String, into out: inout [[String: Any]]) {
        if let dict = node as? [String: Any] {
            if let r = dict[rendererKey] as? [String: Any] { out.append(r) }
            for (_, value) in dict {
                collectRenderers(value, rendererKey: rendererKey, into: &out)
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                collectRenderers(item, rendererKey: rendererKey, into: &out)
            }
        }
    }

    nonisolated static func plainText(_ textObj: [String: Any]) -> String {
        if let s = textObj["simpleText"] as? String { return s }
        if let runs = textObj["runs"] as? [[String: Any]] {
            return runs.map { $0["text"] as? String ?? "" }.joined()
        }
        return ""
    }

    nonisolated static func findVideoId(_ node: Any) -> String {
        if let dict = node as? [String: Any] {
            if let watch = dict["watchEndpoint"] as? [String: Any],
               let vid = watch["videoId"] as? String, !vid.isEmpty {
                return vid
            }
            for (_, value) in dict {
                let found = findVideoId(value)
                if !found.isEmpty { return found }
            }
        } else if let arr = node as? [Any] {
            for item in arr {
                let found = findVideoId(item)
                if !found.isEmpty { return found }
            }
        }
        return ""
    }

    nonisolated static func parseDurationToken(_ token: String) -> Int? {
        let parts = token.split(separator: ":").map { String($0) }
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let nums = parts.compactMap { Int($0) }
        guard nums.count == parts.count else { return nil }
        if nums.count == 2 { return nums[0] * 60 + nums[1] }
        return nums[0] * 3600 + nums[1] * 60 + nums[2]
    }

    nonisolated static func parseSearchTracks(from json: [String: Any]) -> [YouTubeTrack] {
        var items: [[String: Any]] = []
        collectRenderers(json, rendererKey: "musicResponsiveListItemRenderer", into: &items)
        var results: [YouTubeTrack] = []
        var seen = Set<String>()
        for item in items {
            let videoId = findVideoId(item)
            guard !videoId.isEmpty, seen.insert(videoId).inserted else { continue }
            let columns = item["flexColumns"] as? [[String: Any]] ?? []
            var title = ""
            if let first = columns.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
               let text = first["text"] as? [String: Any] {
                title = plainText(text).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !title.isEmpty else { continue }
            var artist = ""
            var album: String?
            var durationSec: Int?
            if columns.count > 1,
               let col = columns[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any],
               let text = col["text"] as? [String: Any] {
                let combined = plainText(text)
                var tokens = combined
                    .components(separatedBy: "•")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                // 末尾 "4:30" 时长
                if let last = tokens.last, last.contains(":"), let sec = parseDurationToken(last) {
                    durationSec = sec
                    tokens.removeLast()
                }
                // 过滤播放量/观看次数类 token
                tokens = tokens.filter { token in
                    let lower = token.lowercased()
                    if lower.contains("播放") || lower.contains("观看") || lower.contains("觀看")
                        || lower.contains("播放次數") || lower.contains("views") { return false }
                    return true
                }
                if let firstToken = tokens.first {
                    artist = firstToken
                }
                if tokens.count > 1 {
                    let candidate = tokens[1]
                    if candidate != artist { album = candidate }
                }
            }
            var coverUrl: String?
            if let thumb = item["thumbnail"] as? [String: Any],
               let mt = thumb["musicThumbnailRenderer"] as? [String: Any],
               let t = mt["thumbnail"] as? [String: Any],
               let arr = t["thumbnails"] as? [[String: Any]],
               let last = arr.last,
               let u = last["url"] as? String, !u.isEmpty {
                coverUrl = u
            }
            results.append(YouTubeTrack(videoId: videoId, title: title,
                                        artist: artist.isEmpty ? "YouTube Music" : artist,
                                        album: album, durationSeconds: durationSec,
                                        coverUrl: coverUrl))
        }
        return results
    }

    nonisolated static func queryParam(_ query: String, name: String) -> String? {
        for pair in query.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, String(parts[0]) == name else { continue }
            let raw = String(parts[1])
            return raw.removingPercentEncoding ?? raw
        }
        return nil
    }

    /// 从 player 响应中提取可播放音频地址：优先 audio/mp4（AVPlayer 原生支持），按码率降序。
    nonisolated static func extractAudioURL(from json: [String: Any]) -> (url: String, mime: String)? {
        guard let streaming = json["streamingData"] as? [String: Any],
              let formats = streaming["adaptiveFormats"] as? [[String: Any]] else { return nil }
        var candidates: [(url: String, bitrate: Int, mime: String)] = []
        for format in formats {
            let mime = (format["mimeType"] as? String ?? "").lowercased()
            guard mime.hasPrefix("audio/") else { continue }
            var urlStr = format["url"] as? String ?? ""
            if urlStr.isEmpty,
               let cipher = (format["signatureCipher"] as? String) ?? (format["cipher"] as? String),
               let u = queryParam(cipher, name: "url") {
                let sig = queryParam(cipher, name: "sig") ?? queryParam(cipher, name: "s") ?? ""
                if !sig.isEmpty {
                    let encoded = sig.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sig
                    urlStr = u + (u.contains("?") ? "&" : "?") + "sig=" + encoded
                } else {
                    urlStr = u
                }
            }
            guard !urlStr.isEmpty, urlStr.hasPrefix("http") else { continue }
            let bitrate = (format["bitrate"] as? NSNumber)?.intValue ?? 0
            candidates.append((urlStr, bitrate, mime))
        }
        guard !candidates.isEmpty else { return nil }
        candidates.sort { a, b in
            let am = a.mime.contains("mp4"), bm = b.mime.contains("mp4")
            if am != bm { return am }
            return a.bitrate > b.bitrate
        }
        return (candidates[0].url, candidates[0].mime)
    }

    /// 从文本/链接中提取 YouTube videoId：watch?v=、youtu.be/、music.youtube.com、shorts、embed 或裸 11 位 ID。
    nonisolated static func extractVideoId(from text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: "(?i)(?:v=|youtu\\.be/|shorts/|embed/|live/)([A-Za-z0-9_-]{11})",
                                     options: .regularExpression) {
            let match = String(trimmed[range])
            if let last = match.components(separatedBy: CharacterSet(charactersIn: "=/")).last,
               last.count == 11 {
                return last
            }
            if let r = match.range(of: "[A-Za-z0-9_-]{11}$", options: .regularExpression) {
                return String(match[r])
            }
        }
        if trimmed.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil {
            // 排除纯数字串（11 位纯数字更可能是网易云歌曲 ID，而不是 YouTube 视频 ID）
            if trimmed.contains(where: { !$0.isNumber }) { return trimmed }
            return nil
        }
        return nil
    }
}

// MARK: - Models
struct YouTubeTrack: Identifiable, Hashable, Sendable {
    let videoId: String
    let title: String
    let artist: String
    let album: String?
    let durationSeconds: Int?
    let coverUrl: String?

    var id: String { videoId }

    var track: Track {
        Track.youtubeMusic(videoId: videoId, name: title, artist: artist,
                           album: album, durationMs: durationSeconds.map { $0 * 1000 },
                           coverUrl: coverUrl)
    }
}

enum YouTubeError: LocalizedError {
    case badURL
    case badResponse
    case server(String)
    case noResults
    case loginRequired(String)
    case playbackUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "YouTube 请求地址无效"
        case .badResponse: return "YouTube 响应解析失败"
        case .server(let msg): return "YouTube 接口错误：\(msg)"
        case .noResults: return "没有找到相关 YouTube Music 歌曲"
        case .loginRequired(let msg): return msg
        case .playbackUnavailable(let msg): return msg
        }
    }
}
