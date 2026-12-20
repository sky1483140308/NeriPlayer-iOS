import SwiftUI

/// 迷你播放栏：固定在每个 Tab 内容底部（Tab 栏之上），不遮挡底部 Tab 栏。
struct MiniPlayer: View {
    @EnvironmentObject var app: AppCoordinator
    var onExpand: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            AsyncImage(url: URL(string: app.currentTrack?.coverUrl ?? "")) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                ZStack {
                    Color.gray.opacity(0.22)
                    Image(systemName: "music.note").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(app.currentTrack?.name ?? "未播放")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(app.currentTrack?.artist ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let badge = app.activeAudioSourceLabel
                        ?? (app.currentTrack?.channelId == SourceRegistry.bilibiliId ? "B站音源" : nil) {
                        Text(badge)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.pink)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.pink.opacity(0.14), in: Capsule())
                    }
                    if let notice = app.activeAudioNotice, !notice.isEmpty {
                        Text(notice)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if app.ltw.isInRoom {
                Image(systemName: app.ltw.isController ? "crown.fill" : "person.2.fill")
                    .font(.caption)
                    .foregroundStyle(app.ltw.isConnected ? Color.accentColor : Color.orange)
                    .padding(.horizontal, 4)
            }

            Button {
                app.togglePlay()
            } label: {
                Image(systemName: app.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(app.isPlaying ? "暂停" : "播放")
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.10), radius: 8, x: 0, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: onExpand)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("打开播放页")
    }
}

/// 给每个 Tab 的根视图挂上迷你播放栏（safeAreaInset 放在 Tab 内容内部，
/// 位于 Tab 栏上方的安全区内，不会像挂在 TabView 上那样盖住底部 Tab 栏）。
struct MiniPlayerHost<Content: View>: View {
    @EnvironmentObject var app: AppCoordinator
    let onExpand: () -> Void
    let content: Content

    init(onExpand: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.onExpand = onExpand
        self.content = content()
    }

    var body: some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if app.currentTrack != nil {
                    MiniPlayer(onExpand: onExpand)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.22), value: app.currentTrack?.stableKey)
    }
}
