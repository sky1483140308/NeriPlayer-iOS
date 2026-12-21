import Foundation

/// Sleep timer modes, aligned with Android NeriPlayer's SleepTimerDialog.
enum SleepTimerMode: Equatable {
    case off
    case endOfTrack
    case minutes(Int)

    var label: String {
        switch self {
        case .off: return "未开启"
        case .endOfTrack: return "播完本首后停止"
        case .minutes(let m): return "\(m) 分钟后淡出并暂停"
        }
    }
}

/// Local-only sleep timer. It never sends anything to the listen-together room.
@MainActor
final class SleepTimer: ObservableObject {
    @Published private(set) var mode: SleepTimerMode = .off
    @Published private(set) var remainingSeconds: Int = 0

    /// Called when a timed fade-out expires. The coordinator pauses local playback only.
    var onFire: (() -> Void)?

    private var timer: Timer?
    private var endDate: Date?

    func start(_ newMode: SleepTimerMode) {
        cancel()
        mode = newMode
        switch newMode {
        case .off:
            remainingSeconds = 0
        case .endOfTrack:
            remainingSeconds = 0
        case .minutes(let minutes):
            let end = Date().addingTimeInterval(Double(minutes * 60))
            endDate = end
            remainingSeconds = minutes * 60
            // Use an unregistered timer and add it to the main run loop exactly once.
            // `scheduledTimer` + `RunLoop.add(forMode: .common)` would register the same
            // timer twice and make the countdown tick at double speed.
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    guard let end = self.endDate else { self.cancel(); return }
                    let left = Int(max(0, end.timeIntervalSinceNow))
                    self.remainingSeconds = left
                    if left <= 0 {
                        self.cancel()
                        self.onFire?()
                    }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func cancel() {
        timer?.invalidate()
        timer = nil
        endDate = nil
        mode = .off
        remainingSeconds = 0
    }

    /// Returns true when the timer consumed the natural end of the current song.
    @discardableResult
    func trackDidEnd() -> Bool {
        guard mode == .endOfTrack else { return false }
        cancel()
        onFire?()
        return true
    }
}
