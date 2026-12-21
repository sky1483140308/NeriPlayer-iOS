import XCTest
@testable import NeriPlayer

@MainActor
final class LyricParserTests: XCTestCase {

    func testNeteaseYRCWordTimings() {
        // Real Netease YRC shape, taken from the Android implementation's fixtures.
        let yrc = "[12580,3470](12580,250,0)难(12830,300,0)以(13130,200,0)忘记"
        let lines = LyricParser.parseYRC(yrc)
        XCTAssertEqual(lines.count, 1)
        let line = lines[0]
        XCTAssertEqual(line.timeMs, 12580)
        XCTAssertEqual(line.text, "难以忘记")
        XCTAssertEqual(line.words.count, 3)
        XCTAssertEqual(line.words[0].text, "难")
        XCTAssertEqual(line.words[0].offsetMs, 0)
        XCTAssertEqual(line.words[0].durationMs, 250)
        XCTAssertEqual(line.words[1].text, "以")
        XCTAssertEqual(line.words[1].offsetMs, 250)
        XCTAssertEqual(line.words[2].text, "忘记")
        XCTAssertEqual(line.words[2].offsetMs, 550)
    }

    func testLegacyYRCFormatStillParses() {
        let yrc = "[t:1000](你,0,200)(好,200,200)"
        let lines = LyricParser.parseYRC(yrc)
        XCTAssertEqual(lines.count, 1)
        XCTAssertEqual(lines[0].text, "你好")
        XCTAssertEqual(lines[0].words.map(\.offsetMs), [0, 200])
    }

    func testYRCTextContainingParenthesesIsNotTruncated() {
        let yrc = "[1000,2000](1000,500,0)Hello (world)(1500,500,0)!"
        let lines = LyricParser.parseYRC(yrc)
        XCTAssertEqual(lines.first?.text, "Hello (world)!")
        XCTAssertEqual(lines.first?.words.count, 2)
    }

    func testLRCWithHundredths() {
        let lines = LyricParser.parseLRC("[00:12.34]歌词\n[00:13.00]下一句")
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(lines[0].timeMs, 12340)
        XCTAssertEqual(lines[0].text, "歌词")
    }

    func testActiveLineBinarySearch() {
        let lines = LyricParser.parseLRC("[00:01.00]A\n[00:02.00]B\n[00:03.00]C")
        XCTAssertNil(LyricParser.activeIndex(for: 0, in: lines))
        XCTAssertEqual(LyricParser.activeIndex(for: 1000, in: lines), 0)
        XCTAssertEqual(LyricParser.activeIndex(for: 2500, in: lines), 1)
        XCTAssertEqual(LyricParser.activeIndex(for: 99999, in: lines), 2)
    }
}

@MainActor
final class UserLibraryTests: XCTestCase {
    private let keys = ["user_favorites_v1", "user_playlists_v1", "user_saved_playlists_v1",
                        "user_downloads_v1", "user_play_stats_v1"]

    override func setUp() {
        super.setUp()
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
    }

    override func tearDown() {
        keys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        super.tearDown()
    }

    func testFavoritesAndPlaylistCRUD() {
        let library = UserLibrary()
        let track = Track.netease(id: "1", name: "晴天", artist: "周杰伦")
        XCTAssertTrue(library.toggleFavorite(track))
        XCTAssertTrue(library.isFavorite(track))
        XCTAssertFalse(library.toggleFavorite(track))
        XCTAssertFalse(library.isFavorite(track))

        let list = library.createPlaylist(name: "通勤")
        library.add(track: track, to: list.id)
        library.add(track: track, to: list.id) // duplicate must be ignored
        XCTAssertEqual(library.playlists.first?.tracks.count, 1)
        library.renamePlaylist(id: list.id, name: "开车")
        XCTAssertEqual(library.playlist(named: "开车")?.id, list.id)
        library.remove(track: track, from: list.id)
        XCTAssertTrue(library.playlists[0].tracks.isEmpty)
        library.deletePlaylist(id: list.id)
        XCTAssertTrue(library.playlists.isEmpty)
    }

    func testStatsSummary() throws {
        let now = Date()
        let calendar = Calendar.current
        let tracks = [
            Track.netease(id: "1", name: "A", artist: "甲", durationMs: 60_000),
            Track.netease(id: "2", name: "B", artist: "甲", durationMs: 120_000),
            Track.netease(id: "3", name: "A", artist: "乙", durationMs: 180_000)
        ]
        let dates = [now, calendar.date(byAdding: .day, value: -1, to: now)!,
                     calendar.date(byAdding: .day, value: -30, to: now)!]
        let stats = zip(tracks, dates).map { track, date -> PlayStat in
            var entry = PlayStat(track: track)
            entry.date = date
            return entry
        }
        let data = try JSONEncoder().encode(stats)
        UserDefaults.standard.set(data, forKey: "user_play_stats_v1")

        let library = UserLibrary()
        let summary = library.summary()
        XCTAssertEqual(summary.totalCount, 3)
        XCTAssertEqual(summary.totalMinutes, 6)
        XCTAssertEqual(summary.todayCount, 1)
        XCTAssertEqual(summary.todayMinutes, 1)
        XCTAssertEqual(summary.topArtists.first?.0, "甲")
        XCTAssertEqual(summary.topArtists.first?.1, 2)
        // Each (name, artist) pair is unique in this fixture, so the top count is 1.
        XCTAssertEqual(summary.topSongs.first?.2, 1)

        library.clearStats()
        XCTAssertEqual(library.summary().totalCount, 0)
    }
}

final class SubsonicParsingTests: XCTestCase {
    func testSongParsing() throws {
        let dict: [String: Any] = [
            "id": "2ASymUTMYY5377TW2J6oZW", "title": "Love", "artist": "Artist",
            "album": "Album", "duration": NSNumber(value: 189), "coverArt": "cover-1",
            "isDir": NSNumber(value: false)
        ]
        let song = try XCTUnwrap(SubsonicSong(dict: dict))
        XCTAssertEqual(song.id, "2ASymUTMYY5377TW2J6oZW")
        XCTAssertEqual(song.track.durationMs, 189_000)
        XCTAssertEqual(song.track.name, "Love")
    }

    func testMissingIsDirIsTreatedAsSong() throws {
        let song = try XCTUnwrap(SubsonicSong(dict: ["id": "1", "title": "S", "artist": "A"]))
        XCTAssertEqual(song.title, "S")
    }

    func testDirectoryIsRejected() {
        XCTAssertNil(SubsonicSong(dict: ["id": "1", "title": "Folder", "isDir": NSNumber(value: true)]))
    }
}

@MainActor
final class SleepTimerTests: XCTestCase {
    func testEndOfTrackFiresExactlyOnce() {
        let timer = SleepTimer()
        var fired = 0
        timer.onFire = { fired += 1 }
        timer.start(.endOfTrack)
        XCTAssertTrue(timer.trackDidEnd())
        XCTAssertEqual(fired, 1)
        XCTAssertEqual(timer.mode, .off)
        XCTAssertFalse(timer.trackDidEnd())
        XCTAssertEqual(fired, 1)
    }

    func testOffModeLabel() {
        XCTAssertEqual(SleepTimerMode.minutes(15).label, "15 分钟后淡出并暂停")
    }
}

@MainActor
final class DownloadManagerTests: XCTestCase {
    func testExtensionFromURLOrMime() {
        XCTAssertEqual(DownloadManager.fileExtension(for: URL(string: "https://x/song.m4a")!, mime: "audio/mp4"), "m4a")
        XCTAssertEqual(DownloadManager.fileExtension(for: URL(string: "https://x/stream")!, mime: "audio/mpeg"), "mp3")
        XCTAssertEqual(DownloadManager.fileExtension(for: URL(string: "https://x/stream")!, mime: "audio/flac"), "flac")
        XCTAssertEqual(DownloadManager.fileExtension(for: URL(string: "https://x/stream")!, mime: "application/octet-stream"), "m4a")
    }

    func testSafeFileName() {
        let name = DownloadManager.safeFileName("周杰伦/晴天: Live?")
        XCTAssertFalse(name.contains("/"))
        XCTAssertFalse(name.contains(":"))
        XCTAssertTrue(name.contains("周杰伦"))
    }
}

/// 媒体库「网易云」页（对齐安卓 NeteaseLibrarySearch.kt / LibraryViewModel.toNeteaseLibraryPlaylist）的纯函数测试。
final class NeteaseLibraryTests: XCTestCase {
    private func playlistDict(id: Any, name: String, cover: String = "http://p1.music.126.net/a.jpg",
                              playCount: Any = NSNumber(value: 3606), trackCount: Any = NSNumber(value: 1291),
                              specialType: Int = 5, subscribed: Bool = false, creatorID: Int64 = 42) -> [String: Any] {
        [
            "id": id, "name": name, "coverImgUrl": cover,
            "playCount": playCount, "trackCount": trackCount,
            "specialType": NSNumber(value: specialType), "subscribed": subscribed,
            "creator": ["userId": NSNumber(value: creatorID)]
        ]
    }

    func testFormatPlayCountMatchesAndroid() {
        XCTAssertEqual(formatPlayCount(0), "0")
        XCTAssertEqual(formatPlayCount(3606), "3606")
        XCTAssertEqual(formatPlayCount(9999), "9999")
        XCTAssertEqual(formatPlayCount(10_000), "1.0万")
        XCTAssertEqual(formatPlayCount(123_456), "12.3万")
        XCTAssertEqual(formatPlayCount(100_000_000), "1.0亿")
    }

    func testRemotePlaylistParsing() throws {
        let liked = try XCTUnwrap(RemotePlaylist(
            dict: playlistDict(id: NSNumber(value: 123456), name: "三更爱听歌喜欢的音乐"),
            currentUID: 42))
        XCTAssertEqual(liked.id, 123456)
        XCTAssertEqual(liked.coverUrl, "https://p1.music.126.net/a.jpg") // 对齐安卓 http -> https
        XCTAssertEqual(liked.playCount, 3606)
        XCTAssertEqual(liked.trackCount, 1291)
        XCTAssertTrue(liked.isLiked)
        XCTAssertTrue(liked.isCreated(by: 42))

        // 收藏的他人歌单：subscribed=true 且 creator 不是自己
        let collected = try XCTUnwrap(RemotePlaylist(
            dict: playlistDict(id: "2233", name: "导入", specialType: 0, subscribed: true, creatorID: 7),
            currentUID: 42))
        XCTAssertEqual(collected.id, 2233)
        XCTAssertFalse(collected.isLiked)
        XCTAssertFalse(collected.isCreated(by: 42))

        XCTAssertNil(RemotePlaylist(dict: ["id": 0], currentUID: 1))
    }

    func testFilterNeteasePlaylistsMatchesAndroidFields() throws {
        let liked = try XCTUnwrap(RemotePlaylist(
            dict: playlistDict(id: NSNumber(value: 123456), name: "三更爱听歌喜欢的音乐"),
            currentUID: 42))
        let imported = try XCTUnwrap(RemotePlaylist(
            dict: playlistDict(id: NSNumber(value: 999), name: "导入", cover: "http://p2.music.126.net/bbb.jpg",
                               playCount: NSNumber(value: 8), trackCount: NSNumber(value: 736),
                               specialType: 0, subscribed: true, creatorID: 42),
            currentUID: 42))
        let all = [liked, imported]

        XCTAssertEqual(filterNeteasePlaylists(all, query: "   ").count, 2)
        XCTAssertEqual(filterNeteasePlaylists(all, query: "三更").map(\.id), [123456])
        XCTAssertEqual(filterNeteasePlaylists(all, query: "3606").map(\.id), [123456])
        XCTAssertEqual(filterNeteasePlaylists(all, query: "1291").map(\.id), [123456])
        XCTAssertEqual(filterNeteasePlaylists(all, query: "736").map(\.id), [999])
        XCTAssertEqual(filterNeteasePlaylists(all, query: "999").map(\.id), [999])
        XCTAssertEqual(filterNeteasePlaylists(all, query: "bbb").map(\.id), [999])
        XCTAssertTrue(filterNeteasePlaylists(all, query: "不存在").isEmpty)
    }

    func testFilterNeteaseAlbumsMatchesAndroidFields() {
        let albums = [
            RemoteAlbum(id: 7, name: "神的游戏", coverUrl: "https://p1.music.126.net/album.jpg", size: 11),
            RemoteAlbum(id: 8, name: "城市", coverUrl: nil, size: 12)
        ]
        XCTAssertEqual(filterNeteaseAlbums(albums, query: "").count, 2)
        XCTAssertEqual(filterNeteaseAlbums(albums, query: "神").map(\.id), [7])
        XCTAssertEqual(filterNeteaseAlbums(albums, query: "album").map(\.id), [7])
        XCTAssertEqual(filterNeteaseAlbums(albums, query: "12").map(\.id), [8])
        XCTAssertEqual(filterNeteaseAlbums(albums, query: "8").map(\.id), [8])
        XCTAssertTrue(filterNeteaseAlbums(albums, query: "不存在").isEmpty)
    }
}
