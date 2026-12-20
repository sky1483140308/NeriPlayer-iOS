import Foundation
import CommonCrypto
import Security

// MARK: - Minimal big-endian hex helper
extension Data {
    init(hex: String) {
        let hex = hex.isEmpty ? "0" : hex
        var data = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            let byte = String(hex[index..<next])
            data.append(UInt8(byte, radix: 16) ?? 0)
            index = next
        }
        self = data
    }
}

// MARK: - weapi crypto
/// Standard NetEase Cloud Music weapi encryption: double AES-CBC + RSA.
enum NeteaseCrypto {
    private static let aesKey = "0CoJUm6Qyw8W8jud"
    private static let iv = "0102030405060708"
    private static let modulus = "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"
    private static let pubKey = "010001"
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    static func encrypt(_ params: [String: Any]) -> (params: String, encSecKey: String)? {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: params),
              let jsonString = String(data: jsonData, encoding: .utf8) else { return nil }

        let secretKey = String((0..<16).map { _ in alphabet.randomElement()! })
        guard let first = aesEncrypt(jsonString, key: aesKey),
              let second = aesEncrypt(first, key: secretKey),
              let encSecKey = rsaEncrypt(String(secretKey.reversed())) else { return nil }
        return (second, encSecKey)
    }

    private static func aesEncrypt(_ text: String, key: String) -> String? {
        guard let keyData = key.data(using: .utf8),
              let plain = text.data(using: .utf8) else { return nil }
        let ivBytes = Array(iv.utf8)
        let keyBytes = Array(keyData)
        let plainBytes = Array(plain)

        let cryptLength = plainBytes.count + kCCBlockSizeAES128
        var cryptData = [UInt8](repeating: 0, count: cryptLength)
        var numBytesEncrypted = 0

        let status = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionPKCS7Padding),
            keyBytes, keyBytes.count,
            ivBytes,
            plainBytes, plainBytes.count,
            &cryptData, cryptLength,
            &numBytesEncrypted
        )
        guard status == kCCSuccess else { return nil }
        return Data(cryptData.prefix(numBytesEncrypted)).base64EncodedString()
    }

    private static func rsaEncrypt(_ text: String) -> String? {
        guard let key = publicKey(),
              let data = text.data(using: .utf8),
              let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, data as CFData, nil) else { return nil }
        return (encrypted as Data).map { String(format: "%02x", $0) }.joined()
    }

    private static func publicKey() -> SecKey? {
        let modData = Data(hex: modulus)
        let expData = Data(hex: pubKey)
        let der = derSequence(derInteger(modData) + derInteger(expData))
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic,
            kSecAttrKeySizeInBits: 2048,
            kSecAttrIsPermanent: false
        ]
        return SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil)
    }

    private static func derLength(_ length: Int) -> Data {
        if length < 128 { return Data([UInt8(length)]) }
        if length < 256 { return Data([0x81, UInt8(length)]) }
        return Data([0x82, UInt8(length >> 8), UInt8(length & 0xff)])
    }

    private static func derInteger(_ value: Data) -> Data {
        var body = value
        if let first = body.first, first & 0x80 != 0 {
            body = Data([0x00]) + body
        }
        return Data([0x02]) + derLength(body.count) + body
    }

    private static func derSequence(_ body: Data) -> Data {
        Data([0x30]) + derLength(body.count) + body
    }
}

// MARK: - Models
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

// MARK: - API client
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
    func setCookie(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cookie = trimmed.contains("=") ? trimmed : "MUSIC_U=\(trimmed)"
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
        // 登录成功后拉取账号信息
        Task { await fetchAccount() }
    }

    // MARK: - Search
    func search(keyword: String, type: SearchCategory = .song, limit: Int = 30, offset: Int = 0) async throws -> [NeteaseSong] {
        let params: [String: Any] = [
            "s": keyword,
            "type": type.rawValue,
            "offset": offset,
            "limit": limit,
            "csrf_token": csrfToken
        ]
        let data = try await weapi(path: "/weapi/search/get", params: params)
        guard let result = data["result"] as? [String: Any] else { return [] }
        if type == .song {
            guard let songs = result["songs"] as? [[String: Any]] else { return [] }
            return songs.compactMap { parseSong($0) }
        }
        return []
    }

    /// 搜索歌单 / 专辑 / 歌手，统一返回 Playlist 以便展示
    func searchCollections(keyword: String, type: SearchCategory, limit: Int = 30) async throws -> [Playlist] {
        let params: [String: Any] = [
            "s": keyword, "type": type.rawValue, "offset": 0, "limit": limit,
            "csrf_token": csrfToken
        ]
        let data = try await weapi(path: "/weapi/search/get", params: params)
        guard let result = data["result"] as? [String: Any] else { return [] }
        let key = type == .playlist ? "playlists" : (type == .album ? "albums" : "artists")
        guard let items = result[key] as? [[String: Any]] else { return [] }
        return items.compactMap { parsePlaylist($0) }
    }

    // MARK: - Play URL
    func playUrl(id: String, level: String? = nil) async throws -> String? {
        let useLevel = level ?? quality.apiLevel
        let params: [String: Any] = [
            "ids": "[\(id)]",
            "level": useLevel,
            "encodeType": "aac",
            "csrf_token": csrfToken
        ]
        let data = try await weapi(path: "/weapi/song/enhance/player/url/v1", params: params)
        guard let arr = data["data"] as? [[String: Any]],
              let first = arr.first,
              let url = first["url"] as? String, !url.isEmpty else { return nil }
        return url
    }

    // MARK: - Lyrics
    func lyrics(id: String) async throws -> (lrc: String?, yrc: String?, translated: String?) {
        let params: [String: Any] = [
            "id": id, "lv": -1, "tv": -1, "rv": -1, "csrf_token": csrfToken
        ]
        let data = try await weapi(path: "/weapi/song/lyric", params: params)
        let lrcObj = data["lrc"] as? [String: Any]
        let yrcObj = data["yrc"] as? [String: Any]
        let tlyricObj = data["tlyric"] as? [String: Any]
        let lrc = lrcObj?["lyric"] as? String
        let yrc = yrcObj?["lyric"] as? String
        let translated = tlyricObj?["lyric"] as? String
        return (lrc, yrc, translated)
    }

    // MARK: - 发现页：推荐歌单（当前有效路径）
    func personalizedPlaylists(limit: Int = 12) async throws -> [Playlist] {
        let params: [String: Any] = ["limit": limit, "csrf_token": csrfToken]
        let data = try await weapi(path: "/weapi/personalized/playlist", params: params)
        guard let arr = data["result"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parsePlaylist($0) }
    }

    // MARK: - 发现页：新歌速递（type 需为 "recommend"）
    func newSongs() async throws -> [NeteaseSong] {
        let params: [String: Any] = ["type": "recommend", "csrf_token": csrfToken]
        let data = try await weapi(path: "/weapi/personalized/newsong", params: params)
        guard let arr = data["result"] as? [[String: Any]] else { return [] }
        return arr.compactMap { dict -> NeteaseSong? in
            if let song = dict["song"] as? [String: Any] {
                var s = parseSong(song)
                // 新歌封可能在顶层 picUrl
                if s?.coverUrl == nil, let pic = dict["picUrl"] as? String { s?.coverUrl = pic }
                return s
            }
            return parseSong(dict)
        }
    }

    // MARK: - 排行榜（榜单列表）
    func rankings() async throws -> [Ranking] {
        let params: [String: Any] = ["csrf_token": csrfToken]
        let data = try await weapi(path: "/weapi/toplist/detail", params: params)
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

    // MARK: - 歌单详情（当前有效路径 /weapi/v3/playlist/detail）
    func playlistDetail(id: Int64) async throws -> PlaylistDetail? {
        let params: [String: Any] = ["id": id, "n": 100, "s": 0, "csrf_token": csrfToken]
        let data = try await weapi(path: "/weapi/v3/playlist/detail", params: params)
        guard let pl = data["playlist"] as? [String: Any] else { return nil }
        let pid = (pl["id"] as? NSNumber)?.int64Value ?? id
        let name = pl["name"] as? String ?? ""
        let cover = pl["coverImgUrl"] as? String
        let desc = pl["description"] as? String
        let creator = (pl["creator"] as? [String: Any])?["nickname"] as? String
        let count = (pl["trackCount"] as? NSNumber)?.intValue

        var tracks: [NeteaseSong] = []
        // 优先用 playlist.tracks（详情接口自带前若干首，稳定）
        if let directTracks = pl["tracks"] as? [[String: Any]], !directTracks.isEmpty {
            tracks = directTracks.compactMap { parseSong($0) }
        }
        // 若 trackIds 更多，尝试批量补全（失败则保留 tracks 预览，不空壳）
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

    /// 批量获取歌曲详情：ids 为 "[1,2,3]"，c 为 '[{"id":1},...]'
    private func songDetail(ids: [Int64]) async throws -> [NeteaseSong] {
        let idStrings = ids.map { String($0) }.joined(separator: ",")
        let cArray = ids.map { ["id": $0] }
        let cString = (try? JSONSerialization.data(withJSONObject: cArray))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let params: [String: Any] = [
            "ids": "[\(idStrings)]",
            "c": cString,
            "csrf_token": csrfToken
        ]
        let data = try await weapi(path: "/weapi/v3/song/detail", params: params)
        guard let arr = data["songs"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parseSong($0) }
    }

    // MARK: - 我的歌单
    func myPlaylists() async throws -> [Playlist] {
        guard let uid else { throw NeteaseError.notLoggedIn }
        let params: [String: Any] = [
            "uid": uid, "limit": 100, "offset": 0, "csrf_token": csrfToken
        ]
        let data = try await weapi(path: "/weapi/user/playlist", params: params)
        guard let arr = data["playlist"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parsePlaylist($0) }
    }

    // MARK: - 账号信息
    func fetchAccount() async {
        let params: [String: Any] = ["csrf_token": csrfToken]
        if let data = try? await weapi(path: "/weapi/w/nuser/account/get", params: params) {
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
    }

    // MARK: - 登录：发送验证码
    func sendCaptcha(phone: String) async throws {
        let params: [String: Any] = ["cellphone": phone, "csrf_token": csrfToken]
        _ = try await weapi(path: "/weapi/sms/captcha/sent", params: params)
    }

    // MARK: - 登录：验证码登录
    func loginByCaptcha(phone: String, captcha: String) async throws {
        let params: [String: Any] = [
            "phone": phone,
            "captcha": captcha,
            "countrycode": "86",
            "rememberLogin": true,
            "csrf_token": csrfToken
        ]
        let data = try await weapi(path: "/weapi/login/cellphone", params: params)
        if let c = data["cookie"] as? String, !c.isEmpty {
            applyLoginCookie(c)
        } else {
            throw NeteaseError.apiError(-1, "登录未返回 Cookie")
        }
    }

    // MARK: - 登录：二维码 key
    func requestQRCodeKey() async throws -> String {
        let params: [String: Any] = ["type": 1, "csrf_token": csrfToken]
        let data = try await weapi(path: "/weapi/login/qrcode/unikey", params: params)
        guard let key = data["unikey"] as? String, !key.isEmpty else {
            throw NeteaseError.badResponse
        }
        return key
    }

    // MARK: - 登录：二维码轮询
    func checkQRCode(key: String) async throws -> QRLoginResult {
        let params: [String: Any] = ["key": key, "type": 1, "csrf_token": csrfToken]
        let data = try await weapi(path: "/weapi/login/qrcode/login", params: params)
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

    // MARK: - weapi request
    private func weapi(path: String, params: [String: Any]) async throws -> [String: Any] {
        guard let encrypted = NeteaseCrypto.encrypt(params) else { throw NeteaseError.badResponse }
        guard let url = URL(string: base + path) else { throw NeteaseError.badResponse }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com", forHTTPHeaderField: "Referer")

        let body = "params=\(percentEncode(encrypted.params))&encSecKey=\(percentEncode(encrypted.encSecKey))"
        request.httpBody = body.data(using: .utf8)

        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, response) = try await session.dataTask(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw NeteaseError.apiError(status, nil) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NeteaseError.badResponse
        }
        // 登录类接口 code 非 200 由调用方处理，这里只拦截通用错误
        if let code = json["code"] as? Int, code == 301 || code == 302 {
            throw NeteaseError.apiError(code, json["message"] as? String)
        }
        return json
    }

    private func percentEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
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
