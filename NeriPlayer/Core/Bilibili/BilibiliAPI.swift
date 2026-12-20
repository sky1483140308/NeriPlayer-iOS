import Foundation
import Combine
import CommonCrypto

// MARK: - B站音源
/// 对齐原版 NeriPlayer 的 Bilibili 音源：
/// 1) wbi 签名（nav 取 img_url / sub_url，注意是任意扩展名，实际为 .png）
/// 2) 搜索 `/x/web-interface/wbi/search/type`
/// 3) `/x/player/pagelist` 取 cid
/// 4) `/x/player/wbi/playurl`（fnval=16）取 DASH 纯音频流（按带宽选最高音质）
/// 登录后自动带 Cookie（SESSDATA 等）。
@MainActor
final class BilibiliAPI: ObservableObject {
    static let shared = BilibiliAPI()

    let auth = BilibiliAuth()
    private let session = URLSession.shared
    private var mixinKey: String?
    private var mixinFetchedAt: Date?
    private var mixinTask: Task<String, Error>?
    private var cancellables = Set<AnyCancellable>()

    private let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    private let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
    ]

    private init() {
        // 把 auth 的变化转发给观察 BilibiliAPI 的视图
        auth.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &cancellables)
    }

    // MARK: - Warm up
    /// 启动时预热 wbi mixinKey 与设备指纹，避免首次换源时多出一次 nav/spi 请求延迟。
    func warmUp() async {
        await auth.ensureFingerprintCookies()
        _ = try? await getMixinKey()
    }

    // MARK: - Search
    /// - Parameter duration: B站搜索时长筛选：0 全部、1 <10 分钟、2 10-30 分钟、3 30-60 分钟、4 >60 分钟
    func search(keyword: String, page: Int = 1, pageSize: Int = 20, duration: Int = 0) async throws -> [BiliVideo] {
        // 对齐原版 BiliClient.searchVideos：search_type / keyword / order / duration / tids / page
        var params: [String: String] = [
            "search_type": "video",
            "keyword": keyword,
            "order": "totalrank",
            "tids": "0",
            "duration": String(max(0, duration)),
            "page": String(page),
            "page_size": String(pageSize)
        ]
        let data = try await wbiGet("/x/web-interface/wbi/search/type", params: params)
        try checkCode(data, fallback: "B站搜索失败")
        guard let d = data["data"] as? [String: Any],
              let result = d["result"] as? [[String: Any]] else { return [] }
        return result.compactMap { parseVideo($0) }
    }

    // MARK: - Stream resolution
    /// 解析 B站视频的 cid 与音频流候选 URL（主地址 + 备用地址，按 CDN 优先级排序）。
    /// 对齐原版 BiliClient.getAllAudioStreams：DASH 音轨（含 dolby / flac 兜底），空音轨重试 3 次，
    /// 仍为空则退回 html5/mp4 整段流。
    func resolveStreams(bvid: String, cid: String? = nil) async throws -> (cid: String?, urls: [String]) {
        // 不传 cid 时用明文 pagelist（无需 wbi 签名，实测约 0.09s）
        var realCid = (cid ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if realCid.isEmpty {
            let pages = try await pagelist(bvid: bvid)
            guard let first = pages.first, !first.cid.isEmpty else {
                throw BiliError.server("该视频没有可播放的分 P")
            }
            realCid = first.cid
        }

        let params = Self.dashPlayParams(bvid: bvid, cid: realCid)
        var lastData: [String: Any]?
        for attempt in 0..<3 {
            let data = try await wbiGet("/x/player/wbi/playurl", params: params)
            try checkCode(data, fallback: "获取 B站播放地址失败")
            guard let d = data["data"] as? [String: Any] else {
                throw BiliError.server("B站播放地址响应为空")
            }
            lastData = d
            let urls = Self.extractAudioURLs(d)
            if !urls.isEmpty { return (realCid, urls) }
            if attempt < 2 {
                try? await Task.sleep(nanoseconds: UInt64(250 * (attempt + 1)) * 1_000_000)
            }
        }
        // 原版 html5 兜底：DASH 无音轨时按 html5/mp4 取整段流（AVPlayer 可正常出声）
        if let html5 = try? await wbiGet("/x/player/wbi/playurl", params: [
            "bvid": bvid, "cid": realCid, "fnval": "0", "fnver": "0", "fourk": "0",
            "otype": "json", "platform": "html5", "high_quality": "1"
        ]), let d = html5["data"] as? [String: Any] {
            let urls = Self.extractDurlURLs(d)
            if !urls.isEmpty { return (realCid, urls) }
        }
        if let data = lastData {
            let urls = Self.extractDurlURLs(data)
            if !urls.isEmpty { return (realCid, urls) }
        }
        throw BiliError.server("该视频没有可用的音频流（可能需要大会员或充电）")
    }

    /// 对齐原版 PlayOptions：DASH + Dolby（fnval = 16 | 256）、otype=json、platform=pc。
    static func dashPlayParams(bvid: String, cid: String) -> [String: String] {
        [
            "bvid": bvid, "cid": cid, "fnval": "272", "fnver": "0", "fourk": "0",
            "otype": "json", "platform": "pc"
        ]
    }

    /// 提取 DASH 音频流（dash.audio → dolby.audio → flac.audio），按带宽从高到低，返回主地址 + 备份地址。
    static func extractAudioURLs(_ data: [String: Any]) -> [String] {
        guard let dash = data["dash"] as? [String: Any] else { return [] }
        var tracks = dash["audio"] as? [[String: Any]] ?? []
        if tracks.isEmpty, let dolby = dash["dolby"] as? [String: Any],
           let audios = dolby["audio"] as? [[String: Any]] {
            tracks = audios
        }
        if tracks.isEmpty, let flac = dash["flac"] as? [String: Any],
           let audio = flac["audio"] as? [String: Any] {
            tracks = [audio]
        }
        let sorted = tracks.sorted { a, b in
            let ba = (a["bandwidth"] as? NSNumber)?.int64Value ?? 0
            let bb = (b["bandwidth"] as? NSNumber)?.int64Value ?? 0
            return ba > bb
        }
        for track in sorted {
            let primary = (track["baseUrl"] as? String) ?? (track["base_url"] as? String)
            let backups = (track["backupUrl"] as? [String]) ?? (track["backup_url"] as? [String]) ?? []
            let urls = streamURLs(primary: primary, backups: backups)
            if !urls.isEmpty { return urls }
        }
        return []
    }

    static func extractDurlURLs(_ data: [String: Any]) -> [String] {
        guard let durl = data["durl"] as? [[String: Any]] else { return [] }
        for item in durl {
            let primary = item["url"] as? String
            let backups = (item["backup_url"] as? [String]) ?? (item["backupUrl"] as? [String]) ?? []
            let urls = streamURLs(primary: primary, backups: backups)
            if !urls.isEmpty { return urls }
        }
        return []
    }

    /// 对齐原版 prioritizeBiliStreamUrls：去重并按 CDN 评分排序
    /// （upos-*.bilivideo.com(3) > 其他 bilivideo(2) > mountaintoys(1)）。
    static func streamURLs(primary: String?, backups: [String]) -> [String] {
        var seen = Set<String>()
        var items: [(url: String, index: Int)] = []
        for raw in [primary ?? ""] + backups {
            let u = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !u.isEmpty, !seen.contains(u) else { continue }
            seen.insert(u)
            items.append((u, items.count))
        }
        return items.sorted { a, b in
            let sa = streamURLScore(a.url)
            let sb = streamURLScore(b.url)
            if sa != sb { return sa > sb }
            return a.index < b.index
        }.map { $0.url }
    }

    private static func streamURLScore(_ raw: String) -> Int {
        guard let host = URL(string: raw)?.host?.lowercased() else { return 0 }
        let bilivideo = host == "bilivideo.com" || host.hasSuffix(".bilivideo.com")
            || host == "bilivideo.cn" || host.hasSuffix(".bilivideo.cn")
        if host.hasPrefix("upos-") && bilivideo { return 3 }
        if bilivideo { return 2 }
        if host == "mountaintoys.cn" || host.hasSuffix(".mountaintoys.cn") { return 1 }
        return 0
    }

    /// 兼容旧接口：只返回最优 URL。
    func resolveStream(bvid: String, cid: String? = nil) async throws -> (cid: String?, url: String?) {
        let resolved = try await resolveStreams(bvid: bvid, cid: cid)
        return (resolved.cid, resolved.urls.first)
    }

    // MARK: - 视频分 P 信息（自动换源选页 / 多 P 视频用）
    struct VideoPageInfo {
        let cid: String
        let part: String
        let durationSec: Int
    }

    /// 轻量明文分 P 列表（`/x/player/pagelist`，无需 wbi 签名 / mixinKey，实测 ~0.09s）：
    /// 返回每条分 P 的 cid、part 标题与时长，自动换源选页直接用搜索结果标题+UP 主评分即可，
    /// 省掉 `/x/web-interface/wbi/view` 的签名与请求耗时。
    func pagelist(bvid: String) async throws -> [VideoPageInfo] {
        guard var comps = URLComponents(string: "https://api.bilibili.com/x/player/pagelist") else {
            throw BiliError.badURL
        }
        comps.queryItems = [URLQueryItem(name: "bvid", value: bvid)]
        guard let url = comps.url else { throw BiliError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        let cookie = auth.cookieHeader ?? ""
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status >= 200, status < 300 else {
            throw BiliError.server("B站分P接口返回 HTTP \(status)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BiliError.badResponse
        }
        try checkCode(json, fallback: "获取B站分P信息失败")
        guard let arr = json["data"] as? [[String: Any]] else { return [] }
        var pages: [VideoPageInfo] = []
        for p in arr {
            guard let c = (p["cid"] as? NSNumber)?.int64Value, c > 0 else { continue }
            let part = stripHTML(p["part"] as? String ?? "")
            let dur = parseDuration(p["duration"]) ?? 0
            pages.append(VideoPageInfo(cid: String(c), part: part, durationSec: dur))
        }
        return pages
    }

    /// 调用 `/x/web-interface/view` 获取视频标题、UP 主与全部分 P（cid / 分 P 标题 / 时长）。
    func videoPages(bvid: String) async throws -> (title: String, ownerName: String, pages: [VideoPageInfo]) {
        let data = try await wbiGet("/x/web-interface/wbi/view", params: ["bvid": bvid])
        try checkCode(data, fallback: "获取 B站视频信息失败")
        guard let d = data["data"] as? [String: Any] else {
            throw BiliError.server("B站视频信息为空")
        }
        let title = stripHTML(d["title"] as? String ?? "")
        let owner = ((d["owner"] as? [String: Any])?["name"] as? String) ?? ""
        var pages: [VideoPageInfo] = []
        if let rawPages = d["pages"] as? [[String: Any]] {
            for p in rawPages {
                guard let c = (p["cid"] as? NSNumber)?.int64Value, c > 0 else { continue }
                let part = stripHTML(p["part"] as? String ?? "")
                let dur = parseDuration(p["duration"]) ?? 0
                pages.append(VideoPageInfo(cid: String(c), part: part, durationSec: dur))
            }
        }
        return (title, owner, pages)
    }

    // MARK: - Video detail（链接解析用）
    func videoDetail(bvid: String) async throws -> BiliVideo? {
        let data = try await wbiGet("/x/web-interface/wbi/view", params: ["bvid": bvid])
        try checkCode(data, fallback: "获取 B站视频信息失败")
        guard let d = data["data"] as? [String: Any] else { return nil }
        let title = stripHTML(d["title"] as? String ?? "")
        let owner = (d["owner"] as? [String: Any])?["name"] as? String ?? ""
        var cover = d["pic"] as? String
        if let c = cover, c.hasPrefix("//") { cover = "https:" + c }
        let duration = parseDuration(d["duration"])
        let realBvid = d["bvid"] as? String ?? bvid
        return BiliVideo(bvid: realBvid, name: title, author: owner,
                         coverUrl: cover, durationSeconds: duration)
    }

    /// 兼容旧签名：只返回 URL
    func playUrl(bvid: String, cid: String? = nil) async throws -> String? {
        try await resolveStream(bvid: bvid, cid: cid).url
    }

    // MARK: - wbi GET
    private func wbiGet(_ path: String, params: [String: String]) async throws -> [String: Any] {
        let result = try await wbiGetOnce(path, params: params)
        let code = (result["code"] as? Int) ?? 0
        // 风控 / 签名失效时刷新一次 mixinKey 重试
        if code == -403 || code == -352 || code == -412 || code == 412 {
            mixinKey = nil
            mixinFetchedAt = nil
            return try await wbiGetOnce(path, params: params)
        }
        return result
    }

    private func wbiGetOnce(_ path: String, params: [String: String]) async throws -> [String: Any] {
        await auth.ensureFingerprintCookies()
        let key = try await getMixinKey()
        var p = params
        p["wts"] = String(Int(Date().timeIntervalSince1970))
        let filtered = p.mapValues { value in
            String(value.filter { !"!'()*".contains($0) })
        }
        let query = filtered.keys.sorted().compactMap { k -> String? in
            guard let v = filtered[k] else { return nil }
            return "\(encode(k))=\(encode(v))"
        }.joined(separator: "&")
        let rid = md5(query + key)
        let finalQuery = query + "&w_rid=" + rid

        guard let url = URL(string: "https://api.bilibili.com\(path)?\(finalQuery)") else {
            throw BiliError.badURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        request.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
        let cookie = auth.cookieHeader ?? ""
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 412 {
            throw BiliError.server("B站触发风控（412），请稍后重试或登录账号")
        }
        guard status >= 200, status < 300 else {
            throw BiliError.server("B站接口返回 HTTP \(status)")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BiliError.badResponse
        }
        return json
    }

    private func checkCode(_ json: [String: Any], fallback: String) throws {
        let code = (json["code"] as? Int) ?? 0
        if code != 0 {
            let msg = (json["message"] as? String) ?? (json["msg"] as? String) ?? "code=\(code)"
            throw BiliError.server("\(fallback)：\(msg)")
        }
    }

    /// 获取 wbi mixin key（带 30 分钟缓存 + 并发去重，避免并发换源时重复请求 nav）
    private func getMixinKey() async throws -> String {
        if let cached = mixinKey, let at = mixinFetchedAt, Date().timeIntervalSince(at) < 1800 {
            return cached
        }
        if let task = mixinTask {
            return try await task.value
        }
        let task = Task<String, Error> { [weak self] in
            guard let self else { throw BiliError.badResponse }
            return try await self.fetchMixinKey()
        }
        mixinTask = task
        defer { mixinTask = nil }
        return try await task.value
    }

    private func fetchMixinKey() async throws -> String {
        if let cached = mixinKey, let at = mixinFetchedAt, Date().timeIntervalSince(at) < 1800 {
            return cached
        }
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            throw BiliError.badURL
        }
        var request = URLRequest(url: url)
        request.setValue(webUA, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let cookie = auth.cookieHeader ?? ""
        if !cookie.isEmpty { request.setValue(cookie, forHTTPHeaderField: "Cookie") }
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let navData = json["data"] as? [String: Any],
              let wbi = navData["wbi_img"] as? [String: Any],
              let imgUrl = wbi["img_url"] as? String,
              let subUrl = wbi["sub_url"] as? String else {
            throw BiliError.badResponse
        }
        let imgKey = fileName(from: imgUrl)
        let subKey = fileName(from: subUrl)
        let raw = Array(imgKey + subKey)
        let key = String(mixinKeyEncTab.compactMap { i in
            i < raw.count ? raw[i] : nil
        }.prefix(32))
        mixinKey = key
        mixinFetchedAt = Date()
        return key
    }

    private func fileName(from urlString: String) -> String {
        guard let url = URL(string: urlString) else { return "" }
        return (url.lastPathComponent as NSString).deletingPathExtension
    }

    private func encode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    private func md5(_ s: String) -> String {
        let data = Array(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_MD5_DIGEST_LENGTH))
        var mutable = data
        CC_MD5(&mutable, CC_LONG(data.count), &digest)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Parsing
    private func parseVideo(_ dict: [String: Any]) -> BiliVideo? {
        guard let bvid = dict["bvid"] as? String, !bvid.isEmpty else { return nil }
        let rawTitle = dict["title"] as? String ?? ""
        let title = stripHTML(rawTitle)
        let author = dict["author"] as? String ?? ""
        var cover = dict["pic"] as? String
        if let c = cover, c.hasPrefix("//") { cover = "https:" + c }
        let durationSeconds = parseDuration(dict["duration"])
        return BiliVideo(bvid: bvid, name: title, author: author,
                         coverUrl: cover, durationSeconds: durationSeconds)
    }

    private func parseDuration(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String {
            let parts = s.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2 { return parts[0] * 60 + parts[1] }
            if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
            if let v = Int(s) { return v }
        }
        return nil
    }

    private func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Model
struct BiliVideo: Identifiable, Hashable, Sendable {
    let bvid: String
    let name: String
    let author: String
    let coverUrl: String?
    let durationSeconds: Int?

    var id: String { bvid }

    var track: Track {
        Track.bilibili(bvid: bvid, name: name, artist: author,
                       coverUrl: coverUrl,
                       durationMs: durationSeconds.map { $0 * 1000 })
    }
}

enum BiliError: LocalizedError {
    case badURL
    case badResponse
    case server(String)

    var errorDescription: String? {
        switch self {
        case .badURL: return "B站请求地址无效"
        case .badResponse: return "B站响应解析失败"
        case .server(let msg): return msg
        }
    }
}
