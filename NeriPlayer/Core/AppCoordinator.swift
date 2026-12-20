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
    /// 网易云音源无法播放时，自动匹配并切换到 B 站音源
    @Published var autoFallbackSource: Bool = true {
        didSet { UserDefaults.standard.set(autoFallbackSource, forKey: "auto_fallback_source") }
    }
    /// 已匹配到的 B 站视频（key = "channelId:audioId"），每次播放时重新解析音频地址
    private var fallbackChoice: [String: BiliVideo] = [:]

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
        if UserDefaults.standard.object(forKey: "auto_fallback_source") != nil {
            autoFallbackSource = UserDefaults.standard.bool(forKey: "auto_fallback_source")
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
        engine.onPlaybackFailed = { [weak self] reason in
            Task { @MainActor in self?.handlePlaybackFailed(reason) }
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
        // 更新队列里的曲目（例如 B站解析出 cid 后 stableKey 变化，或自动换源后替换为 B 站音源）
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
            if let url = try await netease.playUrl(id: track.audioId), !url.isEmpty {
                return url
            }
            // 网易云返回空地址（版权 / VIP / 下架）：尝试自动切换到 B 站音源
            if let fb = await fallbackToBilibili(for: track, reason: "网易云暂无可用地址") {
                track = fb
                return fb.streamUrl
            }
            if !autoFallbackSource { statusMessage = "网易云暂无可用播放地址" }
            return nil
        } catch {
            let msg = error.localizedDescription
            if let fb = await fallbackToBilibili(for: track, reason: msg) {
                track = fb
                return fb.streamUrl
            }
            if !autoFallbackSource { statusMessage = "解析失败：\(msg)" }
            return nil
        }
    }

    // MARK: - 自动换源（网易云 → B 站音源）
    /// AVPlayer 加载 / 播放失败时的兜底：网易云音源无法播放则自动匹配 B 站视频音频。
    private func handlePlaybackFailed(_ reason: String) {
        guard let track = currentTrack else { return }
        guard autoFallbackSource, track.channelId == SourceRegistry.neteaseId else {
            statusMessage = "播放失败：\(reason)"
            return
        }
        if ltw.isInRoom && !isController {
            statusMessage = "播放失败：\(reason)"
            return
        }
        let startAt = max(0, positionMs)
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            guard let fb = await self.fallbackToBilibili(for: track, reason: reason) else { return }
            guard !Task.isCancelled else { return }
            let ok = await self.startLocal(track: fb, startAtMs: startAt, shouldPlay: true)
            guard ok, self.ltw.isInRoom, let cur = self.currentTrack else { return }
            self.ltw.sendSetTrack(track: cur, queue: self.queue, currentIndex: self.currentIndex,
                                  positionMs: self.positionMs, shouldPlay: true,
                                  repeatMode: self.repeatMode, shuffleEnabled: self.shuffleEnabled)
        }
    }

    /// 用「歌名 + 歌手」在 B 站搜索并解析音频流，返回替换后的 B 站 Track（保留原网易云展示信息）。
    private func fallbackToBilibili(for track: Track, reason: String) async -> Track? {
        guard autoFallbackSource, track.channelId == SourceRegistry.neteaseId else { return nil }
        if ltw.isInRoom && !isController {
            statusMessage = "当前歌曲无法播放，等待房主切换"
            return nil
        }
        let key = "\(track.channelId):\(track.audioId)"
        var choice = fallbackChoice[key]
        if choice == nil {
            let keyword = "\(track.name) \(track.artist)".trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty else {
                statusMessage = "网易云无法播放，且歌曲信息为空，无法自动换源"
                return nil
            }
            statusMessage = "网易云无法播放（\(reason)），正在自动切换到 B 站音源…"
            do {
                let videos = try await bilibili.search(keyword: keyword, page: 1, pageSize: 12)
                guard let best = Self.bestBilibiliMatch(videos, name: track.name, artist: track.artist,
                                                        durationSeconds: track.durationMs.map { Double($0) / 1000.0 }) else {
                    statusMessage = "网易云无法播放，未在 B 站找到匹配的音频视频"
                    return nil
                }
                fallbackChoice[key] = best
                choice = best
            } catch {
                statusMessage = "网易云无法播放，B 站搜索失败：\(error.localizedDescription)"
                return nil
            }
        }
        guard let video = choice else { return nil }
        do {
            let resolved = try await bilibili.resolveStream(bvid: video.bvid, cid: nil)
            guard let url = resolved.url, !url.isEmpty else {
                statusMessage = "已匹配 B 站视频《\(video.name)》，但未获取到音频流"
                return nil
            }
            var fb = video.track
            fb.subAudioId = resolved.cid
            fb.stableKey = Track.makeStableKey(channelId: fb.channelId, audioId: fb.audioId,
                                               subAudioId: resolved.cid)
            fb.streamUrl = url
            fb.streamUrls = [url]
            fb.name = track.name
            fb.artist = track.artist
            fb.album = track.album
            fb.coverUrl = track.coverUrl ?? fb.coverUrl
            fb.durationMs = track.durationMs ?? fb.durationMs
            statusMessage = "网易云无法播放，已自动切换到 B 站音源：\(video.name)"
            return fb
        } catch {
            statusMessage = "B 站音源解析失败：\(error.localizedDescription)"
            return nil
        }
    }

    private static func normalizedForMatch(_ s: String) -> String {
        let lowered = s.lowercased()
        return String(String.UnicodeScalarView(lowered.unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }))
    }

    /// 在 B 站搜索结果中挑选最匹配的视频：标题需包含歌名，歌手命中与时长接近者优先。
    private static func bestBilibiliMatch(_ videos: [BiliVideo], name: String,
                                          artist: String, durationSeconds: Double?) -> BiliVideo? {
        let targetName = normalizedForMatch(name)
        guard !targetName.isEmpty else { return nil }
        let separators: Set<Character> = ["/", "、", ",", "&", "，"]
        let artistTokens = artist.split(whereSeparator: { separators.contains($0) })
            .map { normalizedForMatch(String($0)) }
            .filter { !$0.isEmpty }
        var best: (video: BiliVideo, score: Double)?
        for (idx, v) in videos.enumerated() {
            let vt = normalizedForMatch(v.name)
            guard !vt.isEmpty, vt.contains(targetName) else { continue }
            var score = 60.0
            let va = normalizedForMatch(v.author)
            if artistTokens.contains(where: { vt.contains($0) || va.contains($0) }) { score += 20 }
            if !artistTokens.isEmpty, let first = artistTokens.first, va.contains(first) { score += 10 }
            if let d = durationSeconds, d > 0, let vd = v.durationSeconds, vd > 0 {
                let delta = abs(Double(vd) - d)
                score += max(0, 30 - delta)
            }
            score += max(0, 5 - Double(idx) * 0.5)
            if best == nil || score > best!.score { best = (v, score) }
        }
        return best?.video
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
