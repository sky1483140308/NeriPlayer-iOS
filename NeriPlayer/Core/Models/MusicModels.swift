import Foundation

// MARK: - Stream quality
enum StreamQuality: String, CaseIterable, Identifiable {
    case standard = "standard"
    case exhigh = "exhigh"
    case lossless = "lossless"
    case hires = "hires"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .standard: return "标准"
        case .exhigh:   return "极高"
        case .lossless: return "无损"
        case .hires:    return "Hi-Res"
        }
    }

    var apiLevel: String { rawValue }
}

// MARK: - Playlist (歌单)
struct Playlist: Identifiable, Hashable {
    let id: Int64
    let name: String
    let coverUrl: String?
    let playCount: Int?
    let trackCount: Int?
    let creatorName: String?
    let desc: String?

    var idString: String { String(id) }
}

// MARK: - Artist (歌手)
struct Artist: Identifiable, Hashable {
    let id: Int64
    let name: String
    let coverUrl: String?
    let alias: String?

    var idString: String { String(id) }
}

// MARK: - Album (专辑)
struct Album: Identifiable, Hashable {
    let id: Int64
    let name: String
    let coverUrl: String?
    let artistName: String?

    var idString: String { String(id) }
}

// MARK: - Playlist detail (歌单详情)
struct PlaylistDetail: Identifiable, Hashable {
    let id: Int64
    let name: String
    let coverUrl: String?
    let desc: String?
    let creatorName: String?
    let trackCount: Int?
    let tracks: [NeteaseSong]

    var idString: String { String(id) }
}

// MARK: - Ranking (排行榜)
struct Ranking: Identifiable, Hashable {
    let id: Int64
    let name: String
    let coverUrl: String?
    let updateTime: Int64?
    let topSongs: [NeteaseSong]

    var idString: String { String(id) }
}

// MARK: - QR login result
enum QRLoginResult {
    case waiting        // 801 / 802
    case success(cookie: String, uid: Int64?, nickname: String?)
    case expired        // 804
    case failed(String)
}

// MARK: - Search category
enum SearchCategory: Int, CaseIterable, Identifiable {
    case song = 1
    case album = 10
    case artist = 100
    case playlist = 1000

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .song:     return "单曲"
        case .album:    return "专辑"
        case .artist:   return "歌手"
        case .playlist: return "歌单"
        }
    }
}
