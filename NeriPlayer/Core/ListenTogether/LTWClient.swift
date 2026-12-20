import Foundation
import Combine

/// Errors from the LTW (Listen Together Worker) protocol client.
enum LTWError: LocalizedError {
    case invalidServerURL
    case invalidInvite(String)
    case invalidNickname
    case httpError(Int, String?)
    case notOK(String?)
    case notConnected
    case badMessage

    var errorDescription: String? {
        switch self {
        case .invalidServerURL: return "一起听服务端地址无效"
        case .invalidInvite(let msg): return msg
        case .invalidNickname: return "昵称需为 1-24 位中文、字母或数字"
        case .httpError(let code, let msg):
            if let msg, !msg.isEmpty { return "\(LTWError.friendly(msg))（HTTP \(code)）" }
            return "服务器返回 HTTP \(code)"
        case .notOK(let msg):
            guard let msg, !msg.isEmpty else { return "请求被服务器拒绝" }
            return LTWError.friendly(msg)
        case .notConnected: return "房间未连接"
        case .badMessage: return "服务器响应格式错误"
        }
    }

    /// 把 NeriPlayer-LTW Worker 的英文错误转成可操作的中文提示。
    static func friendly(_ raw: String) -> String {
        let s = raw.lowercased()
        if s.contains("room not initialized") || s.contains("room_not_found") || s.contains("room not found") {
            return "房间不存在或已关闭，请确认邀请链接是否最新"
        }
        if s.contains("join secret") || s.contains("invalid secret") || s.contains("invalid_secret") {
            return "邀请密钥无效或已过期，请让房主重新复制邀请链接"
        }
        if s.contains("room closed") || s.contains("room_closed") {
            return "房间已关闭"
        }
        if s.contains("room full") || s.contains("too many members") {
            return "房间人数已满"
        }
        if s.contains("nickname") {
            return "昵称不合法：需为 1-24 位中文、字母或数字"
        }
        if s.contains("user uuid") || s.contains("useruuid") {
            return "设备身份标识无效，请重试"
        }
        return raw
    }
}

/// A decoded event coming from the worker via WebSocket.
enum LTWEvent {
    case welcome(role: String, state: RoomState?, expectedPositionMs: Int64?, nowMs: Int64?)
    case stateUpdated(state: RoomState?, expectedPositionMs: Int64?, nowMs: Int64?, causedBy: [String: Any]?)
    case controlResult(ok: Bool, message: String?, causedBy: [String: Any]?)
    case roomSuspended(state: RoomState?)
    case roomResumed(state: RoomState?)
    case roomClosed(reason: String?)
    case pong(nowMs: Int64)
    case error(String)
}

/// 本地播放快照，供房主心跳与事件负载使用。
struct LTWLocalPlayback {
    var track: Track?
    var queue: [Track]
    var currentIndex: Int
    var positionMs: Int64
    var isPlaying: Bool
    var repeatMode: Int
    var shuffleEnabled: Bool
}

/// Client for the NeriPlayer Listen Together Worker protocol.
/// 对齐原版 modules/listentogether：
/// - 默认服务器 `https://neriplayer.hancat.work/`
/// - 邀请链接 `neriplayer://listen-together/join?roomId=...&secret=...&[baseUrl=...]&[inviter=...]`
/// - HTTP: POST /api/rooms、POST /api/rooms/{roomId}/join、GET /api/rooms/{roomId}/state、POST /api/rooms/{roomId}/leave
/// - WebSocket: 由响应 wsUrl 提供（或 `/api/rooms/{roomId}/ws?token=...`）
@MainActor
final class LTWClient: NSObject, ObservableObject {

    static let defaultServer = "https://neriplayer.hancat.work"

    // MARK: Published state
    @Published private(set) var isConnected = false
    @Published private(set) var isConnecting = false
    @Published private(set) var myRole: String = "listener"
    @Published private(set) var roomState: RoomState?
    @Published private(set) var roomId: String?
    @Published private(set) var joinSecret: String?
    @Published private(set) var lastError: String?
    /// serverNow - localNow
    @Published private(set) var serverTimeOffsetMs: Int64 = 0
    @Published private(set) var serverNowMs: Int64 = 0

    /// 正在房间中（可能正在重连）
    var isInRoom: Bool { roomId != nil }
    var isController: Bool { myRole == "controller" }
    var serverDisplayName: String {
        if LTWClient.isDefaultServer(serverBase) { return "官方默认" }
        return serverBase.replacingOccurrences(of: "https://", with: "")
    }

    var onEvent: ((LTWEvent) -> Void)?
    /// 由 AppCoordinator 注入，用于心跳/请求事件中带上本地播放进度
    var playbackProvider: (() -> LTWLocalPlayback)?

    // MARK: Identity
    let userUuid: String
    private(set) var nickname: String

    // MARK: Private
    private var serverBase: String = LTWClient.defaultServer
    private var token: String?
    private var memberSecret: String?
    private var wsUrl: String?
    private var webSocket: URLSessionWebSocketTask?
    private var urlSession: URLSession!
    private var wsGeneration = 0
    private var eventCounter: Int64 = 0
    private var shouldReconnect = false
    private var isLeaving = false
    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?

    init(userUuid: String? = nil, nickname: String? = nil) {
        let storedUUID = UserDefaults.standard.string(forKey: "ltw_user_uuid")
        let resolved = (userUuid ?? storedUUID ?? UUID().uuidString).trimmingCharacters(in: .whitespacesAndNewlines)
        self.userUuid = resolved.lowercased()
        UserDefaults.standard.set(self.userUuid, forKey: "ltw_user_uuid")

        let storedNick = UserDefaults.standard.string(forKey: "ltw_nickname") ?? ""
        self.nickname = LTWClient.sanitizeNickname(nickname ?? storedNick) ?? LTWClient.defaultNickname()
        UserDefaults.standard.set(self.nickname, forKey: "ltw_nickname")
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 20
        self.urlSession = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    deinit {
        reconnectTask?.cancel()
        pingTask?.cancel()
        heartbeatTask?.cancel()
    }

    // MARK: - Helpers
    static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    static func normalizeBase(_ raw: String?) -> String {
        var s = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return defaultServer }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func isDefaultServer(_ base: String) -> Bool {
        return normalizeBase(base).lowercased() == defaultServer.lowercased()
    }

    static func defaultNickname() -> String {
        let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6).uppercased()
        return "Neri\(hex)"
    }

    static func sanitizeNickname(_ raw: String?) -> String? {
        let t = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 24 else { return nil }
        for scalar in t.unicodeScalars {
            let v = scalar.value
            let isDigit = v >= 48 && v <= 57
            let isUpper = v >= 65 && v <= 90
            let isLower = v >= 97 && v <= 122
            let isHan = (v >= 0x4E00 && v <= 0x9FFF) || (v >= 0x3400 && v <= 0x4DBF)
            if !(isDigit || isUpper || isLower || isHan) { return nil }
        }
        return t
    }

    static func isValidRoomId(_ raw: String) -> Bool {
        let up = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return up.range(of: "^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{6}$", options: .regularExpression) != nil
    }

    /// 更新昵称（下次建房/入房生效）。
    func updateNickname(_ raw: String) throws {
        guard let clean = LTWClient.sanitizeNickname(raw) else { throw LTWError.invalidNickname }
        nickname = clean
        UserDefaults.standard.set(clean, forKey: "ltw_nickname")
    }

    // MARK: - Invite parsing / building
    struct ParsedInvite {
        let roomId: String
        let joinSecret: String
        let baseUrl: String?
        let inviter: String?
    }

    /// 解析邀请文本：支持原版 `neriplayer://listen-together/join?...`（可夹在分享文案里）、
    /// 含 roomId/secret 的链接，以及简单的 `ROOMID:SECRET`。
    func parseInvite(_ raw: String) throws -> ParsedInvite {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw LTWError.invalidInvite("请粘贴邀请链接或房间号:密钥") }

        var candidate = text
        let pattern = "neriplayer(?:-debug)?://listen-together/join\\?[^\\s]+"
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
           let range = Range(match.range, in: text) {
            candidate = String(text[range])
        }

        if let comps = URLComponents(string: candidate), let items = comps.queryItems, !items.isEmpty {
            let room = (items.first(where: { $0.name == "roomId" || $0.name == "room" })?.value ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let secret = (items.first(where: { $0.name == "secret" || $0.name == "joinSecret" })?.value ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let base = (items.first(where: { $0.name == "baseUrl" })?.value ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let inviter = items.first(where: { $0.name == "inviter" })?.value
            if !room.isEmpty || !secret.isEmpty {
                guard LTWClient.isValidRoomId(room) else {
                    throw LTWError.invalidInvite("邀请链接里的房间号无效（需为 6 位字母数字）")
                }
                guard !secret.isEmpty, secret.count <= 256 else {
                    throw LTWError.invalidInvite("邀请链接里缺少密钥")
                }
                var baseUrl: String? = nil
                if !base.isEmpty {
                    let normalized = LTWClient.normalizeBase(base)
                    if normalized.lowercased().hasPrefix("https://") {
                        baseUrl = normalized
                    }
                }
                return ParsedInvite(roomId: room, joinSecret: secret, baseUrl: baseUrl, inviter: inviter)
            }
        }

        // Fallback: ROOMID:SECRET
        if !text.contains("://"), let idx = text.firstIndex(of: ":") {
            let room = String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let secret = String(text[text.index(after: idx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if LTWClient.isValidRoomId(room), !secret.isEmpty, secret.count <= 256 {
                return ParsedInvite(roomId: room, joinSecret: secret, baseUrl: nil, inviter: nil)
            }
        }
        throw LTWError.invalidInvite("无法识别邀请链接。请粘贴安卓/桌面端分享的 neriplayer://listen-together/join?... 链接，或「房间号:密钥」")
    }

    func makeInviteLink(roomId: String, joinSecret: String?) -> String {
        let secret = joinSecret ?? ""
        var comps = URLComponents()
        comps.scheme = "neriplayer"
        comps.host = "listen-together"
        comps.path = "/join"
        var items: [URLQueryItem] = [
            URLQueryItem(name: "roomId", value: roomId.uppercased()),
            URLQueryItem(name: "inviter", value: nickname)
        ]
        if !LTWClient.isDefaultServer(serverBase) {
            items.append(URLQueryItem(name: "baseUrl", value: serverBase))
        }
        items.append(URLQueryItem(name: "secret", value: secret))
        comps.queryItems = items
        return comps.string ?? "neriplayer://listen-together/join?roomId=\(roomId)&secret=\(secret)"
    }

    // MARK: - Create room (controller)
    func createRoom(server: String?, snapshot: InitialSnapshot) async throws -> String {
        configure(server: server)
        guard URL(string: serverBase) != nil else { throw LTWError.invalidServerURL }

        let body: [String: Any] = [
            "userUuid": userUuid,
            "nickname": nickname,
            "initialSnapshot": try encodeToJSONObject(snapshot)
        ]
        let resp: RoomResponse = try await post(path: "/api/rooms", body: body)
        guard resp.ok else { throw LTWError.notOK(resp.error) }
        guard let rid = resp.roomId, let ws = resolveWsUrl(resp, roomId: rid, token: resp.token) else {
            throw LTWError.notOK(resp.error ?? "服务器未返回房间/连接信息")
        }

        self.roomId = rid
        self.token = resp.token
        self.memberSecret = resp.memberSecret
        self.joinSecret = resp.joinSecret
        self.myRole = resp.role ?? "controller"
        self.roomState = resp.state
        self.wsUrl = ws
        self.lastError = nil
        self.shouldReconnect = true
        self.reconnectAttempt = 0

        try connect(wsUrl: ws)
        return makeInviteLink(roomId: rid, joinSecret: resp.joinSecret)
    }

    // MARK: - Join room (listener)
    func joinRoom(server: String?, invite rawInvite: String) async throws {
        let invite = try parseInvite(rawInvite)

        // 邀请自带 baseUrl 优先；否则用户自定义服务器；再否则默认官方服务器
        let base: String
        if let inviteBase = invite.baseUrl {
            base = inviteBase
        } else if let s = server?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            base = LTWClient.normalizeBase(s)
        } else {
            base = LTWClient.defaultServer
        }
        configure(server: base)

        var body: [String: Any] = [
            "userUuid": userUuid,
            "nickname": nickname,
            "joinSecret": invite.joinSecret
        ]
        if let ms = memberSecret, roomId == invite.roomId, let js = joinSecret, js == invite.joinSecret {
            body["memberSecret"] = ms
        }

        let resp: RoomResponse = try await post(path: "/api/rooms/\(invite.roomId)/join", body: body)
        guard resp.ok else { throw LTWError.notOK(resp.error ?? "加入房间失败") }
        let rid = resp.roomId ?? invite.roomId
        guard let ws = resolveWsUrl(resp, roomId: rid, token: resp.token) else {
            throw LTWError.notOK("服务器未返回 WebSocket 地址")
        }

        self.roomId = rid
        self.token = resp.token
        self.memberSecret = resp.memberSecret ?? memberSecret
        self.joinSecret = resp.joinSecret ?? invite.joinSecret
        self.myRole = resp.role ?? "listener"
        self.roomState = resp.state
        self.wsUrl = ws
        self.lastError = nil
        self.shouldReconnect = true
        self.reconnectAttempt = 0

        try connect(wsUrl: ws)
    }

    private func configure(server: String?) {
        serverBase = LTWClient.normalizeBase(server)
    }

    private func resolveWsUrl(_ resp: RoomResponse, roomId: String, token: String?) -> String? {
        if let u = resp.wsUrl, !u.isEmpty { return u }
        guard let tok = token, !tok.isEmpty,
              var comps = URLComponents(string: "\(serverBase)/api/rooms/\(roomId)/ws") else { return nil }
        comps.queryItems = [URLQueryItem(name: "token", value: tok)]
        guard let url = comps.url, var wsComps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        wsComps.scheme = (wsComps.scheme?.lowercased() == "https") ? "wss" : "ws"
        return wsComps.string
    }

    // MARK: - Leave
    func leave() async {
        isLeaving = true
        shouldReconnect = false
        reconnectTask?.cancel(); reconnectTask = nil
        let rid = roomId
        let tok = token
        let base = serverBase
        // 先清空本地状态，UI 立即退出房间；再尽力通知服务端。
        disconnectSocket()
        roomId = nil
        token = nil
        memberSecret = nil
        joinSecret = nil
        roomState = nil
        wsUrl = nil
        isConnected = false
        isConnecting = false
        myRole = "listener"
        lastError = nil
        if let rid, let tok, let url = URL(string: "\(base)/api/rooms/\(rid)/leave") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.httpBody = Data("{}".utf8)
            _ = try? await urlSession.dataTask(for: req)
        }
        isLeaving = false
    }

    // MARK: - WebSocket
    private func connect(wsUrl: String) throws {
        guard let url = URL(string: wsUrl) else { throw LTWError.invalidServerURL }
        stopLoops()
        wsGeneration += 1
        let gen = wsGeneration
        webSocket?.cancel(with: .goingAway, reason: nil)
        let task = urlSession.webSocketTask(with: url)
        task.maximumMessageSize = 2 * 1024 * 1024
        webSocket = task
        self.wsUrl = wsUrl
        isConnecting = true
        task.resume()
        receiveLoop(gen: gen)
    }

    private func receiveLoop(gen: Int) {
        guard gen == wsGeneration, let ws = webSocket else { return }
        ws.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    Task { @MainActor in self.handleText(text) }
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        Task { @MainActor in self.handleText(text) }
                    }
                @unknown default:
                    break
                }
                Task { @MainActor in self.receiveLoop(gen: gen) }
            case .failure(let error):
                Task { @MainActor in
                    if gen == self.wsGeneration { self.handleSocketFailure(error) }
                }
            }
        }
    }

    private func disconnectSocket() {
        stopLoops()
        wsGeneration += 1
        webSocket?.cancel(with: .goingAway, reason: nil)
        webSocket = nil
        isConnected = false
        isConnecting = false
    }

    private func handleSocketFailure(_ error: Error) {
        guard !isLeaving else { return }
        isConnected = false
        isConnecting = false
        stopLoops()
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled {
            return
        }
        lastError = error.localizedDescription
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard shouldReconnect, roomId != nil, reconnectTask == nil else { return }
        reconnectAttempt += 1
        if reconnectAttempt > 10 {
            lastError = "与房间的连接已断开，请重新加入"
            return
        }
        let delay = min(pow(2.0, Double(min(reconnectAttempt, 4))), 10.0)
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.reconnectTask = nil
            await self.reconnectNow()
        }
    }

    private func reconnectNow() async {
        guard shouldReconnect, let rid = roomId else { return }
        if let resp = try? await fetchRoomState(roomId: rid), resp.ok {
            if let st = resp.state {
                roomState = st
                onEvent?(.stateUpdated(state: st, expectedPositionMs: resp.expectedPositionMs, nowMs: resp.serverNowMs, causedBy: nil))
            }
        }
        guard let ws = wsUrl else { return }
        do {
            try connect(wsUrl: ws)
        } catch {
            scheduleReconnect()
        }
    }

    private func fetchRoomState(roomId: String) async throws -> StateResponse {
        guard let token, let url = URL(string: "\(serverBase)/api/rooms/\(roomId)/state") else {
            throw LTWError.invalidServerURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await urlSession.dataTask(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status < 200 || status >= 300 {
            throw LTWError.httpError(status, String(data: data, encoding: .utf8))
        }
        do {
            return try JSONDecoder().decode(StateResponse.self, from: data)
        } catch {
            throw LTWError.badMessage
        }
    }

    // MARK: - Message handling
    private func handleText(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        let localNow = LTWClient.nowMs()
        if let now = (obj["nowMs"] as? NSNumber)?.int64Value {
            serverTimeOffsetMs = now - localNow
            serverNowMs = now
        }
        let expected = (obj["expectedPositionMs"] as? NSNumber)?.int64Value
        let nowMs = (obj["nowMs"] as? NSNumber)?.int64Value

        switch type {
        case "welcome":
            let role = obj["role"] as? String ?? myRole
            self.myRole = role
            let state = Self.decodeRoomState(obj["state"])
            if let state { self.roomState = state }
            isConnected = true
            isConnecting = false
            reconnectAttempt = 0
            if role == "controller" { startHeartbeatLoop() }
            onEvent?(.welcome(role: role, state: state, expectedPositionMs: expected, nowMs: nowMs))

        case "room_state_updated":
            let state = Self.decodeRoomState(obj["state"])
            if let state { self.roomState = state }
            let causedBy = obj["causedBy"] as? [String: Any]
            onEvent?(.stateUpdated(state: state, expectedPositionMs: expected, nowMs: nowMs, causedBy: causedBy))

        case "room_suspended":
            let state = Self.decodeRoomState(obj["state"])
            if let state { self.roomState = state }
            onEvent?(.roomSuspended(state: state))

        case "room_resumed":
            let state = Self.decodeRoomState(obj["state"])
            if let state { self.roomState = state }
            onEvent?(.roomResumed(state: state))

        case "room_closed":
            let state = Self.decodeRoomState(obj["state"])
            let reason = (obj["message"] as? String) ?? state?.closedReason
            shouldReconnect = false
            isConnected = false
            stopLoops()
            onEvent?(.roomClosed(reason: reason))

        case "control_result", "ack":
            let result = obj["result"] as? [String: Any]
            let ok = (obj["ok"] as? Bool) ?? (result?["ok"] as? Bool) ?? true
            let msg = (result?["error"] as? String) ?? (obj["message"] as? String)
            if !ok, let msg, !msg.isEmpty { lastError = msg }
            onEvent?(.controlResult(ok: ok, message: msg, causedBy: obj["causedBy"] as? [String: Any]))

        case "np_pong", "pong":
            onEvent?(.pong(nowMs: nowMs ?? localNow))

        case "error":
            let msg = (obj["message"] as? String) ?? "未知错误"
            lastError = msg
            onEvent?(.error(msg))

        default:
            break
        }
    }

    private static func decodeRoomState(_ value: Any?) -> RoomState? {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(RoomState.self, from: data)
    }

    // MARK: - Loops (ping / heartbeat)
    private func startPingLoop() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { break }
                self.sendPing()
            }
        }
    }

    private func startHeartbeatLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self, !Task.isCancelled else { break }
                guard self.isConnected, self.myRole == "controller" else { continue }
                self.sendHeartbeat()
            }
        }
    }

    private func stopLoops() {
        pingTask?.cancel(); pingTask = nil
        heartbeatTask?.cancel(); heartbeatTask = nil
    }

    private func sendPing() {
        guard let ws = webSocket else { return }
        let text = "{\"type\":\"np_ping\",\"t\":\(LTWClient.nowMs())}"
        ws.send(.string(text)) { _ in }
    }

    private func sendHeartbeat() {
        guard isConnected, myRole == "controller" else { return }
        let p = playbackProvider?()
        var fields: [String: Any] = [
            "state": (p?.isPlaying ?? false) ? "playing" : "paused",
            "positionMs": max(0, p?.positionMs ?? 0)
        ]
        if let p {
            fields["currentIndex"] = p.currentIndex
            fields["repeatMode"] = p.repeatMode
            fields["shuffleEnabled"] = p.shuffleEnabled
            if let t = p.track, let d = encodeTrack(t) { fields["track"] = d }
        }
        sendEvent("HEARTBEAT", fields: fields)
    }

    // MARK: - Event sending
    private func sendEvent(_ type: String, fields: [String: Any] = [:]) {
        guard let ws = webSocket, isConnected else {
            lastError = LTWError.notConnected.errorDescription
            return
        }
        eventCounter += 1
        var evt: [String: Any] = [
            "type": type,
            "eventId": "evt-\(LTWClient.nowMs())-\(UUID().uuidString)",
            "clientTimeMs": LTWClient.nowMs(),
            "clientInstanceId": userUuid,
            "clientSequence": eventCounter
        ]
        for (k, v) in fields { evt[k] = v }
        guard JSONSerialization.isValidJSONObject(evt),
              let data = try? JSONSerialization.data(withJSONObject: evt),
              let text = String(data: data, encoding: .utf8) else { return }
        ws.send(.string(text)) { [weak self] err in
            if let err { Task { @MainActor in self?.lastError = err.localizedDescription } }
        }
    }

    private func encodeTrack(_ track: Track) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(track),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    private func encodeQueue(_ queue: [Track]) -> [[String: Any]] {
        queue.compactMap { encodeTrack($0) }
    }

    private func encodeToJSONObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LTWError.badMessage
        }
        return obj
    }

    private func requestType(_ base: String) -> String {
        return myRole == "controller" ? base : "REQUEST_\(base)"
    }

    // MARK: - Control events
    func sendPlay(positionMs: Int64, track: Track?, queue: [Track], currentIndex: Int,
                  repeatMode: Int, shuffleEnabled: Bool) {
        var fields = playbackFields(positionMs: positionMs, track: track, queue: queue, currentIndex: currentIndex,
                                    repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        fields["shouldPlay"] = true
        fields["state"] = "playing"
        sendEvent(requestType("PLAY"), fields: fields)
    }

    func sendPause(positionMs: Int64, track: Track?, queue: [Track], currentIndex: Int,
                   repeatMode: Int, shuffleEnabled: Bool) {
        var fields = playbackFields(positionMs: positionMs, track: track, queue: queue, currentIndex: currentIndex,
                                    repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        fields["shouldPlay"] = false
        fields["state"] = "paused"
        sendEvent(requestType("PAUSE"), fields: fields)
    }

    func sendSeek(positionMs: Int64, track: Track?, queue: [Track], currentIndex: Int,
                  shouldPlay: Bool, repeatMode: Int, shuffleEnabled: Bool) {
        var fields = playbackFields(positionMs: positionMs, track: track, queue: queue, currentIndex: currentIndex,
                                    repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        fields["shouldPlay"] = shouldPlay
        fields["state"] = shouldPlay ? "playing" : "paused"
        if let track { fields["requestTrackStableKey"] = track.stableKey }
        sendEvent(requestType("SEEK"), fields: fields)
    }

    func sendSetTrack(track: Track, queue: [Track], currentIndex: Int, positionMs: Int64,
                      shouldPlay: Bool, repeatMode: Int, shuffleEnabled: Bool) {
        var fields = playbackFields(positionMs: positionMs, track: track, queue: queue, currentIndex: currentIndex,
                                    repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        fields["shouldPlay"] = shouldPlay
        fields["state"] = shouldPlay ? "playing" : "paused"
        sendEvent(requestType("SET_TRACK"), fields: fields)
    }

    func sendSetQueue(queue: [Track], currentIndex: Int, positionMs: Int64, shouldPlay: Bool,
                      repeatMode: Int, shuffleEnabled: Bool) {
        let track = (currentIndex >= 0 && currentIndex < queue.count) ? queue[currentIndex] : nil
        var fields = playbackFields(positionMs: positionMs, track: track, queue: queue, currentIndex: currentIndex,
                                    repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        fields["shouldPlay"] = shouldPlay
        fields["state"] = shouldPlay ? "playing" : "paused"
        sendEvent(requestType("SET_QUEUE"), fields: fields)
    }

    func sendPlaybackMode(repeatMode: Int, shuffleEnabled: Bool, positionMs: Int64) {
        let p = playbackProvider?()
        var fields: [String: Any] = [
            "repeatMode": repeatMode,
            "shuffleEnabled": shuffleEnabled,
            "positionMs": max(0, positionMs)
        ]
        if let t = p?.track, let d = encodeTrack(t) { fields["track"] = d }
        sendEvent(requestType("PLAYBACK_MODE"), fields: fields)
    }

    func sendTrackFinished(finishedStableKey: String, track: Track?, queue: [Track],
                           currentIndex: Int, shouldPlay: Bool, repeatMode: Int, shuffleEnabled: Bool) {
        var fields: [String: Any] = [
            "finishedTrackStableKey": finishedStableKey,
            "positionMs": 0,
            "shouldPlay": shouldPlay,
            "state": shouldPlay ? "playing" : "paused",
            "repeatMode": repeatMode,
            "shuffleEnabled": shuffleEnabled
        ]
        if myRole == "controller" {
            fields["currentIndex"] = currentIndex
            fields["nextIndex"] = currentIndex
            if let track, let d = encodeTrack(track) { fields["track"] = d }
            if !queue.isEmpty { fields["queue"] = encodeQueue(queue) }
        }
        sendEvent("TRACK_FINISHED", fields: fields)
    }

    func updateSettings(_ settings: RoomSettings) {
        guard let obj = try? encodeToJSONObject(settings) else { return }
        sendEvent("UPDATE_SETTINGS", fields: ["roomSettings": obj])
    }

    private func playbackFields(positionMs: Int64, track: Track?, queue: [Track], currentIndex: Int,
                                repeatMode: Int, shuffleEnabled: Bool) -> [String: Any] {
        var fields: [String: Any] = [
            "positionMs": max(0, positionMs),
            "currentIndex": currentIndex,
            "repeatMode": repeatMode,
            "shuffleEnabled": shuffleEnabled
        ]
        if let track, let d = encodeTrack(track) {
            fields["track"] = d
            fields["requestTrackStableKey"] = track.stableKey
        }
        if !queue.isEmpty { fields["queue"] = encodeQueue(queue) }
        return fields
    }

    // MARK: - HTTP helper
    private func post<T: Decodable>(path: String, body: [String: Any]) async throws -> T {
        guard let url = URL(string: serverBase + path) else { throw LTWError.invalidServerURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        do {
            let (data, response) = try await urlSession.dataTask(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status < 200 || status >= 300 {
                let text = String(data: data, encoding: .utf8)
                var serverError: String?
                if let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    serverError = (d["error"] as? String) ?? (d["message"] as? String)
                }
                throw LTWError.httpError(status, serverError ?? text)
            }
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw LTWError.badMessage
            }
        } catch let e as LTWError {
            throw e
        } catch {
            throw LTWError.notOK(error.localizedDescription)
        }
    }
}

// MARK: - URLSession async data task (iOS 16 compatible)
extension URLSession {
    func dataTask(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            self.dataTask(with: request) { data, response, error in
                if let error { continuation.resume(throwing: error); return }
                guard let data, let response else {
                    continuation.resume(throwing: LTWError.badMessage); return
                }
                continuation.resume(returning: (data, response))
            }.resume()
        }
    }
}

// MARK: - URLSessionWebSocketDelegate
extension LTWClient: URLSessionWebSocketDelegate {
    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                                didOpenWithProtocol protocol: String?) {
        Task { @MainActor in
            guard self.webSocket === webSocketTask else { return }
            self.isConnected = true
            self.isConnecting = false
            self.lastError = nil
            self.reconnectAttempt = 0
            self.startPingLoop()
        }
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                                didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        Task { @MainActor in
            guard self.webSocket === webSocketTask else { return }
            guard !self.isLeaving else { return }
            let reasonText = (reason.flatMap { String(data: $0, encoding: .utf8) }) ?? ""
            self.isConnected = false
            self.isConnecting = false
            self.stopLoops()
            if !reasonText.isEmpty { self.lastError = reasonText }
            self.scheduleReconnect()
        }
    }
}
