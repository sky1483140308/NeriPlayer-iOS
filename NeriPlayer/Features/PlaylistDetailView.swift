import SwiftUI

struct PlaylistDetailView: View {
    @EnvironmentObject var app: AppCoordinator
    @Environment(\.dismiss) var dismiss
    let playlist: Playlist
    @State private var detail: PlaylistDetail?
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("加载歌单…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let d = detail {
                    detailContent(d)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                        Text("歌单加载失败").foregroundStyle(.secondary)
                        Button("重试") { Task { await load() } }
                    }
                }
            }
            .navigationTitle(playlist.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .task { await load() }
        }
        .swipeBackToDismiss()
    }

    private func detailContent(_ d: PlaylistDetail) -> some View {
        List {
            Section {
                HStack(spacing: 14) {
                    if let cover = d.coverUrl, let url = URL(string: cover) {
                        AsyncImage(url: url) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            ZStack { Color.gray.opacity(0.2); Image(systemName: "music.note") }
                        }
                        .frame(width: 100, height: 100).cornerRadius(8).clipped()
                    } else {
                        ZStack {
                            Color.gray.opacity(0.2)
                            Image(systemName: "music.note").font(.largeTitle)
                        }
                        .frame(width: 100, height: 100).cornerRadius(8)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(d.name).font(.headline)
                        if let creator = d.creatorName {
                            Text("by \(creator)").font(.caption).foregroundStyle(.secondary)
                        }
                        if let count = d.trackCount {
                            Text("\(count) 首").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let desc = d.desc, !desc.isEmpty {
                    Text(desc).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                Button {
                    Task { await app.play(songs: d.tracks) }
                } label: {
                    Label("播放全部", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            Section {
                ForEach(Array(d.tracks.enumerated()), id: \.element.id) { idx, song in
                    HStack(spacing: 10) {
                        Text("\(idx + 1)").frame(width: 24).foregroundStyle(.tertiary)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(song.name).font(.body).lineLimit(1)
                            Text(song.artistText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if let dur = song.durationMs {
                            Text(formatDuration(dur)).font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Task { await app.play(songs: d.tracks, startAt: idx) }
                    }
                }
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        do {
            detail = try await app.netease.playlistDetail(id: playlist.id)
        } catch {
            app.statusMessage = "歌单加载失败：\(error.localizedDescription)"
        }
    }

    private func formatDuration(_ ms: Int) -> String {
        let s = ms / 1000
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Ranking detail
struct RankingDetailView: View {
    @EnvironmentObject var app: AppCoordinator
    @Environment(\.dismiss) var dismiss
    let ranking: Ranking
    @State private var detail: PlaylistDetail?

    var body: some View {
        NavigationStack {
            Group {
                if let d = detail {
                    List {
                        Section {
                            Button { Task { await app.play(songs: d.tracks) } } label: {
                                Label("播放全部", systemImage: "play.fill").frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent)
                        }
                        Section {
                            ForEach(Array(d.tracks.enumerated()), id: \.element.id) { idx, song in
                                HStack(spacing: 10) {
                                    Text("\(idx + 1)")
                                        .frame(width: 24)
                                        .foregroundStyle(.secondary)
                                    VStack(alignment: .leading) {
                                        Text(song.name).lineLimit(1)
                                        Text(song.artistText).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    Task { await app.play(songs: d.tracks, startAt: idx) }
                                }
                            }
                        }
                    }
                } else {
                    ProgressView("加载榜单…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .navigationTitle(ranking.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("关闭") { dismiss() } }
            }
            .task {
                detail = try? await app.netease.playlistDetail(id: ranking.id)
            }
        }
        .swipeBackToDismiss()
    }
}
