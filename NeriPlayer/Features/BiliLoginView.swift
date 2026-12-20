import SwiftUI
import UIKit
import CoreImage

/// B站账号登录页，对齐原版 BiliQrLoginActivity / BiliAuthViewModel：
/// - 扫码登录：passport-login/web/qrcode/generate → 轮询 poll（86101 未扫 / 86090 已扫 / 86038 过期 / 0 成功）
/// - 粘贴 Cookie：支持 JSON、`k=v; k2=v2` 完整 Cookie 头，或仅 SESSDATA
/// - 登录后调用 nav 校验并显示昵称 / UID / 头像
struct BiliLoginView: View {
    @EnvironmentObject var app: AppCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var tab = 0

    // 扫码
    @State private var qrImage: UIImage?
    @State private var statusText = "正在准备二维码…"
    @State private var qrError: String?
    @State private var qrExpired = false
    @State private var isLoadingQR = false
    @State private var pollTask: Task<Void, Never>?

    // Cookie
    @State private var cookieText = ""
    @State private var cookieError: String?
    @State private var cookieBusy = false

    private var auth: BilibiliAuth { app.bilibili.auth }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if auth.isLoggedIn && auth.hasSession {
                        loggedInCard
                    } else {
                        Picker("登录方式", selection: $tab) {
                            Text("扫码登录").tag(0)
                            Text("粘贴 Cookie").tag(1)
                        }
                        .pickerStyle(.segmented)

                        if tab == 0 {
                            qrCard
                        } else {
                            cookieCard
                        }
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("哔哩哔哩账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear {
                if !auth.isLoggedIn && tab == 0 && pollTask == nil {
                    startQRLogin()
                }
            }
            .onDisappear {
                pollTask?.cancel()
                pollTask = nil
            }
            .onChange(of: tab) { newTab in
                if newTab == 0 {
                    if !auth.isLoggedIn && (qrImage == nil || qrExpired) {
                        startQRLogin()
                    }
                } else {
                    pollTask?.cancel()
                    pollTask = nil
                    isLoadingQR = false
                }
            }
            .onChange(of: auth.isLoggedIn) { loggedIn in
                if !loggedIn && tab == 0 {
                    startQRLogin()
                }
            }
        }
        .swipeBackToDismiss()
    }

    // MARK: - Logged in

    private var loggedInCard: some View {
        VStack(spacing: 14) {
            AsyncImage(url: URL(string: auth.faceUrl ?? "")) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Circle()
                    .fill(Color.pink.opacity(0.15))
                    .overlay(Image(systemName: "person.fill").font(.title).foregroundStyle(.pink))
            }
            .frame(width: 80, height: 80)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.pink.opacity(0.35), lineWidth: 2))

            Text(auth.uname ?? "B站账号")
                .font(.title3.weight(.semibold))
            if let mid = auth.mid {
                Text("UID \(mid)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                Text("已登录，B站音源请求会携带账号 Cookie")
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    Task { @MainActor in
                        await auth.refreshProfile()
                        app.statusMessage = auth.isLoggedIn ? "账号信息已刷新" : "Cookie 已失效，请重新登录"
                    }
                } label: {
                    Label("刷新信息", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.bordered)

                Button {
                    auth.logout()
                    app.statusMessage = "已退出 B站账号"
                    cookieText = ""
                    qrImage = nil
                    qrExpired = false
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(.bordered)
                .tint(.red)
            }

            Text("已保存 \(auth.savedCookieCount) 个 Cookie 字段（含 SESSDATA）。退出登录只清除本机保存的 Cookie。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    // MARK: - QR login

    private var qrCard: some View {
        VStack(spacing: 14) {
            Text("使用手机「哔哩哔哩」App 扫一扫")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white)
                if let img = qrImage {
                    Image(uiImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(14)
                        .opacity(qrExpired ? 0.22 : 1)
                } else if isLoadingQR {
                    ProgressView()
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 52))
                        .foregroundStyle(.secondary)
                }
                if qrExpired {
                    Button {
                        startQRLogin()
                    } label: {
                        Label("刷新二维码", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 220, height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 2)

            HStack(spacing: 6) {
                if isLoadingQR || (!qrExpired && qrError == nil && qrImage != nil) {
                    ProgressView().controlSize(.small)
                }
                Text(statusText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            if let err = qrError {
                errorLabel(err)
            }

            Button {
                startQRLogin()
            } label: {
                Label("刷新二维码", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .disabled(isLoadingQR)

            Text("扫码由 B站官方 passport 接口完成，App 不接触账号密码。登录后可获得高音质音频流与更稳定的解析；未登录也可以搜索并播放大部分视频的音频。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func startQRLogin() {
        pollTask?.cancel()
        qrImage = nil
        qrError = nil
        qrExpired = false
        isLoadingQR = true
        statusText = "正在获取二维码…"

        let client = BiliQRLoginClient()
        pollTask = Task { @MainActor in
            do {
                let session = try await client.generate()
                guard !Task.isCancelled else { return }
                qrImage = Self.makeQRImage(from: session.url)
                isLoadingQR = false
                statusText = "请用「哔哩哔哩」App 扫码登录"
                if qrImage == nil {
                    qrError = "二维码生成失败，请点击刷新重试"
                    return
                }
                await pollQRLogin(client: client, key: session.key)
            } catch {
                isLoadingQR = false
                qrError = error.localizedDescription
                statusText = "获取二维码失败"
            }
        }
    }

    private func pollQRLogin(client: BiliQRLoginClient, key: String) async {
        let deadline = Date().addingTimeInterval(180)
        var networkFailures = 0

        while !Task.isCancelled, Date() < deadline {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if Task.isCancelled { return }

            do {
                let state = try await client.poll(key: key)
                networkFailures = 0
                switch state {
                case .waitingScan:
                    statusText = "等待扫码…"
                case .scanned:
                    statusText = "已扫码，请在手机上确认登录"
                case .expired:
                    statusText = "二维码已过期，请点击刷新"
                    qrExpired = true
                    return
                case .success(let cookies):
                    statusText = "登录成功，正在校验账号…"
                    let err = await auth.applyLoginCookies(cookies)
                    if let err {
                        qrError = err
                        statusText = "登录校验失败"
                    } else {
                        qrExpired = false
                        app.statusMessage = "B站登录成功：\(auth.uname ?? "B站账号")"
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        dismiss()
                    }
                    return
                case .failed(let message):
                    qrError = message
                    statusText = "登录失败"
                    qrExpired = true
                    return
                }
            } catch {
                networkFailures += 1
                if networkFailures >= 4 {
                    qrError = "网络异常：\(error.localizedDescription)"
                    statusText = "轮询失败，请刷新二维码"
                    qrExpired = true
                    return
                }
                statusText = "网络波动，正在重试…"
            }
        }

        if !Task.isCancelled, !qrExpired, qrError == nil, !auth.isLoggedIn {
            statusText = "二维码已超时，请点击刷新"
            qrExpired = true
        }
    }

    private static func makeQRImage(from string: String) -> UIImage? {
        guard let data = string.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cg = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: - Cookie login

    private var cookieCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("在浏览器登录 bilibili.com，从开发者工具复制任意请求的 Cookie 请求头（需包含 SESSDATA），或直接粘贴 SESSDATA 的值。也支持粘贴 JSON。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ZStack(alignment: .topLeading) {
                if cookieText.isEmpty {
                    Text("SESSDATA=...; bili_jct=...; DedeUserID=...")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $cookieText)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(height: 120)
                    .scrollContentBackground(.hidden)
                    .autocapitalization(.none)
                    .disableAutocorrection(true)
                    .padding(4)
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

            if let err = cookieError {
                errorLabel(err)
            }

            Button {
                importCookie()
            } label: {
                HStack(spacing: 8) {
                    if cookieBusy { ProgressView().controlSize(.small).tint(.white) }
                    Text(cookieBusy ? "正在校验 Cookie…" : "导入并登录")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.pink)
            .disabled(cookieBusy || cookieText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            HStack(spacing: 10) {
                Button {
                    if let s = UIPasteboard.general.string, !s.isEmpty {
                        cookieText = s
                        cookieError = nil
                    }
                } label: {
                    Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.bordered)

                if !cookieText.isEmpty {
                    Button {
                        cookieText = ""
                        cookieError = nil
                    } label: {
                        Label("清空", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func importCookie() {
        guard !cookieBusy else { return }
        let raw = cookieText
        cookieBusy = true
        cookieError = nil
        Task { @MainActor in
            defer { cookieBusy = false }
            if let err = auth.importRaw(raw) {
                cookieError = err
                return
            }
            await auth.ensureFingerprintCookies()
            await auth.refreshProfile()
            if auth.isLoggedIn {
                cookieText = ""
                app.statusMessage = "B站登录成功：\(auth.uname ?? "B站账号")"
                dismiss()
            } else {
                auth.logout()
                cookieError = "Cookie 校验失败：SESSDATA 可能已过期，或缺少 bili_jct 等字段"
            }
        }
    }

    private func errorLabel(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}
