import SwiftUI

/// 迷你播放栏：固定在每个 Tab 内容底部（Tab 栏之上），不遮挡底部 Tab 栏。
struct MiniPlayer: View {
    @EnvironmentObject var app: AppCoordinator
    var onExpand: () -> Void

    @State private var dragX: CGFloat = 0
    @State private var dragY: CGFloat = 0

    /// 音源徽标：自动换源/本地音源标签，或当前曲目自身音源（B站 / YouTube）
    private var audioBadge: String? {
        if let label = app.activeAudioSourceLabel, !label.isEmpty { return label }
        let channel = app.currentTrack?.channelId
        if channel == SourceRegistry.bilibiliId { return "B站音源" }
        if channel == SourceRegistry.youtubeMusicId { return "YouTube" }
        return nil
    }

    /// 迷你播放栏手势：
    /// - 左滑下一首 / 右滑上一首（带轻微跟手位移）
    /// - 上滑展开全屏播放页
    private var swipeGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .local)
            .onChanged { value in
                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dx) >= abs(dy), abs(dx) > 8 {
                    dragX = dx * 0.22
                    dragY = 0
                } else if dy < -8 {
                    dragX = 0
                    dragY = dy * 0.16
                } else {
                    dragX = 0
                    dragY = 0
                }
            }
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                    dragX = 0
                    dragY = 0
                }
                if dy < -26 && abs(dy) > abs(dx) {
                    onExpand()
                } else if abs(dx) > 54 && abs(dx) > abs(dy) {
                    if dx < 0 { app.skipNext() } else { app.skipPrevious() }
                }
            }
    }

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
                    if let badge = audioBadge {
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
        .offset(x: dragX, y: dragY)
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture(perform: onExpand)
        .simultaneousGesture(swipeGesture)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("打开播放页")
        .accessibilityHint("左右轻扫切换歌曲，上滑展开播放页")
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
