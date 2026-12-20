import SwiftUI

/// 全屏播放页（对齐原版 NowPlayingScreen + LyricsScreen 的结构）：
/// - 顶部：收起、封面/歌词分页切换、一起听状态
/// - 中间：分页视图（封面页 / 歌词页），由几何尺寸约束，不会再与底部控件互相挤压
/// - 底部：进度条（拖动松手才 seek，避免拖动时频繁 seek/同步）+ 播放控制 + 播放队列
struct PlayerView: View {
    @EnvironmentObject var app: AppCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var page = 0
    @State private var dragMs: Double?
    @State private var showQueue = false
    /// 全屏播放页下滑收起手势的跟手位移
    @State private var dismissOffset: CGFloat = 0
    @State private var isPullingDown = false

    private var track: Track? { app.currentTrack }
    private var durationMs: Int64 { max(0, Int64(track?.durationMs ?? 0)) }

    /// 下滑收起：封面页可全屏任意位置下拉；歌词页仅允许从顶部区域（含标题栏）开始下拉，
    /// 避免拦截歌词列表的纵向滚动；横向拖动（封面/歌词翻页、进度条）不触发。
    private var pullDownGesture: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .local)
            .onChanged { value in
                let dy = value.translation.height
                let dx = value.translation.width
                let allow = page == 0 || value.startLocation.y < 150
                guard allow, dy > 0, dy > abs(dx) * 1.15 else {
                    if isPullingDown {
                        isPullingDown = false
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            dismissOffset = 0
                        }
                    }
                    return
                }
                isPullingDown = true
                dismissOffset = dy
            }
            .onEnded { value in
                let dy = value.translation.height
                let dx = value.translation.width
                let shouldDismiss = isPullingDown && dy > 110 && dy > abs(dx) * 1.15
                isPullingDown = false
                if shouldDismiss {
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        dismissOffset = 0
                    }
                } else {
                    withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                        dismissOffset = 0
                    }
                }
            }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                playerBackground(size: geo.size)

                VStack(spacing: 0) {
                    header

                    TabView(selection: $page) {
                        coverPage(size: coverSide(geo: geo))
                            .tag(0)
                        lyricsPage
                            .tag(1)
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))

                    bottomControls
                }
                .offset(y: max(0, dismissOffset))
                .scaleEffect(1 - min(max(0, dismissOffset) / 1800, 0.08), anchor: .top)
            }
            .background(Color.black.opacity(Double(min(max(0, dismissOffset) / 500, 0.45))))
            .simultaneousGesture(pullDownGesture)
            .clipped()
        }
        .onChange(of: track?.stableKey) { _ in
            dragMs = nil
        }
        .sheet(isPresented: $showQueue) {
            queueSheet
        }
    }

    private func coverSide(geo: GeometryProxy) -> CGFloat {
        let w = geo.size.width - 72
        let h = geo.size.height * 0.40
        return max(160, min(min(w, h), 340))
    }

    // MARK: - Background

    @ViewBuilder
    private func playerBackground(size: CGSize) -> some View {
        ZStack {
            Color(.systemBackground)
            if let cover = track?.coverUrl, let url = URL(string: cover) {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.clear
                }
                .frame(width: size.width, height: size.height)
                .clipped()
                .blur(radius: 55)
                .opacity(0.38)
            }
            LinearGradient(
                colors: [Color.clear, Color(.systemBackground).opacity(0.55)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("收起播放页")

            Spacer(minLength: 0)

            Picker("页面", selection: $page) {
                Text("封面").tag(0)
                Text("歌词").tag(1)
            }
            .pickerStyle(.segmented)
            .frame(width: 150)

            Spacer(minLength: 0)

            Group {
                if app.ltw.isInRoom {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: app.ltw.isController ? "crown.fill" : "person.2.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(app.ltw.isController ? Color.orange : Color.blue)
                            .frame(width: 44, height: 44)
                        Circle()
                            .fill(app.ltw.isConnected ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                            .offset(x: -10, y: 12)
                    }
                    .accessibilityLabel(app.ltw.isConnected ? "一起听已连接" : "一起听重连中")
                } else {
                    Color.clear.frame(width: 44, height: 44)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    // MARK: - Cover page

    private func coverPage(size: CGFloat) -> some View {
        VStack(spacing: 16) {
            Spacer(minLength: 6)

            Group {
                if let cover = track?.coverUrl, let url = URL(string: cover) {
                    AsyncImage(url: url) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        coverPlaceholder
                    }
                } else {
                    coverPlaceholder
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .shadow(color: Color.black.opacity(0.22), radius: 22, x: 0, y: 10)
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onTapGesture(count: 2) {
                app.togglePlay()
            }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.22)) { page = 1 }
            }

            VStack(spacing: 5) {
                Text(track?.name ?? "未在播放")
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                Text(track?.artist.isEmpty == false ? (track?.artist ?? "") : "选择一首歌开始播放")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let album = track?.album, !album.isEmpty {
                    Text(album)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 28)

            if app.ltw.isInRoom {
                HStack(spacing: 6) {
                    Image(systemName: app.ltw.isController ? "crown.fill" : "person.2.fill")
                    Text("一起听 · \(app.ltw.isController ? "房主" : "听众") · 房间 \(app.ltw.roomId ?? "")")
                }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                .foregroundStyle(Color.accentColor)
            }

            Spacer(minLength: 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var coverPlaceholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.pink.opacity(0.62), Color.orange.opacity(0.52)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 72, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.9))
        }
    }

    // MARK: - Lyrics page

    private var lyricsPage: some View {
        VStack(spacing: 0) {
            if let t = track {
                VStack(spacing: 2) {
                    Text(t.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(t.artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 2)
            }

            if app.lyrics.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 34))
                        .foregroundStyle(.tertiary)
                    Text(track == nil ? "还没有播放歌曲" : "暂无歌词")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if track != nil {
                        Text("纯音乐或该歌曲暂未提供歌词")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                LyricsScrollView(
                    lines: app.lyrics,
                    activeIndex: app.activeLyricIndex,
                    onSeek: { ms in app.seek(to: ms) }
                )
                .id(track?.stableKey ?? "none")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Bottom controls

    private var bottomControls: some View {
        VStack(spacing: 8) {
            VStack(spacing: 0) {
                Slider(
                    value: Binding(
                        get: { dragMs ?? Double(app.positionMs) },
                        set: { dragMs = $0 }
                    ),
                    in: 0...max(1, Double(durationMs)),
                    onEditingChanged: { editing in
                        if !editing, let target = dragMs {
                            dragMs = nil
                            app.seek(to: Int64(max(0, target)))
                        }
                    }
                )
                .disabled(durationMs <= 0 || track == nil)

                HStack {
                    Text(formatTime(Int64(dragMs ?? Double(app.positionMs))))
                        .font(.caption2.monospacedDigit())
                    Spacer()
                    Text(formatTime(durationMs))
                        .font(.caption2.monospacedDigit())
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 26)

            HStack(spacing: 0) {
                controlButton(icon: app.repeatMode == 1 ? "repeat.1" : "repeat",
                              active: app.repeatMode != 0,
                              size: 18,
                              label: repeatLabel) {
                    app.cycleRepeatMode()
                }
                .frame(maxWidth: .infinity)

                controlButton(icon: "backward.fill", active: false, size: 25, label: "上一首") {
                    app.skipPrevious()
                }
                .frame(maxWidth: .infinity)

                Button {
                    app.togglePlay()
                } label: {
                    Image(systemName: app.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(Color.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .accessibilityLabel(app.isPlaying ? "暂停" : "播放")

                controlButton(icon: "forward.fill", active: false, size: 25, label: "下一首") {
                    app.skipNext()
                }
                .frame(maxWidth: .infinity)

                controlButton(icon: "list.bullet", active: false, size: 19, label: "播放队列") {
                    showQueue = true
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 14)
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    private var repeatLabel: String {
        switch app.repeatMode {
        case 1: return "单曲循环"
        case 2: return "列表循环"
        default: return "循环关闭"
        }
    }

    private func controlButton(icon: String, active: Bool, size: CGFloat,
                               label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func formatTime(_ ms: Int64) -> String {
        let total = max(0, Int(ms / 1000))
        if total >= 3600 {
            return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
        }
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    // MARK: - Queue

    private var queueSheet: some View {
        NavigationStack {
            Group {
                if app.queue.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "music.note.list")
                            .font(.system(size: 36))
                            .foregroundStyle(.tertiary)
                        Text("播放队列为空").foregroundStyle(.secondary)
                    }
                } else {
                    List {
                        ForEach(Array(app.queue.enumerated()), id: \.offset) { idx, item in
                            Button {
                                app.playQueueIndex(idx)
                                showQueue = false
                            } label: {
                                HStack(spacing: 10) {
                                    if idx == app.currentIndex {
                                        Image(systemName: app.isPlaying ? "waveform" : "speaker.wave.2.fill")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 22)
                                    } else {
                                        Text("\(idx + 1)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .frame(width: 22)
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                            .font(.subheadline)
                                            .foregroundStyle(idx == app.currentIndex ? Color.accentColor : Color.primary)
                                            .lineLimit(1)
                                        Text(item.artist)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    if let d = item.durationMs, d > 0 {
                                        Text(formatTime(Int64(d)))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("播放队列（\(app.queue.count)）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { showQueue = false }
                }
            }
        }
        .swipeBackToDismiss()
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - Lyrics

/// 歌词滚动视图：行高与字号固定（高亮仅改字重/颜色/缩放，不改变布局），
/// 仅当当前歌词行变化时平滑滚动到中间，避免反复跳动/错位。
private struct LyricsScrollView: View {
    let lines: [LyricLine]
    let activeIndex: Int?
    let onSeek: (Int64) -> Void

    @State private var lastScrolledIndex: Int?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        lyricRow(idx: idx, line: line)
                            .id(idx)
                    }
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 150)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                scroll(proxy: proxy, to: activeIndex, animated: false)
            }
            .onChange(of: activeIndex) { newIndex in
                scroll(proxy: proxy, to: newIndex, animated: true)
            }
        }
    }

    private func scroll(proxy: ScrollViewProxy, to index: Int?, animated: Bool) {
        guard let index, index >= 0, index < lines.count else { return }
        guard lastScrolledIndex != index else { return }
        lastScrolledIndex = index
        DispatchQueue.main.async {
            if animated {
                withAnimation(.easeInOut(duration: 0.38)) {
                    proxy.scrollTo(index, anchor: .center)
                }
            } else {
                proxy.scrollTo(index, anchor: .center)
            }
        }
    }

    private func lyricRow(idx: Int, line: LyricLine) -> some View {
        let active = idx == activeIndex
        return VStack(alignment: .leading, spacing: 4) {
            Text(line.text)
                .font(.system(size: 19, weight: active ? .bold : .regular))
                .foregroundStyle(active ? Color.primary : Color.secondary.opacity(0.72))
                .scaleEffect(active ? 1.05 : 1.0, anchor: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let tr = line.translation, !tr.isEmpty {
                Text(tr)
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(active ? Color.primary.opacity(0.72) : Color.secondary.opacity(0.52))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { onSeek(line.timeMs) }
        .animation(.easeInOut(duration: 0.2), value: active)
    }
}
