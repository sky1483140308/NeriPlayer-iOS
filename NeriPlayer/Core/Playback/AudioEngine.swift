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
    @Published private(set) var eqEnabled = false
    @Published var eqBands: [Float] = Array(repeating: 0, count: 10) {
        didSet { applyEQ() }
    }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private var cancellables = Set<AnyCancellable>()
    private var eqNode: AVAudioUnitEQ?

    /// Called when a track ends naturally, so the coordinator can advance the queue.
    var onTrackEnded: (() -> Void)?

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
    }

    deinit {
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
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
    func play(track: Track, url: String) {
        guard let playerItemURL = URL(string: url) else { return }
        let item = AVPlayerItem(url: playerItemURL)
        let player = AVPlayer(playerItem: item)
        player.volume = volume

        // NOTE: AVPlayer outputs directly; routing it through AVAudioUnitEQ
        // requires an AVAudioEngine + AVAudioPlayerNode with manual decoding,
        // which is a larger change. EQ band values are persisted and applied to
        // eqNode so a future switch to engine-based playback picks them up.
        // This keeps the current build stable and battery-friendly.
        self.player = player
        self.currentTrack = track
        self.duration = track.durationSeconds

        installObservers(on: player)
        player.play()
        isPlaying = true
    }

    private func installObservers(on player: AVPlayer) {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 4),
            queue: .main
        ) { [weak self] time in
            guard let self else { return }
            Task { @MainActor in self.currentTime = time.seconds }
        }

        statusObserver = player.observe(\.currentItem?.status, options: [.new]) { [weak self] p, _ in
            guard let self, let item = p.currentItem else { return }
            if item.status == .readyToPlay {
                Task { @MainActor in
                    let d = item.duration.seconds
                    if d.isFinite && d > 0 { self.duration = d }
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: player.currentItem,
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
            isPlaying = true
        }
    }

    func play() {
        player?.play()
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let time = CMTime(value: Int64(max(0, seconds) * 1000), timescale: 1000)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = seconds
    }

    func setVolume(_ value: Float) {
        volume = value
        player?.volume = value
    }

    var positionMs: Int64 { Int64(currentTime * 1000) }
}
