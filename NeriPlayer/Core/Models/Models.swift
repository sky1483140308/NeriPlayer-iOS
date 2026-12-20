import Foundation

// MARK: - Track
/// 对齐原版 NeriPlayer 的 `ListenTogetherTrack`（modules/model/.../track/ListenTogetherTrack.kt）。
/// 必填字段：stableKey / channelId / audioId / name / artist。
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

    var durationSeconds: Double {
        Double(durationMs ?? 0) / 1000.0
    }

    /// 对齐原版 `listenTogetherTrackKey()`：
    /// - bilibili: `bilibili:{bvid}:{cid}`
    /// - youtubeMusic: `youtubeMusic:{id}:{playlistContextId}`
    /// - 其他: `{channelId}:{audioId}`
    static func makeStableKey(channelId: String, audioId: String,
                              subAudioId: String? = nil,
                              playlistContextId: String? = nil) -> String {
        switch channelId {
        case "bilibili":
            return [channelId, audioId, subAudioId]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: ":")
        case "youtubeMusic":
            return [channelId, audioId, playlistContextId]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
                .joined(separator: ":")
        default:
            return "\(channelId):\(audioId)"
        }
    }

    /// 网易云曲目
    static func netease(id: String, name: String, artist: String, album: String? = nil,
                        durationMs: Int? = nil, coverUrl: String? = nil,
                        streamUrl: String? = nil) -> Track {
        var t = Track(
            stableKey: makeStableKey(channelId: SourceRegistry.neteaseId, audioId: id),
            channelId: SourceRegistry.neteaseId,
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

    /// Bilibili 曲目：audioId = bvid，subAudioId = cid（解析播放地址时补全并重算 stableKey）。
    static func bilibili(bvid: String, cid: String? = nil, name: String, artist: String,
                         coverUrl: String? = nil, durationMs: Int? = nil) -> Track {
        var t = Track(
            stableKey: makeStableKey(channelId: SourceRegistry.bilibiliId, audioId: bvid, subAudioId: cid),
            channelId: SourceRegistry.bilibiliId,
            audioId: bvid,
            subAudioId: cid,
            name: name,
            artist: artist
        )
        t.coverUrl = coverUrl
        t.durationMs = durationMs
        return t
    }
}

// MARK: - Playback state
struct PlaybackState: Codable, Equatable {
    var state: String = "paused"
    var basePositionMs: Int64 = 0
    var baseTimestampMs: Int64 = 0
    var playbackRate: Double = 1
    var repeatMode: Int? = nil
    var shuffleEnabled: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case state, basePositionMs, baseTimestampMs, playbackRate, repeatMode, shuffleEnabled
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = (try? c.decode(String.self, forKey: .state)) ?? "paused"
        basePositionMs = (try? c.decode(Int64.self, forKey: .basePositionMs)) ?? 0
        baseTimestampMs = (try? c.decode(Int64.self, forKey: .baseTimestampMs)) ?? 0
        playbackRate = (try? c.decode(Double.self, forKey: .playbackRate)) ?? 1
        repeatMode = try? c.decodeIfPresent(Int.self, forKey: .repeatMode)
        shuffleEnabled = try? c.decodeIfPresent(Bool.self, forKey: .shuffleEnabled)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(state, forKey: .state)
        try c.encode(basePositionMs, forKey: .basePositionMs)
        try c.encode(baseTimestampMs, forKey: .baseTimestampMs)
        try c.encode(playbackRate, forKey: .playbackRate)
        try c.encodeIfPresent(repeatMode, forKey: .repeatMode)
        try c.encodeIfPresent(shuffleEnabled, forKey: .shuffleEnabled)
    }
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

// MARK: - Room state
/// 对齐原版 `ListenTogetherRoomState`（schemaVersion 2）。
struct RoomState: Codable, Equatable {
    var roomId: String?
    var version: Int?
    var schemaVersion: Int?
    var controllerUserUuid: String?
    var controllerUserId: String?
    var controllerHeartbeatAt: Int64?
    var settings: RoomSettings?
    var members: [Member]?
    var queue: [Track]?
    var currentIndex: Int?
    var track: Track?
    var playback: PlaybackState?
    var controllerOfflineSince: Int64?
    var roomStatus: String?
    var closedReason: String?
    var updatedAt: Int64?

    var currentTrack: Track? {
        if let track { return track }
        if let queue, let idx = currentIndex, idx >= 0, idx < queue.count {
            return queue[idx]
        }
        return nil
    }

    /// 根据播放状态与服务器时间（毫秒）计算当前应处的位置。
    func estimatedPositionMs(serverNowMs: Int64) -> Int64 {
        guard let p = playback else { return 0 }
        if p.state == "playing" {
            let elapsed = max(0, serverNowMs - p.baseTimestampMs)
            let scaled = Int64(Double(elapsed) * (p.playbackRate > 0 ? p.playbackRate : 1))
            return max(0, p.basePositionMs + scaled)
        }
        return max(0, p.basePositionMs)
    }
}

// MARK: - Initial snapshot (POST /api/rooms)
struct InitialSnapshot: Codable {
    var queue: [Track]
    var currentIndex: Int
    var track: Track?
    var settings: RoomSettings
    var isPlaying: Bool
    var positionMs: Int64
    var repeatMode: Int
    var shuffleEnabled: Bool
    var shuffleRestoreQueue: [Track]?
}

// MARK: - HTTP responses
struct RoomResponse: Codable {
    var ok: Bool
    var roomId: String?
    var userUuid: String?
    var userId: String?
    var nickname: String?
    var role: String?
    var memberSecret: String?
    var joinSecret: String?
    var autoPauseOnJoin: Bool?
    var token: String?
    var state: RoomState?
    var wsUrl: String?
    var error: String?
}

struct StateResponse: Codable {
    var ok: Bool
    var state: RoomState?
    var expectedPositionMs: Int64?
    var serverNowMs: Int64?
    var autoPauseOnJoin: Bool?
    var error: String?
}

// MARK: - Source registry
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
