import SwiftUI

/// 评论一级菜单（用户要求：像安卓一样可以单独进入评论区）。
/// 播放页仍保留评论 sheet；这里以「当前播放歌曲」为入口，换歌自动重载。
struct CommentsCenterView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var comments: [NeteaseComment] = []
    @State private var total = 0
    @State private var page = 1
    @State private var loading = false
    @State private var errorMessage: String?

    private var track: Track? { app.currentTrack }
    private var supported: Bool { track?.channelId == SourceRegistry.neteaseId }

    var body: some View {
        Group {
            if let track, supported {
                List {
                    Section {
                        HStack(spacing: 10) {
                            AsyncImage(url: URL(string: track.coverUrl ?? "")) { phase in
                                if case .success(let image) = phase {
                                    image.resizable().scaledToFill()
                                } else {
                                    Color.gray.opacity(0.2)
                                }
                            }
                            .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.name).font(.subheadline).lineLimit(1)
                                Text(track.artist).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if app.isPlaying {
                                Image(systemName: "waveform").foregroundStyle(.pink)
                            }
                        }
                    }
                    Section("评论（\(total)）") {
                        ForEach(comments) { comment in
                            NavigationLink {
                                CommentsView(track: track)
                                    .environmentObject(app)
                            } label: {
                                commentRow(comment)
                            }
                        }
                        if comments.count < total {
                            Button {
                                Task { await load(page: page + 1) }
                            } label: {
                                HStack {
                                    Text(loading ? "加载中…" : "加载更多评论")
                                    Spacer()
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 36)).foregroundStyle(.tertiary)
                    Text("评论区").font(.subheadline)
                    Text("播放一首网易云歌曲后，这里会显示它的评论。")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if let errorMessage {
                        Text(errorMessage).font(.caption2).foregroundStyle(.red)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: track?.stableKey ?? "") {
            await load(page: 1)
        }
    }

    private func commentRow(_ c: NeteaseComment) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(c.user).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(c.timeText).font(.caption2).foregroundStyle(.tertiary)
            }
            Text(c.content).font(.subheadline).lineLimit(3)
            HStack(spacing: 4) {
                Image(systemName: "heart").font(.caption2)
                Text("\(c.likedCount)").font(.caption2)
            }
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func load(page target: Int) async {
        guard !loading, let track, supported else { return }
        loading = true
        errorMessage = nil
        do {
            let result = try await app.netease.comments(songId: track.audioId, page: target, limit: 20)
            if target == 1 {
                comments = result.items
            } else {
                comments.append(contentsOf: result.items)
            }
            total = result.total
            page = target
        } catch {
            errorMessage = error.localizedDescription
        }
        loading = false
    }
}
