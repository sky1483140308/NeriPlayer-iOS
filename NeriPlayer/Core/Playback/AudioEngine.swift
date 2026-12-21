import Foundation
import AVFoundation
import Combine

/// Playback engine wrapping AVPlayer. No USB exclusive / bit-perfect (removed for iOS).
/// Supports standard playback, 10-band EQ via AVAudioUnitEQ, background audio, and
/// exposes current position for the listen-together sync layer.
@MainActor
final class AudioEngine: ObservableObject {

    @Published private(set) var isPlaying = false
    @Published var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var currentTrack: Track?
    @Published var volume: Float = 1.0
    @Published private(set) var playbackRate: Float = 1.0
    @Published private(set) var eqEnabled = false
    @Published var eqBands: [Float] = Array(repeating: 0, count: 10) {
        didSet { applyEQ() }
    }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var cancellables = Set<AnyCancellable>()
    private var eqNode: AVAudioUnitEQ?
    private var volumeBeforeDuck: Float = 1
    private var wasPlayingBeforeDuck = false

    /// Called when a track ends naturally, so the coordinator can advance the queue.
    var onTrackEnded: (() -> Void)?
    /// Called when the current item fails to load / fails mid-playback (so the coordinator can fall back to another source).
    var onPlaybackFailed: ((String) -> Void)?
    private var reportedFailure = false
    private var failureObserver: NSObjectProtocol?

    /// Suppresses sync-driven seeks triggering control events back to the server.
    var applyRemoteChange = false

    init() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("AudioSession setup failed: \(error)")
        }
        setupEQ()
        setupInterruptionHandling()
    }

    deinit {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
    }

    /// 通话 / Siri / 闹钟中断时自动降音量，结束后恢复并续播（纯本机行为，不影响一起听房间）。
    private func setupInterruptionHandling() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }
            Task { @MainActor in
                switch type {
                case .began:
                    self.volumeBeforeDuck = self.volume
                    self.wasPlayingBeforeDuck = self.isPlaying
                    self.setVolume(max(0.05, self.volume * 0.2))
                case .ended:
                    self.setVolume(self.volumeBeforeDuck)
                    let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                    if self.wasPlayingBeforeDuck && options.contains(.shouldResume) {
                        self.play()
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    // MARK: - EQ
    private let eqFrequencies: [Float] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    private func setupEQ() {
        let eq = AVAudioUnitEQ(numberOfBands: 10)
        for (i, band) in eq.bands.enumerated() {
            band.filterType = .parametric
            band.frequency = eqFrequencies[i]
            band.bandwidth = 1.0
            band.gain = 0
            band.bypass = true
        }
        eq.globalGain = 0
        eq.bypass = true
        eqNode = eq
    }

    private func applyEQ() {
        guard let eqNode else { return }
        for (i, band) in eqNode.bands.enumerated() {
            band.gain = eqBands[i]
            band.bypass = !eqEnabled
        }
        eqNode.bypass = !eqEnabled
    }

    func setEQEnabled(_ enabled: Bool) {
        eqEnabled = enabled
        applyEQ()
    }

    func resetEQ() {
        eqBands = Array(repeating: 0, count: 10)
    }

    // MARK: - Playback control
    /// 加载一首歌；autoplay 为 false 时只准备不自动播放（用于一起听按远端状态对齐）。
    func play(track: Track, url: String, autoplay: Bool = true) {
        guard let playerItemURL = URL(string: url), let scheme = playerItemURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "file" else {
            cleanupPlayerObservers()
            self.player = nil
            self.currentTrack = track
            reportFailure("无效的播放地址")
            return
        }
        cleanupPlayerObservers()
        reportedFailure = false
        let item = Self.makePlayerItem(url: playerItemURL)
        let player = AVPlayer(playerItem: item)
        player.volume = volume
        player.automaticallyWaitsToMinimizeStalling = true

        self.player = player
        self.currentTrack = track
        self.duration = track.durationSeconds
        self.currentTime = 0

        installObservers(on: player, item: item)
        if autoplay {
            player.play()
            player.rate = playbackRate
            isPlaying = true
        } else {
            player.pause()
            isPlaying = false
        }
    }

    /// 构造 AVPlayerItem：
    /// B 站音频流 CDN（bilivideo.com / bilivideo.cn / mountaintoys.cn / upos-*.akamaized.net）会校验
    /// `Referer` + 浏览器 `User-Agent`（实测缺任一都返回 403），且 m4s 常返回 `application/octet-stream`、
    /// 扩展名 .m4s AVFoundation 也不识别。对齐安卓原版 ConditionalHttpDataSourceFactory：
    /// 注入 Referer / UA / Cookie，并通过 AVURLAsset 选项声明 MP4 MIME 类型。
    private static func makePlayerItem(url: URL) -> AVPlayerItem {
        // YouTube 音频流（googlevideo.com）：带 Referer/Origin/UA 提高 CDN 兼容性，
        // 音频为 m4a/AAC（audio/mp4）时 AVFoundation 原生可播。
        if PlaybackHTTP.isYouTubeStream(url: url) {
            let headers: [String: String] = [
                "Referer": "https://music.youtube.com/",
                "Origin": "https://music.youtube.com",
                "User-Agent": PlaybackHTTP.browserUA
            ]
            let asset = AVURLAsset(url: url, options: [
                "AVURLAssetHTTPHeaderFieldsKey": headers
            ])
            return AVPlayerItem(asset: asset)
        }
        guard PlaybackHTTP.isBilibiliStream(url: url) else {
            return AVPlayerItem(url: url)
        }
        var headers: [String: String] = [
            "Referer": "https://www.bilibili.com",
            "User-Agent": PlaybackHTTP.browserUA,
            "Origin": "https://www.bilibili.com"
        ]
        if let cookie = BilibiliAPI.shared.auth.cookieHeader, !cookie.isEmpty,
           !PlaybackHTTP.isBilibiliAkamaiHost(url.host) {
            headers["Cookie"] = cookie
        }
        let asset = AVURLAsset(url: url, options: [
            "AVURLAssetHTTPHeaderFieldsKey": headers,
            "AVURLAssetOutOfBandMIMETypeKey": "video/mp4"
        ])
        return AVPlayerItem(asset: asset)
    }

    private func cleanupPlayerObservers() {
        if let timeObserver, let old = player {
            old.removeTimeObserver(timeObserver)
        }
        timeObserver = nil
        statusObserver?.invalidate()
        statusObserver = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        endObserver = nil
        if let failureObserver {
            NotificationCenter.default.removeObserver(failureObserver)
        }
        failureObserver = nil
    }

    private func reportFailure(_ reason: String) {
        guard !reportedFailure else { return }
        reportedFailure = true
        isPlaying = false
        onPlaybackFailed?(reason)
    }

    private func installObservers(on player: AVPlayer, item: AVPlayerItem) {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in self.currentTime = time.seconds }
        }

        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            if item.status == .readyToPlay {
                Task { @MainActor in
                    guard let self else { return }
                    let d = item.duration.seconds
                    if d.isFinite && d > 0 { self.duration = d }
                }
            } else if item.status == .failed {
                let msg = item.error?.localizedDescription ?? "无法加载音频"
                Task { @MainActor in self?.reportFailure(msg) }
            }
        }

        failureObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] note in
            let msg = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription
                ?? "播放中断"
            Task { @MainActor in self?.reportFailure(msg) }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.onTrackEnded?()
            }
        }
    }

    func togglePlay() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            player.play()
            player.rate = playbackRate
            isPlaying = true
        }
    }

    func play() {
        guard let player else { return }
        player.play()
        player.rate = playbackRate
        isPlaying = true
    }

    /// 倍速播放（一起听房间内由协调器锁定为 1.0）。
    func setRate(_ rate: Float) {
        let clamped = min(2.0, max(0.5, rate))
        playbackRate = clamped
        // Setting AVPlayer.rate to a positive value resumes playback. Only apply it
        // while the player is intentionally playing, otherwise changing speed in the
        // sheet would unexpectedly start the song.
        if isPlaying { player?.rate = clamped }
    }

    func pause() {
        guard let player else { return }
        player.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let clamped = max(0, seconds)
        let time = CMTime(value: Int64(clamped * 1000), timescale: 1000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = clamped
    }

    func setVolume(_ value: Float) {
        volume = value
        player?.volume = value
    }

    var positionMs: Int64 { Int64(currentTime * 1000) }
}

/// 播放流请求头判定（对齐安卓原版 ConditionalHttpDataSourceFactory / BiliStreamUrls）
enum PlaybackHTTP {
    static let browserUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

    private static let biliStreamSuffixes = ["bilivideo.com", "bilivideo.cn", "mountaintoys.cn"]

    static func isBilibiliStream(url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if biliStreamSuffixes.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        if host.hasSuffix("hdslb.com") || host.hasSuffix("bilibili.com") { return true }
        return isBilibiliAkamaiHost(host)
    }

    static func isYouTubeStream(url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "googlevideo.com" || host.hasSuffix(".googlevideo.com")
            || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    static func isBilibiliAkamaiHost(_ rawHost: String?) -> Bool {
        guard let host = rawHost?.lowercased() else { return false }
        return host == "upos-hz-mirrorakam.akamaized.net"
            || (host.hasPrefix("upos-") && host.hasSuffix("akamaized.net"))
    }
}
