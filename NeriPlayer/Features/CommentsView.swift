import SwiftUI

/// 网易云歌曲评论区（对齐安卓 CommentSheet）。
struct CommentsView: View {
    @EnvironmentObject var app: AppCoordinator
    @Environment(\.dismiss) private var dismiss
    let track: Track

    @State private var comments: [NeteaseComment] = []
    @State private var total = 0
    @State private var page = 1
    @State private var loading = false
    @State private var error: String?

    private var supported: Bool { track.channelId == SourceRegistry.neteaseId }

    var body: some View {
        NavigationStack {
            Group {
                if !supported {
                    VStack(spacing: 10) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 36)).foregroundStyle(.tertiary)
                        Text("此歌曲不支援評論區").font(.subheadline)
                        Text("評論區目前僅支援網易雲歌曲。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !app.netease.isLoggedIn {
                    VStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.questionmark")
                            .font(.system(size: 36)).foregroundStyle(.tertiary)
                        Text("请先登录网易云账号").font(.subheadline)
                        Text("登录后即可查看与同步歌曲评论。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if comments.isEmpty && loading {
                    ProgressView("載入評論中…")
                } else if let error, comments.isEmpty {
                    VStack(spacing: 10) {
                        Text("評論載入失敗：\(error)")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("重试") { Task { await load(page: 1) } }
                    }
                } else if comments.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "bubble.left").font(.system(size: 32)).foregroundStyle(.tertiary)
                        Text("还没有评论").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        Section("评论（\(total)）") {
                            ForEach(comments) { comment in
                                commentRow(comment)
                            }
                            if comments.count < total {
                                Button {
                                    Task { await load(page: page + 1) }
                                } label: {
                                    HStack {
                                        Text(loading ? "載入中…" : "加载更多评论")
                                        Spacer()
                                    }
                                }
                            } else {
                                Text("已載入全部評論")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("评论")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                if supported && app.netease.isLoggedIn && comments.isEmpty {
                    await load(page: 1)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func load(page target: Int) async {
        guard !loading else { return }
        loading = true
        error = nil
        do {
            let result = try await app.netease.comments(songId: track.audioId, page: target, limit: 20)
            if target == 1 {
                comments = result.items
            } else {
                let existing = Set(comments.map { $0.id })
                comments.append(contentsOf: result.items.filter { !existing.contains($0.id) })
            }
            total = result.total
            page = target
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func commentRow(_ comment: NeteaseComment) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if let avatar = comment.avatar, let url = URL(string: avatar) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Circle().fill(Color.gray.opacity(0.18))
                }
                .frame(width: 34, height: 34)
                .clipShape(Circle())
            } else {
                Circle().fill(Color.gray.opacity(0.18)).frame(width: 34, height: 34)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(comment.user).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(comment.timeText).font(.caption2).foregroundStyle(.tertiary)
                }
                Text(comment.content).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Image(systemName: "heart").font(.caption2)
                    Text("\(comment.likedCount)").font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}
