import SwiftUI

struct DiscoverView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var playlists: [Playlist] = []
    @State private var rankings: [Ranking] = []
    @State private var newSongs: [NeteaseSong] = []
    @State private var selectedPlaylist: Playlist?
    @State private var selectedRanking: Ranking?
    @State private var isLoading = true
    @State private var loadError: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                if isLoading {
                    ProgressView("加载中…").padding(.top, 60)
                } else {
                    VStack(alignment: .leading, spacing: 24) {
                        if let err = loadError {
                            VStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.orange)
                                Text("部分内容加载失败").font(.subheadline.bold())
                                Text(err).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                                Button("重试") { Task { await load() } }.buttonStyle(.bordered)
                            }
                            .frame(maxWidth: .infinity)
                            .padding()
                        }
                        // 推荐歌单
                        sectionHeader("推荐歌单", icon: "square.grid.2x2")
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(playlists) { pl in
                                    Button { selectedPlaylist = pl } label: {
                                        VStack(alignment: .leading, spacing: 6) {
                                            coverView(pl.coverUrl, placeholder: "music.note")
                                                .frame(width: 110, height: 110)
                                            Text(pl.name).font(.caption).lineLimit(2)
                                                .frame(width: 110, alignment: .leading)
                                            if let pc = pl.playCount {
                                                Text("\(formatCount(pc)) 次播放")
                                                    .font(.caption2).foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal)
                        }

                        // 排行榜
                        sectionHeader("排行榜", icon: "chart.bar.fill")
                        ForEach(rankings.prefix(6)) { rank in
                            Button { selectedRanking = rank } label: {
                                HStack(spacing: 12) {
                                    coverView(rank.coverUrl, placeholder: "chart.bar")
                                        .frame(width: 60, height: 60)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(rank.name).font(.subheadline.bold())
                                        if let first = rank.topSongs.first {
                                            Text("1. \(first.name) - \(first.artistText)")
                                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal)
                        }

                        // 新歌速递
                        sectionHeader("新歌速递", icon: "sparkles")
                        ForEach(newSongs.prefix(10)) { song in
                            songRow(song)
                        }
                    }
                    .padding(.vertical)
                }
            }
            .navigationTitle("发现")
            .refreshable { await load() }
            .sheet(item: $selectedPlaylist) { pl in
                PlaylistDetailView(playlist: pl).environmentObject(app)
            }
            .sheet(item: $selectedRanking) { rank in
                RankingDetailView(ranking: rank).environmentObject(app)
            }
            .task { await load() }
        }
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(.red)
            Text(title).font(.headline)
        }
        .padding(.horizontal)
    }

    private func coverView(_ urlString: String?, placeholder: String) -> some View {
        Group {
            if let s = urlString, let url = URL(string: s) {
                AsyncImage(url: url) { img in
                    img.resizable().scaledToFill()
                } placeholder: {
                    ZStack { Color.gray.opacity(0.2); Image(systemName: placeholder) }
                }
                .clipped()
            } else {
                ZStack { Color.gray.opacity(0.2); Image(systemName: placeholder).foregroundStyle(.secondary) }
            }
        }
        .cornerRadius(8)
    }

    private func songRow(_ song: NeteaseSong) -> some View {
        Button {
            Task {
                await app.play(songs: newSongs, startAt: newSongs.firstIndex(where: { $0.id == song.id }) ?? 0)
            }
        } label: {
            HStack(spacing: 12) {
                coverView(song.coverUrl, placeholder: "music.note").frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(song.name).font(.body).lineLimit(1)
                    Text(song.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "play.circle").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
    }

    private func load() async {
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        // 三个请求相互独立：任何一个失败不影响其它两块，且错误直接显示在页面上。
        var errors: [String] = []
        do { playlists = try await app.netease.personalizedPlaylists() }
        catch { errors.append("推荐歌单：\(error.localizedDescription)") }
        do { rankings = try await app.netease.rankings() }
        catch { errors.append("排行榜：\(error.localizedDescription)") }
        do { newSongs = try await app.netease.newSongs() }
        catch { errors.append("新歌：\(error.localizedDescription)") }
        if !errors.isEmpty { loadError = errors.joined(separator: "；") }
    }

    private func formatCount(_ n: Int) -> String {
        if n >= 10_000 { return String(format: "%.1f万", Double(n) / 10_000) }
        return "\(n)"
    }
}
