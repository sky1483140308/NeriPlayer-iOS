import SwiftUI

/// 探索页（对齐安卓 NeriPlayer ExploreScreen）：
/// 搜索框 + 音源（网易云 / 哔哩哔哩 / 链接）+ 搜索历史 + 分类歌单卡片瀑布流；
/// 输入关键词后显示搜索结果。
struct SearchView: View {
    @EnvironmentObject var app: AppCoordinator

    @State private var keyword = ""
    @State private var source: String = SourceRegistry.neteaseId
    @State private var category: SearchCategory = .song

    @State private var songs: [NeteaseSong] = []
    @State private var collections: [Playlist] = []
    @State private var biliVideos: [BiliVideo] = []
    @State private var ytTracks: [YouTubeTrack] = []

    @State private var searchTask: Task<Void, Never>?
    @State private var selectedPlaylist: Playlist?
    @State private var isSearching = false
    @State private var showBiliLogin = false
    @State private var showYouTubeLogin = false

    // 探索页（空关键词）
    @State private var history: [String] = []
    @State private var exploreCat = "全部"
    @State private var catPlaylists: [Playlist] = []
    @State private var catLoading = false
    @State private var catError: String?
    @State private var exploreRequestID = 0
    @State private var exploreLoaded = false

    // 链接解析
    @State private var linkText = ""
    @State private var linkBusy = false
    @State private var linkStatus = ""
    @State private var linkError = false

    private let linkSource = "link"
    private let exploreCats = ["全部", "流行", "影视原声", "华语", "怀旧", "摇滚", "民谣", "电子", "二次元", "说唱", "爵士", "轻音乐", "古典"]
    private let sources: [(id: String, title: String)] = [
        (SourceRegistry.neteaseId, "网易云"),
        (SourceRegistry.bilibiliId, "哔哩哔哩"),
        (SourceRegistry.youtubeMusicId, "YouTube"),
        ("link", "链接")
    ]

    private var isBili: Bool { source == SourceRegistry.bilibiliId }
    private var isYouTube: Bool { source == SourceRegistry.youtubeMusicId }
    private var isLink: Bool { source == linkSource }
    private var trimmedKeyword: String { keyword.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("探索")
                        .font(.system(size: 28, weight: .heavy))
                        .padding(.horizontal, 16)
                        .padding(.top, 4)

                    searchField
                    sourcePicker

                    if isLink {
                        linkPanel
                    } else if isBili {
                        biliAccountBar
                        if trimmedKeyword.isEmpty {
                            placeholderInfo("搜索 B站视频", "输入关键词搜索 B站视频，点击即可播放其音频流")
                        } else if isSearching && biliVideos.isEmpty {
                            loadingRow
                        } else if biliVideos.isEmpty {
                            emptyRow("没有找到相关视频")
                        } else {
                            biliResultList
                        }
                    } else if isYouTube {
                        youtubeAccountBar
                        if trimmedKeyword.isEmpty {
                            placeholderInfo("搜索 YouTube Music", "输入关键词搜索 YouTube Music 歌曲，点击即可播放音频流\n（游客可用；播放被风控时登录账号即可）")
                        } else if isSearching && ytTracks.isEmpty {
                            loadingRow
                        } else if ytTracks.isEmpty {
                            emptyRow("没有找到相关 YouTube Music 歌曲")
                        } else {
                            youtubeResultList
                        }
                    } else {
                        if trimmedKeyword.isEmpty {
                            neteaseExplore
                        } else {
                            resultTypePicker
                            if isSearching && songs.isEmpty && collections.isEmpty {
                                loadingRow
                            } else if category == .song {
                                if songs.isEmpty { emptyRow("没有找到相关歌曲") }
                                else { songResultList }
                            } else {
                                if collections.isEmpty { emptyRow("没有找到相关结果") }
                                else { collectionResultList }
                            }
                        }
                    }
                }
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .task {
                if let requested = UserDefaults.standard.string(forKey: "explore_requested_source") {
                    source = requested
                    UserDefaults.standard.removeObject(forKey: "explore_requested_source")
                }
                if history.isEmpty { history = SearchHistoryStore.load() }
                if !exploreLoaded {
                    exploreLoaded = true
                    await loadExplore(cat: exploreCat)
                }
            }
            .onChange(of: keyword) { newValue in
                triggerSearch(newValue)
            }
            .onChange(of: category) { _ in
                songs = []
                collections = []
                if !trimmedKeyword.isEmpty && !isBili && !isLink {
                    triggerSearch(trimmedKeyword)
                }
            }
            .sheet(item: $selectedPlaylist) { pl in
                PlaylistDetailView(playlist: pl).environmentObject(app)
            }
        }
    }

    // MARK: - Search field + source picker
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField(searchPlaceholder, text: $keyword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { submitSearch() }
            if !keyword.isEmpty {
                Button {
                    keyword = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索词")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 16)
    }

    private var searchPlaceholder: String {
        if isLink { return "粘贴链接" }
        if isBili { return "搜索 B站视频" }
        if isYouTube { return "搜索 YouTube Music 歌曲" }
        return "搜索关键词"
    }

    private var sourcePicker: some View {
        HStack(spacing: 4) {
            ForEach(sources, id: \.id) { item in
                Button {
                    changeSource(item.id)
                } label: {
                    Text(item.title)
                        .font(.subheadline.weight(source == item.id ? .semibold : .regular))
                        .foregroundStyle(source == item.id ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background(source == item.id ? Color(.systemBackground) : Color.clear, in: Capsule())
                        .shadow(color: source == item.id ? Color.black.opacity(0.08) : Color.clear, radius: 4, y: 1)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
        .padding(.horizontal, 16)
    }

    private func changeSource(_ newSource: String) {
        guard source != newSource else { return }
        source = newSource
        searchTask?.cancel()
        songs = []
        collections = []
        biliVideos = []
        ytTracks = []
        isSearching = false
        linkStatus = ""
        linkError = false
        if !trimmedKeyword.isEmpty && newSource != linkSource {
            triggerSearch(trimmedKeyword)
        }
        if newSource == SourceRegistry.neteaseId {
            Task { await loadExplore(cat: exploreCat) }
        }
    }

    // MARK: - 网易云探索（搜索历史 + 分类 + 歌单瀑布流）
    private var neteaseExplore: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !history.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("搜索历史")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("清空") { clearHistory() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 16)

                FlowLayout(spacing: 8) {
                    ForEach(history, id: \.self) { item in
                        Button {
                            keyword = item
                            submitSearch(record: false)
                        } label: {
                            HStack(spacing: 6) {
                                Text(item)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Image(systemName: "xmark")
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(exploreCats, id: \.self) { cat in
                        Button {
                            Task { await loadExplore(cat: cat) }
                        } label: {
                            Text(cat)
                                .font(.subheadline.weight(exploreCat == cat ? .semibold : .regular))
                                .foregroundStyle(exploreCat == cat ? Color.red : Color.primary)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 9)
                                .background(exploreCat == cat ? Color.red.opacity(0.08) : Color(.secondarySystemGroupedBackground), in: Capsule())
                                .overlay(
                                    Capsule().strokeBorder(exploreCat == cat ? Color.red : Color.clear, lineWidth: 1.2)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }

            if catLoading && catPlaylists.isEmpty {
                HStack {
                    Spacer()
                    ProgressView("加载歌单…")
                    Spacer()
                }
                .padding(.top, 36)
            } else if let err = catError, catPlaylists.isEmpty {
                VStack(spacing: 10) {
                    Text("歌单加载失败：\(err)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("重试") {
                        Task { await loadExplore(cat: exploreCat) }
                    }
                    .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 30)
            } else {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)],
                          alignment: .leading, spacing: 16) {
                    ForEach(catPlaylists) { pl in
                        Button {
                            selectedPlaylist = pl
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                exploreCover(pl.coverUrl)
                                Text(pl.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                Text(exploreSubtitle(pl))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func exploreSubtitle(_ pl: Playlist) -> String {
        var parts: [String] = []
        if let pc = pl.playCount { parts.append("\(formatCount(pc)) 播放") }
        if let tc = pl.trackCount { parts.append("\(tc) 首") }
        if parts.isEmpty, let creator = pl.creatorName { parts.append(creator) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func exploreCover(_ urlString: String?) -> some View {
        ZStack {
            Color.gray.opacity(0.15)
            if let s = urlString, let url = URL(string: s) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    ProgressView()
                }
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - 网易云搜索结果
    private var resultTypePicker: some View {
        Picker("搜索类型", selection: $category) {
            ForEach(SearchCategory.allCases) { c in
                Text(c.label).tag(c)
            }
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
    }

    private var songResultList: some View {
        LazyVStack(spacing: 0) {
            ForEach(songs) { song in
                songRow(song)
                Divider().padding(.leading, 76)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }

    private var collectionResultList: some View {
        LazyVStack(spacing: 0) {
            ForEach(collections) { pl in
                collectionRow(pl)
                Divider().padding(.leading, 76)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }

    private func songRow(_ song: NeteaseSong) -> some View {
        HStack(spacing: 12) {
            coverThumb(song.coverUrl, placeholder: "music.note", width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(song.name).lineLimit(1)
                Text(song.artistText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                Task { await playSong(song) }
            } label: {
                Image(systemName: "play.circle").font(.title3)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await playSong(song) }
        }
    }

    private func playSong(_ song: NeteaseSong) async {
        recordHistory(trimmedKeyword)
        let idx = songs.firstIndex(where: { $0.id == song.id }) ?? 0
        await app.play(songs: songs, startAt: idx)
    }

    private func collectionRow(_ pl: Playlist) -> some View {
        HStack(spacing: 12) {
            coverThumb(pl.coverUrl, placeholder: "square.grid.2x2", width: 50, height: 50)
            VStack(alignment: .leading, spacing: 3) {
                Text(pl.name).lineLimit(2)
                if let creator = pl.creatorName {
                    Text(creator).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let count = pl.trackCount {
                    Text("\(count) 首").font(.caption2).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            if category == .playlist {
                selectedPlaylist = pl
            } else {
                Task {
                    let result = try? await app.netease.search(keyword: pl.name, type: .song, limit: 20)
                    if let found = result, !found.isEmpty {
                        recordHistory(trimmedKeyword)
                        await app.play(songs: found, startAt: 0)
                    } else {
                        app.statusMessage = "没有找到「\(pl.name)」的歌曲"
                    }
                }
            }
        }
    }

    // MARK: - B站
    private var biliAccountBar: some View {
        HStack(spacing: 8) {
            Image(systemName: app.bilibili.auth.isLoggedIn ? "checkmark.circle.fill" : "person.crop.circle")
                .font(.caption)
                .foregroundStyle(app.bilibili.auth.isLoggedIn ? Color.green : Color.secondary)
            if app.bilibili.auth.isLoggedIn {
                Text("已登录 B站：\(app.bilibili.auth.uname ?? "B站账号")")
                    .font(.caption)
                    .lineLimit(1)
            } else {
                Text("未登录 B站（登录后音质更好、解析更稳）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(app.bilibili.auth.isLoggedIn ? "切换账号" : "登录 B站") {
                showBiliLogin = true
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .sheet(isPresented: $showBiliLogin) {
            BiliLoginView().environmentObject(app)
        }
    }

    private var biliResultList: some View {
        LazyVStack(spacing: 0) {
            ForEach(biliVideos) { video in
                biliRow(video)
                Divider().padding(.leading, 92)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }

    private func biliRow(_ video: BiliVideo) -> some View {
        HStack(spacing: 12) {
            coverThumb(video.coverUrl, placeholder: "play.rectangle", width: 72, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(video.name).font(.subheadline).lineLimit(2)
                Text("UP: \(video.author)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let sec = video.durationSeconds {
                    Text(formatDuration(sec))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button {
                Task { await playBili(video) }
            } label: {
                Image(systemName: "play.circle").font(.title3)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await playBili(video) }
        }
    }

    private func playBili(_ video: BiliVideo) async {
        recordHistory(trimmedKeyword)
        let idx = biliVideos.firstIndex(where: { $0.id == video.id }) ?? 0
        await app.play(bilibili: biliVideos, startAt: idx)
    }

    // MARK: - YouTube Music
    private var youtubeAccountBar: some View {
        HStack(spacing: 8) {
            Image(systemName: app.youtube.isLoggedIn ? "checkmark.circle.fill" : "play.rectangle.fill")
                .font(.caption)
                .foregroundStyle(app.youtube.isLoggedIn ? Color.green : Color.red.opacity(0.75))
            if app.youtube.isLoggedIn {
                Text("已登录 YouTube Music（\(app.youtube.savedCookieCount) 个 Cookie）")
                    .font(.caption)
                    .lineLimit(1)
            } else {
                Text("未登录 YouTube（游客可搜索/播放，被风控时请登录）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button(app.youtube.isLoggedIn ? "切换账号" : "登录 YouTube") {
                showYouTubeLogin = true
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .sheet(isPresented: $showYouTubeLogin) {
            YouTubeLoginView().environmentObject(app)
        }
    }

    private var youtubeResultList: some View {
        LazyVStack(spacing: 0) {
            ForEach(ytTracks) { item in
                youtubeRow(item)
                Divider().padding(.leading, 76)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }

    private func youtubeRow(_ item: YouTubeTrack) -> some View {
        HStack(spacing: 12) {
            coverThumb(item.coverUrl, placeholder: "play.rectangle.fill", width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.subheadline).lineLimit(2)
                Text(albumLine(item))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let sec = item.durationSeconds, sec > 0 {
                    Text(formatDuration(sec))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button {
                Task { await playYoutube(item) }
            } label: {
                Image(systemName: "play.circle").font(.title3)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            Task { await playYoutube(item) }
        }
    }

    private func albumLine(_ item: YouTubeTrack) -> String {
        var parts = [item.artist]
        if let album = item.album, !album.isEmpty, album != item.artist {
            parts.append(album)
        }
        return parts.joined(separator: " · ")
    }

    private func playYoutube(_ item: YouTubeTrack) async {
        recordHistory(trimmedKeyword)
        let idx = ytTracks.firstIndex(where: { $0.videoId == item.videoId }) ?? 0
        await app.play(youtube: ytTracks, startAt: idx)
    }

    // MARK: - 链接解析
    private var linkPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("粘贴链接播放")
                .font(.headline)
            Text("支持网易云歌曲/歌单链接、纯数字歌曲 ID、B站视频链接或 BV 号、YouTube 视频链接（youtube.com/watch?v= / youtu.be / music.youtube.com）或 11 位视频 ID。")
                .font(.caption)
                .foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $linkText)
                    .font(.footnote)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .frame(minHeight: 110)
                    .padding(6)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                if linkText.isEmpty {
                    Text("例如：https://music.163.com/song?id=123456\n或 https://www.bilibili.com/video/BV...")
                        .font(.footnote)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 14)
                        .allowsHitTesting(false)
                }
            }
            Button {
                Task { await resolveLink() }
            } label: {
                HStack(spacing: 6) {
                    if linkBusy { ProgressView().tint(.white) }
                    Text(linkBusy ? "正在解析…" : "解析并播放")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(linkBusy || linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if !linkStatus.isEmpty {
                Text(linkStatus)
                    .font(.caption)
                    .foregroundStyle(linkError ? Color.red : Color.secondary)
            }
        }
        .padding(.horizontal, 16)
    }

    private func resolveLink() async {
        let raw = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        linkBusy = true
        linkStatus = ""
        linkError = false
        defer { linkBusy = false }

        if let bvid = Self.extractBvid(raw) {
            do {
                guard let video = try await app.bilibili.videoDetail(bvid: bvid) else {
                    linkStatus = "未找到该 B站视频"
                    linkError = true
                    return
                }
                linkStatus = "正在播放：\(video.name)"
                await app.play(bilibili: [video], startAt: 0)
            } catch {
                linkStatus = "B站解析失败：\(error.localizedDescription)"
                linkError = true
            }
            return
        }

        if let ytId = YouTubeMusicAPI.extractVideoId(from: raw) {
            linkStatus = "正在解析 YouTube 视频…"
            do {
                let info = try await app.youtube.fetchVideoInfo(videoId: ytId)
                linkStatus = "正在播放：\(info.title) - \(info.artist)"
                await app.play(youtube: [info], startAt: 0)
            } catch {
                linkStatus = "YouTube 解析失败：\(error.localizedDescription)"
                linkError = true
            }
            return
        }

        guard let parsed = Self.extractNetease(from: raw) else {
            linkStatus = "无法识别链接，请检查后重试"
            linkError = true
            return
        }

        do {
            if parsed.isPlaylist {
                guard let detail = try await app.netease.playlistDetail(id: parsed.id), !detail.tracks.isEmpty else {
                    linkStatus = "歌单为空或加载失败"
                    linkError = true
                    return
                }
                linkStatus = "正在播放歌单：\(detail.name)（\(detail.tracks.count) 首）"
                await app.play(songs: detail.tracks, startAt: 0)
            } else {
                guard let song = try await app.netease.songDetail(id: parsed.id) else {
                    linkStatus = "未找到该歌曲"
                    linkError = true
                    return
                }
                linkStatus = "正在播放：\(song.name) - \(song.artistText)"
                await app.play(songs: [song], startAt: 0)
            }
        } catch {
            linkStatus = "网易云解析失败：\(error.localizedDescription)"
            linkError = true
        }
    }

    static func extractBvid(_ text: String) -> String? {
        guard let range = text.range(of: "BV[0-9A-Za-z]{10}", options: .regularExpression) else { return nil }
        return String(text[range])
    }

    static func extractNetease(from text: String) -> (id: Int64, isPlaylist: Bool)? {
        let lower = text.lowercased()
        if let range = text.range(of: "(?i)id=(\\d+)", options: .regularExpression) {
            let match = String(text[range])
            let idStr = match.components(separatedBy: "=").last ?? ""
            if let id = Int64(idStr) {
                let isPlaylist = lower.contains("playlist") || lower.contains("toplist") || lower.contains("discover")
                return (id, isPlaylist)
            }
        }
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = Int64(digits) { return (id, false) }
        return nil
    }

    // MARK: - Helpers
    @ViewBuilder
    private func coverThumb(_ urlString: String?, placeholder: String, width: CGFloat, height: CGFloat) -> some View {
        if let s = urlString, !s.isEmpty, let url = URL(string: s) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack { Color.gray.opacity(0.18); Image(systemName: placeholder).foregroundStyle(.secondary) }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            ZStack { Color.gray.opacity(0.18); Image(systemName: placeholder).foregroundStyle(.secondary) }
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var loadingRow: some View {
        HStack {
            Spacer()
            ProgressView("搜索中…")
            Spacer()
        }
        .padding(.top, 36)
    }

    private func emptyRow(_ text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(.tertiary)
            Text(text).font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 44)
    }

    private func placeholderInfo(_ title: String, _ subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: isBili || isYouTube ? "play.rectangle" : "magnifyingglass")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text(title).font(.headline).foregroundStyle(.secondary)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 44)
    }

    private func formatCount(_ n: Int) -> String {
        if n >= 100_000_000 { return String(format: "%.1f亿", Double(n) / 100_000_000) }
        if n >= 10_000 { return String(format: "%.1f万", Double(n) / 10_000) }
        return "\(n)"
    }

    private func formatDuration(_ sec: Int) -> String {
        let m = sec / 60
        let s = sec % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Loading
    private func loadExplore(cat: String) async {
        exploreCat = cat
        exploreRequestID += 1
        let req = exploreRequestID
        catLoading = true
        catError = nil
        do {
            let list = try await app.netease.playlistList(cat: cat, limit: 24)
            if req == exploreRequestID {
                catPlaylists = list
                catLoading = false
            }
        } catch {
            if req == exploreRequestID {
                catError = error.localizedDescription
                catPlaylists = []
                catLoading = false
            }
        }
    }

    private func submitSearch(record: Bool = true) {
        let q = trimmedKeyword
        guard !q.isEmpty else { return }
        if record && !isBili && !isLink {
            recordHistory(q)
        }
        triggerSearch(q)
    }

    private func triggerSearch(_ newValue: String) {
        searchTask?.cancel()
        let q = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            songs = []
            collections = []
            biliVideos = []
            ytTracks = []
            isSearching = false
            return
        }
        let currentSource = source
        let currentCategory = category
        if currentSource == linkSource { return }

        searchTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            if currentSource == SourceRegistry.bilibiliId {
                await MainActor.run { isSearching = true }
                do {
                    let found = try await app.bilibili.search(keyword: q)
                    if !Task.isCancelled {
                        await MainActor.run {
                            biliVideos = found
                            songs = []
                            collections = []
                            ytTracks = []
                            isSearching = false
                        }
                    }
                } catch {
                    if !Task.isCancelled {
                        await MainActor.run {
                            isSearching = false
                            app.statusMessage = "搜索失败：\(error.localizedDescription)"
                        }
                    }
                }
                return
            }

            if currentSource == SourceRegistry.youtubeMusicId {
                await MainActor.run { isSearching = true }
                do {
                    let found = try await app.youtube.search(keyword: q)
                    if !Task.isCancelled {
                        await MainActor.run {
                            ytTracks = found
                            songs = []
                            collections = []
                            biliVideos = []
                            isSearching = false
                        }
                    }
                } catch {
                    if !Task.isCancelled {
                        await MainActor.run {
                            isSearching = false
                            ytTracks = []
                            app.statusMessage = "YouTube 搜索失败：\(error.localizedDescription)"
                        }
                    }
                }
                return
            }

            await MainActor.run { isSearching = true }
            do {
                if currentCategory == .song {
                    let found = try await app.netease.search(keyword: q, type: .song)
                    if !Task.isCancelled {
                        await MainActor.run {
                            songs = found
                            collections = []
                            biliVideos = []
                            isSearching = false
                        }
                    }
                } else {
                    let found = try await app.netease.searchCollections(keyword: q, type: currentCategory)
                    if !Task.isCancelled {
                        await MainActor.run {
                            collections = found
                            songs = []
                            biliVideos = []
                            isSearching = false
                        }
                    }
                }
            } catch {
                if !Task.isCancelled {
                    await MainActor.run {
                        isSearching = false
                        app.statusMessage = "搜索失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    // MARK: - History
    private func recordHistory(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        history.removeAll { $0 == q }
        history.insert(q, at: 0)
        if history.count > 12 { history = Array(history.prefix(12)) }
        SearchHistoryStore.save(history)
    }

    private func clearHistory() {
        history = []
        SearchHistoryStore.clear()
    }
}

// MARK: - 搜索历史存储
enum SearchHistoryStore {
    private static let key = "search_history"

    static func load() -> [String] {
        UserDefaults.standard.stringArray(forKey: key) ?? []
    }

    static func save(_ items: [String]) {
        UserDefaults.standard.set(items, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - FlowLayout（搜索历史 chips 自动换行，iOS 16 Layout）
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : maxX, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                       proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
