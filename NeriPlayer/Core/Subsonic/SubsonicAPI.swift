import Foundation

/// Minimal Subsonic / Navidrome / Airsonic client (0.4.0).
/// Supports ping, search3, getAlbum, getMusicDirectory and stream/cover URL building.
final class SubsonicAPI: ObservableObject {
    static let shared = SubsonicAPI()

    @Published var baseURL: String {
        didSet { UserDefaults.standard.set(baseURL, forKey: "subsonic_base") }
    }
    @Published var user: String {
        didSet { UserDefaults.standard.set(user, forKey: "subsonic_user") }
    }
    @Published var password: String {
        didSet { UserDefaults.standard.set(password, forKey: "subsonic_password") }
    }
    @Published var forceTranscode: Bool {
        didSet { UserDefaults.standard.set(forceTranscode, forKey: "subsonic_transcode") }
    }

    var isConfigured: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !user.isEmpty && !password.isEmpty
    }

    private init() {
        baseURL = UserDefaults.standard.string(forKey: "subsonic_base") ?? ""
        user = UserDefaults.standard.string(forKey: "subsonic_user") ?? ""
        password = UserDefaults.standard.string(forKey: "subsonic_password") ?? ""
        forceTranscode = UserDefaults.standard.bool(forKey: "subsonic_transcode")
    }

    private var normalizedBase: String {
        var value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        return value
    }

    private func commonParams() -> [String: String] {
        [
            "u": user,
            "p": password,
            "v": "1.16.1",
            "c": "NeriPlayeriOS",
            "f": "json"
        ]
    }

    private func endpoint(_ path: String, extra: [String: String] = [:]) -> URL? {
        guard !normalizedBase.isEmpty else { return nil }
        var components = URLComponents(string: normalizedBase + "/rest/" + path + ".view")
        var query = commonParams()
        for (key, value) in extra { query[key] = value }
        components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        return components?.url
    }

    private func request(_ path: String, extra: [String: String] = [:]) async throws -> [String: Any] {
        guard let url = endpoint(path, extra: extra) else { throw SubsonicError.notConfigured }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw SubsonicError.http(status) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let root = json["subsonic-response"] as? [String: Any] else {
            throw SubsonicError.badResponse
        }
        if let error = root["error"] as? [String: Any] {
            let code = (error["code"] as? NSNumber)?.intValue ?? 0
            let message = error["message"] as? String ?? "服务器回报错"
            throw SubsonicError.server(code, message)
        }
        guard (root["status"] as? String) == "ok" else { throw SubsonicError.badResponse }
        return root
    }

    func ping() async throws {
        guard isConfigured else { throw SubsonicError.notConfigured }
        _ = try await request("ping")
    }

    func search(query: String) async throws -> [SubsonicSong] {
        guard isConfigured else { throw SubsonicError.notConfigured }
        let root = try await request("search3", extra: [
            "query": query, "songCount": "60", "albumCount": "30", "artistCount": "20"
        ])
        let songs = (((root["searchResult3"] as? [String: Any])?["song"]) as? [[String: Any]]) ?? []
        return songs.compactMap { SubsonicSong(dict: $0) }
    }

    func albumTracks(id: String) async throws -> [SubsonicSong] {
        guard isConfigured else { throw SubsonicError.notConfigured }
        let root = try await request("getAlbum", extra: ["id": id])
        let songs = (((root["album"] as? [String: Any])?["song"]) as? [[String: Any]]) ?? []
        return songs.compactMap { SubsonicSong(dict: $0) }
    }

    func directoryTracks(id: String) async throws -> [SubsonicSong] {
        guard isConfigured else { throw SubsonicError.notConfigured }
        let root = try await request("getMusicDirectory", extra: ["id": id])
        let children = (((root["directory"] as? [String: Any])?["child"]) as? [[String: Any]]) ?? []
        return children.compactMap { SubsonicSong(dict: $0) }
    }

    func streamURL(songId: String) -> String? {
        guard isConfigured, var url = endpoint("stream", extra: ["id": songId]) else { return nil }
        if forceTranscode, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            var items = components.queryItems ?? []
            items.append(URLQueryItem(name: "format", value: "mp3"))
            items.append(URLQueryItem(name: "maxBitRate", value: "192"))
            components.queryItems = items
            url = components.url ?? url
        }
        return url.absoluteString
    }

    func coverURL(coverId: String?) -> String? {
        guard let coverId, isConfigured else { return nil }
        return endpoint("getCoverArt", extra: ["id": coverId])?.absoluteString
    }
}

struct SubsonicSong: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artist: String
    let album: String?
    let durationSeconds: Int?
    let coverId: String?
    let isDir: Bool

    init?(dict: [String: Any]) {
        guard let rawID = dict["id"] else { return nil }
        // Some Subsonic-compatible servers omit `isDir` for songs. Only an explicit
        // directory flag should cause the entry to be dropped.
        if let rawDir = dict["isDir"] as? Bool, rawDir { return nil }
        if let rawDir = dict["isDir"] as? NSNumber, rawDir.boolValue { return nil }
        id = String(describing: rawID)
        title = dict["title"] as? String ?? dict["name"] as? String ?? "未知歌曲"
        artist = dict["artist"] as? String ?? "未知歌手"
        album = dict["album"] as? String
        if let number = dict["duration"] as? NSNumber {
            durationSeconds = number.intValue
        } else if let text = dict["duration"] as? String {
            durationSeconds = Int(text)
        } else {
            durationSeconds = nil
        }
        coverId = dict["coverArt"] as? String
        self.isDir = false
    }

    var track: Track {
        var t = Track(
            stableKey: "\(SourceRegistry.subsonicId):\(id)",
            channelId: SourceRegistry.subsonicId,
            audioId: id,
            name: title,
            artist: artist
        )
        t.album = album
        t.durationMs = durationSeconds.map { $0 * 1000 }
        t.coverUrl = SubsonicAPI.shared.coverURL(coverId: coverId)
        return t
    }
}

enum SubsonicError: LocalizedError {
    case notConfigured
    case http(Int)
    case badResponse
    case server(Int, String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "尚未設定 Subsonic 伺服器，請到設定頁填 URL / 帳號 / 密碼"
        case .http(let code): return "服务器返回 HTTP \(code)"
        case .badResponse: return "服务器响应不是 Subsonic JSON，请确认 URL 指向 Navidrome / Airsonic 等相容伺服器"
        case .server(let code, let message):
            switch code {
            case 40: return "帐号或密码错误 / 无权限"
            case 50: return "找不到请求的内容"
            case 60: return "版本不相容，请更新 App"
            case 70: return "试用期间已过（服务器授权问题）"
            default: return "服务器错误（代码 \(code)）：\(message)"
            }
        }
    }
}
