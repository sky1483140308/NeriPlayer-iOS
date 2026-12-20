import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: AppCoordinator
    @State private var cookieInput = ""
    @State private var nickname = UserDefaults.standard.string(forKey: "ltw_nickname") ?? ""
    @State private var eqEnabled = false
    @State private var showLogin = false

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
                        Text("本地音乐").tag(SourceRegistry.localId)
                    }
                    Text("对齐音理音理：网易云为在线主音源（登录/发现/歌单/排行榜/逐字歌词）；B站音源在「搜索」页切换到哔哩哔哩，可搜视频并播放音频流（wbi 签名，无需登录）；本地音乐用「音乐库」导入。YouTube Music 暂未接入。")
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
                        }
                    } else {
                        Button {
                            showLogin = true
                        } label: {
                            Label("登录网易云（手机号 / 二维码）", systemImage: "person.circle")
                        }
                        DisclosureGroup("高级：手动粘贴 Cookie") {
                            SecureField("粘贴完整 Cookie 或 MUSIC_U", text: $cookieInput)
                                .autocapitalization(.none)
                            Button("保存 Cookie") {
                                app.netease.setCookie(cookieInput)
                                app.statusMessage = "Cookie 已保存"
                                cookieInput = ""
                            }
                            Text("在浏览器登录 music.163.com，从开发者工具复制完整 Cookie 或 MUSIC_U。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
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
                        }
                    Text("昵称和身份在首次创建/加入房间时生效。")
                        .font(.caption).foregroundStyle(.secondary)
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

                // MARK: 关于
                Section("关于") {
                    Text("音理 iOS · 0.2.0").foregroundStyle(.secondary)
                    Text("已移除：USB 独占 / DLNA、悬浮窗歌词 / 状态栏歌词 / CarPlay、卡拉 OK 人声分离。")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("一起听对接 NeriPlayer-LTW 官方协议，可与安卓端、桌面端互通。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("设置")
            .sheet(isPresented: $showLogin) {
                LoginView().environmentObject(app)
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
