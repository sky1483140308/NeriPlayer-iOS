import Foundation

/// Downloads an already-resolved audio stream into the app sandbox so it can be played offline.
/// Only streams the user is allowed to play are passed here by the coordinator (previews are rejected).
@MainActor
final class DownloadManager: ObservableObject {
    @Published private(set) var isDownloading = false
    @Published private(set) var downloadingKey: String?

    /// Incremented by `cancel()` so an in-flight download started before the cancel
    /// is discarded when it finishes instead of being added to the library.
    private var generation = 0

    func cancel() {
        generation += 1
        isDownloading = false
        downloadingKey = nil
    }

    func download(track: Track, urlString: String) async throws -> DownloadEntry {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw DownloadError.invalidURL
        }

        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue(PlaybackHTTP.browserUA, forHTTPHeaderField: "User-Agent")
        if PlaybackHTTP.isBilibiliStream(url: url) {
            request.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
            if let cookie = BilibiliAPI.shared.auth.cookieHeader,
               !PlaybackHTTP.isBilibiliAkamaiHost(url.host) {
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
        } else if PlaybackHTTP.isYouTubeStream(url: url) {
            request.setValue("https://music.youtube.com/", forHTTPHeaderField: "Referer")
            request.setValue("https://music.youtube.com", forHTTPHeaderField: "Origin")
        }

        let myGeneration = generation
        isDownloading = true
        downloadingKey = track.stableKey
        defer {
            isDownloading = false
            downloadingKey = nil
        }

        let (tempURL, response) = try await URLSession.shared.download(for: request)
        guard myGeneration == generation else { throw DownloadError.cancelled }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard status == 200 || status == 206 else {
            throw DownloadError.http(status)
        }
        let mime = http?.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        // `mpegurl` is an HLS playlist, not an audio file. Saving it with an m4a
        // extension would produce a file that can never be played offline.
        guard mime.isEmpty || mime.contains("audio") || mime.contains("octet-stream") else {
            throw DownloadError.notAudio
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: tempURL.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { throw DownloadError.empty }

        let ext = Self.fileExtension(for: url, mime: mime)
        let safeName = Self.safeFileName("\(track.name)-\(track.artist)") + "." + ext
        let destination = UserLibrary.downloadsDirectory.appendingPathComponent(safeName)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: tempURL, to: destination)

        return DownloadEntry(track: track, fileName: safeName, size: size, downloadedAt: Date())
    }

    static func fileExtension(for url: URL, mime: String) -> String {
        let raw = (url.pathExtension as NSString).lowercased
        if ["m4a", "mp3", "aac", "mp4", "flac", "ogg", "wav"].contains(raw) { return raw }
        if mime.contains("flac") { return "flac" }
        if mime.contains("mpeg") { return "mp3" }
        return "m4a"
    }

    static func safeFileName(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        let mapped = String(raw.map { c -> Character in
            guard let scalar = c.unicodeScalars.first, allowed.contains(scalar) else { return "_" }
            return c
        })
        return String(mapped.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum DownloadError: LocalizedError {
    case invalidURL
    case http(Int)
    case notAudio
    case empty
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "解析到的不是可下载的有效地址"
        case .http(let code): return "下载失败：服务器回应 HTTP \(code)"
        case .notAudio: return "下载失败：服务器回传的不是音频内容"
        case .empty: return "下载失败：取得的档案是空的"
        case .cancelled: return "下载已取消"
        }
    }
}
