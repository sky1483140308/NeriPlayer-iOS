import Foundation
import CommonCrypto

// MARK: - B站音源
/// 对齐安卓原版 NeriPlayer 的 Bilibili 音源能力：
/// 1) 从 /x/web-interface/nav 取 wbi 签名 key
/// 2) 搜索 /x/web-interface/wbi/search/type（需 wbi 签名）
/// 3) /x/player/pagelist 取 cid
/// 4) /x/player/wbi/playurl 取 DASH 纯音频流（audio only）
/// 全部在 2026-12 实测可用。
@MainActor
final class BilibiliAPI: ObservableObject {
    static let shared = BilibiliAPI()

    private let session = URLSession.shared
    private var mixinKey: String?

    // wbi 密钥重排表（官方固定）
    private let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52
    ]

    private init() {}

    // MARK: - 搜索
    func search(keyword: String, page: Int = 1, pageSize: Int = 20) async throws -> [BiliVideo] {
        let params: [String: String] = [
            "search_type": "video",
            "keyword": keyword,
            "page": String(page),
            "page_size": String(pageSize)
        ]
        let data = try await wbiGet("/x/web-interface/wbi/search/type", params: params)
        guard let result = data["result"] as? [[String: Any]] else { return [] }
        return result.compactMap { parseVideo($0) }
    }

    // MARK: - 解析播放地址（DASH 纯音频）
    /// cid 为空时先请求 pagelist 取第一个分 P 的 cid。
    func playUrl(bvid: String, cid: String? = nil) async throws -> String? {
        var realCid = cid ?? ""
        if realCid.isEmpty {
            let list = try await wbiGet("/x/player/pagelist", params: ["bvid": bvid])
            guard let pages = list["data"] as? [[String: Any]],
                  let first = pages.first,
                  let c = (first["cid"] as? NSNumber)?.int64Value else { return nil }
            realCid = String(c)
        }
        let params: [String: String] = [
            "bvid": bvid,
            "cid": realCid,
            "qn": "64",
            "fnval": "16",
            "fnver": "0",
            "fourk": "1"
        ]
        let data = try await wbiGet("/x/player/wbi/playurl", params: params)
        guard let d = data["data"] as? [String: Any],
              let dash = d["dash"] as? [String: Any],
              let audios = dash["audio"] as? [[String: Any]],
              let first = audios.first else { return nil }
        // 优先 baseUrl，其次 backupUrl
        if let base = first["baseUrl"] as? String, !base.isEmpty { return base }
        if let backups = first["backupUrl"] as? [String], let b = backups.first { return b }
        return nil
    }

    // MARK: - wbi GET 请求
    private func wbiGet(_ path: String, params: [String: String]) async throws -> [String: Any] {
        let key = try await getMixinKey()
        var p = params
        p["wts"] = String(Int(Date().timeIntervalSince1970))
        // 过滤特殊字符
        let filtered = p.mapValues { value in
            String(value.filter { !"!'()*".contains($0) })
        }
        // 按 key 排序并编码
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
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")

        let (data, _) = try await session.dataTask(for: request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw BiliError.badResponse
        }
        return json
    }

    /// 获取 wbi mixin key（带缓存）
    private func getMixinKey() async throws -> String {
        if let cached = mixinKey { return cached }
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/nav") else {
            throw BiliError.badURL
        }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36", forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.bilibili.com/", forHTTPHeaderField: "Referer")
        let (data, _) = try await session.dataTask(for: request)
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
        return key
    }

    private func fileName(from urlString: String) -> String {
        guard let url = URL(string: urlString) else { return "" }
        let name = url.lastPathComponent as NSString
        return name.deletingPathExtension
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
        let cover = dict["pic"] as? String
        let durationSeconds = (dict["duration"] as? NSNumber)?.intValue
        return BiliVideo(bvid: bvid, name: title, author: author,
                         coverUrl: cover, durationSeconds: durationSeconds)
    }

    private func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&#39;", with: "'")
    }
}

// MARK: - Model
struct BiliVideo: Identifiable, Hashable {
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

    var errorDescription: String? {
        switch self {
        case .badURL: return "B站请求地址无效"
        case .badResponse: return "B站响应解析失败"
        }
    }
}
