import Foundation
import CommonCrypto
import Security

// MARK: - 远端歌单 / 专辑（对齐安卓 PlaylistSummary / AlbumSummary / NeteaseRemotePlaylist）
struct RemotePlaylist: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let coverUrl: String?
    let playCount: Int64
    let trackCount: Int
    let creatorID: Int64
    let specialType: Int
    let subscribed: Bool
    var isLiked: Bool { specialType == 5 }

    init?(dict: [String: Any], currentUID: Int64) {
        let rawID = (dict["id"] as? NSNumber)?.int64Value ?? Int64(dict["id"] as? String ?? "")
        guard let id = rawID, id > 0 else { return nil }
        self.id = id
        name = dict["name"] as? String ?? "未命名歌单"
        // 安卓 `toNeteaseLibraryPlaylist`：封面统一 http -> https
        coverUrl = (dict["coverImgUrl"] as? String)?
            .replacingOccurrences(of: "http://", with: "https://")
        playCount = (dict["playCount"] as? NSNumber)?.int64Value
            ?? Int64(dict["playCount"] as? String ?? "") ?? 0
        trackCount = (dict["trackCount"] as? NSNumber)?.intValue ?? 0
        let creator = dict["creator"] as? [String: Any]
        creatorID = (creator?["userId"] as? NSNumber)?.int64Value ?? currentUID
        specialType = (dict["specialType"] as? NSNumber)?.intValue ?? 0
        subscribed = (dict["subscribed"] as? Bool) ?? false
    }

    /// 安卓 `getUserCreatedPlaylists` 的判定：creatorId == uid || !subscribed
    func isCreated(by uid: Int64) -> Bool { creatorID == uid || !subscribed }
}

/// 收藏专辑（对齐安卓 AlbumSummary / parseNeteaseLibraryAlbums）。
struct RemoteAlbum: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let coverUrl: String?
    let size: Int
}

struct RemotePlaylistDetail: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let coverUrl: String?
    let trackIds: [Int64]
    let tracks: [NeteaseSong]
}

// MARK: - Song model
struct NeteaseSong: Codable, Identifiable, Hashable, Sendable {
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

// MARK: - 播放地址解析结果（对齐原版 NeteasePlaybackResponseParser）
enum NeteasePlaybackFailureReason: Equatable, Sendable {
    case noPermission
    case noPlayUrl
    case unknown
}

struct NeteasePlaybackStream {
    let url: String
    let level: String?
    let type: String?
    let bitrateKbps: Int?
    let isPreview: Bool
}

enum NeteasePlaybackAttempt {
    case success(NeteasePlaybackStream)
    case requiresLogin
    case failure(NeteasePlaybackFailureReason, requiresPurchase: Bool)
}

// MARK: - weapi crypto (double AES-CBC + RSA)
/// 仅用于必须走 weapi 的接口（例如验证码登录）；网易云 2026-12 已对验证码登录加风控，
/// 常规数据接口全部走明文 `/api/*` GET。
private extension Data {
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

private enum NeteaseCrypto {
    private static let aesKey = "0CoJUm6Qyw8W8jud"
    private static let iv = "0102030405060708"
    private static let modulus = "00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7"
    private static let pubKey = "010001"
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    static func md5Hex(_ text: String) -> String {
        guard let data = text.data(using: .utf8) else { return "" }
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        data.withUnsafeBytes { _ = CC_MD5($0.baseAddress, CC_LONG(data.count), &digest) }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// EAPI：AES/ECB/PKCS7 + 固定 key `e82ckenh8dichen8`，输出大写 hex。
    private static func aesECBHex(_ text: String, key: String) -> String? {
        guard let keyData = key.data(using: .utf8),
              let plain = text.data(using: .utf8) else { return nil }
        let keyBytes = Array(keyData)
        let plainBytes = Array(plain)
        let cryptLength = plainBytes.count + kCCBlockSizeAES128
        var cryptData = [UInt8](repeating: 0, count: cryptLength)
        var numBytesEncrypted = 0
        let status = CCCrypt(
            CCOperation(kCCEncrypt),
            CCAlgorithm(kCCAlgorithmAES),
            CCOptions(kCCOptionECBMode | kCCOptionPKCS7Padding),
            keyBytes, keyBytes.count,
            nil,
            plainBytes, plainBytes.count,
            &cryptData, cryptLength,
            &numBytesEncrypted
        )
        guard status == kCCSuccess else { return nil }
        return Data(cryptData.prefix(numBytesEncrypted)).map { String(format: "%02X", $0) }.joined()
    }

    /// 对齐安卓 `NeteaseCrypto.eApiEncrypt`：
    /// message = "<apiPath>-36cd479b6b5-<json>-36cd479b6b5-<md5(nobody+apiPath+use+json+md5forencrypt)>"，
    /// 其中 apiPath 把 URL 路径里的 `/eapi` 换成 `/api`。
    static func eapiEncrypt(path: String, params: [String: Any]) -> String? {
        guard let jsonData = try? JSONSerialization.data(withJSONObject: params, options: [.sortedKeys]),
              let json = String(data: jsonData, encoding: .utf8) else { return nil }
        let apiPath = path.replacingOccurrences(of: "/eapi", with: "/api")
        let digest = md5Hex("nobody\(apiPath)use\(json)md5forencrypt")
        let message = "\(apiPath)-36cd479b6b5-\(json)-36cd479b6b5-\(digest)"
        return aesECBHex(message, key: "e82ckenh8dichen8")
    }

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

// MARK: - API client
/// 网易云数据层（2026-12 校准，对齐安卓原版 NeriPlayer 的登录方式）
///
/// 明文 GET 接口（当前稳定可用）：
///   /api/personalized/playlist          推荐歌单
///   /api/personalized/newsong           新歌速递
///   /api/toplist/detail                 排行榜
///   /api/playlist/detail                歌单 / 雷达歌单详情
///   /api/playlist/list                  分类歌单（探索页）
///   /api/cloudsearch/pc                 搜索（带封面、歌手、专辑、歌单）
///   /api/v1/discovery/recommend/songs   每日推荐（需登录）
///   /api/v1/radio/get                   私人漫游（可匿名）
///   /api/song/enhance/player/url/v1     播放地址（需登录）
///   /api/song/lyric                     歌词
///   /api/login/qrcode/unikey           二维码 key
///   /api/login/qrcode/client/login     二维码轮询（801/802/803/800）
///
/// 登录方式（与安卓原版一致，网易云已直接拦截明文验证码登录 401 ENC）：
///   1) WebView 网页登录 https://music.163.com/m/login（手机号验证码/一键登录），捕获 MUSIC_U
///   2) App 扫码登录
///   3) 手动粘贴 Cookie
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

    /// 雷达歌单（对齐安卓原版 NeteaseRadarPlaylistDefinitions）
    static let radarDefinitions: [(id: Int64, name: String)] = [
        (5_320_167_908, "时光雷达"),
        (5_362_359_247, "宝藏雷达"),
        (5_300_458_264, "新歌雷达"),
        (5_327_906_368, "乐迷雷达"),
        (5_341_776_086, "神秘雷达")
    ]

    /// 首页占位用的默认雷达歌单（封面加载后替换）
    static let radarDefaults: [Playlist] = radarDefinitions.map {
        Playlist(id: $0.id, name: $0.name, coverUrl: nil, playCount: nil,
                 trackCount: nil, creatorName: "私人雷达", desc: nil)
    }

    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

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

    // MARK: - Helpers
    private func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    private func int64Value(_ any: Any?) -> Int64? {
        if let n = any as? NSNumber { return n.int64Value }
        if let s = any as? String { return Int64(s) }
        return nil
    }

    private func intValue(_ any: Any?) -> Int? {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) }
        return nil
    }

    private func message(_ json: [String: Any]) -> String? {
        if let m = json["message"] as? String, !m.isEmpty { return m }
        if let m = json["msg"] as? String, !m.isEmpty { return m }
        return nil
    }

    /// 把任意形式的 Cookie（完整 header / 换行分隔 / JSON 风格）规范成 `k=v; k2=v2`
    func normalizedCookie(_ raw: String) -> String {
        var seen = Set<String>()
        var pairs: [(String, String)] = []
        let cleaned = raw.replacingOccurrences(of: "\r", with: "\n")
        let parts = cleaned.split(separator: ";").flatMap { $0.split(separator: "\n") }
        for part in parts {
            let s = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = s.firstIndex(of: "=") else { continue }
            let key = s[..<eq].trimmingCharacters(in: .whitespaces)
            let val = s[s.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.contains(" "), !val.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            pairs.append((key, val))
        }
        return pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "; ")
    }

    /// 从登录响应里提取带 MUSIC_U 的 Cookie 字符串
    private func extractCookieString(json: [String: Any], response: HTTPURLResponse?) -> String? {
        if let raw = json["cookie"] as? String, raw.contains("MUSIC_U") {
            return normalizedCookie(raw)
        }
        if let response, let url = response.url {
            let headers = response.allHeaderFields.reduce(into: [String: String]()) { acc, item in
                if let k = item.key as? String, let v = item.value as? String {
                    acc[k] = v
                }
            }
            var merged = normalizedCookie(cookie ?? "")
            let parsed = HTTPCookie.cookies(withResponseHeaderFields: headers, for: url)
            var map: [String: String] = [:]
            for c in parsed where c.value.isEmpty == false { map[c.name] = c.value }
            // 手工解析（部分响应头 key 大小写 / 合并情况不同）
            for (k, v) in headers where k.lowercased() == "set-cookie" {
                for chunk in v.components(separatedBy: ",") {
                    let first = chunk.split(separator: ";").first.map(String.init) ?? ""
                    let kv = first.split(separator: "=", maxSplits: 1)
                    if kv.count == 2 {
                        let name = kv[0].trimmingCharacters(in: .whitespaces)
                        let value = kv[1].trimmingCharacters(in: .whitespaces)
                        if !name.isEmpty, !value.isEmpty, !["expires", "path", "domain", "max-age"].contains(name.lowercased()) {
                            map[name] = value
                        }
                    }
                }
            }
            if let m = map["MUSIC_U"], !m.isEmpty {
                let extra = map.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; ")
                let both = merged.isEmpty ? extra : extra + "; " + merged
                return normalizedCookie(both)
            }
        }
        return nil
    }

    // MARK: - Cookie management
    /// Accept either a full cookie string or just the MUSIC_U value.
    /// 保存后立即向网易云验证账号；无效 cookie 不会被当成"已登录"。
    func setCookie(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        cookie = trimmed.contains("=") ? normalizedCookie(trimmed) : "MUSIC_U=\(trimmed)"
        Task { await verifyLogin() }
    }

    /// 登录页/设置页统一入口：保存 Cookie 并验证账号，返回是否有效。
    @discardableResult
    func loginWithCookie(_ raw: String) async -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        cookie = trimmed.contains("=") ? normalizedCookie(trimmed) : "MUSIC_U=\(trimmed)"
        let ok = await verifyLogin()
        if !ok { clearCookie() }
        return ok
    }

    /// 校验当前 cookie 是否有效；无效则清除登录态。返回是否登录有效。
    @discardableResult
    func verifyLogin() async -> Bool {
        guard cookie != nil else { isLoggedIn = false; return false }
        do {
            let data = try await apiGet("/api/w/nuser/account/get", query: ["timestamp": "\(nowMs())"])
            let account = data["account"] as? [String: Any]
            let valid = int64Value(account?["id"]) ?? 0
            guard valid != 0 else {
                clearCookie()
                return false
            }
            uid = valid
            UserDefaults.standard.set(valid, forKey: "netease_uid")
            if let name = (data["profile"] as? [String: Any])?["nickname"] as? String, !name.isEmpty {
                nickname = name
                UserDefaults.standard.set(name, forKey: "netease_nickname")
            }
            isLoggedIn = true
            return true
        } catch {
            // 网络异常时不误删已保存的 Cookie
            return false
        }
    }

    func clearCookie() {
        cookie = nil
        nickname = nil
        uid = nil
        UserDefaults.standard.removeObject(forKey: "netease_nickname")
        UserDefaults.standard.removeObject(forKey: "netease_uid")
    }

    private func applyLoginCookie(_ raw: String) {
        cookie = normalizedCookie(raw)
        Task { await verifyLogin() }
    }

    // MARK: - Search（cloudsearch/pc：带封面/歌手/专辑/歌单）
    func search(keyword: String, type: SearchCategory = .song, limit: Int = 30, offset: Int = 0) async throws -> [NeteaseSong] {
        guard type == .song else { return [] }
        let data = try await apiGet("/api/cloudsearch/pc", query: [
            "s": keyword, "type": "1", "limit": String(limit), "offset": String(offset),
            "timestamp": "\(nowMs())"
        ])
        let code = intValue(data["code"]) ?? 200
        guard code == 200 else { throw NeteaseError.apiError(code, message(data)) }
        guard let result = data["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]] else { return [] }
        return songs.compactMap { parseSong($0) }
    }

    /// 搜索歌单 / 专辑 / 歌手，统一返回 Playlist 以便展示
    func searchCollections(keyword: String, type: SearchCategory, limit: Int = 30) async throws -> [Playlist] {
        let data = try await apiGet("/api/cloudsearch/pc", query: [
            "s": keyword, "type": String(type.rawValue), "limit": String(limit), "offset": "0",
            "timestamp": "\(nowMs())"
        ])
        let code = intValue(data["code"]) ?? 200
        guard code == 200 else { throw NeteaseError.apiError(code, message(data)) }
        guard let result = data["result"] as? [String: Any] else { return [] }
        switch type {
        case .playlist:
            let arr = result["playlists"] as? [[String: Any]] ?? []
            return arr.compactMap { parsePlaylist($0) }
        case .album:
            let arr = result["albums"] as? [[String: Any]] ?? []
            return arr.compactMap { dict -> Playlist? in
                guard let id = int64Value(dict["id"]) else { return nil }
                let name = (dict["name"] as? String ?? "").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                let pic = dict["picUrl"] as? String
                let artist = (dict["artist"] as? [String: Any])?["name"] as? String
                let count = intValue(dict["size"])
                return Playlist(id: id, name: name, coverUrl: pic, playCount: nil,
                                trackCount: count, creatorName: artist,
                                desc: (dict["company"] as? String))
            }
        case .artist:
            let arr = result["artists"] as? [[String: Any]] ?? []
            return arr.compactMap { dict -> Playlist? in
                guard let id = int64Value(dict["id"]) else { return nil }
                let name = (dict["name"] as? String ?? "").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                let pic = dict["picUrl"] as? String ?? dict["img1v1Url"] as? String
                let alias = (dict["alias"] as? [String])?.first
                return Playlist(id: id, name: name, coverUrl: pic, playCount: nil,
                                trackCount: nil, creatorName: alias, desc: nil)
            }
        default:
            return []
        }
    }

    // MARK: - Play URL（对齐原版 NeteasePlaybackUrls / NeteasePlaybackResponseParser）
    /// 原版音质降级顺序：从用户所选音质起逐级向下尝试。
    static let qualityFallbackOrder: [String] = [
        "jymaster", "sky", "jyeffect", "hires", "lossless", "exhigh", "higher", "standard"
    ]

    static func qualityCandidates(preferred: String) -> [String] {
        let normalized = preferred.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let q = normalized.isEmpty ? "exhigh" : normalized
        if let idx = qualityFallbackOrder.firstIndex(of: q) {
            return Array(qualityFallbackOrder[idx...])
        }
        var out: [String] = []
        for item in [q, "exhigh", "standard"] where !out.contains(item) { out.append(item) }
        return out
    }

    /// 单次解析 `/api/song/enhance/player/url/v1`。
    /// 业务结果（含 301 需要登录、无版权 / 无地址）以 `NeteasePlaybackAttempt` 返回；
    /// 网络 / 响应异常向上抛出，由调用方按瞬时失败重试。
    func fetchPlayback(id: String, level: String) async throws -> NeteasePlaybackAttempt {
        let data = try await apiGet("/api/song/enhance/player/url/v1", query: [
            "ids": "[\(id)]",
            "level": level,
            "encodeType": "aac",
            "timestamp": "\(nowMs())"
        ])
        let code = intValue(data["code"]) ?? -1
        if code == 301 { return .requiresLogin }
        guard code == 200 else { return .failure(.unknown, requiresPurchase: false) }
        guard let obj = Self.extractPlaybackData(data) else {
            return .failure(.noPlayUrl, requiresPurchase: false)
        }
        if let url = Self.cleanPlaybackString(obj["url"]), !url.isEmpty {
            let stream = NeteasePlaybackStream(
                url: url,
                level: Self.cleanPlaybackString(obj["level"]),
                type: Self.cleanPlaybackString(obj["type"]),
                bitrateKbps: Self.playbackBitrateKbps(obj),
                isPreview: Self.hasPreviewInfo(obj)
            )
            return .success(stream)
        }
        return Self.classifyPlaybackFailure(obj)
    }

    static func extractPlaybackData(_ data: [String: Any]) -> [String: Any]? {
        if let obj = data["data"] as? [String: Any] { return obj }
        if let arr = data["data"] as? [[String: Any]] { return arr.first }
        return nil
    }

    /// 只要接口明确给出 `freeTrialInfo`（非 null）就按试听片段处理。
    static func hasPreviewInfo(_ obj: [String: Any]) -> Bool {
        guard let raw = obj["freeTrialInfo"] else { return false }
        return !(raw is NSNull)
    }

    static func classifyPlaybackFailure(_ obj: [String: Any]) -> NeteasePlaybackAttempt {
        let dataCode = intFromAny(obj["code"])
        let privilege = obj["freeTrialPrivilege"] as? [String: Any]
        let cannotListen = intFromAny(privilege?["cannotListenReason"])
        let fee = intFromAny(obj["fee"]) ?? 0
        if dataCode == 404 { return .failure(.noPermission, requiresPurchase: false) }
        if cannotListen == 1 || fee > 0 { return .failure(.noPermission, requiresPurchase: true) }
        return .failure(.noPlayUrl, requiresPurchase: false)
    }

    private static func intFromAny(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private static func cleanPlaybackString(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        let s: String
        if let str = value as? String { s = str } else { s = String(describing: value) }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "null" { return nil }
        return trimmed
    }

    private static func playbackBitrateKbps(_ obj: [String: Any]) -> Int? {
        for key in ["br", "bitrate", "bitrateKbps"] {
            if let raw = intFromAny(obj[key]), raw > 0 {
                let kbps = raw >= 10_000 ? raw / 1_000 : raw
                if kbps > 0 { return kbps }
            }
        }
        return nil
    }

    /// 兼容旧调用：解析到可用地址返回 URL，否则 nil（业务失败不抛错）。
    func playUrl(id: String, level: String? = nil) async throws -> String? {
        let attempt = try await fetchPlayback(id: id, level: level ?? quality.apiLevel)
        if case .success(let stream) = attempt { return stream.url }
        return nil
    }

    // MARK: - Lyrics
    func lyrics(id: String) async throws -> (lrc: String?, yrc: String?, translated: String?) {
        let data = try await apiGet("/api/song/lyric", query: ["id": id, "lv": "-1", "tv": "-1", "rv": "-1"])
        let lrc = (data["lrc"] as? [String: Any])?["lyric"] as? String
        let yrc = (data["yrc"] as? [String: Any])?["lyric"] as? String
        let translated = (data["tlyric"] as? [String: Any])?["lyric"] as? String
        return (lrc, yrc, translated)
    }

    // MARK: - 首页：推荐歌单
    func personalizedPlaylists(limit: Int = 12) async throws -> [Playlist] {
        let data = try await apiGet("/api/personalized/playlist", query: [
            "limit": String(limit), "timestamp": "\(nowMs())"
        ])
        guard let arr = data["result"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parsePlaylist($0) }
    }

    // MARK: - 首页：雷达歌单（私人雷达系列）
    func radarPlaylists() async -> [Playlist] {
        var result: [Playlist] = []
        for def in Self.radarDefinitions {
            if let data = try? await apiGet("/api/playlist/detail", query: ["id": String(def.id)]),
               let pl = (data["result"] as? [String: Any]) ?? (data["playlist"] as? [String: Any]),
               let parsed = parsePlaylist(pl) {
                let name = parsed.name.isEmpty ? def.name : parsed.name
                result.append(Playlist(id: def.id, name: name, coverUrl: parsed.coverUrl,
                                       playCount: nil, trackCount: parsed.trackCount,
                                       creatorName: "私人雷达", desc: parsed.desc))
            } else {
                result.append(Playlist(id: def.id, name: def.name, coverUrl: nil, playCount: nil,
                                       trackCount: nil, creatorName: "私人雷达", desc: nil))
            }
        }
        return result
    }

    // MARK: - 首页：新歌速递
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

    // MARK: - 首页：每日推荐（需登录）
    /// 明文 `/api/v1/discovery/recommend/songs` 返回 `recommend` 数组；
    /// 未登录时返回空数组，登录后返回你的每日推荐。
    func dailyRecommendSongs() async throws -> [NeteaseSong] {
        guard isLoggedIn else { throw NeteaseError.notLoggedIn }
        let data = try await apiGet("/api/v1/discovery/recommend/songs", query: ["timestamp": "\(nowMs())"])
        let code = intValue(data["code"]) ?? 200
        if code != 200 {
            throw NeteaseError.apiError(code, message(data))
        }
        let arr = (data["recommend"] as? [[String: Any]])
            ?? ((data["data"] as? [String: Any])?["dailySongs"] as? [[String: Any]])
            ?? []
        return arr.compactMap { dict -> NeteaseSong? in
            if let song = dict["song"] as? [String: Any] { return parseSong(song) }
            return parseSong(dict)
        }
    }

    // MARK: - 首页：私人漫游 / 私人 FM（可匿名）
    /// 每次 `/api/v1/radio/get` 返回一批歌曲；多次请求合并去重，得到可直接连播的队列。
    func personalFmSongs(maxBatches: Int = 4) async throws -> [NeteaseSong] {
        var result: [NeteaseSong] = []
        var seen = Set<Int64>()
        let batches = max(1, maxBatches)
        for i in 0..<batches {
            let data = try await apiGet("/api/v1/radio/get", query: ["timestamp": "\(nowMs())"])
            let code = intValue(data["code"]) ?? 200
            if code != 200 {
                if result.isEmpty { throw NeteaseError.apiError(code, message(data)) }
                break
            }
            let items = data["data"] as? [[String: Any]] ?? []
            var added = 0
            for dict in items {
                if let s = parseSong(dict), !seen.contains(s.id) {
                    seen.insert(s.id)
                    result.append(s)
                    added += 1
                }
            }
            if items.isEmpty || added == 0 || result.count >= 20 { break }
            if i < batches - 1 {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        return result
    }

    // MARK: - 排行榜（榜单列表）
    func rankings() async throws -> [Ranking] {
        let data = try await apiGet("/api/toplist/detail", query: ["timestamp": "\(nowMs())"])
        guard let arr = data["list"] as? [[String: Any]] else { return [] }
        return arr.compactMap { dict -> Ranking? in
            guard let id = int64Value(dict["id"]) else { return nil }
            let name = dict["name"] as? String ?? ""
            let cover = dict["coverImgUrl"] as? String ?? dict["picUrl"] as? String
            let update = int64Value(dict["updateTime"])
            var top: [NeteaseSong] = []
            if let tracks = dict["tracks"] as? [[String: Any]] {
                top = tracks.prefix(5).compactMap { parseSong($0) }
            }
            return Ranking(id: id, name: name, coverUrl: cover, updateTime: update, topSongs: top)
        }
    }

    // MARK: - 探索页：分类歌单
    func playlistList(cat: String, limit: Int = 20, offset: Int = 0) async throws -> [Playlist] {
        let data = try await apiGet("/api/playlist/list", query: [
            "cat": cat,
            "order": "hot",
            "limit": String(limit),
            "offset": String(offset),
            "total": "true",
            "timestamp": "\(nowMs())"
        ])
        let code = intValue(data["code"]) ?? 200
        guard code == 200 else { throw NeteaseError.apiError(code, message(data)) }
        guard let arr = data["playlists"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parsePlaylist($0) }
    }

    // MARK: - 歌单详情
    func playlistDetail(id: Int64) async throws -> PlaylistDetail? {
        let data = try await apiGet("/api/playlist/detail", query: ["id": String(id), "n": "1000", "s": "0"])
        // 明文接口返回顶层 result
        let pl = (data["playlist"] as? [String: Any]) ?? (data["result"] as? [String: Any])
        guard let pl else { return nil }
        let pid = int64Value(pl["id"]) ?? id
        let name = pl["name"] as? String ?? ""
        let cover = pl["coverImgUrl"] as? String ?? pl["picUrl"] as? String
        let desc = pl["description"] as? String
        let creator = (pl["creator"] as? [String: Any])?["nickname"] as? String
        let count = intValue(pl["trackCount"])

        var tracks: [NeteaseSong] = []
        if let directTracks = pl["tracks"] as? [[String: Any]], !directTracks.isEmpty {
            tracks = directTracks.compactMap { parseSong($0) }
        }
        if let trackIds = pl["trackIds"] as? [[String: Any]] {
            let ids = trackIds.compactMap { int64Value($0["id"]) }
            if ids.count > tracks.count {
                if let full = try? await songDetails(ids: Array(ids.prefix(100))), !full.isEmpty {
                    tracks = full
                }
            }
        }
        return PlaylistDetail(id: pid, name: name, coverUrl: cover, desc: desc,
                              creatorName: creator, trackCount: count, tracks: tracks)
    }

    /// 单曲详情（链接解析用）
    func songDetail(id: Int64) async throws -> NeteaseSong? {
        let data = try await apiGet("/api/song/detail", query: ["ids": "[\(id)]"])
        guard let arr = data["songs"] as? [[String: Any]] else { return nil }
        return arr.compactMap { parseSong($0) }.first
    }

    /// 批量获取歌曲详情
    private func songDetails(ids: [Int64]) async throws -> [NeteaseSong] {
        let idStrings = ids.map { String($0) }.joined(separator: ",")
        let data = try await apiGet("/api/song/detail", query: ["ids": "[\(idStrings)]"])
        guard let arr = data["songs"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parseSong($0) }
    }

    // MARK: - 我的歌单
    func myPlaylists() async throws -> [Playlist] {
        guard let uid else { throw NeteaseError.notLoggedIn }
        let data = try await apiGet("/api/user/playlist", query: [
            "uid": String(uid), "limit": "100", "offset": "0", "timestamp": "\(nowMs())"
        ])
        guard let arr = data["playlist"] as? [[String: Any]] else { return [] }
        return arr.compactMap { parsePlaylist($0) }
    }

    // MARK: - 账号信息
    func fetchAccount() async {
        guard let data = try? await apiGet("/api/w/nuser/account/get", query: [:]) else { return }
        if let account = data["account"] as? [String: Any], let id = int64Value(account["id"]), id != 0 {
            uid = id
            UserDefaults.standard.set(id, forKey: "netease_uid")
        }
        if let profile = data["profile"] as? [String: Any],
           let name = profile["nickname"] as? String, !name.isEmpty {
            nickname = name
            UserDefaults.standard.set(name, forKey: "netease_nickname")
        }
        isLoggedIn = (uid != nil)
    }

    // MARK: - 登录：发送验证码
    func sendCaptcha(phone: String) async throws {
        let data = try await apiGet("/api/sms/captcha/sent", query: ["cellphone": phone, "timestamp": "\(nowMs())"])
        let code = intValue(data["code"]) ?? -1
        if code != 200 {
            throw NeteaseError.apiError(code, message(data) ?? "验证码发送失败")
        }
    }

    // MARK: - 登录：验证码登录（weapi 加密）
    /// 2026-12 起网易云会以 8821 风控要求「切换登录方式」，明文接口返回 401 ENC。
    /// 这里按原版做加密请求；若仍被风控会抛出明确中文提示，引导改用网页/扫码登录。
    func loginByCaptcha(phone: String, captcha: String) async throws {
        let params: [String: Any] = [
            "phone": phone,
            "captcha": captcha,
            "countrycode": "86",
            "rememberLogin": "true",
            "csrf_token": csrfToken
        ]
        let (data, response) = try await weapiRaw(path: "/weapi/login/cellphone", params: params)
        let code = intValue(data["code"]) ?? -1
        if code == 200 {
            if let c = extractCookieString(json: data, response: response), c.contains("MUSIC_U") {
                cookie = c
                let ok = await verifyLogin()
                if !ok {
                    clearCookie()
                    throw NeteaseError.apiError(-1, "登录成功但账号校验失败，请重试")
                }
                return
            }
            throw NeteaseError.apiError(-1, "登录成功但未返回 Cookie，请改用网页登录")
        }
        if [8821, 8810, -462, -460].contains(code) {
            throw NeteaseError.apiError(code, "网易云风控要求切换登录方式，请改用「网页登录」或「扫码登录」")
        }
        throw NeteaseError.apiError(code, message(data))
    }

    // MARK: - 登录：二维码 key
    func requestQRCodeKey() async throws -> String {
        let data = try await apiGet("/api/login/qrcode/unikey", query: ["type": "1", "timestamp": "\(nowMs())"])
        let code = intValue(data["code"]) ?? -1
        if code != 200 {
            throw NeteaseError.apiError(code, message(data) ?? "获取二维码失败")
        }
        guard let key = data["unikey"] as? String, !key.isEmpty else {
            throw NeteaseError.badResponse
        }
        return key
    }

    // MARK: - 登录：二维码轮询
    /// 明文接口 `/api/login/qrcode/client/login`：800 过期 / 801 等待 / 802 已扫码待确认 / 803 成功
    func checkQRCode(key: String) async throws -> QRLoginResult {
        let (data, response) = try await apiGetRaw("/api/login/qrcode/client/login", query: [
            "key": key, "type": "1", "timestamp": "\(nowMs())"
        ])
        let code = intValue(data["code"]) ?? 0
        switch code {
        case 800:
            return .expired
        case 801, 802:
            return .waiting
        case 803:
            if let c = extractCookieString(json: data, response: response), c.contains("MUSIC_U") {
                return .success(cookie: c, uid: nil, nickname: nil)
            }
            return .failed("登录已确认但未取得 Cookie，请重试或改用网页登录")
        case 8821, 8810, -462, -460:
            return .failed("网易云限制了该二维码（\(code)），请改用网页登录")
        default:
            return .failed(message(data) ?? "二维码登录失败（\(code)）")
        }
    }

    /// 保留旧接口：扫码成功后异步验证
    func completeQRLogin(cookie: String) {
        applyLoginCookie(cookie)
    }

    // MARK: - Plain API transport
    private func apiGetRaw(_ path: String, query: [String: String]) async throws -> ([String: Any], HTTPURLResponse?) {
        var components = URLComponents(string: base + path)
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw NeteaseError.badResponse }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, response) = try await session.dataTask(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 else { throw NeteaseError.apiError(status, nil) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NeteaseError.badResponse
        }
        return (json, http)
    }

    private func apiGet(_ path: String, query: [String: String]) async throws -> [String: Any] {
        let result = try await apiGetRaw(path, query: query)
        return result.0
    }

    /// Many Netease endpoints answer HTTP 200 with a non-200 JSON `code` (301 = login
    /// required, 400 = bad parameter). Without this check the caller would silently
    /// treat a failed subscribe / cloud request as success.
    private func apiGetChecked(_ path: String, query: [String: String]) async throws -> [String: Any] {
        let json = try await apiGet(path, query: query)
        let code = intValue(json["code"]) ?? 0
        guard code == 200 else {
            let message = json["message"] as? String ?? json["msg"] as? String
            throw NeteaseError.apiError(code, message)
        }
        return json
    }

    // MARK: - weapi transport（保留给验证码登录）
    private func percentEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private func weapiRaw(path: String, params: [String: Any]) async throws -> ([String: Any], HTTPURLResponse?) {
        try await weapiRaw(urlString: base + path, params: params)
    }

    /// 对齐安卓 `buildRequest`：WEAPI 请求 URL 统一附带 `csrf_token` 查询参数（值来自 Cookie 的 `__csrf`）。
    private func weapiRaw(urlString: String, params: [String: Any]) async throws -> ([String: Any], HTTPURLResponse?) {
        guard let encrypted = NeteaseCrypto.encrypt(params) else { throw NeteaseError.badResponse }
        let separator = urlString.contains("?") ? "&" : "?"
        guard let url = URL(string: urlString + separator + "csrf_token=" + percentEncode(csrfToken)) else {
            throw NeteaseError.badResponse
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        let body = "params=\(percentEncode(encrypted.params))&encSecKey=\(percentEncode(encrypted.encSecKey))"
        request.httpBody = body.data(using: .utf8)
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, response) = try await session.dataTask(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 else { throw NeteaseError.apiError(status, nil) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NeteaseError.badResponse
        }
        return (json, http)
    }

    /// EAPI 请求（对齐安卓 `CryptoMode.EAPI`）：`params` 为 AES-ECB 大写 hex，表单提交。
    private func eapiRaw(urlString: String, params: [String: Any]) async throws -> [String: Any] {
        guard let parsed = URL(string: urlString),
              let cipher = NeteaseCrypto.eapiEncrypt(path: parsed.path, params: params) else {
            throw NeteaseError.badResponse
        }
        var request = URLRequest(url: parsed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.mobileUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.httpBody = "params=\(cipher)".data(using: .utf8)
        if let cookie { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, response) = try await session.dataTask(for: request)
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 else { throw NeteaseError.apiError(status, nil) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NeteaseError.badResponse
        }
        return json
    }

    // MARK: - 账号同步（对齐安卓 NeteaseClient.FavoriteSession / getUserPlaylists）
    /// 安卓 `buildSongLikeParams`：alg=itembased, trackId, like, time="3"，POST /weapi/radio/like（WEAPI 加密）。
    func setLiked(songId: String, liked: Bool) async throws {
        guard isLoggedIn else { throw NeteaseError.notLoggedIn }
        let params: [String: Any] = [
            "alg": "itembased",
            "trackId": songId,
            "like": liked,
            "time": "3"
        ]
        let (json, _) = try await weapiRaw(path: "/weapi/radio/like", params: params)
        let code = intValue(json["code"]) ?? -1
        guard code == 200 else {
            throw NeteaseError.apiError(code, message(json))
        }
    }

    /// 当前登录用户 ID：优先内存 / UserDefaults 缓存，否则向 `/api/w/nuser/account/get` 取（对齐安卓 getCurrentUserId）。
    private func resolvedUID() async throws -> Int64 {
        if let uid, uid > 0 { return uid }
        let account = try await apiGetChecked("/api/w/nuser/account/get", query: [:])
        let profile = (account["profile"] as? [String: Any]) ?? account
        let id = int64Value(profile["userId"]) ?? int64Value(profile["uid"])
            ?? int64Value((account["account"] as? [String: Any])?["id"])
        guard let id, id > 0 else { throw NeteaseError.notLoggedIn }
        uid = id
        UserDefaults.standard.set(id, forKey: "netease_uid")
        return id
    }

    /// 安卓 `/weapi/song/like/get`：账号「我喜欢的音乐」全部歌曲 ID。
    func likedSongIds() async throws -> [String] {
        guard isLoggedIn else { throw NeteaseError.notLoggedIn }
        let targetUID = try await resolvedUID()
        let (json, _) = try await weapiRaw(path: "/weapi/song/like/get", params: ["uid": "\(targetUID)"])
        let code = intValue(json["code"]) ?? -1
        guard code == 200, let ids = json["ids"] as? [Any] else {
            throw NeteaseError.apiError(code, message(json))
        }
        return ids.compactMap { int64Value($0) }.map(String.init)
    }

    /// 安卓 `getUserPlaylists`：uid/offset/limit/includeVideo=true。
    func userPlaylists(uid: Int64? = nil, limit: Int = 100) async throws -> [RemotePlaylist] {
        guard isLoggedIn else { throw NeteaseError.notLoggedIn }
        let targetUID: Int64
        if let uid { targetUID = uid } else { targetUID = try await resolvedUID() }
        let (json, _) = try await weapiRaw(path: "/weapi/user/playlist", params: [
            "uid": "\(targetUID)", "offset": "0", "limit": "\(limit)", "includeVideo": "true"
        ])
        let code = intValue(json["code"]) ?? -1
        guard code == 200, let lists = json["playlist"] as? [[String: Any]] else {
            throw NeteaseError.apiError(code, message(json))
        }
        return lists.compactMap { RemotePlaylist(dict: $0, currentUID: targetUID) }
    }

    /// 安卓 `getUserStaredAlbums`：EAPI `/eapi/mine/rn/resource/list`，
    /// 读取 `data.mainCollectInfo.mineAllTabDto.dataList[].dataInfo.data`。
    func userAlbums(limit: Int = 1000) async throws -> [RemoteAlbum] {
        guard isLoggedIn else { throw NeteaseError.notLoggedIn }
        let targetUID = try await resolvedUID()
        let json = try await eapiRaw(
            urlString: "https://interface3.music.163.com/eapi/mine/rn/resource/list",
            params: [
                "userId": "\(targetUID)", "offset": "0", "limit": "\(limit)",
                "pageType": "3", "needRcmd": "0", "isVistor": "false",
                "includeStarPodcast": "true"
            ]
        )
        let code = intValue(json["code"]) ?? -1
        guard code == 200 else { throw NeteaseError.apiError(code, message(json)) }
        let data = json["data"] as? [String: Any] ?? [:]
        let main = data["mainCollectInfo"] as? [String: Any] ?? [:]
        let tab = main["mineAllTabDto"] as? [String: Any] ?? [:]
        let list = tab["dataList"] as? [[String: Any]] ?? []
        return list.compactMap { item -> RemoteAlbum? in
            guard let info = item["dataInfo"] as? [String: Any],
                  let album = info["data"] as? [String: Any],
                  let id = int64Value(album["id"]), id > 0,
                  let name = album["name"] as? String, !name.isEmpty else { return nil }
            let cover = (info["picUrl"] as? String)?
                .replacingOccurrences(of: "http://", with: "https://")
            return RemoteAlbum(id: id, name: name, coverUrl: cover,
                               size: intValue(album["size"]) ?? 0)
        }
    }

    /// 安卓 `getLikedPlaylistId`：creator.userId == uid && specialType == 5（不靠歌单名）。
    func likedPlaylistId() async throws -> Int64? {
        guard let uid else { return nil }
        let lists = try await userPlaylists(uid: uid, limit: 1000)
        return lists.first { $0.isLiked && $0.creatorID == uid }?.id
    }

    /// 安卓 `getSongDetail`：/api/v3/song/detail 批量取歌曲详情（c=[{id}], ids=1,2,3）。
    func songs(byIDs ids: [String]) async throws -> [NeteaseSong] {
        guard !ids.isEmpty else { return [] }
        let batch = Array(ids.prefix(300))
        let joined = batch.joined(separator: ",")
        let c = "[" + batch.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"
        let data = try await apiGetChecked("/api/v3/song/detail", query: ["c": c, "ids": joined])
        let songs = (data["songs"] as? [[String: Any]]) ?? []
        return songs.compactMap(parseSong)
    }

    /// 安卓 `getPlaylistDetail`：/api/v6/playlist/detail?s=8（包含 trackIds）。
    func remotePlaylistDetail(id: Int64) async throws -> RemotePlaylistDetail {
        let data = try await apiGetChecked("/api/v6/playlist/detail", query: [
            "id": "\(id)", "s": "8", "n": "100000"
        ])
        let playlist = (data["playlist"] as? [String: Any]) ?? [:]
        let name = playlist["name"] as? String ?? "网易云歌单"
        let trackIds = ((playlist["trackIds"] as? [[String: Any]]) ?? [])
            .compactMap { int64Value($0["id"]) }
        let tracks = ((playlist["tracks"] as? [[String: Any]]) ?? []).compactMap(parseSong)
        let cover = playlist["coverImgUrl"] as? String
        return RemotePlaylistDetail(id: id, name: name, coverUrl: cover,
                                    trackIds: trackIds, tracks: tracks)
    }

    /// 安卓 `getAlbumDetail`：POST interface.music.163.com/weapi/v1/album/<id>（n=100000, s=8）。
    func albumSongs(id: Int64) async throws -> [NeteaseSong] {
        guard isLoggedIn else { throw NeteaseError.notLoggedIn }
        let (json, _) = try await weapiRaw(
            urlString: "https://interface.music.163.com/weapi/v1/album/\(id)",
            params: ["n": "100000", "s": "8"]
        )
        let code = intValue(json["code"]) ?? -1
        guard code == 200 else { throw NeteaseError.apiError(code, message(json)) }
        return (json["songs"] as? [[String: Any]] ?? []).compactMap(parseSong)
    }

    // MARK: - Parsing
    private func parseSong(_ dict: [String: Any]) -> NeteaseSong? {
        guard let id = int64Value(dict["id"]) else { return nil }
        let rawName = dict["name"] as? String ?? ""
        let name = rawName.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let artists = (dict["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String }
            ?? (dict["ar"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        let albumDict = (dict["album"] as? [String: Any]) ?? (dict["al"] as? [String: Any])
        let album = albumDict?["name"] as? String
        let durationMs = intValue(dict["duration"]) ?? intValue(dict["dt"])
        let coverUrl = (albumDict?["picUrl"] as? String)
            ?? (dict["picUrl"] as? String)
            ?? ((dict["artists"] as? [[String: Any]])?.first?["img1v1Url"] as? String)
        return NeteaseSong(id: id, name: name, artists: artists, album: album,
                           durationMs: durationMs, coverUrl: coverUrl)
    }

    private func parsePlaylist(_ dict: [String: Any]) -> Playlist? {
        guard let id = int64Value(dict["id"]) else { return nil }
        let name = (dict["name"] as? String ?? "").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let cover = dict["picUrl"] as? String ?? dict["coverImgUrl"] as? String
        let playCount = intValue(dict["playCount"])
        let trackCount = intValue(dict["trackCount"])
        let creator = (dict["creator"] as? [String: Any])?["nickname"] as? String
            ?? dict["creatorName"] as? String
        let desc = dict["description"] as? String ?? dict["copywriter"] as? String
        return Playlist(id: id, name: name, coverUrl: cover, playCount: playCount,
                        trackCount: trackCount, creatorName: creator, desc: desc)
    }

    // MARK: - Comments / cloud drive / playlist subscription (0.4.0)

    /// Netease song comments (`/api/v1/resource/comments/R_SO_4_<id>`).
    func comments(songId: String, page: Int = 1, limit: Int = 20) async throws -> (items: [NeteaseComment], total: Int) {
        // Comments are publicly readable; a cookie is optional. Guest access was
        // verified against the live endpoint.
        let json = try await apiGetChecked("/api/v1/resource/comments/R_SO_4_\(songId)",
                                           query: ["limit": "\(limit)", "offset": "\(max(0, (page - 1) * limit))"])
        let total = intValue(json["total"]) ?? 0
        let raw = json["comments"] as? [[String: Any]] ?? []
        let items = raw.compactMap { dict -> NeteaseComment? in
            guard let cid = int64Value(dict["commentId"]) else { return nil }
            let user = (dict["user"] as? [String: Any])?["nickname"] as? String ?? "网易云用户"
            let avatar = (dict["user"] as? [String: Any])?["avatarUrl"] as? String
            let content = dict["content"] as? String ?? ""
            let time = int64Value(dict["time"]).map { Date(timeIntervalSince1970: Double($0) / 1000) }
            let formatter = DateFormatter()
            formatter.dateFormat = "MM-dd HH:mm"
            return NeteaseComment(id: cid, user: user, avatar: avatar, content: content,
                                  timeText: time.map { formatter.string(from: $0) } ?? "",
                                  likedCount: intValue(dict["likedCount"]) ?? 0)
        }
        return (items, total)
    }

    /// Songs uploaded to the user's Netease cloud drive.
    func cloudSongs(offset: Int = 0, limit: Int = 30) async throws -> [NeteaseCloudSong] {
        guard isLoggedIn else { throw NeteaseError.notLoggedIn }
        let json = try await apiGetChecked("/api/v1/cloud/get",
                                           query: ["offset": "\(max(0, offset))", "limit": "\(limit)"])
        let data = (json["data"] as? [[String: Any]]) ?? []
        return data.compactMap { entry in
            let song = (entry["song"] as? [String: Any]) ?? entry
            guard let id = int64Value(song["id"]) else { return nil }
            let parsed = parseSong(song)
            return NeteaseCloudSong(
                id: id,
                name: parsed?.name ?? song["name"] as? String ?? "云盘歌曲",
                artist: parsed?.artists.joined(separator: " / ") ?? "未知歌手",
                album: parsed?.album,
                durationMs: parsed?.durationMs,
                coverUrl: parsed?.coverUrl
            )
        }
    }

    /// Follow / unfollow an online playlist.
    func setPlaylistFavorite(id: Int64, follow: Bool) async throws {
        guard isLoggedIn else { throw NeteaseError.notLoggedIn }
        _ = try await apiGetChecked("/api/playlist/subscribe",
                                    query: ["id": "\(id)", "t": follow ? "1" : "2"])
    }
}

// MARK: - Comments & cloud models

struct NeteaseComment: Identifiable, Hashable, Sendable {
    let id: Int64
    let user: String
    let avatar: String?
    let content: String
    let timeText: String
    let likedCount: Int
}

struct NeteaseCloudSong: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let artist: String
    let album: String?
    let durationMs: Int?
    let coverUrl: String?

    var track: Track {
        Track.netease(id: String(id), name: name, artist: artist,
                      album: album, durationMs: durationMs, coverUrl: coverUrl)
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
        case .apiError(let code, let msg):
            if let msg, !msg.isEmpty { return "网易云错误 \(code): \(msg)" }
            return "网易云错误 \(code)"
        case .noResult: return "没有找到结果"
        case .notLoggedIn: return "请先登录网易云账号"
        }
    }
}
