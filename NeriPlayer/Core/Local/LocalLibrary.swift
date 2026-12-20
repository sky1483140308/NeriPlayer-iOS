import Foundation
import AVFoundation

/// Local audio file support. No full-device scan (iOS sandbox) — user imports
/// files via the Files app / document picker and we keep security-scoped bookmarks.
@MainActor
final class LocalLibrary: ObservableObject {
    @Published private(set) var tracks: [Track] = []

    private let storeKey = "local_tracks_v1"

    init() { load() }

    func load() {
        guard let data = UserDefaults.standard.data(forKey: storeKey),
              let decoded = try? JSONDecoder().decode([Track].self, from: data) else { return }
        tracks = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(tracks) else { return }
        UserDefaults.standard.set(data, forKey: storeKey)
    }

    /// Add a local file URL. We persist the URL string; playback works while the
    /// app owns the security scope. Note: local tracks cannot be shared in a room
    /// (the server rejects channelId "local").
    func add(url: URL) {
        let name = url.deletingPathExtension().lastPathComponent
        var t = Track(
            stableKey: "local:\(url.lastPathComponent):\(Int(Date().timeIntervalSince1970))",
            channelId: "local",
            audioId: url.lastPathComponent,
            name: name,
            artist: "本地音乐"
        )
        t.mediaUri = url.absoluteString
        guard !tracks.contains(where: { $0.mediaUri == t.mediaUri }) else { return }
        tracks.append(t)
        save()
    }

    func remove(_ track: Track) {
        tracks.removeAll { $0.stableKey == track.stableKey }
        save()
    }

    var playableURLs: [String: URL] {
        Dictionary(uniqueKeysWithValues: tracks.compactMap { t in
            guard let s = t.mediaUri, let u = URL(string: s) else { return nil }
            return (t.stableKey, u)
        })
    }
}
