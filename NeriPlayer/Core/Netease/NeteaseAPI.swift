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
    let coverUrl: String?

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

    var errorDescription: String? {
        switch self {
        case .badResponse: return "响应解析失败"
        case .apiError(let code, let msg): return "网易云错误 \(code): \(msg ?? "")"
        case .noResult: return "没有找到结果"
        }
    }
}

// MARK: - API client
@MainActor
final class NeteaseAPI: ObservableObject {
    static let shared = NeteaseAPI()

    @Published private(set) var isLoggedIn = false
    @Published private(set) var nickname: String?

    private let base = "https://music.163.com"
    private let session = URLSession.shared
    private var cookie: String? {
        get { UserDefaults.standard.string(forKey: "netease_cookie") }
        set {
            if let newValue { UserDefaults.standard.set(newValue, forKey: "netease_cookie") }
            else { UserDefaults.standard.removeObject(forKey: "netease_cookie") }
            isLoggedIn = newValue != nil
        }
    }

    private init() {
        isLoggedIn = UserDefaults.standard.string(forKey: "netease_cookie") != nil
    }

    /// Paste your MUSIC_U cookie (from browser DevTools / official client).
    func setCookie(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cookie = trimmed.hasPrefix("MUSIC_U=") ? trimmed : "MUSIC_U=\(trimmed)"
    }

    func clearCookie() { cookie = nil }

    // MARK: Search
    func search(keyword: String, limit: Int = 30) async throws -> [NeteaseSong] {
        let params: [String: Any] = [
            "s": keyword,
            "type": 1,
            "offset": 0,
            "limit": limit,
            "csrf_token": ""
        ]
        let data = try await weapi(path: "/weapi/search/get", params: params)
        guard let result = data["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]] else { return [] }
        return songs.compactMap { parseSong($0) }
    }

    // MARK: Play URL
    func playUrl(id: String, level: String = "exhigh") async throws -> String? {
        let params: [String: Any] = [
            "ids": "[\(id)]",
            "level": level,
            "encodeType": "aac",
            "csrf_token": ""
        ]
        let data = try await weapi(path: "/weapi/song/enhance/player/url/v1", params: params)
        guard let arr = data["data"] as? [[String: Any]],
              let first = arr.first,
              let url = first["url"] as? String, !url.isEmpty else { return nil }
        return url
    }

    // MARK: Lyrics
    func lyrics(id: String) async throws -> (lrc: String?, yrc: String?, translated: String?) {
        let params: [String: Any] = [
            "id": id,
            "lv": -1,
            "tv": -1,
            "rv": -1,
            "csrf_token": ""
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

    // MARK: weapi request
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
        if let code = json["code"] as? Int, code != 200 {
            throw NeteaseError.apiError(code, json["message"] as? String)
        }
        return json
    }

    private func percentEncode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s
    }

    // MARK: Parsing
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
}
