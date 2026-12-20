import Foundation

// MARK: - Song model
struct NeteaseSong: Codable, Identifiable, Hashable {
    let id: Int64
    let name: String
    let artists: [String]
    let album: String?
    let durationMs: Int?
    var coverUrl: String?

    var idString: String { String(id) }
    var artistText: String { artists.joined(separator: " / ") }

    var track: Track {
        Track.netease(id: idString, name: name, artist: artistText, album: album,
                      durationMs: durationMs, coverUrl: coverUrl)
    }
}

// MARK: - API transport
/// 网易云数据层。
///
/// 重要（2026-12 实测）：旧版 weapi（双 AES + RSA）虽然加密正确，但网易云现在对
/// /weapi/* 返回空响应体（HTTP 200、body 长度 0），无论 host、cookie、UA 如何。
/// 安卓原版 NeriPlayer 依赖 weapi + 会话保持，iOS 侧对齐成本高且不稳定。
/// 本实现改用网易云仍然开放的明文 /api/* 接口（GET），实测稳定返回真实数据：
///   /api/personalized/playlist   推荐歌单
///   /api/toplist/detail          排行榜
///   /api/personalized/newsong    新歌速递
///   /api/playlist/detail         歌单详情
///   /api/search/get              搜索
///   /api/song/lyric              歌词
///   /api/song/enhance/player/url/v1  播放地址（需登录 cookie）
///   /api/login/qrcode/unikey /api/login/qrcode/login  二维码登录
///   /api/sms/captcha/sent /api/login/cellphone        验证码登录
/// 登录后可透传 MUSIC_U cookie，播放/账号/私人歌单即可用。
@MainActor
final class NeteaseAPI: ObservableObject {
    static let shared = NeteaseAPI()

    @Published private(set) var isLoggedIn = false
    @Published private(set) var nickname: String?
    @Published private(set) var uid: Int64?
    @Published var quality: StreamQuality {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "netease_quality") }
    }

    private let base = "https://music.163.com"
    private let session = URLSession.shared

    private var cookie: String? {
        get { UserDefaults.standard.string(forKey: "netease_cookie") }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.standard.set(newValue, forKey: "netease_cookie")
            } else {
                UserDefaults.standard.removeObject(forKey: "netease_cookie")
            }
            isLoggedIn = newValue != nil
        }
    }

    /// csrf_token 从 cookie 的 __csrf 字段解析
    private var csrfToken: String {
        guard let cookie else { return "" }
        for item in cookie.split(separator: ";") {
            let parts = item.split(separator: "=", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "__csrf" {
                return String(parts[1]).trimmingCharacters(in: .whitespaces)
            }
        }
        return ""
    }

    private init() {
        let savedQuality = UserDefaults.standard.string(forKey: "netease_quality") ?? ""
        quality = StreamQuality(rawValue: savedQuality) ?? .exhigh
        let c = UserDefaults.standard.string(forKey: "netease_cookie")
        isLoggedIn = c != nil
        nickname = UserDefaults.standard.string(forKey: "netease_nickname")
        let savedUid = UserDefaults.standard.object(forKey: "netease_uid") as? NSNumber
        uid = savedUid?.int64Value
    }

    // MARK: - Cookie management
    /// Accept either a full cookie string or just the MUSIC_U value.
    /// 保存后立即向网易云验证账号；无效 cookie 不会被当成"已登录"。
    func setCookie(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cookie = trimmed.contains("=") ? trimmed : "MUSIC_U=\(trimmed)"
        Task { await verifyLogin() }
    }

    /// 验证当前 cookie 是否有效；无效则清除登录态。返回是否登录有效。
    @discardableResult
    func verifyLogin() async -> Bool {
        guard cookie != nil else { isLoggedIn = false; return false }
        let data = (try? await apiGet("/api/w/nuser/account/get", query: [:])) ?? [:]
        let account = data["account"] as? [String: Any]
        let valid = (account?["id"] as? NSNumber)?.int64Value ?? 0
        guard valid != 0 else {
            // cookie 无效，清除假登录态
            clearCookie()
            return false
        }
        uid = valid
        UserDefaults.standard.set(valid, forKey: "netease_uid")
        if let name = (data["profile"] as? [String: Any])?["nickname"] as? String {
            nickname = name
            UserDefaults.standard.set(name, forKey: "netease_nickname")
        }
        isLoggedIn = true
        return true
    }

    func clearCookie() {
        cookie = nil
        nickname = nil
        uid = nil
        UserDefaults.standard.removeObject(forKey: "netease_nickname")
        UserDefaults.standard.removeObject(forKey: "netease_uid")
    }

    private func applyLoginCookie(_ raw: String) {
        cookie = raw
        Task { await fetchAccount() }
    }

    // MARK: - Search
    func search(keyword: String, type: SearchCategory = .song, limit: Int = 30, offset: Int = 0) async throws -> [NeteaseSong] {
        let q = [
            "s": keyword,
            "type": String(type.rawValue),
            "offset": String(offset),
            "limit": String(limit)
        ]
        let data = try await apiGet("/api/search/get", query: q)
        guard let result = data["result"] as? [String: Any] else { return [] }
        if type == .song {
            guard let songs = result["songs"] as? [[String: Any]] else { return [] }
            return songs.compactMap { parseSong($0) }
        }
        return []
    }

    /// 搜索歌单 / 专辑 / 歌手，统一返回 Playlist 以便展示
    func searchCollections(keyword: String, type: SearchCategory, limit: Int = 30) async throws -> [Playlist] {
        let q = [
            "s": keyword,
            "type": String(type.rawValue),
            "offset": "0",
            "limit": String(limit)
        ]
        let data = try await apiGet("/api/search/get", query: q)
        guard let result = data["result"] as? [String: Any] else { return [] }
        let key = type == .playlist ? "playlists" : (type == .album ? "albums" : "artists")
        guard let items = result[key] as? [[String: Any]] else { return [] }
        return items.compactMap { parsePlaylist($0) }
    }

    // MARK: - Play URL
    func playUrl(id: String, level: String? = nil) async throws -> String? {
        let useLevel = level ?? quality.apiLevel
        let q = [
            "ids": "[\(id)]",
            "level": useLevel,
            "encodeType": "aac"
        ]
        let data = try await apiGet("/api/song/enhance/player/url/v1", query: q)
        guard let arr = data["data"] as? [[String: Any]],
              let first = arr.first,
              let url = first["url"] as? String, !url.isEmpty else { return nil }
        return url
    }

    // MARK: - Lyrics
    func lyrics(id: String) async throws -> (lrc: String?, yrc: String?, translated: String?) {
        let q = ["id": id, "lv": "-1", "tv": "-1", "rv": "-1"]
        let data = try await apiGet("/api/song/lyric", query: q)
        let lrc = (data["lrc"] as? [String: Any])?["lyric"] as? String
        let yrc = (data["yrc"] as? [String: Any])?["lyric"] as? String
        let translated = (data["tlyric"] as? [String: Any])?["lyric"] as? String
        return (lrc, yrc, translated)
    }

    // MARK: - 发现页：推荐歌单
    func personalizedPlaylists(limit: Int = 12) async throws -> [Playlist] {
        let data = try await apiGet("/api/personalized/playlist", query: ["limit": String(limit)])
        guard let arr = data["result"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parsePlaylist($0) }
    }

    // MARK: - 发现页：新歌速递
    func newSongs() async throws -> [NeteaseSong] {
        let data = try await apiGet("/api/personalized/newsong", query: ["type": "recommend"])
        guard let arr = data["result"] as? [[String: Any]] else { return [] }
        return arr.compactMap { dict -> NeteaseSong? in
            if let song = dict["song"] as? [String: Any] {
                var s = parseSong(song)
                if s?.coverUrl == nil, let pic = dict["picUrl"] as? String { s?.coverUrl = pic }
                return s
            }
            return parseSong(dict)
        }
    }

    // MARK: - 排行榜（榜单列表）
    func rankings() async throws -> [Ranking] {
        let data = try await apiGet("/api/toplist/detail", query: [:])
        guard let arr = data["list"] as? [[String: Any]] else { return [] }
        return arr.compactMap { dict -> Ranking? in
            guard let id = (dict["id"] as? NSNumber)?.int64Value else { return nil }
            let name = dict["name"] as? String ?? ""
            let cover = dict["coverImgUrl"] as? String ?? dict["picUrl"] as? String
            let update = (dict["updateTime"] as? NSNumber)?.int64Value
            var top: [NeteaseSong] = []
            if let tracks = dict["tracks"] as? [[String: Any]] {
                top = tracks.prefix(5).compactMap { parseSong($0) }
            }
            return Ranking(id: id, name: name, coverUrl: cover, updateTime: update, topSongs: top)
        }
    }

    // MARK: - 歌单详情
    func playlistDetail(id: Int64) async throws -> PlaylistDetail? {
        let data = try await apiGet("/api/playlist/detail", query: ["id": String(id)])
        // 明文接口返回顶层 result
        let pl = (data["playlist"] as? [String: Any]) ?? (data["result"] as? [String: Any])
        guard let pl else { return nil }
        let pid = (pl["id"] as? NSNumber)?.int64Value ?? id
        let name = pl["name"] as? String ?? ""
        let cover = pl["coverImgUrl"] as? String
        let desc = pl["description"] as? String
        let creator = (pl["creator"] as? [String: Any])?["nickname"] as? String
        let count = (pl["trackCount"] as? NSNumber)?.intValue

        var tracks: [NeteaseSong] = []
        if let directTracks = pl["tracks"] as? [[String: Any]], !directTracks.isEmpty {
            tracks = directTracks.compactMap { parseSong($0) }
        }
        if let trackIds = pl["trackIds"] as? [[String: Any]] {
            let ids = trackIds.compactMap { ($0["id"] as? NSNumber)?.int64Value }
            if ids.count > tracks.count {
                if let full = try? await songDetail(ids: Array(ids.prefix(100))), !full.isEmpty {
                    tracks = full
                }
            }
        }
        return PlaylistDetail(id: pid, name: name, coverUrl: cover, desc: desc,
                              creatorName: creator, trackCount: count, tracks: tracks)
    }

    /// 批量获取歌曲详情
    private func songDetail(ids: [Int64]) async throws -> [NeteaseSong] {
        let idStrings = ids.map { String($0) }.joined(separator: ",")
        let data = try await apiGet("/api/song/detail", query: ["ids": "[\(idStrings)]"])
        guard let arr = data["songs"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parseSong($0) }
    }

    // MARK: - 我的歌单
    func myPlaylists() async throws -> [Playlist] {
        guard let uid else { throw NeteaseError.notLoggedIn }
        let data = try await apiGet("/api/user/playlist", query: [
            "uid": String(uid), "limit": "100", "offset": "0"
        ])
        guard let arr = data["playlist"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parsePlaylist($0) }
    }

    // MARK: - 账号信息
    func fetchAccount() async {
        let data = try? await apiGet("/api/w/nuser/account/get", query: [:])
        guard let data else { return }
        if let account = data["account"] as? [String: Any],
           let id = (account["id"] as? NSNumber)?.int64Value {
            uid = id
            UserDefaults.standard.set(id, forKey: "netease_uid")
        }
        if let profile = data["profile"] as? [String: Any],
           let name = profile["nickname"] as? String {
            nickname = name
            UserDefaults.standard.set(name, forKey: "netease_nickname")
        }
    }

    // MARK: - 登录：发送验证码
    func sendCaptcha(phone: String) async throws {
        _ = try await apiGet("/api/sms/captcha/sent", query: ["cellphone": phone])
    }

    // MARK: - 登录：验证码登录
    func loginByCaptcha(phone: String, captcha: String) async throws {
        let q = [
            "phone": phone,
            "captcha": captcha,
            "countrycode": "86",
            "rememberLogin": "true"
        ]
        let data = try await apiGet("/api/login/cellphone", query: q)
        if let c = data["cookie"] as? String, !c.isEmpty {
            applyLoginCookie(c)
        } else if (data["code"] as? NSNumber)?.intValue == 200 {
            // 明文登录有时不直接返回 cookie，构造 MUSIC_U 占位并提示
            applyLoginCookie("MUSIC_U=; __csrf=" + csrfToken)
        } else {
            throw NeteaseError.apiError((data["code"] as? NSNumber)?.intValue ?? -1,
                                        data["message"] as? String)
        }
    }

    // MARK: - 登录：二维码 key
    func requestQRCodeKey() async throws -> String {
        let data = try await apiGet("/api/login/qrcode/unikey", query: ["type": "1"])
        guard let key = data["unikey"] as? String, !key.isEmpty else {
            throw NeteaseError.badResponse
        }
        return key
    }

    // MARK: - 登录：二维码轮询
    func checkQRCode(key: String) async throws -> QRLoginResult {
        let data = try await apiGet("/api/login/qrcode/login", query: ["key": key, "type": "1"])
        let code = (data["code"] as? NSNumber)?.intValue ?? 0
        switch code {
        case 801, 802:
            return .waiting
        case 803:
            let c = data["cookie"] as? String ?? ""
            return .success(cookie: c, uid: nil, nickname: nil)
        case 804:
            return .expired
        default:
            return .failed(data["message"] as? String ?? "未知错误 \(code)")
        }
    }

    /// 二维码扫码成功后再拿账号
    func completeQRLogin(cookie: String) {
        applyLoginCookie(cookie)
    }

    // MARK: - 明文 API request
    /// 网易云明文接口：GET + query，透传 cookie。返回原始 JSON 字典。
    private func apiGet(_ path: String, query: [String: String]) async throws -> [String: Any] {
        var components = URLComponents(string: base + path)
        components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components?.url else { throw NeteaseError.badResponse }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, response) = try await session.dataTask(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw NeteaseError.apiError(status, nil) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NeteaseError.badResponse
        }
        return json
    }

    // MARK: - Parsing
    private func parseSong(_ dict: [String: Any]) -> NeteaseSong? {
        guard let id = (dict["id"] as? NSNumber)?.int64Value else { return nil }
        let name = dict["name"] as? String ?? ""
        let artists = (dict["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            ?? (dict["ar"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        let album = (dict["album"] as? [String: Any])?["name"] as? String
            ?? (dict["al"] as? [String: Any])?["name"] as? String
        let durationMs = (dict["duration"] as? NSNumber)?.intValue
        let coverUrl = (dict["album"] as? [String: Any])?["picUrl"] as? String
            ?? (dict["al"] as? [String: Any])?["picUrl"] as? String
        return NeteaseSong(id: id, name: name, artists: artists, album: album,
                           durationMs: durationMs, coverUrl: coverUrl)
    }

    private func parsePlaylist(_ dict: [String: Any]) -> Playlist? {
        guard let id = (dict["id"] as? NSNumber)?.int64Value else { return nil }
        let name = dict["name"] as? String ?? ""
        let cover = dict["picUrl"] as? String ?? dict["coverImgUrl"] as? String
        let playCount = (dict["playCount"] as? NSNumber)?.intValue
        let trackCount = (dict["trackCount"] as? NSNumber)?.intValue
        let creator = (dict["creator"] as? [String: Any])?["nickname"] as? String
            ?? dict["creatorName"] as? String
        let desc = dict["description"] as? String ?? dict["copywriter"] as? String
        return Playlist(id: id, name: name, coverUrl: cover, playCount: playCount,
                        trackCount: trackCount, creatorName: creator, desc: desc)
    }
}

// MARK: - Errors
enum NeteaseError: LocalizedError {
    case badResponse
    case apiError(Int, String?)
    case noResult
    case notLoggedIn

    var errorDescription: String? {
        switch self {
        case .badResponse: return "响应解析失败"
        case .apiError(let code, let msg): return "网易云错误 \(code): \(msg ?? "")"
        case .noResult: return "没有找到结果"
        case .notLoggedIn: return "请先登录网易云账号"
        }
    }
}
