import SwiftUI

/// 首页（对齐安卓 NeriPlayer HomeScreen）：问候日期、搜索入口、继续播放、每日推荐、
/// 私人漫游、雷达歌单、推荐歌单、热门榜单、新歌速递。
struct DiscoverView: View {
    @EnvironmentObject var app: AppCoordinator
    var onSearch: () -> Void = {}

    @State private var playlists: [Playlist] = []
    @State private var rankings: [Ranking] = []
    @State private var newSongs: [NeteaseSong] = []
    @State private var radarPlaylists: [Playlist] = []

    @State private var dailySongs: [NeteaseSong] = []
    @State private var dailyLoading = false
    @State private var dailyError: String?

    @State private var fmLoading = false
    @State private var fmError: String?

    @State private var selectedPlaylist: Playlist?
    @State private var selectedRanking: Ranking?
    @State private var showLogin = false

    @State private var isLoading = true
    @State private var loadError: String?
    @State private var hasLoaded = false

    /// 首次加载雷达前的占位（与安卓原版 NeteaseRadarPlaylistDefinitions 对齐）
    private static let defaultRadar: [Playlist] = [
        Playlist(id: 5_320_167_908, name: "时光雷达", coverUrl: nil, playCount: nil, trackCount: nil, creatorName: "私人雷达", desc: nil),
        Playlist(id: 5_362_359_247, name: "宝藏雷达", coverUrl: nil, playCount: nil, trackCount: nil, creatorName: "私人雷达", desc: nil),
        Playlist(id: 5_300_458_264, name: "新歌雷达", coverUrl: nil, playCount: nil, trackCount: nil, creatorName: "私人雷达", desc: nil),
        Playlist(id: 5_327_906_368, name: "乐迷雷达", coverUrl: nil, playCount: nil, trackCount: nil, creatorName: "私人雷达", desc: nil),
        Playlist(id: 5_341_776_086, name: "神秘雷达", coverUrl: nil, playCount: nil, trackCount: nil, creatorName: "私人雷达", desc: nil)
    ]

    private var shownRadar: [Playlist] {
        radarPlaylists.isEmpty ? Self.defaultRadar : radarPlaylists
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    searchBarButton

                    if let err = loadError {
                        errorBanner(err)
                    }

                    if isLoading && playlists.isEmpty && rankings.isEmpty && newSongs.isEmpty {
                        HStack {
                            Spacer()
                            ProgressView("加载中…")
                            Spacer()
                        }
                        .padding(.top, 48)
                    } else {
                        if !app.recentPlays.isEmpty {
                            continueSection
                        }
                        dailyCard
                        fmCard
                        radarSection
                        playlistSection
                        rankingSection
                        newSongSection
                        biliMusicSection
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .refreshable { await loadAll(force: true) }
            .task {
                if !hasLoaded { await loadAll() }
            }
            .onChange(of: app.netease.isLoggedIn) { _ in
                Task { await loadDaily() }
            }
            .sheet(item: $selectedPlaylist) { pl in
                PlaylistDetailView(playlist: pl).environmentObject(app)
            }
            .sheet(item: $selectedRanking) { rank in
                RankingDetailView(ranking: rank).environmentObject(app)
            }
            .sheet(isPresented: $showLogin) {
                LoginView().environmentObject(app)
            }
        }
    }

    // MARK: - Header / Search
    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("NeriPlayer")
                    .font(.system(size: 28, weight: .heavy))
                Text(greetingText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await loadAll(force: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 38, height: 38)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("刷新首页")
        }
        .padding(.horizontal, 16)
    }

    private var greetingText: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let prefix: String
        if hour < 6 { prefix = "夜深了" }
        else if hour < 12 { prefix = "上午好" }
        else if hour < 18 { prefix = "下午好" }
        else { prefix = "晚上好" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 EEEE"
        return "\(prefix)！· \(formatter.string(from: Date()))"
    }

    private var searchBarButton: some View {
        Button(action: onSearch) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                Text("搜索歌曲、歌手、歌单、B站")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .accessibilityLabel("搜索")
    }

    private func errorBanner(_ err: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(err)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
            Spacer(minLength: 4)
            Button("重试") { Task { await loadAll(force: true) } }
                .font(.caption.weight(.semibold))
        }
        .padding(10)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 16)
    }

    /// 安卓版 SectionHeader：图标 + 标题 + 右侧箭头
    private func sectionHeader(_ title: String, icon: String = "music.note") -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 24, height: 24)
                .background(Color.accentColor.opacity(0.12), in: Circle())
            Text(title)
                .font(.title3.weight(.bold))
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 16)
    }

    /// B站音乐入口：跳到探索页并预选 B 站音源（对齐安卓首页 BILIBILI 分区）
    private var biliMusicSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("B站音乐", icon: "play.rectangle.fill")
            Button {
                UserDefaults.standard.set(SourceRegistry.bilibiliId, forKey: "explore_requested_source")
                onSearch()
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        LinearGradient(colors: [.pink.opacity(0.75), .purple.opacity(0.65)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: "play.rectangle.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(.white)
                    }
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("B站音乐榜 · 热门音频").font(.subheadline.weight(.semibold))
                        Text("搜索视频、BV 号或粘贴链接，直接播放音频流")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .padding(10)
                .background(Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 继续播放
    private var continueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("继续播放", icon: "clock.arrow.circlepath")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(Array(app.recentPlays.prefix(4))) { item in
                    Button {
                        Task { await app.play(songs: item.songs, startAt: item.index) }
                    } label: {
                        HStack(spacing: 10) {
                            coverView(item.coverUrl, placeholder: "music.note", cornerRadius: 10)
                                .frame(width: 46, height: 46)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(item.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 每日推荐
    private var dailyCard: some View {
        let now = Date()
        let month = Calendar.current.component(.month, from: now)
        let day = Calendar.current.component(.day, from: now)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(spacing: 0) {
                    Text("\(month)月")
                        .font(.system(size: 11, weight: .semibold))
                    Text("\(day)")
                        .font(.system(size: 24, weight: .heavy))
                }
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text("每日推荐")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: "music.note.list")
                    .foregroundStyle(.white.opacity(0.45))
            }

            Text(dailyStatusText)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(2)

            Button {
                Task { await playDaily() }
            } label: {
                HStack(spacing: 6) {
                    if dailyLoading {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.bold))
                    }
                    Text(dailySongs.isEmpty ? "播放全部" : "播放全部 · \(dailySongs.count) 首")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.18), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(dailyLoading && dailySongs.isEmpty)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Color(red: 0.16, green: 0.15, blue: 0.17),
                                    Color(red: 0.07, green: 0.07, blue: 0.09)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .padding(.horizontal, 16)
    }

    private var dailyStatusText: String {
        if !app.netease.isLoggedIn {
            return "登录网易云后，每天为你推荐 30 首好歌（点此登录）"
        }
        if dailyLoading {
            return "正在为你加载首页推荐…"
        }
        if let err = dailyError {
            return "加载失败：\(err)"
        }
        if dailySongs.isEmpty {
            return "今天还没有推荐歌曲，点「播放全部」重试"
        }
        return "已为你推荐 \(dailySongs.count) 首歌曲，点击即可连播"
    }

    // MARK: - 私人漫游
    private var fmSubtitle: String {
        if fmLoading { return "正在为你挑选歌曲…" }
        if let err = fmError { return "加载失败：\(err)" }
        return "选个心情或场景，一直听下去"
    }

    private var fmCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.white.opacity(0.18))
                Image(systemName: "radio.fill")
                    .font(.title3)
                    .foregroundStyle(.white)
            }
            .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 3) {
                Text("私人漫游")
                    .font(.headline)
                    .foregroundStyle(.white)
                Text(fmSubtitle)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                Task { await startFM() }
            } label: {
                ZStack {
                    Circle().fill(Color(red: 0.86, green: 0.15, blue: 0.17))
                    if fmLoading {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 48, height: 48)
            }
            .buttonStyle(.plain)
            .disabled(fmLoading)
            .accessibilityLabel("播放私人漫游")
        }
        .padding(14)
        .background(
            LinearGradient(colors: [Color(red: 0.84, green: 0.25, blue: 0.28),
                                    Color(red: 0.20, green: 0.34, blue: 0.74)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .padding(.horizontal, 16)
    }

    // MARK: - 雷达歌单
    private var radarSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("雷达歌单", icon: "waveform.path.ecg")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(shownRadar) { pl in
                        Button {
                            selectedPlaylist = pl
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                radarCover(pl)
                                Text(pl.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(pl.trackCount.map { "\($0) 首歌曲" } ?? "私人雷达")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 136, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private func radarCover(_ pl: Playlist) -> some View {
        if let urlString = pl.coverUrl, !urlString.isEmpty {
            coverView(urlString, placeholder: "dot.radiowaves.left.and.right", cornerRadius: 14)
                .frame(width: 136, height: 136)
        } else {
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: radarColors(pl.id), startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Text("雷达")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.25), in: Capsule())
                    .padding(8)
            }
            .frame(width: 136, height: 136)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func radarColors(_ id: Int64) -> [Color] {
        switch id {
        case 5_320_167_908:
            return [Color(red: 0.30, green: 0.82, blue: 0.72), Color(red: 0.42, green: 0.90, blue: 0.58)]
        case 5_362_359_247:
            return [Color(red: 0.86, green: 0.32, blue: 0.36), Color(red: 0.95, green: 0.62, blue: 0.36)]
        case 5_300_458_264:
            return [Color(red: 0.27, green: 0.52, blue: 0.94), Color(red: 0.48, green: 0.35, blue: 0.92)]
        case 5_327_906_368:
            return [Color(red: 0.96, green: 0.60, blue: 0.26), Color(red: 0.93, green: 0.36, blue: 0.42)]
        default:
            return [Color(red: 0.24, green: 0.20, blue: 0.58), Color(red: 0.52, green: 0.28, blue: 0.86)]
        }
    }

    // MARK: - 推荐歌单
    private var playlistSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("推荐歌单", icon: "square.grid.2x2")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(playlists.prefix(12)) { pl in
                        Button {
                            selectedPlaylist = pl
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                coverView(pl.coverUrl, placeholder: "music.note", cornerRadius: 12)
                                    .frame(width: 110, height: 110)
                                Text(pl.name)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .frame(width: 110, alignment: .leading)
                                if let pc = pl.playCount {
                                    Text("\(formatCount(pc)) 次播放")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: - 热门榜单
    private var rankingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("热门榜单", icon: "chart.bar.fill")
            VStack(spacing: 8) {
                ForEach(rankings.prefix(4)) { rank in
                    Button {
                        selectedRanking = rank
                    } label: {
                        HStack(spacing: 12) {
                            coverView(rank.coverUrl, placeholder: "chart.bar.fill", cornerRadius: 10)
                                .frame(width: 54, height: 54)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(rank.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if let first = rank.topSongs.first {
                                    Text("1. \(first.name) - \(first.artistText)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                } else {
                                    Text("查看榜单")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if rank.topSongs.count > 1 {
                                    Text("2. \(rank.topSongs[1].name) - \(rank.topSongs[1].artistText)")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - 新歌速递
    private var newSongSection: some View {
        let items = Array(newSongs.prefix(10))
        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("新歌速递", icon: "music.note.list")
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, song in
                    Button {
                        Task { await app.play(songs: newSongs, startAt: newSongs.firstIndex(where: { $0.id == song.id }) ?? 0) }
                    } label: {
                        HStack(spacing: 12) {
                            coverView(song.coverUrl, placeholder: "music.note", cornerRadius: 10)
                                .frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(song.name)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(song.artistText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "play.circle")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if index < items.count - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Helpers
    @ViewBuilder
    private func coverView(_ urlString: String?, placeholder: String, cornerRadius: CGFloat = 10) -> some View {
        if let s = urlString, !s.isEmpty, let url = URL(string: s) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack {
                    Color.gray.opacity(0.18)
                    Image(systemName: placeholder).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            ZStack {
                Color.gray.opacity(0.18)
                Image(systemName: placeholder).foregroundStyle(.secondary)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    private func formatCount(_ n: Int) -> String {
        if n >= 10_000 { return String(format: "%.1f万", Double(n) / 10_000) }
        return "\(n)"
    }

    // MARK: - Loading
    private func loadAll(force: Bool = false) async {
        if isLoading && hasLoaded && !force { return }
        isLoading = true
        loadError = nil
        var errors: [String] = []

        do { playlists = try await app.netease.personalizedPlaylists() }
        catch { errors.append("推荐歌单：\(error.localizedDescription)") }
        do { rankings = try await app.netease.rankings() }
        catch { errors.append("排行榜：\(error.localizedDescription)") }
        do { newSongs = try await app.netease.newSongs() }
        catch { errors.append("新歌：\(error.localizedDescription)") }

        isLoading = false
        hasLoaded = true
        if !errors.isEmpty { loadError = errors.joined(separator: "；") }

        await loadDaily()
        await loadRadar()
    }

    private func loadDaily() async {
        guard app.netease.isLoggedIn else {
            dailySongs = []
            dailyError = nil
            dailyLoading = false
            return
        }
        dailyLoading = true
        dailyError = nil
        defer { dailyLoading = false }
        do {
            dailySongs = try await app.netease.dailyRecommendSongs()
        } catch {
            dailySongs = []
            dailyError = error.localizedDescription
        }
    }

    private func loadRadar() async {
        let list = await app.netease.radarPlaylists()
        if !list.isEmpty { radarPlaylists = list }
    }

    private func playDaily() async {
        if !app.netease.isLoggedIn {
            showLogin = true
            return
        }
        if dailySongs.isEmpty {
            await loadDaily()
        }
        guard !dailySongs.isEmpty else {
            if dailyError == nil { app.statusMessage = "每日推荐暂时为空，请稍后再试" }
            return
        }
        await app.play(songs: dailySongs, startAt: 0)
    }

    private func startFM() async {
        guard !fmLoading else { return }
        fmLoading = true
        fmError = nil
        defer { fmLoading = false }
        do {
            let songs = try await app.netease.personalFmSongs()
            guard !songs.isEmpty else { throw NeteaseError.noResult }
            await app.play(songs: songs, startAt: 0)
        } catch {
            fmError = error.localizedDescription
            app.statusMessage = "私人漫游失败：\(error.localizedDescription)"
        }
    }
}
