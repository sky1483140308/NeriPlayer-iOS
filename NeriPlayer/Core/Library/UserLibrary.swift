import Foundation

// MARK: - Local data models (aligned with Android NeriPlayer's library layer)

/// One playback record. Kept locally only; never uploaded.
struct PlayStat: Codable, Identifiable, Equatable {
    var id: String
    var trackKey: String
    var name: String
    var artist: String
    var durationMs: Int
    var date: Date

    enum CodingKeys: String, CodingKey {
        case id, trackKey, name, artist, durationMs, date
    }

    init(track: Track) {
        id = "\(Date().timeIntervalSince1970)-\(UUID().uuidString.prefix(8))"
        trackKey = track.stableKey
        name = track.name
        artist = track.artist
        durationMs = track.durationMs ?? 0
        date = Date()
    }
}

struct LocalPlaylist: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var tracks: [Track]
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, name, tracks, createdAt
    }

    init(id: String = UUID().uuidString, name: String, tracks: [Track] = []) {
        self.id = id
        self.name = name
        self.tracks = tracks
        self.createdAt = Date()
    }
}

/// A saved online playlist (favorite playlist), not the songs themselves.
struct SavedPlaylist: Codable, Identifiable, Equatable {
    var id: Int64
    var name: String
    var coverUrl: String?
    var trackCount: Int?
    var creatorName: String?

    enum CodingKeys: String, CodingKey {
        case id, name, coverUrl, trackCount, creatorName
    }
}

struct DownloadEntry: Codable, Identifiable, Equatable {
    var track: Track
    var fileName: String
    var size: Int64
    var downloadedAt: Date

    var id: String { track.stableKey }

    enum CodingKeys: String, CodingKey {
        case track, fileName, size, downloadedAt
    }
}

struct LibraryStatsSummary {
    var todayCount = 0
    var todayMinutes = 0
    var weekCount = 0
    var weekMinutes = 0
    var totalCount = 0
    var totalMinutes = 0
    var topArtists: [(String, Int)] = []
    var topSongs: [(String, String, Int)] = []
}

/// Persistent user data layer: favorites, playlists, saved playlists, downloads and play stats.
@MainActor
final class UserLibrary: ObservableObject {
    @Published var favorites: [Track] = []
    @Published var playlists: [LocalPlaylist] = []
    @Published var savedPlaylists: [SavedPlaylist] = []
    @Published var downloads: [DownloadEntry] = []
    @Published private(set) var stats: [PlayStat] = []

    private let defaults = UserDefaults.standard

    private enum Key {
        static let favorites = "user_favorites_v1"
        static let playlists = "user_playlists_v1"
        static let savedPlaylists = "user_saved_playlists_v1"
        static let downloads = "user_downloads_v1"
        static let stats = "user_play_stats_v1"
    }

    init() { load() }

    private func load() {
        favorites = decode([Track].self, Key.favorites) ?? []
        playlists = decode([LocalPlaylist].self, Key.playlists) ?? []
        savedPlaylists = decode([SavedPlaylist].self, Key.savedPlaylists) ?? []
        downloads = decode([DownloadEntry].self, Key.downloads) ?? []
        stats = decode([PlayStat].self, Key.stats) ?? []
    }

    private func decode<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func persist<T: Encodable>(_ value: T, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    // MARK: - Favorites

    func isFavorite(_ track: Track) -> Bool {
        favorites.contains { $0.stableKey == track.stableKey }
    }

    /// 幂等加入喜欢（云端 reconcile 用），已存在时不重复插入。
    func add(favorite track: Track) {
        guard !isFavorite(track) else { return }
        favorites.insert(track, at: 0)
        persist(favorites, Key.favorites)
    }

    /// Returns true when the song is now in "我喜欢的音乐".
    @discardableResult
    func toggleFavorite(_ track: Track) -> Bool {
        if let idx = favorites.firstIndex(where: { $0.stableKey == track.stableKey }) {
            favorites.remove(at: idx)
            persist(favorites, Key.favorites)
            return false
        }
        favorites.insert(track, at: 0)
        persist(favorites, Key.favorites)
        return true
    }

    // MARK: - Local playlists

    @discardableResult
    func createPlaylist(name: String, tracks: [Track] = []) -> LocalPlaylist {
        let list = LocalPlaylist(name: name, tracks: tracks)
        playlists.insert(list, at: 0)
        persist(playlists, Key.playlists)
        return list
    }

    func deletePlaylist(id: String) {
        playlists.removeAll { $0.id == id }
        persist(playlists, Key.playlists)
    }

    func renamePlaylist(id: String, name: String) {
        guard let idx = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[idx].name = name
        persist(playlists, Key.playlists)
    }

    func add(track: Track, to playlistID: String) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        guard !playlists[idx].tracks.contains(where: { $0.stableKey == track.stableKey }) else { return }
        playlists[idx].tracks.append(track)
        persist(playlists, Key.playlists)
    }

    func remove(track: Track, from playlistID: String) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[idx].tracks.removeAll { $0.stableKey == track.stableKey }
        persist(playlists, Key.playlists)
    }

    func playlist(named name: String) -> LocalPlaylist? {
        playlists.first { $0.name == name }
    }

    // MARK: - Saved online playlists

    func isSavedPlaylist(_ id: Int64) -> Bool {
        savedPlaylists.contains { $0.id == id }
    }

    @discardableResult
    func toggleSavedPlaylist(_ item: SavedPlaylist) -> Bool {
        if let idx = savedPlaylists.firstIndex(where: { $0.id == item.id }) {
            savedPlaylists.remove(at: idx)
            persist(savedPlaylists, Key.savedPlaylists)
            return false
        }
        savedPlaylists.insert(item, at: 0)
        persist(savedPlaylists, Key.savedPlaylists)
        return true
    }

    // MARK: - Downloads

    func downloadedTrack(for key: String) -> Track? {
        downloads.first { $0.track.stableKey == key }?.track
    }

    func isDownloaded(_ track: Track) -> Bool {
        downloads.contains { $0.track.stableKey == track.stableKey }
    }

    func addDownload(track: Track, fileName: String, size: Int64) {
        removeDownload(track: track)
        downloads.insert(DownloadEntry(track: track, fileName: fileName, size: size, downloadedAt: Date()), at: 0)
        persist(downloads, Key.downloads)
    }

    func removeDownload(track: Track) {
        guard let entry = downloads.first(where: { $0.track.stableKey == track.stableKey }) else { return }
        let url = Self.downloadsDirectory.appendingPathComponent(entry.fileName)
        try? FileManager.default.removeItem(at: url)
        downloads.removeAll { $0.track.stableKey == track.stableKey }
        persist(downloads, Key.downloads)
    }

    func removeAllDownloads() {
        for entry in downloads {
            let url = Self.downloadsDirectory.appendingPathComponent(entry.fileName)
            try? FileManager.default.removeItem(at: url)
        }
        downloads.removeAll()
        persist(downloads, Key.downloads)
    }

    static var downloadsDirectory: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Downloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    // MARK: - Play stats

    func record(track: Track) {
        let entry = PlayStat(track: track)
        stats.append(entry)
        if stats.count > 5000 { stats = Array(stats.suffix(5000)) }
        persist(stats, Key.stats)
    }

    func clearStats() {
        stats.removeAll()
        persist(stats, Key.stats)
    }

    func summary() -> LibraryStatsSummary {
        let now = Date()
        let calendar = Calendar.current
        let startOfToday = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: now)
        let startOfWeek = calendar.date(byAdding: .day, value: -(weekday + 5) % 7, to: startOfToday) ?? startOfToday

        var result = LibraryStatsSummary()
        var artistCounts: [String: Int] = [:]
        var songCounts: [String: (name: String, artist: String, count: Int)] = [:]

        for item in stats {
            let minutes = item.durationMs / 60_000
            result.totalCount += 1
            result.totalMinutes += minutes
            if item.date >= startOfToday {
                result.todayCount += 1
                result.todayMinutes += minutes
            }
            if item.date >= startOfWeek {
                result.weekCount += 1
                result.weekMinutes += minutes
            }
            if !item.artist.isEmpty { artistCounts[item.artist, default: 0] += 1 }
            let songKey = "\(item.name)|\(item.artist)"
            let previous = songCounts[songKey]?.count ?? 0
            songCounts[songKey] = (name: item.name, artist: item.artist, count: previous + 1)
        }
        result.topArtists = artistCounts.sorted { $0.value > $1.value }.prefix(5).map { ($0.key, $0.value) }
        result.topSongs = songCounts.sorted { $0.value.count > $1.value.count }
            .prefix(5)
            .map { ($0.value.name, $0.value.artist, $0.value.count) }
        return result
    }
}
