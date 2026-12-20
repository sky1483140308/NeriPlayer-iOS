import Foundation

// MARK: - Track
/// Mirrors the server's sanitizeTrack() output. The five required fields
/// (stableKey, channelId, audioId, name, artist) must all be non-empty or the
/// server rejects the room. channelId "local" is forbidden by the server.
struct Track: Codable, Equatable, Identifiable, Hashable {
    var stableKey: String
    var channelId: String
    var audioId: String
    var subAudioId: String?
    var playlistContextId: String?
    var mediaUri: String?
    var streamUrl: String?
    var streamUrls: [String]?
    var name: String
    var artist: String
    var album: String?
    var durationMs: Int?
    var coverUrl: String?

    var id: String { stableKey }

    /// Build a netease track from a song id. stableKey format matches NeriPlayer's
    /// convention closely enough for server matching within our own clients.
    static func netease(id: String, name: String, artist: String, album: String? = nil,
                        durationMs: Int? = nil, coverUrl: String? = nil,
                        streamUrl: String? = nil) -> Track {
        var t = Track(
            stableKey: "netease:\(id)",
            channelId: "netease",
            audioId: id,
            name: name,
            artist: artist
        )
        t.album = album
        t.durationMs = durationMs
        t.coverUrl = coverUrl
        t.streamUrl = streamUrl
        if let streamUrl { t.streamUrls = [streamUrl] }
        return t
    }

    /// Build a Bilibili track. cid 在播放时才从 pagelist 解析，先留空。
    static func bilibili(bvid: String, cid: String? = nil, name: String, artist: String,
                         coverUrl: String? = nil, durationMs: Int? = nil) -> Track {
        var t = Track(
            stableKey: "bilibili:\(bvid)",
            channelId: "bilibili",
            audioId: bvid,
            subAudioId: cid,
            name: name,
            artist: artist
        )
        t.coverUrl = coverUrl
        t.durationMs = durationMs
        return t
    }

    var durationSeconds: Double {
        Double(durationMs ?? 0) / 1000.0
    }
}

// MARK: - Playback state
struct PlaybackState: Codable, Equatable {
    var state: String = "paused"     // "playing" | "paused"
    var basePositionMs: Int = 0
    var baseTimestampMs: Int64 = 0
    var playbackRate: Double = 1
    var repeatMode: Int = 0          // 0 off, 1 single, 2 loop
    var shuffleEnabled: Bool = false
}

// MARK: - Room settings
struct RoomSettings: Codable, Equatable {
    var allowMemberControl: Bool = true
    var autoPauseOnMemberChange: Bool = true
    var shareAudioLinks: Bool = true
}

// MARK: - Member
struct Member: Codable, Equatable, Identifiable {
    var userUuid: String
    var userId: String?
    var nickname: String
    var role: String
    var joinedAt: Int64?

    var id: String { userUuid }
}

// MARK: - Room state snapshot
/// Top-level room snapshot returned inside `state` field of welcome / room_state_updated.
struct RoomState: Codable, Equatable {
    var roomId: String?
    var version: Int?
    var schemaVersion: Int?
    var controllerUserUuid: String?
    var settings: RoomSettings?
    var members: [Member]?
    var queue: [Track]?
    var currentIndex: Int?
    var track: Track?
    var playback: PlaybackState?
    var roomStatus: String?
    var updatedAt: Int64?

    var currentTrack: Track? {
        if let track { return track }
        if let queue, let idx = currentIndex, idx >= 0, idx < queue.count {
            return queue[idx]
        }
        return nil
    }
}

// MARK: - Initial snapshot (create room payload)
/// The server's sanitizeInitialSnapshot expects these fields.
struct InitialSnapshot: Codable {
    var track: Track
    var queue: [Track]
    var currentIndex: Int
    var isPlaying: Bool
    var positionMs: Int
    var repeatMode: Int
    var shuffleEnabled: Bool
    var settings: RoomSettings
    var shuffleRestoreQueue: [Track]? = nil

    enum CodingKeys: String, CodingKey {
        case track, queue, currentIndex, isPlaying, positionMs
        case repeatMode, shuffleEnabled, settings, shuffleRestoreQueue
    }
}

// MARK: - HTTP responses
struct CreateRoomResponse: Codable {
    var ok: Bool
    var error: String?
    var roomId: String?
    var userUuid: String?
    var nickname: String?
    var role: String?
    var memberSecret: String?
    var joinSecret: String?
    var token: String?
    var state: RoomState?
    var wsUrl: String?
}

struct JoinRoomResponse: Codable {
    var ok: Bool
    var error: String?
    var roomId: String?
    var userUuid: String?
    var role: String?
    var memberSecret: String?
    var joinSecret: String?
    var autoPauseOnJoin: Bool?
    var token: String?
    var state: RoomState?
    var wsUrl: String?
}

// MARK: - Source registry
/// 对齐 NeriPlayer 原项目：网易云为在线主音源，本地音乐走「音乐库」导入。
enum SourceRegistry {
    static let neteaseId = "netease"
    static let bilibiliId = "bilibili"
    static let localId = "local"

    static func displayName(_ id: String) -> String {
        switch id {
        case neteaseId: return "网易云音乐"
        case bilibiliId: return "哔哩哔哩"
        case localId:   return "本地音乐"
        default:        return id
        }
    }
}
