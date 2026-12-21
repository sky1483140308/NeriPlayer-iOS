import Foundation

// MARK: - Track
/// 对齐原版 NeriPlayer 的 `ListenTogetherTrack`（modules/model/.../track/ListenTogetherTrack.kt）。
/// 必填字段：stableKey / channelId / audioId / name / artist。
struct Track: Codable, Equatable, Identifiable, Hashable, Sendable {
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

    enum CodingKeys: String, CodingKey {
        case stableKey, channelId, audioId, subAudioId, playlistContextId, mediaUri
        case streamUrl, streamUrls, name, artist, album, durationMs, coverUrl
    }

    init(stableKey: String, channelId: String, audioId: String, subAudioId: String? = nil,
         name: String, artist: String) {
        self.stableKey = stableKey
        self.channelId = channelId
        self.audioId = audioId
        self.subAudioId = subAudioId
        self.name = name
        self.artist = artist
    }

    /// 宽松解码：服务端字段缺失或类型偏差（如 durationMs 为浮点/字符串）时不至于整条状态解码失败。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let ch = (try? c.decode(String.self, forKey: .channelId)) ?? ""
        let aid = (try? c.decode(String.self, forKey: .audioId)) ?? ""
        channelId = ch
        audioId = aid
        subAudioId = try? c.decodeIfPresent(String.self, forKey: .subAudioId)
        playlistContextId = try? c.decodeIfPresent(String.self, forKey: .playlistContextId)
        mediaUri = try? c.decodeIfPresent(String.self, forKey: .mediaUri)
        streamUrl = try? c.decodeIfPresent(String.self, forKey: .streamUrl)
        streamUrls = try? c.decodeIfPresent([String].self, forKey: .streamUrls)
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        artist = (try? c.decode(String.self, forKey: .artist)) ?? ""
        album = try? c.decodeIfPresent(String.self, forKey: .album)
        durationMs = Track.flexInt64(c, .durationMs).map { Int(clamping: $0) }
        coverUrl = try? c.decodeIfPresent(String.self, forKey: .coverUrl)
        let sk = (try? c.decode(String.self, forKey: .stableKey)) ?? ""
        stableKey = sk.isEmpty
            ? Track.makeStableKey(channelId: channelId, audioId: audioId,
                                  subAudioId: subAudioId, playlistContextId: playlistContextId)
            : sk
    }

    /// 兼容 Int / Double / 数字字符串的整数字段解码。
    static func flexInt64<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Int64? {
        if let v = try? c.decodeIfPresent(Int64.self, forKey: key) { return v }
        if let d = try? c.decodeIfPresent(Double.self, forKey: key) { return Int64(d) }
        if let s = try? c.decodeIfPresent(String.self, forKey: key) { return Int64(s) }
        return nil
    }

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

    /// YouTube Music 曲目：audioId = videoId。
    static func youtubeMusic(videoId: String, name: String, artist: String,
                             album: String? = nil, durationMs: Int? = nil,
                             coverUrl: String? = nil) -> Track {
        var t = Track(
            stableKey: makeStableKey(channelId: SourceRegistry.youtubeMusicId, audioId: videoId),
            channelId: SourceRegistry.youtubeMusicId,
            audioId: videoId,
            name: name,
            artist: artist
        )
        t.album = album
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
        state = (try? c.decodeIfPresent(String.self, forKey: .state)) ?? "paused"
        basePositionMs = Track.flexInt64(c, .basePositionMs) ?? 0
        baseTimestampMs = Track.flexInt64(c, .baseTimestampMs) ?? 0
        playbackRate = (try? c.decodeIfPresent(Double.self, forKey: .playbackRate)) ?? 1
        repeatMode = Track.flexInt64(c, .repeatMode).map { Int(clamping: $0) }
        if let b = try? c.decodeIfPresent(Bool.self, forKey: .shuffleEnabled) {
            shuffleEnabled = b
        } else if let n = Track.flexInt64(c, .shuffleEnabled) {
            shuffleEnabled = n != 0
        } else {
            shuffleEnabled = nil
        }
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

    enum CodingKeys: String, CodingKey {
        case allowMemberControl, autoPauseOnMemberChange, shareAudioLinks
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allowMemberControl = (try? c.decodeIfPresent(Bool.self, forKey: .allowMemberControl)) ?? true
        autoPauseOnMemberChange = (try? c.decodeIfPresent(Bool.self, forKey: .autoPauseOnMemberChange)) ?? true
        shareAudioLinks = (try? c.decodeIfPresent(Bool.self, forKey: .shareAudioLinks)) ?? true
    }
}

// MARK: - Member
struct Member: Codable, Equatable, Identifiable {
    var userUuid: String
    var userId: String?
    var nickname: String
    var role: String
    var joinedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case userUuid, userId, nickname, role, joinedAt
    }

    var id: String { userUuid.isEmpty ? "member-\(nickname)" : userUuid }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        userUuid = (try? c.decode(String.self, forKey: .userUuid)) ?? ""
        userId = try? c.decodeIfPresent(String.self, forKey: .userId)
        nickname = (try? c.decode(String.self, forKey: .nickname)) ?? "听众"
        role = (try? c.decode(String.self, forKey: .role)) ?? "listener"
        joinedAt = Track.flexInt64(c, .joinedAt)
    }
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

    enum CodingKeys: String, CodingKey {
        case roomId, version, schemaVersion, controllerUserUuid, controllerUserId
        case controllerHeartbeatAt, settings, members, queue, currentIndex, track, playback
        case controllerOfflineSince, roomStatus, closedReason, updatedAt
    }

    /// 宽松解码：任一子字段异常都不影响房间其余状态（成员/队列/播放进度）可用。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roomId = try? c.decodeIfPresent(String.self, forKey: .roomId)
        version = Track.flexInt64(c, .version).map { Int(clamping: $0) }
        schemaVersion = Track.flexInt64(c, .schemaVersion).map { Int(clamping: $0) }
        controllerUserUuid = try? c.decodeIfPresent(String.self, forKey: .controllerUserUuid)
        controllerUserId = try? c.decodeIfPresent(String.self, forKey: .controllerUserId)
        controllerHeartbeatAt = Track.flexInt64(c, .controllerHeartbeatAt)
        settings = try? c.decodeIfPresent(RoomSettings.self, forKey: .settings)
        members = try? c.decodeIfPresent([Member].self, forKey: .members)
        queue = try? c.decodeIfPresent([Track].self, forKey: .queue)
        currentIndex = Track.flexInt64(c, .currentIndex).map { Int(clamping: $0) }
        track = try? c.decodeIfPresent(Track.self, forKey: .track)
        playback = try? c.decodeIfPresent(PlaybackState.self, forKey: .playback)
        controllerOfflineSince = Track.flexInt64(c, .controllerOfflineSince)
        roomStatus = try? c.decodeIfPresent(String.self, forKey: .roomStatus)
        closedReason = try? c.decodeIfPresent(String.self, forKey: .closedReason)
        updatedAt = Track.flexInt64(c, .updatedAt)
    }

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
/// 宽松解码：即使 `state` 解析失败也能拿到 roomId / token / wsUrl / joinSecret 等关键字段。
struct RoomResponse: Decodable {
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

    enum CodingKeys: String, CodingKey {
        case ok, roomId, userUuid, userId, nickname, role, memberSecret, joinSecret
        case autoPauseOnJoin, token, state, wsUrl, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? false
        roomId = try? c.decodeIfPresent(String.self, forKey: .roomId)
        userUuid = try? c.decodeIfPresent(String.self, forKey: .userUuid)
        userId = try? c.decodeIfPresent(String.self, forKey: .userId)
        nickname = try? c.decodeIfPresent(String.self, forKey: .nickname)
        role = try? c.decodeIfPresent(String.self, forKey: .role)
        memberSecret = try? c.decodeIfPresent(String.self, forKey: .memberSecret)
        joinSecret = try? c.decodeIfPresent(String.self, forKey: .joinSecret)
        autoPauseOnJoin = try? c.decodeIfPresent(Bool.self, forKey: .autoPauseOnJoin)
        token = try? c.decodeIfPresent(String.self, forKey: .token)
        state = try? c.decodeIfPresent(RoomState.self, forKey: .state)
        wsUrl = try? c.decodeIfPresent(String.self, forKey: .wsUrl)
        error = try? c.decodeIfPresent(String.self, forKey: .error)
    }
}

struct StateResponse: Decodable {
    var ok: Bool
    var state: RoomState?
    var expectedPositionMs: Int64?
    var serverNowMs: Int64?
    var autoPauseOnJoin: Bool?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case ok, state, expectedPositionMs, serverNowMs, autoPauseOnJoin, error
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decodeIfPresent(Bool.self, forKey: .ok)) ?? false
        state = try? c.decodeIfPresent(RoomState.self, forKey: .state)
        expectedPositionMs = Track.flexInt64(c, .expectedPositionMs)
        serverNowMs = Track.flexInt64(c, .serverNowMs)
        autoPauseOnJoin = try? c.decodeIfPresent(Bool.self, forKey: .autoPauseOnJoin)
        error = try? c.decodeIfPresent(String.self, forKey: .error)
    }
}

// MARK: - Source registry
enum SourceRegistry {
    static let neteaseId = "netease"
    static let bilibiliId = "bilibili"
    static let youtubeMusicId = "youtubeMusic"
    static let localId = "local"
    static let subsonicId = "subsonic"

    static func displayName(_ id: String) -> String {
        switch id {
        case neteaseId:      return "网易云音乐"
        case bilibiliId:     return "哔哩哔哩"
        case youtubeMusicId: return "YouTube Music"
        case localId:        return "本地音乐"
        case subsonicId:     return "自建音乐服务器"
        default:             return id
        }
    }
}
