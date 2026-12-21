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
    /// 网易云无完整音源时自动切换 B 站音源（对齐原版 neteaseAutoSourceSwitchEnabled）
    @Published var autoBiliSourceEnabled: Bool = true {
        didSet { UserDefaults.standard.set(autoBiliSourceEnabled, forKey: "netease_auto_bili_source") }
    }
    /// 网易云无法播放时优先匹配本地曲库（对齐原版 neteaseLocalSourceFallbackEnabled）
    @Published var autoLocalSourceEnabled: Bool = true {
        didSet { UserDefaults.standard.set(autoLocalSourceEnabled, forKey: "netease_auto_local_source") }
    }
    /// 用户数据层：喜欢 / 本地歌单 / 收藏歌单 / 下载 / 播放统计（对齐安卓媒体库）
    let userLibrary = UserLibrary()
    let sleepTimer = SleepTimer()
    let downloadManager = DownloadManager()
    /// 倍速（一起听房间内锁定 1.0）
    @Published var playbackRate: Float = 1.0
    /// 逐字 Karaoke 歌词开关
    @Published var karaokeEnabled: Bool = UserDefaults.standard.bool(forKey: "karaoke_enabled") {
        didSet { UserDefaults.standard.set(karaokeEnabled, forKey: "karaoke_enabled") }
    }
    /// 当前实际播放音频来源标记（自动换源 / 试听片段时非空，用于播放栏徽标与提示）
    @Published var activeAudioSourceLabel: String?
    /// 试听片段等提示文案
    @Published var activeAudioNotice: String?
    /// 本曲已匹配到的 B 站自动换源候选（key = "channelId:audioId"）
    private var activeAutoBiliCandidate: [String: (bvid: String, cid: String, title: String)] = [:]
    /// B 站自动换源候选缓存（key = "channelId:audioId"）
    private var autoBiliCache: [String: (bvid: String, cid: String, title: String)] = [:]
    /// B 站自动换源已解析音频缓存（key = "channelId:audioId:bvid"，15 分钟有效）
    private var autoBiliAudioCache: [String: (audio: ResolvedAudio, at: Date)] = [:]
    /// B 站搜索原始结果短缓存（key = "query|durationFilter"，60 秒有效，用于失败重试/备用候选重解析提速）
    private var biliSearchCache: [String: (items: [BiliVideo], at: Date)] = [:]
    /// 已解析但未使用的备用音频流（原版 PlaybackUrlCandidate：主候选失败时直接尝试）
    private var backupStreams: [String: [ResolvedAudio]] = [:]
    /// 连续播放失败计数（原版 consecutivePlayFailures，上限 MAX_CONSECUTIVE_FAILURES = 10）
    private var consecutivePlayFailures = 0
    /// 当前曲目已进行过的运行中失败刷新次数（原版 URL 刷新冷却：每首歌只刷新一次后转入失败推进）
    private var refreshAttempts = 0
    /// 播放统计去重：同一首歌因续播/换源重复调用 applyResolution 时只记录一次
    private var lastStatKey = ""
    private var lastStatDate = Date.distantPast

    let engine = AudioEngine()
    let ltw = LTWClient()
    let netease = NeteaseAPI.shared
    let bilibili = BilibiliAPI.shared
    let youtube = YouTubeMusicAPI.shared
    let local = LocalLibrary()
    let spotify = SpotifyAPI.shared
    /// 供 ASWebAuthenticationSession 等无 SwiftUI 环境的回调使用（弱引用，不额外创建实例）。
    static weak var shared: AppCoordinator?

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
        Self.shared = self
        if let saved = UserDefaults.standard.string(forKey: "active_source") {
            activeSource = saved
        }
        if let data = UserDefaults.standard.data(forKey: "recent_plays"),
           let items = try? JSONDecoder().decode([RecentPlay].self, from: data) {
            recentPlays = items
        }
        if UserDefaults.standard.object(forKey: "netease_auto_bili_source") != nil {
            autoBiliSourceEnabled = UserDefaults.standard.bool(forKey: "netease_auto_bili_source")
        } else if UserDefaults.standard.object(forKey: "auto_fallback_source") != nil {
            // 兼容 0.3.1 旧开关
            autoBiliSourceEnabled = UserDefaults.standard.bool(forKey: "auto_fallback_source")
        }
        if UserDefaults.standard.object(forKey: "netease_auto_local_source") != nil {
            autoLocalSourceEnabled = UserDefaults.standard.bool(forKey: "netease_auto_local_source")
        }
        // `object(forKey:) as? Float` frequently returns nil for a stored NSNumber;
        // use the typed accessor with an existence check instead.
        if UserDefaults.standard.object(forKey: "playback_rate_v1") != nil {
            let saved = UserDefaults.standard.float(forKey: "playback_rate_v1")
            if saved >= 0.5 && saved <= 2.0 { playbackRate = saved }
        }
        engine.setRate(playbackRate)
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
        youtube.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &cancellables)
        userLibrary.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &cancellables)
        sleepTimer.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &cancellables)
        downloadManager.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in self?.objectWillChange.send() }
        }.store(in: &cancellables)
        sleepTimer.onFire = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.engine.pause()
                self.isPlaying = false
                self.statusMessage = "睡眠定时已到，已暂停播放"
            }
        }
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
        // 锁屏 / 控制中心远程控制（对齐安卓 MediaSessionCallback）
        engine.onRemoteNext = { [weak self] in Task { @MainActor in self?.skipNext() } }
        engine.onRemotePrevious = { [weak self] in Task { @MainActor in self?.skipPrevious() } }
        engine.onRemoteToggleFavorite = { [weak self] in
            Task { @MainActor in _ = self?.toggleFavoriteCurrent() }
        }
        engine.onNowPlayingQueueInfo = { [weak self] in
            guard let self else { return (0, 0) }
            return (self.currentIndex, self.queue.count)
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

    /// 内部：解析地址并加载播放（多源解析 / 自动换源 / 失败推进均在此闭环）
    @discardableResult
    private func startLocal(track: Track, startAtMs: Int64, shouldPlay: Bool) async -> Bool {
        refreshAttempts = 0
        let result = await resolveStream(for: track)
        if Task.isCancelled { return false }
        switch result {
        case .success(let audio):
            consecutivePlayFailures = 0
            _ = await applyResolution(track: track, audio: audio, startAtMs: startAtMs, shouldPlay: shouldPlay)
            return true
        case .failure(let failure):
            consecutivePlayFailures += 1
            activeAudioSourceLabel = nil
            activeAudioNotice = nil
            if failure.kind != .cancelled { statusMessage = failure.message }
            await advanceAfterFailure(shouldPlay: shouldPlay)
            return false
        }
    }

    /// 把解析出的音频流装载到引擎：队列里的歌曲身份保持不变（网易云歌曲自动换源后仍是网易云身份，
    /// 歌词 / 封面 / 一起听 stableKey 不受影响，仅实际音频来自 B 站或本地曲库）。
    @discardableResult
    private func applyResolution(track: Track, audio: ResolvedAudio, startAtMs: Int64,
                                 shouldPlay: Bool, preserveBackup: Bool = false) async -> Track {
        var resolvedTrack = track
        // B 站曲目解析出 cid 后 stableKey 变化：同步回队列
        if track.channelId == SourceRegistry.bilibiliId, let cid = audio.biliCid, !cid.isEmpty {
            resolvedTrack.subAudioId = cid
            resolvedTrack.stableKey = Track.makeStableKey(channelId: track.channelId,
                                                          audioId: track.audioId,
                                                          subAudioId: cid)
            if let idx = queue.firstIndex(where: { $0.channelId == track.channelId && $0.audioId == track.audioId }) {
                queue[idx].subAudioId = cid
                queue[idx].stableKey = resolvedTrack.stableKey
            }
        }
        // 网易云原曲自动换源成功：一起听房主在开启共享音频链接时把实际播放地址随房间状态下发，
        // 听众端解析失败时可直接复用（原版 decorateListenTogetherStreamUrl / audio link fallback）。
        let key = trackKey(track)
        if track.channelId == SourceRegistry.neteaseId, audio.sourceLabel != nil, !audio.url.isEmpty {
            resolvedTrack.streamUrl = audio.url
            resolvedTrack.streamUrls = [audio.url]
            let shareInRoom = ltw.isInRoom && isController && (ltw.roomState?.settings?.shareAudioLinks ?? true)
            if shareInRoom,
               let idx = queue.firstIndex(where: { $0.channelId == track.channelId && $0.audioId == track.audioId }) {
                queue[idx].streamUrl = audio.url
                queue[idx].streamUrls = [audio.url]
            }
        }
        activeAudioSourceLabel = audio.sourceLabel
        activeAudioNotice = audio.notice
        if !preserveBackup { backupStreams[key] = audio.alternates }
        if let bvid = audio.autoBiliBvid, let cid = audio.autoBiliCid {
            activeAutoBiliCandidate[key] = (bvid: bvid, cid: cid, title: audio.autoBiliTitle ?? "")
        } else {
            activeAutoBiliCandidate[key] = nil
        }
        if let label = audio.sourceLabel, !label.isEmpty {
            if let title = audio.autoBiliTitle, !title.isEmpty {
                statusMessage = "网易云无完整音源，已自动切换到 B 站音源：\(title)"
            } else {
                statusMessage = "网易云无完整音源，已自动切换到\(label)"
            }
        } else if let notice = audio.notice {
            statusMessage = notice
        }
        engine.play(track: resolvedTrack, url: audio.url, autoplay: false)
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
        // 播放统计：同一首歌的续播/备用流切换不重复计数
        if resolvedTrack.stableKey != lastStatKey || Date().timeIntervalSince(lastStatDate) > 30 {
            userLibrary.record(track: resolvedTrack)
            lastStatKey = resolvedTrack.stableKey
            lastStatDate = Date()
        }
        await loadLyrics(for: resolvedTrack)
        activeLyricIndex = LyricParser.activeIndex(for: positionMs, in: lyrics)
        return resolvedTrack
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
        // 睡眠定时「播完本首停止」只暂停本机，不通知一起听房间
        if sleepTimer.trackDidEnd() {
            engine.pause()
            isPlaying = false
            statusMessage = "睡眠定时已到，已暂停本机播放"
            return
        }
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

    // MARK: - Stream resolution (按音源路由 / 多源兜底，对齐原版 NeteasePlaybackUrls)
    private func trackKey(_ track: Track) -> String {
        "\(track.channelId):\(track.audioId)"
    }

    private func sharedStreamURL(for track: Track) -> String? {
        if let u = track.streamUrl, !u.isEmpty { return u }
        if let u = track.streamUrls?.first(where: { !$0.isEmpty }) { return u }
        return nil
    }

    /// 解析某首歌的可播放地址：
    /// - 本地 / B 站曲目直接解析各自平台；
    /// - 网易云走「音质级联 → 本地匹配 → B 站自动换源 → 试听片段兜底 → 失败分类」，
    ///   瞬时失败按原版退避（250ms × n，最多 5 次；未确认失败 1 次；明确无版权不重试）。
    private func resolveStream(for track: Track,
                               allowAlternate: Bool = true,
                               failedBiliCandidate: String? = nil,
                               deferAlternates: Bool = false) async -> StreamResolveResult {
        if track.channelId == SourceRegistry.localId {
            guard let uri = track.mediaUri, !uri.isEmpty else {
                return .failure(StreamResolveFailure(kind: .definitive,
                                                     message: "本地文件不可用（请重新从「文件」导入）"))
            }
            return .success(ResolvedAudio(url: uri))
        }

        if track.channelId == SourceRegistry.subsonicId {
            guard let url = SubsonicAPI.shared.streamURL(songId: track.audioId) else {
                return .failure(StreamResolveFailure(kind: .definitive,
                                                     message: "尚未設定 Subsonic 伺服器，請到設定頁填 URL / 帳號 / 密碼"))
            }
            return .success(ResolvedAudio(url: url))
        }

        if track.channelId == SourceRegistry.bilibiliId {
            do {
                let resolved = try await bilibili.resolveStreams(bvid: track.audioId, cid: track.subAudioId)
                guard let url = resolved.urls.first, !url.isEmpty else {
                    return .failure(StreamResolveFailure(kind: .unconfirmed, message: "B站未返回可播放的音频流"))
                }
                var audio = ResolvedAudio(url: url, biliCid: resolved.cid)
                audio.alternates = resolved.urls.dropFirst().map {
                    ResolvedAudio(url: $0, biliCid: resolved.cid)
                }
                return .success(audio)
            } catch {
                return .failure(StreamResolveFailure(kind: .transient,
                                                     message: "B站解析失败：\(error.localizedDescription)"))
            }
        }

        if track.channelId == SourceRegistry.youtubeMusicId {
            var lastFailure: StreamResolveFailure?
            for attempt in 0..<2 {
                if Task.isCancelled {
                    return .failure(StreamResolveFailure(kind: .cancelled, message: "已取消"))
                }
                do {
                    let resolved = try await youtube.resolveAudio(videoId: track.audioId)
                    return .success(ResolvedAudio(url: resolved.url))
                } catch is CancellationError {
                    return .failure(StreamResolveFailure(kind: .cancelled, message: "已取消"))
                } catch let error as YouTubeError {
                    if case .loginRequired = error {
                        return .failure(StreamResolveFailure(kind: .requiresLogin,
                                                             message: error.localizedDescription))
                    }
                    lastFailure = StreamResolveFailure(kind: .unconfirmed, message: error.localizedDescription)
                } catch {
                    lastFailure = StreamResolveFailure(kind: .transient,
                                                       message: "YouTube 解析失败：\(error.localizedDescription)")
                }
                if attempt == 0 {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
            return .failure(lastFailure ?? StreamResolveFailure(kind: .unconfirmed,
                                                                message: "YouTube 未返回可播放音频流"))
        }

        var retryNumber = 0
        while true {
            if Task.isCancelled {
                return .failure(StreamResolveFailure(kind: .cancelled, message: "已取消"))
            }
            let result = await resolveNeteaseOnce(for: track,
                                                  allowAlternate: allowAlternate,
                                                  failedBiliCandidate: failedBiliCandidate,
                                                  deferAlternates: deferAlternates)
            guard case .failure(let failure) = result else { return result }
            let allowed: Int
            switch failure.kind {
            case .transient: allowed = AutoSourceSwitch.transientRetryCount
            case .unconfirmed: allowed = 1
            case .definitive, .requiresLogin, .cancelled: allowed = 0
            }
            if retryNumber >= allowed { return result }
            retryNumber += 1
            try? await Task.sleep(nanoseconds: UInt64(250 * retryNumber) * 1_000_000)
        }
    }

    /// 单次请求某个音质（供首选音质与并发降级复用）。
    private func fetchNeteaseLevel(track: Track, level: String) async -> NeteaseSingleOutcome {
        do {
            let attempt = try await netease.fetchPlayback(id: track.audioId, level: level)
            switch attempt {
            case .requiresLogin:
                return .requiresLogin
            case .success(let stream):
                var url = stream.url
                if url.hasPrefix("http://") {
                    url = "https://" + url.dropFirst("http://".count)
                }
                let audio = ResolvedAudio(url: url,
                                          notice: stream.isPreview ? "仅可试听片段" : nil,
                                          isPreview: stream.isPreview)
                return stream.isPreview ? .preview(audio) : .full(audio)
            case .failure(let reason, let requiresPurchase):
                return .failure(reason, requiresPurchase)
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .transient("网易云解析异常：\(error.localizedDescription)")
        }
    }

    /// 单轮网易云解析（提速版）：
    /// 1) 先只请求用户所选音质——网易云接口通常会自动降级返回当前账号可用的最高音质，
    ///    不再像原版那样对 8 档音质逐个串行等待（无版权歌曲可省 7 次请求 ≈ 0.4~0.8s）；
    /// 2) 首选音质明确不可播（无版权 / 无地址）时，其余音质**并发**降级，按优先级取结果；
    /// 3) 需要登录 / 仅试听片段时立刻停止，转本地曲库 / B 站自动换源寻找完整版。
    private func resolveNeteaseOnce(for track: Track,
                                    allowAlternate: Bool,
                                    failedBiliCandidate: String?,
                                    deferAlternates: Bool) async -> StreamResolveResult {
        let candidates = NeteaseAPI.qualityCandidates(preferred: netease.quality.apiLevel)
        var previewFallback: ResolvedAudio?
        var requiresLogin = false
        var lastFailure: NeteasePlaybackFailureReason?
        var lastRequiresPurchase = false

        if let firstLevel = candidates.first {
            let firstOutcome = await fetchNeteaseLevel(track: track, level: firstLevel)
            switch firstOutcome {
            case .full(let audio):
                return .success(audio)
            case .preview(let audio):
                previewFallback = audio
            case .requiresLogin:
                requiresLogin = true
            case .failure(let reason, let purchase):
                lastFailure = reason
                lastRequiresPurchase = purchase
            case .transient(let message):
                return .failure(StreamResolveFailure(kind: .transient, message: message))
            case .cancelled:
                return .failure(StreamResolveFailure(kind: .cancelled, message: "已取消"))
            }
        }

        if !requiresLogin, previewFallback == nil, lastFailure != nil, candidates.count > 1 {
            let rest = Array(candidates.dropFirst())
            let outcomes = await withTaskGroup(of: (Int, NeteaseSingleOutcome).self) { group in
                for (idx, level) in rest.enumerated() {
                    group.addTask { [weak self] in
                        guard let self else { return (idx, NeteaseSingleOutcome.cancelled) }
                        return (idx, await self.fetchNeteaseLevel(track: track, level: level))
                    }
                }
                var collected: [(Int, NeteaseSingleOutcome)] = []
                for await item in group { collected.append(item) }
                return collected.sorted { $0.0 < $1.0 }
            }
            var fallbackFull: ResolvedAudio?
            for (_, outcome) in outcomes {
                switch outcome {
                case .full(let audio):
                    if fallbackFull == nil { fallbackFull = audio }
                case .preview(let audio):
                    if previewFallback == nil { previewFallback = audio }
                case .requiresLogin:
                    requiresLogin = true
                case .failure(let reason, let purchase):
                    lastFailure = reason
                    lastRequiresPurchase = purchase
                case .transient:
                    break
                case .cancelled:
                    return .failure(StreamResolveFailure(kind: .cancelled, message: "已取消"))
                }
                if fallbackFull != nil { break }
            }
            if let audio = fallbackFull { return .success(audio) }
        }

        var searchedAutoBili = false
        if allowAlternate, previewFallback != nil || lastFailure == .noPermission {
            if let alternate = await resolveAlternateSource(for: track,
                                                            failedBiliCandidate: failedBiliCandidate,
                                                            deferAlternates: deferAlternates) {
                return .success(alternate)
            }
            searchedAutoBili = autoBiliSourceEnabled
        }

        if let preview = previewFallback { return .success(preview) }
        if requiresLogin {
            return .failure(StreamResolveFailure(kind: .requiresLogin,
                                                 message: "网易云该歌曲需要登录（或会员）后播放"))
        }

        var kind: StreamResolveFailure.Kind
        if lastFailure == .noPermission {
            kind = .definitive
        } else if lastFailure == .noPlayUrl {
            kind = .unconfirmed
        } else {
            kind = .transient
        }
        if kind == .definitive && searchedAutoBili { kind = .unconfirmed }

        let message: String
        if lastFailure == .noPermission {
            message = lastRequiresPurchase
                ? "网易云需要会员或购买，未找到可替代音源"
                : "网易云无版权或已下架，未找到可替代音源"
        } else if lastFailure == .noPlayUrl {
            message = "网易云未返回播放地址，未找到可替代音源"
        } else {
            message = "网易云解析失败（检查登录或网络）"
        }
        return .failure(StreamResolveFailure(kind: kind, message: message))
    }

    /// 原版 resolveNeteaseAlternateSource：先本地曲库匹配，再（听众）复用房间共享音频链接，最后 B 站自动换源。
    private func resolveAlternateSource(for track: Track,
                                        failedBiliCandidate: String?,
                                        deferAlternates: Bool) async -> ResolvedAudio? {
        if autoLocalSourceEnabled {
            let candidates = AutoSourceSwitch.selectLocalFallbackCandidates(track: track, localTracks: local.tracks)
            for candidate in candidates {
                if let uri = candidate.mediaUri, !uri.isEmpty {
                    return ResolvedAudio(url: uri, sourceLabel: "本地音源")
                }
            }
        }
        if ltw.isInRoom && !isController, let shared = sharedStreamURL(for: track) {
            return ResolvedAudio(url: shared, sourceLabel: "共享音源")
        }
        if autoBiliSourceEnabled {
            return await resolveAutoBiliSource(for: track,
                                               failedBiliCandidate: failedBiliCandidate,
                                               deferAlternates: deferAlternates)
        }
        return nil
    }

    /// B 站自动换源（原版 NeteaseFallbackResolver + selectNeteaseBiliSources 的并发提速版）：
    /// - 上次命中的候选优先直接复用（15 分钟内已解析音频流瞬时返回）；
    /// - 3 组查询（歌名 歌手 / 歌手 歌名 / 歌名，各加「无损」）**并发**搜索，合并去重后按候选得分降序；
    /// - 候选最多 3 路**并发**解析（明文 pagelist 快路径 → 选分 P → playurl），任一候选成功立即采用并取消其余；
    /// - 失败候选排除后重搜（播放中断刷新 / 换源失败重试路径）。
    private func resolveAutoBiliSource(for track: Track,
                                       failedBiliCandidate: String?,
                                       deferAlternates: Bool) async -> ResolvedAudio? {
        let key = trackKey(track)
        var visited = Set<String>()
        if let failed = failedBiliCandidate, !failed.isEmpty { visited.insert(failed) }

        // 0. 上次命中的候选：优先复用未过期的音频地址缓存
        if let cached = autoBiliCache[key], !visited.contains(cached.bvid) {
            visited.insert(cached.bvid)
            if let hit = cachedAutoBiliAudio(key: key, bvid: cached.bvid) {
                return hit
            }
            if let resolved = await resolveBiliCandidate(track: track, bvid: cached.bvid) {
                return resolved
            }
        }

        let queries = AutoSourceSwitch.buildQueries(for: track)
        guard !queries.isEmpty else { return nil }
        statusMessage = "网易云无完整音源，正在自动匹配 B 站音源…"
        let durationFilter = AutoSourceSwitch.durationFilter(durationMs: track.durationMs)

        // 1. 多组查询并发搜索
        var rankedAll: [BiliVideo] = []
        var seenBvid = Set<String>()
        await withTaskGroup(of: (Int, [BiliVideo]).self) { group in
            for (idx, query) in queries.enumerated() {
                group.addTask { [weak self] in
                    guard let self else { return (idx, []) }
                    let list = await self.rankedBiliCandidates(query: "\(query) 无损",
                                                               track: track,
                                                               durationFilter: durationFilter)
                    return (idx, list)
                }
            }
            var byOrder: [(Int, [BiliVideo])] = []
            for await item in group { byOrder.append(item) }
            byOrder.sort { $0.0 < $1.0 }
            for (_, list) in byOrder {
                for video in list where seenBvid.insert(video.bvid).inserted {
                    rankedAll.append(video)
                }
            }
        }

        guard !rankedAll.isEmpty else { return nil }
        rankedAll.sort { a, b in
            let scoreA = AutoSourceSwitch.score(track: track, title: a.name, author: a.author,
                                                durationSec: a.durationSeconds ?? 0)
            let scoreB = AutoSourceSwitch.score(track: track, title: b.name, author: b.author,
                                                durationSec: b.durationSeconds ?? 0)
            return scoreA > scoreB
        }
        let pending = rankedAll.filter { !visited.contains($0.bvid) }
        guard !pending.isEmpty else { return nil }
        for item in pending { visited.insert(item.bvid) }

        // 2. 并发解析候选（最多 3 路），第一个成功即返回
        var primary: ResolvedAudio?
        await withTaskGroup(of: ResolvedAudio?.self) { group in
            var nextIndex = 0
            var active = 0
            let maxConcurrent = 3
            while active < maxConcurrent && nextIndex < pending.count {
                let cand = pending[nextIndex]
                nextIndex += 1
                active += 1
                group.addTask { [weak self] in
                    guard let self else { return nil }
                    return await self.resolveBiliCandidate(track: track, bvid: cand.bvid,
                                                           searchCandidate: cand)
                }
            }
            while active > 0 {
                guard let result = await group.next() else { break }
                active -= 1
                if let resolved = result {
                    primary = resolved
                    group.cancelAll()
                    break
                }
                if nextIndex < pending.count {
                    let cand = pending[nextIndex]
                    nextIndex += 1
                    active += 1
                    group.addTask { [weak self] in
                        guard let self else { return nil }
                        return await self.resolveBiliCandidate(track: track, bvid: cand.bvid,
                                                               searchCandidate: cand)
                    }
                }
            }
        }
        _ = deferAlternates
        return primary
    }

    private func rankedBiliCandidates(query: String, track: Track, durationFilter: Int) async -> [BiliVideo] {
        let cacheKey = "\(query)|\(durationFilter)"
        if let entry = biliSearchCache[cacheKey], Date().timeIntervalSince(entry.at) < 60 {
            return AutoSourceSwitch.rankCandidates(entry.items, for: track)
        }
        var items: [BiliVideo] = []
        do {
            items = try await bilibili.search(keyword: query, page: 1, pageSize: 20, duration: durationFilter)
        } catch is CancellationError {
            return []
        } catch {
            items = []
        }
        if items.isEmpty && durationFilter != 0 {
            items = (try? await bilibili.search(keyword: query, page: 1, pageSize: 20, duration: 0)) ?? []
        }
        if !items.isEmpty {
            if biliSearchCache.count > 60 { biliSearchCache.removeAll() }
            biliSearchCache[cacheKey] = (items: items, at: Date())
        }
        return AutoSourceSwitch.rankCandidates(items, for: track)
    }

    private func cachedAutoBiliAudio(key: String, bvid: String) -> ResolvedAudio? {
        let cacheKey = "\(key):\(bvid)"
        guard let entry = autoBiliAudioCache[cacheKey],
              Date().timeIntervalSince(entry.at) < 900 else {
            autoBiliAudioCache[cacheKey] = nil
            return nil
        }
        return entry.audio
    }

    /// 解析单个 B 站候选：
    /// 快路径：明文 `/x/player/pagelist`（~0.09s，无需 wbi 签名）替代 `wbi/view`（~0.16s + 签名），
    /// 标题/UP 主直接复用搜索结果；分 P 评分（≥70）→ 解析音频流 → 写入候选与音频缓存。
    private func resolveBiliCandidate(track: Track, bvid: String,
                                      searchCandidate: BiliVideo? = nil) async -> ResolvedAudio? {
        if Task.isCancelled { return nil }
        let key = trackKey(track)
        if let hit = cachedAutoBiliAudio(key: key, bvid: bvid) { return hit }
        do {
            var infoTitle = ""
            var ownerName = ""
            var pages: [BilibiliAPI.VideoPageInfo] = []
            var usedFastPath = false
            if let cand = searchCandidate {
                let fastPages = (try? await bilibili.pagelist(bvid: bvid)) ?? []
                if !fastPages.isEmpty {
                    infoTitle = cand.name
                    ownerName = cand.author
                    pages = fastPages
                    usedFastPath = true
                }
            }
            if !usedFastPath {
                let info = try await bilibili.videoPages(bvid: bvid)
                infoTitle = info.title
                ownerName = info.ownerName
                pages = info.pages
            }
            if Task.isCancelled { return nil }
            let candidate = searchCandidate ?? BiliVideo(bvid: bvid, name: infoTitle, author: ownerName,
                                                         coverUrl: nil,
                                                         durationSeconds: pages.first?.durationSec)
            guard !pages.isEmpty,
                  let match = AutoSourceSwitch.selectPage(track: track, candidate: candidate,
                                                          videoTitle: infoTitle, ownerName: ownerName,
                                                          pages: pages),
                  match.score >= AutoSourceSwitch.minAcceptScore else { return nil }
            let resolved = try await bilibili.resolveStreams(bvid: bvid, cid: match.page.cid)
            if Task.isCancelled { return nil }
            guard let url = resolved.urls.first, !url.isEmpty else { return nil }
            autoBiliCache[key] = (bvid: bvid, cid: match.page.cid, title: infoTitle)
            var audio = ResolvedAudio(url: url,
                                      sourceLabel: "B站音源",
                                      autoBiliBvid: bvid,
                                      autoBiliCid: match.page.cid,
                                      autoBiliTitle: infoTitle)
            // 同一音频流的备用 CDN 地址（原版 candidateUrls / fallbackCandidates）
            audio.alternates = resolved.urls.dropFirst().map {
                ResolvedAudio(url: $0,
                              sourceLabel: "B站音源",
                              biliCid: resolved.cid,
                              autoBiliBvid: bvid,
                              autoBiliCid: match.page.cid,
                              autoBiliTitle: infoTitle)
            }
            autoBiliAudioCache["\(key):\(bvid)"] = (audio: audio, at: Date())
            return audio
        } catch is CancellationError {
            return nil
        } catch {
            return nil
        }
    }

    // MARK: - 播放失败处理
    /// AVPlayer 加载 / 播放中断（常见于 URL 过期）：对齐原版 PlaybackUrlRefresher。
    /// 1. 若有备用候选流，直接尝试下一个备用候选；
    /// 2. 否则重新解析当前曲目地址（若正在播放 B 站自动换源候选，则排除该候选重新匹配；B 站曲目/本地曲目重新解析自身）；
    /// 3. 刷新成功从原位置续播；失败则按失败策略自动下一首。
    private func handlePlaybackFailed(_ reason: String) {
        guard let track = currentTrack else { return }
        if Task.isCancelled { return }
        let position = max(0, positionMs)
        let key = trackKey(track)
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            // 1. 备用候选流（原版 fallbackCandidates）
            if var backups = self.backupStreams[key], !backups.isEmpty {
                let next = backups.removeFirst()
                self.backupStreams[key] = backups
                self.consecutivePlayFailures = 0
                _ = await self.applyResolution(track: track, audio: next, startAtMs: position,
                                               shouldPlay: true, preserveBackup: true)
                if self.ltw.isInRoom, self.isController, let cur = self.currentTrack {
                    self.ltw.sendSetTrack(track: cur, queue: self.queue, currentIndex: self.currentIndex,
                                          positionMs: self.positionMs, shouldPlay: true,
                                          repeatMode: self.repeatMode, shuffleEnabled: self.shuffleEnabled)
                }
                return
            }
            // 2. 刷新：重新解析（每首歌只刷新一次，避免死循环）
            if self.refreshAttempts < 1 {
                self.refreshAttempts += 1
                let failedBili = self.activeAutoBiliCandidate[key]?.bvid
                if let failedBili {
                    self.autoBiliAudioCache["\(key):\(failedBili)"] = nil
                    if self.autoBiliCache[key]?.bvid == failedBili { self.autoBiliCache[key] = nil }
                }
                let result = await self.resolveStream(for: track, failedBiliCandidate: failedBili)
                if case .success(let audio) = result, !Task.isCancelled {
                    self.consecutivePlayFailures = 0
                    _ = await self.applyResolution(track: track, audio: audio, startAtMs: position,
                                                   shouldPlay: true)
                    if self.ltw.isInRoom, self.isController, let cur = self.currentTrack {
                        self.ltw.sendSetTrack(track: cur, queue: self.queue, currentIndex: self.currentIndex,
                                              positionMs: self.positionMs, shouldPlay: true,
                                              repeatMode: self.repeatMode, shuffleEnabled: self.shuffleEnabled)
                    }
                    return
                }
            }
            guard !Task.isCancelled else { return }
            // 3. 刷新失败 → 连续失败计数 + 自动下一首 / 停止
            self.consecutivePlayFailures += 1
            self.statusMessage = "播放失败：\(reason)"
            await self.advanceAfterFailure(shouldPlay: true)
        }
    }

    /// 原版 resolvePlaybackFailureAdvanceAction + MAX_CONSECUTIVE_FAILURES：
    /// 无法播放时自动切到下一首（仅在列表循环且位于末尾时回到开头），连续失败达到上限（10 次）则停止。
    private func advanceAfterFailure(shouldPlay: Bool) async {
        if ltw.isInRoom && !isController {
            // 听众端等待房主推进，不自行切歌
            isPlaying = false
            return
        }
        if consecutivePlayFailures >= AutoSourceSwitch.maxConsecutiveFailures {
            statusMessage = "连续播放失败次数过多，已停止播放"
            engine.pause()
            isPlaying = false
            return
        }
        guard !queue.isEmpty else { return }
        let canWrap = repeatMode == 2 && queue.count > 1
        let next: Int?
        if currentIndex < queue.count - 1 {
            next = currentIndex + 1
        } else if canWrap {
            next = 0
        } else {
            next = nil
        }
        guard let nextIndex = next, nextIndex != currentIndex, nextIndex < queue.count else {
            engine.pause()
            isPlaying = false
            return
        }
        currentIndex = nextIndex
        guard let nextTrack = currentTrack else { return }
        startTask?.cancel()
        startTask = Task { [weak self] in
            guard let self else { return }
            let ok = await self.startLocal(track: nextTrack, startAtMs: 0, shouldPlay: shouldPlay)
            guard ok, self.ltw.isInRoom, let cur = self.currentTrack else { return }
            self.ltw.sendSetTrack(track: cur, queue: self.queue, currentIndex: self.currentIndex,
                                  positionMs: 0, shouldPlay: shouldPlay,
                                  repeatMode: self.repeatMode, shuffleEnabled: self.shuffleEnabled)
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

    /// 播放一批 YouTube Music 歌曲
    func play(youtube items: [YouTubeTrack], startAt index: Int = 0) async {
        guard !items.isEmpty else { return }
        queue = items.map { $0.track }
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

    // MARK: - 0.4.0 library / playback actions

    /// 播放任意 Track 队列（本地歌单 / 我喜欢 / 下载页共用）。
    func play(tracks: [Track], startAt index: Int = 0) async {
        guard !tracks.isEmpty else { return }
        queue = tracks
        currentIndex = min(max(0, index), queue.count - 1)
        guard let track = currentTrack else { return }
        await startLocal(track: track, startAtMs: 0, shouldPlay: true)
        if ltw.isInRoom, let cur = currentTrack {
            ltw.sendSetTrack(track: cur, queue: queue, currentIndex: currentIndex, positionMs: 0,
                             shouldPlay: true, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        }
    }

    /// 删除队列项时同步修正 currentIndex，避免越界或指向错误歌曲。
    func removeQueueItems(at offsets: IndexSet) {
        guard !offsets.isEmpty else { return }
        let removedBeforeCurrent = offsets.filter { $0 <= currentIndex }.count
        let currentWasRemoved = offsets.contains(currentIndex)
        queue.remove(atOffsets: offsets)
        if queue.isEmpty {
            currentIndex = 0
            engine.pause()
            isPlaying = false
            return
        }
        currentIndex = max(0, min(currentIndex - removedBeforeCurrent, queue.count - 1))
        if currentWasRemoved {
            engine.pause()
            isPlaying = false
        }
    }

    func setPlaybackRate(_ rate: Float) {
        if ltw.isInRoom {
            statusMessage = "一起听房间内倍速固定 1，避免与成员不同步；离开房间后可调整"
            return
        }
        engine.setRate(rate)
        playbackRate = engine.playbackRate
        UserDefaults.standard.set(playbackRate, forKey: "playback_rate_v1")
    }

    /// 爱心（对齐安卓 NowPlayingFavorites + NeteaseFavoriteSync）：
    /// 网易云曲目在登录状态下同步到账号「我喜欢」（/weapi/radio/like），同时本地双写；
    /// 非网易云 / 未登录只写本地歌单。失败时保留本地改动并明确提示。
    @discardableResult
    func toggleFavoriteCurrent() -> Bool {
        guard let track = currentTrack else { return false }
        let added = userLibrary.toggleFavorite(track)
        let isNetease = track.channelId == SourceRegistry.neteaseId
        if isNetease, netease.isLoggedIn {
            Task { @MainActor in
                do {
                    try await netease.setLiked(songId: track.audioId, liked: added)
                    statusMessage = added ? "已加入网易云「我喜欢的音乐」" : "已从网易云「我喜欢的音乐」移除"
                    await refreshNeteaseLibrary()
                } catch {
                    statusMessage = "本地已更新，但同步网易云失败：\(error.localizedDescription)"
                }
            }
        } else {
            statusMessage = added ? "已加入本地「我喜欢的音乐」" : "已从本地「我喜欢的音乐」移除"
        }
        // 对齐 IPA5「爱心跨来源同步」：按歌名+歌手匹配 Spotify 同一首歌后同步点赞。
        // 仅在用户已连结 Spotify 且授权含 user-library-modify 时尝试；匹配不到不擅自加。
        if spotify.isLinked && spotify.grantedScopes.contains("user-library-modify") {
            Task { @MainActor in
                do {
                    let results = try await spotify.search(keyword: "\(track.name) \(track.artist)", limit: 5)
                    let needle = track.name.lowercased()
                    let artist = track.artist.lowercased()
                    guard let match = results.first(where: { item in
                        item.name.lowercased() == needle &&
                        (item.artist.lowercased().contains(artist) || artist.contains(item.artist.lowercased()))
                    }) else { return }
                    try await spotify.setLiked(trackID: match.id, liked: added)
                } catch {
                    // 跨源同步失败不影响本地/网易云主链路，仅提示
                    statusMessage = "已更新主账号，但同步 Spotify 失败：\(error.localizedDescription)"
                }
            }
        }
        return added
    }

    /// 拉取网易云「我的收藏」（对齐安卓 LibraryViewModel / NeteaseClient）：
    /// - 歌单：`/weapi/user/playlist`（我喜欢的音乐 + 创建的歌单 + 收藏的歌单）
    /// - 专辑：EAPI `/eapi/mine/rn/resource/list`（收藏的专辑）
    /// - 我喜欢的音乐：`/weapi/song/like/get`（并把云端喜欢补全到本地「我喜欢的音乐」）
    /// 三项互相独立，任一项失败不影响其余项展示。
    @Published var remotePlaylists: [RemotePlaylist] = []
    @Published var remoteAlbums: [RemoteAlbum] = []
    @Published var remoteLikedIDs: Set<String> = []
    @Published var neteaseLibrarySyncedAt: Date?
    private var neteaseRefreshGeneration = 0
    func refreshNeteaseLibrary() async {
        neteaseRefreshGeneration += 1
        let generation = neteaseRefreshGeneration
        guard netease.isLoggedIn else {
            remotePlaylists = []
            remoteAlbums = []
            remoteLikedIDs = []
            return
        }
        var failures: [String] = []
        do {
            let lists = try await netease.userPlaylists(limit: 1000)
            guard generation == neteaseRefreshGeneration else { return }
            remotePlaylists = lists
        } catch {
            guard generation == neteaseRefreshGeneration else { return }
            failures.append("歌单：\(error.localizedDescription)")
        }
        do {
            let albums = try await netease.userAlbums()
            guard generation == neteaseRefreshGeneration else { return }
            remoteAlbums = albums
        } catch {
            guard generation == neteaseRefreshGeneration else { return }
            failures.append("收藏专辑：\(error.localizedDescription)")
        }
        do {
            let ids = try await netease.likedSongIds()
            guard generation == neteaseRefreshGeneration else { return }
            remoteLikedIDs = Set(ids)
            // 对齐安卓 reconcile：把云端喜欢的歌曲补全到本地「我喜欢的音乐」歌单。
            await reconcileLikedWithLocal(ids)
        } catch {
            guard generation == neteaseRefreshGeneration else { return }
            failures.append("我喜欢的音乐：\(error.localizedDescription)")
        }
        guard generation == neteaseRefreshGeneration else { return }
        if failures.isEmpty {
            neteaseLibrarySyncedAt = Date()
        } else {
            statusMessage = "同步网易云我的收藏部分失败：" + failures.joined(separator: "；")
        }
    }

    private func reconcileLikedWithLocal(_ ids: [String]) async {
        let existing = Set(userLibrary.favorites.filter { $0.channelId == SourceRegistry.neteaseId }.map(\.audioId))
        let missing = ids.filter { !existing.contains($0) }
        guard !missing.isEmpty else { return }
        // 逐批取详情，避免单次请求过大；失败不影响已取得的部分。
        for chunk in stride(from: 0, to: missing.count, by: 100) {
            let batch = Array(missing[chunk..<min(chunk + 100, missing.count)])
            guard let songs = try? await netease.songs(byIDs: batch) else { continue }
            for song in songs {
                userLibrary.add(favorite: song.track)
            }
        }
    }

    func addCurrentToPlaylist(id: String) {
        guard let track = currentTrack else { return }
        userLibrary.add(track: track, to: id)
        statusMessage = "已加入歌单"
    }

    func playDownloaded(_ entry: DownloadEntry) {
        let url = UserLibrary.downloadsDirectory.appendingPathComponent(entry.fileName)
        var track = entry.track
        track.channelId = SourceRegistry.localId
        track.mediaUri = url.absoluteString
        track.streamUrl = nil
        track.streamUrls = nil
        track.stableKey = "local:\(entry.track.stableKey)"
        Task { await playTrack(track) }
    }

    /// 把当前歌曲的完整音源下载到本地，供离线播放。试听片段与需付费歌曲会被拒绝。
    func downloadCurrent() async {
        guard let track = currentTrack else {
            statusMessage = "还没有播放歌曲"
            return
        }
        if track.channelId == SourceRegistry.localId {
            statusMessage = "本地音乐已在本机，不需下载"
            return
        }
        if userLibrary.isDownloaded(track) {
            statusMessage = "已下载，可在音乐库「下载」页播放"
            return
        }
        let audioURL: String
        if activeAudioNotice?.contains("试听") == true {
            statusMessage = "仅有试听片段，无法下载完整歌曲"
            return
        }
        if let stream = track.streamUrl, !stream.isEmpty {
            audioURL = stream
        } else {
            switch await resolveStream(for: track) {
            case .success(let audio):
                if audio.isPreview {
                    statusMessage = "仅有试听片段，无法下载完整歌曲"
                    return
                }
                audioURL = audio.url
            case .failure(let failure):
                statusMessage = "下载失败：\(failure.message)"
                return
            }
        }
        do {
            let entry = try await downloadManager.download(track: track, urlString: audioURL)
            userLibrary.addDownload(track: entry.track, fileName: entry.fileName, size: entry.size)
            statusMessage = "已下载，可在音乐库「下载」页播放"
        } catch {
            statusMessage = error.localizedDescription
        }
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

// MARK: - 多源解析结果
private enum NeteaseSingleOutcome: Sendable {
    case full(ResolvedAudio)
    case preview(ResolvedAudio)
    case requiresLogin
    case failure(NeteasePlaybackFailureReason, Bool)
    case transient(String)
    case cancelled
}

private struct ResolvedAudio: Sendable {
    var url: String
    var sourceLabel: String? = nil
    var notice: String? = nil
    var isPreview: Bool = false
    var biliCid: String? = nil
    var autoBiliBvid: String? = nil
    var autoBiliCid: String? = nil
    var autoBiliTitle: String? = nil
    var alternates: [ResolvedAudio] = []
}

private struct StreamResolveFailure: Error {
    enum Kind { case transient, unconfirmed, definitive, requiresLogin, cancelled }
    let kind: Kind
    let message: String
}

private typealias StreamResolveResult = Result<ResolvedAudio, StreamResolveFailure>
