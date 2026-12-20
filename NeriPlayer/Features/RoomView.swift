import SwiftUI
import UIKit

/// 一起听（Listen Together）云房间页。
/// 对齐原版 NeriPlayer 的 Listen Together 流程：
/// - 官方默认服务器 https://neriplayer.hancat.work（可留空自定义）
/// - 创建房间：以当前播放歌曲/队列生成 initialSnapshot，返回原版邀请链接
///   `neriplayer://listen-together/join?roomId=...&inviter=...&secret=...`
/// - 加入房间：粘贴邀请链接或「房间号:密钥」，失败时在页面内给出明确原因
struct RoomView: View {
    @EnvironmentObject var app: AppCoordinator

    @State private var serverURL: String = UserDefaults.standard.string(forKey: "ltw_server") ?? ""
    @State private var invite = ""
    @State private var busy = false
    @State private var actionError: String?
    @State private var showAdvancedServer = false
    @State private var copied = false

    private var trimmedServer: String {
        serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 留空则使用官方默认服务器
    private var effectiveServer: String? {
        trimmedServer.isEmpty ? nil : trimmedServer
    }

    private var serverDisplay: String {
        trimmedServer.isEmpty ? LTWClient.defaultServer : LTWClient.normalizeBase(trimmedServer)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statusCard

                    if app.ltw.isInRoom {
                        roomCard
                        membersCard
                    } else {
                        createCard
                        joinCard
                        serverCard
                    }

                    if let err = actionError, !err.isEmpty {
                        errorBanner(err)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("一起听")
        }
    }

    // MARK: - Status

    private var statusColor: Color {
        if !app.ltw.isInRoom { return .gray }
        return app.ltw.isConnected ? .green : .orange
    }

    private var statusIcon: String {
        if !app.ltw.isInRoom { return "waveform" }
        return app.ltw.isConnected ? "checkmark.icloud.fill" : "arrow.triangle.2.circlepath"
    }

    private var statusTitle: String {
        if let rid = app.ltw.roomId {
            return app.ltw.isConnected ? "已连接 · 房间 \(rid)" : "房间 \(rid) · 连接中…"
        }
        return "未加入房间"
    }

    private var statusSubtitle: String {
        if !app.ltw.isInRoom {
            return "创建房间当房主，或用邀请链接加入好友的房间"
        }
        if app.ltw.isConnected {
            return app.ltw.isController
                ? "你是房主，切歌/暂停/进度会同步给所有成员"
                : "你是听众，播放由房主控制（可在设置里申请控制）"
        }
        return app.ltw.isConnecting ? "正在建立实时同步通道…" : "连接已断开，正在自动重连…"
    }

    private var statusCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(statusColor.opacity(0.18)).frame(width: 42, height: 42)
                Image(systemName: statusIcon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(statusColor)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(statusTitle).font(.headline)
                Text(statusSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if app.ltw.isInRoom {
                Text(app.ltw.isController ? "房主" : "听众")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background((app.ltw.isController ? Color.orange : Color.blue).opacity(0.16),
                                in: Capsule())
                    .foregroundStyle(app.ltw.isController ? Color.orange : Color.blue)
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - In room

    @ViewBuilder
    private var roomCard: some View {
        if let link = app.roomInviteLink {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("邀请链接", systemImage: "link")
                        .font(.headline)
                    Spacer()
                    Button {
                        copy(link)
                    } label: {
                        Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Text(link)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

                Text("把链接发给好友（安卓 / 桌面端 / 另一台 iOS）。对方打开「一起听」→ 粘贴邀请链接 → 加入房间。房主保持在线即可同步播放。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if !app.ltw.isConnected {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(app.ltw.isConnecting ? "正在连接同步通道…" : "连接已断开，正在自动重连…")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } else if let e = app.ltw.lastError, !e.isEmpty {
                    Text("连接提示：\(e)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        } else if let rid = app.ltw.roomId {
            // 非房主没有 joinSecret，显示房间号与密钥提示
            VStack(alignment: .leading, spacing: 8) {
                Label("房间号 \(rid)", systemImage: "link")
                    .font(.headline)
                Text("你是听众，邀请链接由房主分享。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        }

        Button(role: .destructive) {
            app.leaveRoom()
            actionError = nil
            copied = false
        } label: {
            Label("离开房间", systemImage: "rectangle.portrait.and.arrow.right")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .buttonStyle(.bordered)
        .tint(.red)
    }

    private var membersCard: some View {
        let members = app.ltw.roomState?.members ?? []
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("房间成员", systemImage: "person.2.fill")
                    .font(.headline)
                Text("\(members.isEmpty ? 1 : members.count) 人")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let status = app.ltw.roomState?.roomStatus, status != "active" {
                    Text(status == "controller_offline" ? "房主离线" : status)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.orange.opacity(0.16), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }

            if members.isEmpty {
                Text("等待成员加入… 把上面的邀请链接发给好友吧")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(members) { member in
                    memberRow(member)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private func memberRow(_ member: Member) -> some View {
        let isMe = member.userUuid.lowercased() == app.ltw.userUuid.lowercased()
        let isHost = member.role == "controller" || member.role == "host" || member.role == "owner"
        return HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill((isHost ? Color.orange : Color.blue).opacity(0.16))
                    .frame(width: 34, height: 34)
                Text(String(member.nickname.prefix(1)))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isHost ? Color.orange : Color.blue)
            }
            Text(member.nickname)
                .font(.subheadline)
                .lineLimit(1)
            if isMe {
                Text("我")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }
            Spacer()
            HStack(spacing: 4) {
                Image(systemName: isHost ? "crown.fill" : "headphones")
                    .font(.caption2)
                Text(isHost ? "房主" : "听众").font(.caption2)
            }
            .foregroundStyle(isHost ? Color.orange : Color.secondary)
        }
    }

    // MARK: - Not in room: create

    private var createCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("创建房间", systemImage: "plus.circle.fill")
                .font(.headline)
                .foregroundStyle(.pink)

            Text("以当前播放的歌曲和队列创建房间，你将成为房主。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let t = app.currentTrack {
                HStack(spacing: 10) {
                    AsyncImage(url: URL(string: t.coverUrl ?? "")) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        ZStack {
                            Color.gray.opacity(0.2)
                            Image(systemName: "music.note").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 40, height: 40)
                    .cornerRadius(6)
                    .clipped()

                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前歌曲").font(.caption2).foregroundStyle(.secondary)
                        Text("\(t.name) - \(t.artist)")
                            .font(.subheadline)
                            .lineLimit(1)
                    }
                    Spacer()
                }
                .padding(8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Label("请先在「发现」或「搜索」里播放一首歌，再来创建房间", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            Button {
                create()
            } label: {
                HStack(spacing: 8) {
                    if busy { ProgressView().controlSize(.small).tint(.white) }
                    Text(busy ? "正在创建…" : "创建房间并复制邀请")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.pink)
            .disabled(busy || app.currentTrack == nil || app.ltw.isInRoom)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .onChange(of: invite) { _ in
            if actionError != nil, !app.ltw.isInRoom { actionError = nil }
        }
    }

    // MARK: - Not in room: join

    private var joinCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("加入好友的房间", systemImage: "person.badge.plus")
                .font(.headline)
                .foregroundStyle(.blue)

            Text("粘贴好友分享的邀请链接（neriplayer://listen-together/join?...）或「房间号:密钥」。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ZStack(alignment: .topLeading) {
                if invite.isEmpty {
                    Text("neriplayer://listen-together/join?roomId=...")
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $invite)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(height: 76)
                    .scrollContentBackground(.hidden)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .padding(4)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 10) {
                Button {
                    if let s = UIPasteboard.general.string, !s.isEmpty {
                        invite = s
                        actionError = nil
                    }
                } label: {
                    Label("粘贴剪贴板", systemImage: "doc.on.clipboard")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)

                if !invite.isEmpty {
                    Button {
                        invite = ""
                        actionError = nil
                    } label: {
                        Label("清空", systemImage: "xmark.circle")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                }
                Spacer()
            }

            Button {
                join()
            } label: {
                HStack(spacing: 8) {
                    if busy { ProgressView().controlSize(.small) }
                    Text(busy ? "正在加入…" : "加入房间")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
            .disabled(busy || invite.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || app.ltw.isInRoom)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Server

    private var serverCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $showAdvancedServer) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("留空使用官方服务器", text: $serverURL)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.URL)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)
                        .onChange(of: serverURL) { v in
                            UserDefaults.standard.set(v, forKey: "ltw_server")
                        }

                    Text("官方默认服务器：\(LTWClient.defaultServer)。仅当自行部署了 NeriPlayer-LTW（Cloudflare Workers）时才填写自定义地址；加入好友房间时，邀请链接里自带的 baseUrl 优先。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !trimmedServer.isEmpty {
                        Button("恢复默认服务器") {
                            serverURL = ""
                            UserDefaults.standard.removeObject(forKey: "ltw_server")
                        }
                        .font(.caption)
                    }
                }
                .padding(.top, 8)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "server.rack").foregroundStyle(.secondary)
                    Text("一起听服务器").font(.subheadline)
                    Spacer()
                    Text(serverDisplay.replacingOccurrences(of: "https://", with: ""))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    // MARK: - Components

    private func errorBanner(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text(text)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: - Actions

    private func create() {
        guard !busy else { return }
        busy = true
        actionError = nil
        let server = effectiveServer
        Task { @MainActor in
            let err = await app.createRoom(server: server)
            if let err { actionError = err }
            busy = false
        }
    }

    private func join() {
        guard !busy else { return }
        let text = invite.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            actionError = "请先粘贴邀请链接或「房间号:密钥」"
            return
        }
        busy = true
        actionError = nil
        let server = effectiveServer
        Task { @MainActor in
            let err = await app.joinRoom(server: server, invite: text)
            if let err {
                actionError = err
            } else {
                invite = ""
            }
            busy = false
        }
    }

    private func copy(_ link: String) {
        UIPasteboard.general.string = link
        copied = true
        app.statusMessage = "邀请链接已复制，发给好友即可一起听"
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copied = false
        }
    }
}
