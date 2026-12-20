import Foundation
import Combine
import UIKit

/// Central coordinator that binds playback, listen-together sync, and lyrics.
/// Handles the tricky part: applying remote state to the local player without
/// feeding control events back into the server (echo), and pushing local
/// control events out when we are the controller.
@MainActor
final class AppCoordinator: ObservableObject {

    @Published var queue: [Track] = []
    @Published var currentIndex: Int = 0
    @Published var isPlaying = false
    @Published var positionMs: Int64 = 0
    @Published var repeatMode: Int = 0
    @Published var shuffleEnabled = false
    @Published var lyrics: [LyricLine] = []
    @Published var activeLyricIndex: Int?
    @Published var statusMessage: String = ""
    @Published var activeSource: String = SourceRegistry.neteaseId {
        didSet { UserDefaults.standard.set(activeSource, forKey: "active_source") }
    }

    let engine = AudioEngine()
    let ltw = LTWClient()
    let netease = NeteaseAPI.shared
    let bilibili = BilibiliAPI.shared
    let local = LocalLibrary()

    var currentSourceName: String { SourceRegistry.displayName(activeSource) }

    /// Whether this device created the room (controller) or joined (listener).
    @Published private(set) var isController = false
    private var applyingRemote = false
    private var cancellables = Set<AnyCancellable>()

    var currentTrack: Track? {
        guard currentIndex >= 0, currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    init() {
        if let saved = UserDefaults.standard.string(forKey: "active_source") {
            activeSource = saved
        }
        ltw.onEvent = { [weak self] event in
            Task { @MainActor in self?.handleLTWEvent(event) }
        }

        engine.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] seconds in
                guard let self else { return }
                if !self.applyingRemote {
                    self.positionMs = Int64(seconds * 1000)
                }
                self.activeLyricIndex = LyricParser.activeIndex(
                    for: self.positionMs, in: self.lyrics)
            }
            .store(in: &cancellables)

        engine.onTrackEnded = { [weak self] in
            Task { @MainActor in self?.handleTrackEnded() }
        }
    }

    // MARK: - Local playback
    func playTrack(_ track: Track) async {
        guard let url = await resolveStreamURL(for: track) else {
            statusMessage = "无法获取播放地址（检查登录或网络）"
            return
        }
        engine.play(track: track, url: url)
        isPlaying = true
        positionMs = 0
        await loadLyrics(for: track)

        // If we are the controller, publish this change to the room.
        if isController && ltw.isConnected {
            pushPlayState()
        }
    }

    func togglePlay() {
        engine.togglePlay()
        isPlaying = engine.isPlaying
        if isController && ltw.isConnected { pushPlayState() }
        else if !isController && ltw.isConnected {
            if isPlaying { ltw.requestPlay(track: currentTrack, positionMs: Int(positionMs)) }
            else { ltw.requestPause(track: currentTrack, positionMs: Int(positionMs)) }
        }
    }

    func seek(to ms: Int64) {
        positionMs = ms
        engine.seek(to: Double(ms) / 1000.0)
        if isController && ltw.isConnected {
            ltw.seek(positionMs: Int(ms), track: currentTrack, queue: queue,
                     currentIndex: currentIndex, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        }
    }

    func skipNext() {
        guard !queue.isEmpty else { return }
        let next = (currentIndex + 1) % queue.count
        currentIndex = next
        if isController && ltw.isConnected {
            ltw.trackFinished(queue: queue, nextIndex: next,
                              repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        }
        if let track = currentTrack { Task { await playTrack(track) } }
    }

    func skipPrevious() {
        guard !queue.isEmpty else { return }
        let prev = currentIndex > 0 ? currentIndex - 1 : queue.count - 1
        currentIndex = prev
        if let track = currentTrack { Task { await playTrack(track) } }
    }

    // MARK: - Room hosting / joining
    func createRoom(server: String) async {
        guard let track = currentTrack else {
            statusMessage = "请先选择一首在线歌曲再创建房间"
            return
        }
        let snapshot = InitialSnapshot(
            track: track,
            queue: queue,
            currentIndex: currentIndex,
            isPlaying: isPlaying,
            positionMs: Int(positionMs),
            repeatMode: repeatMode,
            shuffleEnabled: shuffleEnabled,
            settings: RoomSettings()
        )
        do {
            let invite = try await ltw.createRoom(server: server, snapshot: snapshot)
            isController = true
            statusMessage = "房间已创建：\(invite)"
            UIPasteboard.general.string = invite
        } catch {
            statusMessage = "创建失败：\(error.localizedDescription)"
        }
    }

    func joinRoom(server: String, invite: String) async {
        do {
            try await ltw.joinRoom(server: server, invite: invite)
            isController = (ltw.myRole == "controller")
            statusMessage = "已加入房间 \(ltw.roomId ?? "")"
            applyingRemote = true
            defer { applyingRemote = false }
            apply(roomState: ltw.roomState)
        } catch {
            statusMessage = "加入失败：\(error.localizedDescription)"
        }
    }

    func leaveRoom() {
        ltw.disconnect()
        isController = false
        statusMessage = "已离开房间"
    }

    // MARK: - LTW event handling
    private func handleLTWEvent(_ event: LTWEvent) {
        switch event {
        case .welcome(_, let role, let state, let expectedPos, _):
            isController = (role == "controller")
            applyingRemote = true
            apply(roomState: state)
            applyRemotePosition(expectedPos)
            applyingRemote = false

        case .stateUpdated(let state, let expectedPos, _, let causedBy):
            let causedByMe = (causedBy?["userUuid"] as? String) == ltw.userUuid
            applyingRemote = true
            apply(roomState: state)
            if !causedByMe { applyRemotePosition(expectedPos) }
            applyingRemote = false

        case .roomSuspended:
            statusMessage = "房主暂时离线，房间已挂起"
        case .roomResumed:
            statusMessage = "房主已恢复，继续播放"
        case .roomClosed:
            statusMessage = "房间已关闭"
            isController = false
        case .controlResult(let ok, let message, _):
            if !ok { statusMessage = "控制被拒绝：\(message ?? "未知原因")" }
        case .error(let msg):
            statusMessage = "房间错误：\(msg)"
        case .pong:
            break
        }
    }

    /// Apply remote room state to local queue / track / play state.
    private func apply(roomState: RoomState?) {
        guard let state = roomState else { return }
        if let q = state.queue, !q.isEmpty { queue = q }
        if let idx = state.currentIndex { currentIndex = idx }
        if let p = state.playback {
            repeatMode = p.repeatMode
            shuffleEnabled = p.shuffleEnabled
            let shouldPlay = p.state == "playing"
            if shouldPlay != isPlaying {
                if shouldPlay { engine.play() } else { engine.pause() }
                isPlaying = shouldPlay
            }
        }
        // If current track changed, start it locally.
        if let track = currentTrack, track.stableKey != engine.currentTrack?.stableKey {
            Task { await playTrack(track) }
        }
    }

    /// Correct local playback position using server timestamp.
    private func applyRemotePosition(_ expectedPos: Int64) {
        let corrected = expectedPos + ltw.serverTimeOffsetMs
        positionMs = max(0, corrected)
        engine.seek(to: Double(corrected) / 1000.0)
    }

    private func pushPlayState() {
        ltw.play(positionMs: Int(positionMs), track: currentTrack, queue: queue,
                 currentIndex: currentIndex, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
    }

    private func handleTrackEnded() {
        if repeatMode == 1 {
            engine.seek(to: 0)
            engine.play()
            isPlaying = true
            return
        }
        skipNext()
    }

    // MARK: - Stream resolution (按音源路由)
    func resolveStreamURL(for track: Track) async -> String? {
        if track.channelId == "local", let uri = track.mediaUri, let url = URL(string: uri) {
            return url.absoluteString
        }
        if let url = track.streamUrl, !url.isEmpty { return url }
        do {
            if track.channelId == "bilibili" {
                return try await bilibili.playUrl(bvid: track.audioId, cid: track.subAudioId)
            }
            return try await netease.playUrl(id: track.audioId)
        } catch {
            statusMessage = "解析失败：\(error.localizedDescription)"
            return nil
        }
    }

    /// 播放一批歌曲（歌单/排行榜/搜索结果），从指定下标开始
    func play(songs: [NeteaseSong], startAt index: Int = 0) async {
        guard !songs.isEmpty else { return }
        queue = songs.map { $0.track }
        currentIndex = min(max(0, index), queue.count - 1)
        if let track = currentTrack { await playTrack(track) }
    }

    /// 播放一批 B站视频（音频流），从指定下标开始
    func play(bilibili videos: [BiliVideo], startAt index: Int = 0) async {
        guard !videos.isEmpty else { return }
        queue = videos.map { $0.track }
        currentIndex = min(max(0, index), queue.count - 1)
        if let track = currentTrack { await playTrack(track) }
    }

    func loadLyrics(for track: Track) async {
        guard track.channelId == "netease" else { lyrics = []; return }
        do {
            let result = try await netease.lyrics(id: track.audioId)
            let yrc = LyricParser.parseYRC(result.yrc)
            if !yrc.isEmpty {
                lyrics = yrc
            } else {
                lyrics = LyricParser.parseLRC(result.lrc, translated: result.translated)
            }
            activeLyricIndex = LyricParser.activeIndex(for: positionMs, in: lyrics)
        } catch {
            lyrics = []
        }
    }
}
