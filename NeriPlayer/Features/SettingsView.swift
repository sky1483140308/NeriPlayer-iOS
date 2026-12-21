import SwiftUI
import AVKit

struct SettingsView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var cookieInput = ""
    @State private var nickname = UserDefaults.standard.string(forKey: "ltw_nickname") ?? ""
    @State private var eqEnabled = false
    @State private var showLogin = false
    @State private var showBiliLogin = false
    @State private var showYouTubeLogin = false

    var body: some View {
        NavigationStack {
            Form {
                // MARK: 音源
                Section("音源") {
                    Picker("当前音源", selection: Binding(
                        get: { app.activeSource },
                        set: { app.activeSource = $0 }
                    )) {
                        Text("网易云音乐").tag(SourceRegistry.neteaseId)
                        Text("哔哩哔哩").tag(SourceRegistry.bilibiliId)
                        Text("YouTube Music").tag(SourceRegistry.youtubeMusicId)
                        Text("本地音乐").tag(SourceRegistry.localId)
                    }
                    Text("对齐音理音理：已接入网易云、哔哩哔哩、YouTube Music 与本地音乐。网易云为在线主音源（登录 / 每日推荐 / 私人漫游 / 雷达歌单 / 歌单 / 排行榜 / 分类歌单 / 逐字歌词）；B站与 YouTube Music 在「探索」页切换到对应音源即可搜索并播放音频流（均支持网页登录 / 粘贴 Cookie 登录）；本地音乐用「音乐库」导入。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: 自动换源
                Section("多源兜底") {
                    Toggle(isOn: Binding(
                        get: { app.autoBiliSourceEnabled },
                        set: { app.autoBiliSourceEnabled = $0 }
                    )) {
                        Label("网易云无完整音源时自动切换 B 站音源", systemImage: "arrow.triangle.2.circlepath")
                    }
                    Toggle(isOn: Binding(
                        get: { app.autoLocalSourceEnabled },
                        set: { app.autoLocalSourceEnabled = $0 }
                    )) {
                        Label("网易云无法播放时优先匹配本地曲库", systemImage: "internaldrive")
                    }
                    Text("对齐安卓原版的多源兜底策略：① 先从所选音质逐级降级（最高 → 标准）尝试，仅试听片段也继续降级找完整版；② 仍无完整音源（无版权 / 会员 / 仅试听）时，先匹配本地曲库（时长相差 ≤ 8 秒且歌名/歌手一致），再自动到 B 站按「歌名 歌手 / 歌手 歌名 / 歌名 + 无损」搜索，按标题命中 55 分、歌手命中 25 分、时长接近 30/22/12 分打分（总分 ≥ 70 才采用），并自动选择最匹配的分 P；主候选外最多再缓存 2 个备用流。③ 队列里的歌曲保持网易云身份不变，歌词/封面/一起听身份不受影响，仅音频来自替代源，播放栏显示「B站音源 / 本地音源」标记。④ B站音频流（bilivideo.com / bilivideo.cn / mountaintoys.cn / upos akamai）会按原版注入 Referer + 浏览器 UA（登录后含 Cookie）并声明 MP4 MIME，避免 CDN 403；多个 CDN 候选地址按 upos → bilivideo → mountaintoys 排序依次兜底。⑤ 网络等瞬时失败按 250ms×n 退避最多重试 5 次；播放中断会先用备用流或重新解析地址从未播完的位置续播；彻底无法播放时自动下一首，连续失败 10 次才停止。⑥ 换源提速：首选音质只请求一次（无版权时其余音质并发降级）；3 组 B 站查询并发搜索；候选最多 3 路并发解析并用明文 pagelist 快路径替代 wbi/view；已解析候选与音频流短时缓存复用；启动时预热 wbi mixinKey 与设备指纹。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: 网易云账号
                Section("网易云账号") {
                    if app.netease.isLoggedIn {
                        HStack {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            VStack(alignment: .leading) {
                                Text(app.netease.nickname ?? "已登录").font(.body)
                                if let uid = app.netease.uid {
                                    Text("UID \(uid)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Button("退出登录", role: .destructive) {
                            app.netease.clearCookie()
                            NeteaseWebCookieReader.clearWebLoginData()
                            app.statusMessage = "已退出网易云"
                        }
                    } else {
                        Button {
                            showLogin = true
                        } label: {
                            Label("登录网易云（扫码 / 网页登录）", systemImage: "person.circle")
                        }
                        DisclosureGroup("高级：手动粘贴 Cookie") {
                            SecureField("粘贴完整 Cookie 或 MUSIC_U", text: $cookieInput)
                                .autocapitalization(.none)
                            Button("保存 Cookie") {
                                let input = cookieInput
                                cookieInput = ""
                                Task {
                                    let ok = await app.netease.loginWithCookie(input)
                                    app.statusMessage = ok ? "登录成功：\(app.netease.nickname ?? "网易云账号")" : "登录失败：Cookie 无效或已过期"
                                }
                            }
                            Text("在浏览器登录 music.163.com，从开发者工具复制完整 Cookie 或 MUSIC_U。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                // MARK: 哔哩哔哩账号
                Section("哔哩哔哩账号（B站音源）") {
                    if app.bilibili.auth.isLoggedIn {
                        Button {
                            showBiliLogin = true
                        } label: {
                            HStack(spacing: 10) {
                                AsyncImage(url: URL(string: app.bilibili.auth.faceUrl ?? "")) { image in
                                    image.resizable().scaledToFill()
                                } placeholder: {
                                    Circle().fill(Color.pink.opacity(0.15))
                                }
                                .frame(width: 40, height: 40)
                                .clipShape(Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.bilibili.auth.uname ?? "B站账号")
                                        .foregroundStyle(.primary)
                                    if let mid = app.bilibili.auth.mid {
                                        Text("UID \(mid)").font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        Button {
                            showBiliLogin = true
                        } label: {
                            Label("登录哔哩哔哩（扫码 / 粘贴 Cookie）", systemImage: "person.crop.circle.badge.plus")
                        }
                    }
                    Text("B站音源未登录也能搜索并播放大部分视频音频；登录后可获得更高音质与更稳定的解析。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: YouTube Music 账号
                Section("YouTube Music 账号（YouTube 音源）") {
                    if app.youtube.isLoggedIn {
                        Button {
                            showYouTubeLogin = true
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "play.rectangle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.red)
                                    .frame(width: 36, height: 36)
                                    .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("已登录 YouTube Music").foregroundStyle(.primary)
                                    Text("已保存 \(app.youtube.savedCookieCount) 个 Cookie 字段")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        Button {
                            showYouTubeLogin = true
                        } label: {
                            Label("登录 YouTube Music（网页 / 粘贴 Cookie）", systemImage: "play.rectangle")
                        }
                    }
                    Text("游客可搜索并尝试播放公开内容；若播放时提示「需要登录 / 人机验证」，请登录 YouTube 账号（导入包含 SAPISID / __Secure-3PSID 的 Cookie）。InnerTube 请求会自动携带 Cookie、SAPISIDHASH 授权头与 visitorData，并依次尝试 iOS / Android VR / Web Remix 等多客户端获取音频流（优先 m4a/AAC）。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: Spotify
                Section("Spotify") {
                    NavigationLink {
                        SpotifyView().environmentObject(app)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "music.note").foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(app.spotify.isLinked ? "已连结 Spotify" : "连结 Spotify")
                                if app.spotify.isLinked {
                                    Text(app.spotify.isPremium ? "Premium · 可控制播放" : "免费账号 · 可用换源播放")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Text("需要你自己的 Spotify Client ID（developer.spotify.com/dashboard，Redirect URI 填 neriplayer://spotify-callback）。连结后可搜索、看歌单与收藏；爱心可同步到 Spotify 已按赞的歌曲。完整歌曲由 Spotify 播放需 Premium，免费账号请用换源播放。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: 音质
                Section("播放音质") {
                    Picker("音质", selection: Binding(
                        get: { app.netease.quality },
                        set: { app.netease.quality = $0 }
                    )) {
                        ForEach(StreamQuality.allCases) { q in
                            Text(q.label).tag(q)
                        }
                    }
                    Text("无损 / Hi-Res 需要网易云会员；非会员会自动降级到可用音质。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: 一起听身份
                Section("一起听身份") {
                    TextField("昵称（1-24 字，中文/字母/数字）", text: $nickname)
                        .onChange(of: nickname) { v in
                            UserDefaults.standard.set(v, forKey: "ltw_nickname")
                            try? app.ltw.updateNickname(v)
                        }
                    Text("昵称仅支持中文/字母/数字，最多 24 位；建房或入房时生效。留空或无效时会自动回退到上一个有效昵称。")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text("一起听服务器").foregroundStyle(.secondary)
                        Spacer()
                        Text(app.ltw.serverDisplayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                // MARK: 音效
                Section("音效 / 10 段均衡器") {
                    Toggle("启用均衡器", isOn: $eqEnabled)
                        .onChange(of: eqEnabled) { v in app.engine.setEQEnabled(v) }
                    if eqEnabled {
                        EQView(bands: Binding(
                            get: { app.engine.eqBands },
                            set: { app.engine.eqBands = $0 }
                        ))
                        Button("重置") { app.engine.resetEQ() }
                    }
                    Text("均衡器参数可调可存；音频处理链接入需后续版本。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: 播放行为（对齐安卓）
                Section("播放行为") {
                    Toggle("逐字卡拉 OK 歌词（YRC）", isOn: Binding(
                        get: { app.karaokeEnabled },
                        set: { app.karaokeEnabled = $0 }
                    ))
                    HStack {
                        Text("倍速播放")
                        Spacer()
                        Text(String(format: "%.2fx", Double(app.playbackRate)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("倍速在播放页「更多」中调整；一起听房间内固定 1.0。通话 / Siri / 闹钟中断期间会自动降到约 20% 音量，结束后恢复并续播，纯本机行为。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: 音频输出
                Section("音频输出") {
                    RoutePickerView()
                        .frame(height: 44)
                    Text("取樣率為系統音訊工作階段的目前值，隨輸出裝置由系統決定。iOS 沒有 USB DAC 獨占模式：App 無法繞過系統混音器、強制 bit-perfect 或指定 DAC 取樣率；接 USB DAC 時系統會自動切換路由。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: 本机数据
                Section("本机数据") {
                    HStack {
                        Text("我喜欢的音乐")
                        Spacer()
                        Text("\(app.userLibrary.favorites.count) 首").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("本地歌单")
                        Spacer()
                        Text("\(app.userLibrary.playlists.count) 个").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("收藏歌单")
                        Spacer()
                        Text("\(app.userLibrary.savedPlaylists.count) 个").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("离线下载")
                        Spacer()
                        Text("\(app.userLibrary.downloads.count) 首").foregroundStyle(.secondary)
                    }
                    Button("清除播放统计", role: .destructive) { app.userLibrary.clearStats() }
                    Button("删除全部下载", role: .destructive) { app.userLibrary.removeAllDownloads() }
                    Text("所有数据只保存在本机，不包含账号密码与串流地址。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                // MARK: 关于
                Section("关于") {
                    Text("音理 iOS · 0.6.0").foregroundStyle(.secondary)
                    Text("手势：播放页下滑收起、封面双击播放/暂停；迷你播放栏左右滑切歌、上滑展开；弹窗/登录页左边缘右滑关闭；播放队列等面板支持下滑关闭。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("0.6.0 严格对标安卓源码：播放页顶栏一级评论按钮（喜欢 / 评论 / 更多，对齐 NowPlayingCoverTopActions）；媒体库一级标签对齐安卓（本地 / 收藏 / 网易云 / 下载 / 统计 / 自建），本地含系统歌单「我喜欢的音乐」与自建歌单；网易云页展示账号「我的收藏」——歌单（我喜欢的音乐 + 创建 + 收藏）、专辑（EAPI 收藏专辑）、搜索过滤与云盘入口，对齐 LibraryScreenNeteaseContent。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("0.5.0 新增：锁屏 / 控制中心播放信息（MPNowPlayingInfoCenter / MPRemoteCommandCenter）、爱心同步网易云「我喜欢的音乐」（/weapi/radio/like）、Spotify PKCE OAuth 与点赞/歌单同步。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("iOS 系统限制无法实现：USB DAC 独占 / bit-perfect、悬浮窗歌词 / 状态栏歌词、CarPlay、卡拉 OK 人声分离。Spotify / DLNA / GitHub-WebDAV 同步需要外部凭证或局域网权限，暂未提供。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("一起听对接 NeriPlayer-LTW 官方协议，可与安卓端、桌面端互通。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .sheet(isPresented: $showLogin) {
                LoginView().environmentObject(app)
            }
            .sheet(isPresented: $showBiliLogin) {
                BiliLoginView().environmentObject(app)
            }
            .sheet(isPresented: $showYouTubeLogin) {
                YouTubeLoginView().environmentObject(app)
            }
        }
    }
}

struct EQView: View {
    @Binding var bands: [Float]
    private let labels = ["31", "62", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]

    private func bandBinding(_ index: Int) -> Binding<Float> {
        Binding(get: { bands[index] }, set: { bands[index] = $0 })
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(0..<10, id: \.self) { i in
                    VStack {
                        Text(labels[i]).font(.caption2)
                        Slider(value: bandBinding(i), in: -12...12).frame(width: 90)
                    }
                }
            }
        }
    }
}
