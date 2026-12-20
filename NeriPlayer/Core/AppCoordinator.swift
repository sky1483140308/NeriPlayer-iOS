import Foundation
import Combine
import UIKit

/// Central coordinator binding playback, listen-together sync and lyrics.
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
    /// 首页「继续播放」：最近播放过的网易云队列（本地持久化，最多 6 条）
    @Published var recentPlays: [RecentPlay] = []

    let engine = AudioEngine()
    let ltw = LTWClient()
    let netease = NeteaseAPI.shared
    let bilibili = BilibiliAPI.shared
    let local = LocalLibrary()

    var currentSourceName: String { SourceRegistry.displayName(activeSource) }

    /// Whether this device is the room controller (房主).
    @Published private(set) var isController = false
    private var cancellables = Set<AnyCancellable>()
    private var startTask: Task<Void, Never>?

    var currentTrack: Track? {
        guard currentIndex >= 0, currentIndex < queue.count else { return nil }
        return queue[currentIndex]
    }

    var roomInviteLink: String? {
        guard let rid = ltw.roomId, ltw.isController else { return nil }
        return ltw.makeInviteLink(roomId: rid, joinSecret: ltw.joinSecret)
    }

    init() {
        if let saved = UserDefaults.standard.string(forKey: "active_source") {
            activeSource = saved
        }
        if let data = UserDefaults.standard.data(forKey: "recent_plays"),
           let items = try? JSONDecoder().decode([RecentPlay].self, from: data) {
            recentPlays = items
        }
        // 把子对象的变更转发给 AppCoordinator，保证观察 app 的视图能随一起听/账号状态刷新
        ltw.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &cancellables)
        netease.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &cancellables)
        bilibili.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &cancellables)
        ltw.onEvent = { [weak self] event in
            Task { @MainActor in self?.handleLTWEvent(event) }
        }
        ltw.playbackProvider = { [weak self] in
            guard let self else {
                return LTWLocalPlayback(track: nil, queue: [], currentIndex: 0, positionMs: 0,
                                        isPlaying: false, repeatMode: 0, shuffleEnabled: false)
            }
            return LTWLocalPlayback(track: self.currentTrack, queue: self.queue,
                                    currentIndex: self.currentIndex, positionMs: self.positionMs,
                                    isPlaying: self.isPlaying, repeatMode: self.repeatMode,
                                    shuffleEnabled: self.shuffleEnabled)
        }

        engine.$currentTime
            .receive(on: DispatchQueue.main)
            .sink { [weak self] seconds in
                guard let self else { return }
                self.positionMs = Int64(max(0, seconds) * 1000)
                self.activeLyricIndex = LyricParser.activeIndex(for: self.positionMs, in: self.lyrics)
            }
            .store(in: &cancellables)

        engine.onTrackEnded = { [weak self] in
            Task { @MainActor in self?.handleTrackEnded() }
        }
    }

    // MARK: - Local playback
    /// 播放单曲（会切换队列为当前歌曲，除非它已在队列里）
    func playTrack(_ track: Track) async {
        if let idx = queue.firstIndex(where: { sameTrack($0, track) }) {
            currentIndex = idx
        } else {
            queue = [track]
            currentIndex = 0
        }
        await startLocal(track: track, startAtMs: 0, shouldPlay: true)
        if ltw.isInRoom, let t = currentTrack {
            ltw.sendSetTrack(track: t, queue: queue, currentIndex: currentIndex, positionMs: 0,
                             shouldPlay: true, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        }
    }

    /// 内部：解析地址并加载播放
    @discardableResult
    private func startLocal(track: Track, startAtMs: Int64, shouldPlay: Bool) async -> Bool {
        var resolved = track
        guard let url = await resolveStreamURL(for: &resolved), !url.isEmpty else {
            if statusMessage.isEmpty { statusMessage = "无法获取播放地址（检查登录或网络）" }
            return false
        }
        // 更新队列里的曲目（例如 B站解析出 cid 后 stableKey 变化）
        if let idx = queue.firstIndex(where: { $0.channelId == track.channelId && $0.audioId == track.audioId }) {
            queue[idx] = resolved
            if idx == currentIndex || currentIndex >= queue.count { currentIndex = idx }
        }
        engine.play(track: resolved, url: url, autoplay: false)
        let start = max(0, startAtMs)
        positionMs = start
        engine.seek(to: Double(start) / 1000.0)
        if shouldPlay {
            engine.play()
            isPlaying = true
        } else {
            engine.pause()
            isPlaying = false
        }
        await loadLyrics(for: resolved)
        activeLyricIndex = LyricParser.activeIndex(for: positionMs, in: lyrics)
        return true
    }

    func togglePlay() {
        guard engine.currentTrack != nil else {
            if let t = currentTrack {
                Task { await startLocal(track: t, startAtMs: 0, shouldPlay: true) }
            }
            return
        }
        engine.togglePlay()
        isPlaying = engine.isPlaying
        guard ltw.isInRoom else { return }
        let pos = Int64(engine.positionMs)
        if isPlaying {
            ltw.sendPlay(positionMs: pos, track: currentTrack, queue: queue, currentIndex: currentIndex,
                         repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        } else {
            ltw.sendPause(positionMs: pos, track: currentTrack, queue: queue, currentIndex: currentIndex,
                          repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        }
    }

    func seek(to ms: Int64) {
        let target = max(0, ms)
        positionMs = target
        engine.seek(to: Double(target) / 1000.0)
        activeLyricIndex = LyricParser.activeIndex(for: positionMs, in: lyrics)
        guard ltw.isInRoom else { return }
        ltw.sendSeek(positionMs: target, track: currentTrack, queue: queue, currentIndex: currentIndex,
                     shouldPlay: isPlaying, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
    }

    func skipNext() {
        guard !queue.isEmpty else { return }
        let next = (currentIndex + 1) % queue.count
        switchToQueueIndex(next)
    }

    func skipPrevious() {
        guard !queue.isEmpty else { return }
        if positionMs > 3000 {
            seek(to: 0)
            return
        }
        let prev = currentIndex > 0 ? currentIndex - 1 : queue.count - 1
        switchToQueueIndex(prev)
    }

    private func switchToQueueIndex(_ index: Int) {
        guard index >= 0, index < queue.count else { return }
        currentIndex = index
        guard let track = currentTrack else { return }
        let shouldPlay = isPlaying || ltw.isInRoom
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            let ok = await self.startLocal(track: track, startAtMs: 0, shouldPlay: shouldPlay)
            guard ok, self.ltw.isInRoom, let cur = self.currentTrack else { return }
            self.ltw.sendSetTrack(track: cur, queue: self.queue, currentIndex: self.currentIndex,
                                  positionMs: 0, shouldPlay: shouldPlay,
                                  repeatMode: self.repeatMode, shuffleEnabled: self.shuffleEnabled)
        }
    }

    /// 从播放队列指定位置开始播放（队列面板点击）
    func playQueueIndex(_ index: Int) {
        guard index >= 0, index < queue.count, index != currentIndex else { return }
        switchToQueueIndex(index)
    }

    /// 循环模式：0 顺序 → 1 单曲循环 → 2 列表循环
    func cycleRepeatMode() {
        repeatMode = (repeatMode + 1) % 3
        if ltw.isInRoom {
            ltw.sendPlaybackMode(repeatMode: repeatMode, shuffleEnabled: shuffleEnabled, positionMs: positionMs)
        }
    }

    func toggleShuffle() {
        shuffleEnabled.toggle()
        if ltw.isInRoom {
            ltw.sendPlaybackMode(repeatMode: repeatMode, shuffleEnabled: shuffleEnabled, positionMs: positionMs)
        }
    }

    // MARK: - Room hosting / joining
    /// 创建房间；成功返回 nil，失败返回错误文案
    func createRoom(server: String?) async -> String? {
        guard let track = currentTrack, !queue.isEmpty else {
            return "请先在「发现」或「搜索」播放一首歌，再创建一起听房间"
        }
        let snapshot = InitialSnapshot(
            queue: queue,
            currentIndex: currentIndex,
            track: track,
            settings: RoomSettings(),
            isPlaying: isPlaying,
            positionMs: positionMs,
            repeatMode: repeatMode,
            shuffleEnabled: shuffleEnabled,
            shuffleRestoreQueue: nil
        )
        do {
            let link = try await ltw.createRoom(server: server, snapshot: snapshot)
            isController = ltw.isController
            if let state = ltw.roomState {
                applyRoomState(state)
            }
            UIPasteboard.general.string = link
            statusMessage = "房间已创建：\(ltw.roomId ?? "")"
            return nil
        } catch {
            let msg = error.localizedDescription
            statusMessage = "创建失败：\(msg)"
            return msg
        }
    }

    /// 加入房间；成功返回 nil，失败返回错误文案
    func joinRoom(server: String?, invite: String) async -> String? {
        do {
            try await ltw.joinRoom(server: server, invite: invite)
            isController = ltw.isController
            if let state = ltw.roomState {
                applyRemoteState(state, expectedPositionMs: nil,
                                 receivedAtMs: LTWClient.nowMs(), causedByMe: false)
            }
            statusMessage = "已加入房间 \(ltw.roomId ?? "")"
            return nil
        } catch {
            let msg = error.localizedDescription
            statusMessage = "加入失败：\(msg)"
            return msg
        }
    }

    func leaveRoom() {
        startTask?.cancel()
        startTask = nil
        Task { await ltw.leave() }
        isController = false
        statusMessage = "已离开房间"
    }

    // MARK: - LTW event handling
    private func handleLTWEvent(_ event: LTWEvent) {
        let receivedAt = LTWClient.nowMs()
        switch event {
        case .welcome(let role, let state, let expected, _):
            isController = (role == "controller")
            if let state {
                applyRemoteState(state, expectedPositionMs: expected,
                                 receivedAtMs: receivedAt, causedByMe: false)
            }

        case .stateUpdated(let state, let expected, _, let causedBy):
            let causedByMe = (causedBy?["userUuid"] as? String) == ltw.userUuid
            if let state {
                applyRemoteState(state, expectedPositionMs: expected,
                                 receivedAtMs: receivedAt, causedByMe: causedByMe)
            }

        case .roomSuspended:
            statusMessage = "房主暂时离线，房间已挂起"

        case .roomResumed:
            statusMessage = "房主已恢复，继续播放"

        case .roomClosed(let reason):
            isController = false
            engine.pause()
            isPlaying = false
            if let reason, !reason.isEmpty {
                statusMessage = "房间已关闭：\(reason)"
            } else {
                statusMessage = "房间已关闭"
            }
            Task { await ltw.leave() }

        case .controlResult(let ok, let message, _):
            if !ok {
                if let message, !message.isEmpty {
                    statusMessage = "操作被拒绝：\(message)"
                } else {
                    statusMessage = "操作被服务器拒绝"
                }
            }

        case .error(let msg):
            statusMessage = "房间错误：\(msg)"

        case .pong:
            break
        }
    }

    /// 只同步房间元信息（队列/序号/播放模式）
    private func applyRoomState(_ state: RoomState) {
        if let q = state.queue, !q.isEmpty { queue = q }
        if let idx = state.currentIndex, !queue.isEmpty {
            currentIndex = min(max(0, idx), queue.count - 1)
        }
        if let p = state.playback {
            if let r = p.repeatMode { repeatMode = r }
            if let s = p.shuffleEnabled { shuffleEnabled = s }
        }
    }

    /// 应用远端房间状态到本地播放器
    private func applyRemoteState(_ state: RoomState, expectedPositionMs: Int64?,
                                  receivedAtMs: Int64, causedByMe: Bool) {
        if causedByMe { return }
        applyRoomState(state)
        guard let track = currentTrack else { return }
        let shouldPlay = (state.playback?.state ?? "paused") == "playing"

        let now = LTWClient.nowMs()
        let target: Int64
        if let exp = expectedPositionMs {
            let elapsed = max(0, now - receivedAtMs)
            target = max(0, exp + (shouldPlay ? elapsed : 0))
        } else {
            let serverNow = now + ltw.serverTimeOffsetMs
            target = state.estimatedPositionMs(serverNowMs: serverNow)
        }

        let sameTrack = engine.currentTrack?.stableKey == track.stableKey
            && engine.currentTrack?.audioId == track.audioId
        if !sameTrack {
            startTask?.cancel()
            let received = receivedAtMs
            startTask = Task { [weak self] in
                guard let self else { return }
                let extra = shouldPlay ? max(0, LTWClient.nowMs() - received) : 0
                await self.startLocal(track: track, startAtMs: target + extra, shouldPlay: shouldPlay)
            }
            return
        }

        if shouldPlay != isPlaying {
            if shouldPlay { engine.play(); isPlaying = true } else { engine.pause(); isPlaying = false }
        }
        let drift = abs(positionMs - target)
        let threshold: Int64 = shouldPlay ? 900 : 400
        if drift > threshold {
            positionMs = target
            engine.seek(to: Double(target) / 1000.0)
        }
        activeLyricIndex = LyricParser.activeIndex(for: positionMs, in: lyrics)
    }

    // MARK: - Track ended
    private func handleTrackEnded() {
        guard let finished = currentTrack else { return }
        // 听众播完不自行切歌，等房主推进（下一次状态同步会切歌）
        if ltw.isInRoom && !isController {
            isPlaying = false
            engine.pause()
            return
        }
        if repeatMode == 1 {
            engine.seek(to: 0)
            engine.play()
            isPlaying = true
            positionMs = 0
            if ltw.isInRoom {
                ltw.sendPlay(positionMs: 0, track: finished, queue: queue, currentIndex: currentIndex,
                             repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
            }
            return
        }
        guard !queue.isEmpty else { return }
        let next = (currentIndex + 1) % queue.count
        currentIndex = next
        guard let nextTrack = currentTrack else { return }
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            await self.startLocal(track: nextTrack, startAtMs: 0, shouldPlay: true)
            if self.ltw.isInRoom {
                let isCtrl = self.isController
                self.ltw.sendTrackFinished(
                    finishedStableKey: finished.stableKey,
                    track: isCtrl ? self.currentTrack : nil,
                    queue: isCtrl ? self.queue : [],
                    currentIndex: self.currentIndex,
                    shouldPlay: true,
                    repeatMode: self.repeatMode,
                    shuffleEnabled: self.shuffleEnabled
                )
            }
        }
    }

    // MARK: - Stream resolution (按音源路由)
    private func resolveStreamURL(for track: inout Track) async -> String? {
        if track.channelId == SourceRegistry.localId {
            if let uri = track.mediaUri, !uri.isEmpty { return uri }
            return nil
        }
        if track.channelId == SourceRegistry.bilibiliId {
            do {
                let resolved = try await bilibili.resolveStream(bvid: track.audioId, cid: track.subAudioId)
                if let cid = resolved.cid, !cid.isEmpty {
                    track.subAudioId = cid
                    track.stableKey = Track.makeStableKey(channelId: track.channelId,
                                                          audioId: track.audioId,
                                                          subAudioId: cid)
                }
                if let url = resolved.url, !url.isEmpty { return url }
                statusMessage = "B站未返回可播放的音频流"
                return nil
            } catch {
                statusMessage = "B站解析失败：\(error.localizedDescription)"
                return nil
            }
        }
        if let url = track.streamUrl, !url.isEmpty { return url }
        do {
            return try await netease.playUrl(id: track.audioId)
        } catch {
            statusMessage = "解析失败：\(error.localizedDescription)"
            return nil
        }
    }

    /// 播放一批网易云歌曲（歌单/排行榜/搜索结果/每日推荐/私人漫游）
    func play(songs: [NeteaseSong], startAt index: Int = 0) async {
        guard !songs.isEmpty else { return }
        queue = songs.map { $0.track }
        currentIndex = min(max(0, index), queue.count - 1)
        recordRecent(songs: songs, index: currentIndex)
        guard let track = currentTrack else { return }
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            let ok = await self.startLocal(track: track, startAtMs: 0, shouldPlay: true)
            guard ok, self.ltw.isInRoom, let cur = self.currentTrack else { return }
            self.ltw.sendSetTrack(track: cur, queue: self.queue, currentIndex: self.currentIndex,
                                  positionMs: 0, shouldPlay: true,
                                  repeatMode: self.repeatMode, shuffleEnabled: self.shuffleEnabled)
        }
    }

    /// 记录到「继续播放」（UserDefaults 持久化）
    private func recordRecent(songs: [NeteaseSong], index: Int) {
        guard index >= 0, index < songs.count else { return }
        let current = songs[index]
        let item = RecentPlay(
            id: String(current.id),
            title: current.name,
            subtitle: current.artistText,
            coverUrl: current.coverUrl ?? songs.first?.coverUrl,
            songs: songs,
            index: index
        )
        recentPlays.removeAll { $0.id == item.id }
        recentPlays.insert(item, at: 0)
        if recentPlays.count > 6 { recentPlays = Array(recentPlays.prefix(6)) }
        if let data = try? JSONEncoder().encode(recentPlays) {
            UserDefaults.standard.set(data, forKey: "recent_plays")
        }
    }

    /// 播放一批 B站视频（音频流）
    func play(bilibili videos: [BiliVideo], startAt index: Int = 0) async {
        guard !videos.isEmpty else { return }
        queue = videos.map { $0.track }
        currentIndex = min(max(0, index), queue.count - 1)
        guard let track = currentTrack else { return }
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            let ok = await self.startLocal(track: track, startAtMs: 0, shouldPlay: true)
            guard ok, self.ltw.isInRoom, let cur = self.currentTrack else { return }
            self.ltw.sendSetTrack(track: cur, queue: self.queue, currentIndex: self.currentIndex,
                                  positionMs: 0, shouldPlay: true,
                                  repeatMode: self.repeatMode, shuffleEnabled: self.shuffleEnabled)
        }
    }

    func loadLyrics(for track: Track) async {
        guard track.channelId == SourceRegistry.neteaseId else {
            lyrics = []
            activeLyricIndex = nil
            return
        }
        do {
            let result = try await netease.lyrics(id: track.audioId)
            let yrc = LyricParser.parseYRC(result.yrc)
            if !yrc.isEmpty {
                lyrics = yrc
            } else {
                lyrics = LyricParser.parseLRC(result.lrc, translated: result.translated)
            }
        } catch {
            lyrics = []
        }
        activeLyricIndex = LyricParser.activeIndex(for: positionMs, in: lyrics)
    }

    private func sameTrack(_ a: Track, _ b: Track) -> Bool {
        return a.stableKey == b.stableKey || (a.channelId == b.channelId && a.audioId == b.audioId)
    }
}

// MARK: - 最近播放（首页「继续播放」）
struct RecentPlay: Codable, Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String
    let coverUrl: String?
    let songs: [NeteaseSong]
    let index: Int
}
