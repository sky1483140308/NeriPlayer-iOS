import Foundation
import Security
import CommonCrypto

// MARK: - Spotify Web API（对齐 NeriPlayer5.ipa 的 SpotifyAPI / SpotifyAuthPresenter）
/// 从 IPA 反查确认的实现要点：
/// - ASWebAuthenticationSession callbackURLScheme = "com.neri.player.spotify"
/// - redirect_uri = neriplayer://spotify-callback
/// - OAuth 使用 PKCE（code_challenge_method），scope 含 user-library-read/modify、
///   playlist-modify-public/private、user-read-playback-state
/// - API base = https://api.spotify.com/v1，token = https://accounts.spotify.com/api/token
/// - 完整歌曲由 Spotify App 播放（需 Premium），或换源在本 App 内播放
@MainActor
final class SpotifyAPI: ObservableObject {
    static let shared = SpotifyAPI()

    @Published private(set) var isLinked = false
    @Published private(set) var displayName: String?
    @Published private(set) var isPremium = false
    @Published var clientID: String = UserDefaults.standard.string(forKey: "spotify_client_id") ?? "" {
        didSet { UserDefaults.standard.set(clientID, forKey: "spotify_client_id") }
    }
    @Published private(set) var grantedScopes: Set<String> = []

    private let apiBase = "https://api.spotify.com/v1"
    private let tokenURL = "https://accounts.spotify.com/api/token"
    let callbackURLScheme = "com.neri.player.spotify"
    let redirectURI = "neriplayer://spotify-callback"
    let scope = "user-library-read user-library-modify playlist-read-private playlist-modify-public playlist-modify-private user-read-playback-state user-modify-playback-state"

    private var accessToken: String?
    private var refreshToken: String? { Keychain.string(for: "spotify_refresh_token") }
    private var codeVerifier: String?

    private init() {
        grantedScopes = Set(UserDefaults.standard.stringArray(forKey: "spotify_granted_scopes") ?? [])
        if refreshToken != nil { Task { await restore() } }
    }

    // MARK: - PKCE OAuth
    private static func randomHex(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// SHA256 + base64url（PKCE S256）
    private static func challenge(for verifier: String) -> String {
        let data = Data(verifier.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { raw in
            _ = CC_SHA256(raw.baseAddress, CC_LONG(data.count), &digest)
        }
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func makeAuthorizationURL() -> URL? {
        guard !clientID.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let verifier = Self.randomHex(32)
        codeVerifier = verifier
        var c = URLComponents(string: "https://accounts.spotify.com/authorize")!
        c.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: Self.challenge(for: verifier)),
            URLQueryItem(name: "show_dialog", value: "false")
        ]
        return c.url
    }

    func exchange(code: String) async throws {
        guard let verifier = codeVerifier else { throw SpotifyError.noVerifier }
        let body = [
            "grant_type=authorization_code",
            "code=\(code.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? code)",
            "redirect_uri=\(redirectURI.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? redirectURI)",
            "client_id=\(clientID)",
            "code_verifier=\(verifier)"
        ].joined(separator: "&")
        let json = try await postForm(tokenURL, body: body)
        applyToken(json)
    }

    func logout() {
        accessToken = nil
        codeVerifier = nil
        Keychain.delete("spotify_refresh_token")
        isLinked = false
        displayName = nil
        isPremium = false
        grantedScopes = []
        UserDefaults.standard.removeObject(forKey: "spotify_granted_scopes")
    }

    private func restore() async {
        do { try await refresh() } catch { logout() }
    }

    func refresh() async throws {
        guard let refresh = refreshToken else { throw SpotifyError.notLinked }
        let body = [
            "grant_type=refresh_token",
            "refresh_token=\(refresh)",
            "client_id=\(clientID)"
        ].joined(separator: "&")
        let json = try await postForm(tokenURL, body: body)
        applyToken(json)
    }

    private func applyToken(_ json: [String: Any]) {
        guard let token = json["access_token"] as? String else { return }
        accessToken = token
        if let refresh = json["refresh_token"] as? String {
            Keychain.set(refresh, for: "spotify_refresh_token")
        }
        if let scopeText = json["scope"] as? String {
            grantedScopes = Set(scopeText.split(separator: " ").map(String.init))
            UserDefaults.standard.set(Array(grantedScopes), forKey: "spotify_granted_scopes")
        }
        isLinked = true
        Task { await loadProfile() }
    }

    private func loadProfile() async {
        guard let json = try? await get("/me") else { return }
        displayName = json["display_name"] as? String
        isPremium = (json["product"] as? String) == "premium"
    }

    // MARK: - Transport
    private func authorizedRequest(_ url: URL, method: String = "GET", body: Data? = nil) async throws -> URLRequest {
        if accessToken == nil, refreshToken != nil { try await refresh() }
        guard let token = accessToken else { throw SpotifyError.notLinked }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = body
        }
        return req
    }

    private func get(_ path: String, query: [String: String] = [:]) async throws -> [String: Any] {
        var comps = URLComponents(string: apiBase + path)!
        if !query.isEmpty { comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = comps.url else { throw SpotifyError.badURL }
        let req = try await authorizedRequest(url)
        return try await perform(req)
    }

    private func postForm(_ urlString: String, body: String) async throws -> [String: Any] {
        guard let url = URL(string: urlString) else { throw SpotifyError.badURL }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = body.data(using: .utf8)
        return try await perform(req)
    }

    private func send(_ path: String, method: String, body: [String: Any]?) async throws {
        var req = URLRequest(url: URL(string: apiBase + path)!)
        req.httpMethod = method
        if let body { req.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        req = try await authorizedRequest(req.url!, method: method, body: req.httpBody)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code >= 300 {
            throw SpotifyError.http(code, String(data: data, encoding: .utf8))
        }
    }

    private func perform(_ req: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SpotifyError.badResponse
        }
        if code == 401 { throw SpotifyError.unauthorized }
        guard code < 300 else { throw SpotifyError.http(code, json["message"] as? String) }
        return json
    }

    // MARK: - 搜索 / 歌单 / 收藏
    func search(keyword: String, limit: Int = 30) async throws -> [SpotifyTrack] {
        let json = try await get("/search", query: [
            "q": keyword, "type": "track", "limit": "\(limit)"
        ])
        let items = ((json["tracks"] as? [String: Any])?["items"] as? [[String: Any]]) ?? []
        return items.compactMap(SpotifyTrack.init(dict:))
    }

    func myPlaylists() async throws -> [SpotifyPlaylist] {
        let json = try await get("/me/playlists", query: ["limit": "50"])
        let items = (json["items"] as? [[String: Any]]) ?? []
        return items.compactMap(SpotifyPlaylist.init(dict:))
    }

    func likedTracks(limit: Int = 50) async throws -> [SpotifyTrack] {
        let json = try await get("/me/tracks", query: ["limit": "\(limit)"])
        let items = (json["items"] as? [[String: Any]]) ?? []
        return items.compactMap { SpotifyTrack.init(dict: $0["track"] as? [String: Any] ?? [:]) }
    }

    /// 爱心同步（对齐 IPA5「爱心可同步到 Spotify 已按赞的歌曲」）
    func setLiked(trackID: String, liked: Bool) async throws {
        guard grantedScopes.contains("user-library-modify") else { throw SpotifyError.insufficientScope }
        if liked {
            var req = URLRequest(url: URL(string: "\(apiBase)/me/tracks")!)
            req.httpMethod = "PUT"
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["ids": [trackID]])
            req = try await authorizedRequest(req.url!, method: "PUT", body: req.httpBody)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code < 300 else { throw SpotifyError.http(code, nil) }
        } else {
            try await send("/me/tracks?ids=\(trackID)", method: "DELETE", body: nil)
        }
    }

    /// 收藏歌单同步（对齐 IPA5「歌单可同步收藏」）
    func setPlaylistFollowed(_ id: String, followed: Bool) async throws {
        guard grantedScopes.contains("playlist-modify-public") ||
              grantedScopes.contains("playlist-modify-private") else {
            throw SpotifyError.insufficientScope
        }
        if followed {
            var req = URLRequest(url: URL(string: "\(apiBase)/playlists/\(id)/followers")!)
            req.httpMethod = "PUT"
            req.httpBody = "{\"public\":false}".data(using: .utf8)
            req = try await authorizedRequest(req.url!, method: "PUT", body: req.httpBody)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code < 300 else { throw SpotifyError.http(code, nil) }
        } else {
            try await send("/playlists/\(id)/followers", method: "DELETE", body: nil)
        }
    }

    func playlistTracks(_ id: String) async throws -> [SpotifyTrack] {
        let json = try await get("/playlists/\(id)/tracks", query: ["limit": "100"])
        let items = (json["items"] as? [[String: Any]]) ?? []
        return items.compactMap { SpotifyTrack.init(dict: $0["track"] as? [String: Any] ?? [:]) }
    }

    // MARK: - 设备与播放控制（需 Premium）
    func devices() async throws -> [SpotifyDevice] {
        let json = try await get("/me/player/devices")
        let items = (json["devices"] as? [[String: Any]]) ?? []
        return items.compactMap(SpotifyDevice.init(dict:))
    }

    /// 让 Spotify App 播放指定曲目（对齐 IPA5「完整歌曲由 Spotify 播放，需 Premium」）
    func play(trackURI: String, deviceID: String?) async throws {
        guard isPremium else { throw SpotifyError.requiresPremium }
        var query: [String: String] = [:]
        if let deviceID { query["device_id"] = deviceID }
        let body = ["uris": [trackURI]]
        var req = URLRequest(url: URL(string: "\(apiBase)/me/player/play")!)
        req.httpMethod = "PUT"
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        req = try await authorizedRequest(req.url!, method: "PUT", body: req.httpBody)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (_, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code < 300 else {
            if code == 403 { throw SpotifyError.requiresPremium }
            throw SpotifyError.http(code, nil)
        }
    }

    func pause() async throws {
        guard isPremium else { throw SpotifyError.requiresPremium }
        try await send("/me/player/pause", method: "PUT", body: nil)
    }
}

// MARK: - Models
struct SpotifyTrack: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let artist: String
    let album: String?
    let coverURL: String?
    let uri: String
    var durationMs: Int?

    init?(dict: [String: Any]) {
        guard let id = dict["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        name = dict["name"] as? String ?? ""
        let artists = (dict["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        artist = artists.joined(separator: " / ")
        album = (dict["album"] as? [String: Any])?["name"] as? String
        let images = ((dict["album"] as? [String: Any])?["images"] as? [[String: Any]]) ?? []
        coverURL = images.first?["url"] as? String
        uri = dict["uri"] as? String ?? "spotify:track:\(id)"
        durationMs = (dict["duration_ms"] as? NSNumber)?.intValue
    }
}

struct SpotifyPlaylist: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let coverURL: String?
    let trackCount: Int
    init?(dict: [String: Any]) {
        guard let id = dict["id"] as? String else { return nil }
        self.id = id
        name = dict["name"] as? String ?? ""
        let images = (dict["images"] as? [[String: Any]]) ?? []
        coverURL = images.first?["url"] as? String
        trackCount = ((dict["tracks"] as? [String: Any])?["total"] as? NSNumber)?.intValue ?? 0
    }
}

struct SpotifyDevice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    init?(dict: [String: Any]) {
        guard let id = dict["id"] as? String else { return nil }
        self.id = id
        name = dict["name"] as? String ?? "Spotify 设备"
    }
}

enum SpotifyError: LocalizedError {
    case notLinked
    case noVerifier
    case badURL
    case badResponse
    case unauthorized
    case http(Int, String?)
    case requiresPremium
    case insufficientScope

    var errorDescription: String? {
        switch self {
        case .notLinked: return "尚未连结 Spotify，请先到设置页登入"
        case .noVerifier: return "授权已过期，请重新登入"
        case .badURL: return "网址组装失败"
        case .badResponse: return "Spotify 服务器回应异常"
        case .unauthorized: return "Spotify 授权已过期，请重新登入"
        case .http(let code, let msg): return "Spotify 错误（HTTP \(code)）：\(msg ?? "")"
        case .requiresPremium: return "用 Web API 控制 Spotify 播放需要 Premium，请先在手机打开 Spotify App 播放任意歌曲"
        case .insufficientScope: return "权限不足，请到设置页重新授权 Spotify"
        }
    }
}

// MARK: - Keychain（refresh token 存系统钥匙串）
private enum Keychain {
    static func string(for key: String) -> String? {
        let q: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: key,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func set(_ value: String, for key: String) {
        let data = Data(value.utf8)
        let q: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrAccount: key
        ]
        let attr: [CFString: Any] = [kSecValueData: data]
        if SecItemUpdate(q as CFDictionary, attr as CFDictionary) == errSecItemNotFound {
            var add = q
            add[kSecValueData] = data
            SecItemAdd(add as CFDictionary, nil)
        }
    }
    static func delete(_ key: String) {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrAccount: key]
        SecItemDelete(q as CFDictionary)
    }
}
