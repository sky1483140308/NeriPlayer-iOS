import Foundation
import Combine

/// Errors from the LTW (Listen Together Worker) protocol client.
enum LTWError: LocalizedError {
    case invalidServerURL
    case invalidInvite
    case httpError(Int, String?)
    case notOK(String?)
    case notConnected
    case badMessage

    var errorDescription: String? {
        switch self {
        case .invalidServerURL: return "服务端地址无效"
        case .invalidInvite: return "邀请链接无效"
        case .httpError(let code, let msg): return "HTTP \(code): \(msg ?? "")"
        case .notOK(let msg): return msg ?? "请求失败"
        case .notConnected: return "房间未连接"
        case .badMessage: return "消息格式错误"
        }
    }
}

/// A decoded event coming from the worker via WebSocket.
enum LTWEvent {
    case welcome(sessionId: String, role: String, state: RoomState, expectedPositionMs: Int64, nowMs: Int64)
    case stateUpdated(state: RoomState, expectedPositionMs: Int64, nowMs: Int64, causedBy: [String: Any]?)
    case controlResult(ok: Bool, message: String?, causedBy: [String: Any]?)
    case roomSuspended(state: RoomState?)
    case roomResumed(state: RoomState?)
    case roomClosed
    case pong(nowMs: Int64)
    case error(String)
}

/// Client for the NeriPlayer Listen Together Worker protocol.
/// Implements: create/join room over HTTP, WebSocket state sync, control events,
/// heartbeat, and server-time position correction.
@MainActor
final class LTWClient: NSObject, ObservableObject {

    // MARK: Published state
    @Published private(set) var isConnected = false
    @Published private(set) var myRole: String = "listener"
    @Published private(set) var roomState: RoomState?
    @Published private(set) var roomId: String?
    @Published private(set) var joinSecret: String?
    @Published private(set) var lastError: String?
    @Published private(set) var serverTimeOffsetMs: Int64 = 0  // serverNow - localNow

    /// Server's estimated position of the current track, corrected to local time.
    @Published private(set) var correctedPositionMs: Int64 = 0

    var onEvent: ((LTWEvent) -> Void)?

    // MARK: Identity
    /// UUID v1-v5, lowercase — required by the server's USER_UUID_REGEX.
    let userUuid: String
    let nickname: String

    private var token: String?
    private var memberSecret: String?
    private var webSocket: URLSessionWebSocketTask?
    private var urlSession: URLSession!
    private var heartbeatTimer: Timer?
    private var eventCounter = 0
    private var lastKnownPositionMs: Int64 = 0
    private var lastKnownPlaying = false

    // Server base URL, e.g. https://xxx.workers.dev
    private var serverBase: String = ""

    init(userUuid: String? = nil, nickname: String? = nil) {
        let storedUUID = UserDefaults.standard.string(forKey: "ltw_user_uuid")
        let resolvedUUID = userUuid ?? storedUUID ?? UUID().uuidString
        self.userUuid = resolvedUUID.lowercased()
        UserDefaults.standard.set(self.userUuid, forKey: "ltw_user_uuid")

        let storedNick = UserDefaults.standard.string(forKey: "ltw_nickname")
        self.nickname = nickname ?? storedNick ?? "iOS\(Int.random(in: 100...999))"
        super.init()
        self.urlSession = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
    }

    deinit {
        heartbeatTimer?.invalidate()
        webSocket?.cancel()
    }

    // MARK: - Configuration
    func configure(server: String) {
        var s = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        self.serverBase = s
    }

    // MARK: - Create room (controller)
    func createRoom(server: String, snapshot: InitialSnapshot) async throws -> String {
        configure(server: server)
        guard !serverBase.isEmpty else { throw LTWError.invalidServerURL }

        let body: [String: Any] = [
            "userUuid": userUuid,
            "nickname": nickname,
            "initialSnapshot": try encodeDict(snapshot)
        ]
        let resp: CreateRoomResponse = try await post(path: "/api/rooms", body: body)
        guard resp.ok == true else { throw LTWError.notOK(resp.error) }
        guard let roomId = resp.roomId, let wsUrl = resp.wsUrl else { throw LTWError.badMessage }

        self.roomId = roomId
        self.token = resp.token
        self.memberSecret = resp.memberSecret
        self.joinSecret = resp.joinSecret
        self.myRole = resp.role ?? "controller"
        self.roomState = resp.state

        try connect(wsUrl: wsUrl)
        startHeartbeat()
        return makeInviteLink(roomId: roomId, joinSecret: resp.joinSecret)
    }

    // MARK: - Join room (listener)
    /// invite can be a full URL (with roomId + joinSecret query params) or "ROOMID:JOINSECRET".
    func joinRoom(server: String, invite: String) async throws {
        configure(server: server)
        guard !serverBase.isEmpty else { throw LTWError.invalidServerURL }
        let (room, secret) = try parseInvite(invite)

        let body: [String: Any] = [
            "userUuid": userUuid,
            "nickname": nickname,
            "joinSecret": secret
        ]
        let resp: JoinRoomResponse = try await post(path: "/api/rooms/\(room)/join", body: body)
        guard resp.ok == true else { throw LTWError.notOK(resp.error) }
        guard let wsUrl = resp.wsUrl else { throw LTWError.badMessage }

        self.roomId = resp.roomId ?? room
        self.token = resp.token
        self.memberSecret = resp.memberSecret
        self.joinSecret = resp.joinSecret
        self.myRole = resp.role ?? "listener"
        self.roomState = resp.state

        try connect(wsUrl: wsUrl)
        startHeartbeat()
    }

    // MARK: - Invite link
    /// NeriPlayer invite links carry roomId + joinSecret. We use a stable, parseable format.
    func makeInviteLink(roomId: String, joinSecret: String?) -> String {
        let secret = joinSecret ?? ""
        return "\(serverBase)/join?room=\(roomId)&secret=\(secret)"
    }

    private func parseInvite(_ invite: String) throws -> (String, String) {
        let trimmed = invite.trimmingCharacters(in: .whitespacesAndNewlines)
        // Support "ROOM:SECRET" shorthand
        if trimmed.contains(":") && !trimmed.contains("://") {
            let parts = trimmed.split(separator: ":", maxSplits: 1)
            return (String(parts[0]).uppercased(), String(parts[1]))
        }
        guard let url = URL(string: trimmed),
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems,
              let room = items.first(where: { $0.name == "room" })?.value,
              let secret = items.first(where: { $0.name == "secret" })?.value else {
            throw LTWError.invalidInvite
        }
        // Also accept NeriPlayer's own param names if present
        let finalRoom = items.first(where: { $0.name == "roomId" })?.value ?? room
        return (finalRoom.uppercased(), secret)
    }

    // MARK: - WebSocket
    private func connect(wsUrl: String) throws {
        guard let url = URL(string: wsUrl) else { throw LTWError.invalidServerURL }
        webSocket?.cancel()
        let request = URLRequest(url: url)
        webSocket = urlSession.webSocketTask(with: request)
        webSocket?.resume()
        isConnected = true
        receiveLoop()
    }

    func disconnect() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        webSocket?.cancel(with: .goingAway, reason: nil)
        webSocket = nil
        isConnected = false
    }

    private func receiveLoop() {
        webSocket?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handleMessage(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) { self.handleMessage(text) }
                @unknown default:
                    break
                }
                self.receiveLoop()
            case .failure:
                Task { @MainActor in self.isConnected = false }
            }
        }
    }

    private func handleMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        let serverNow = (obj["nowMs"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970 * 1000)
        let expectedPos = (obj["expectedPositionMs"] as? NSNumber)?.int64Value ?? 0

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.serverTimeOffsetMs = serverNow - Int64(Date().timeIntervalSince1970 * 1000)
            self.correctedPositionMs = expectedPos + self.serverTimeOffsetMs

            switch type {
            case "welcome":
                let state = Self.decodeRoomState(obj["state"])
                self.myRole = obj["role"] as? String ?? self.myRole
                if let state { self.roomState = state }
                self.onEvent?(.welcome(
                    sessionId: obj["sessionId"] as? String ?? "",
                    role: self.myRole,
                    state: state ?? RoomState(),
                    expectedPositionMs: expectedPos,
                    nowMs: serverNow
                ))

            case "room_state_updated", "room_suspended", "room_resumed":
                let state = Self.decodeRoomState(obj["state"])
                if let state { self.roomState = state }
                let causedBy = obj["causedBy"] as? [String: Any]
                switch type {
                case "room_suspended":
                    self.onEvent?(.roomSuspended(state: state))
                case "room_resumed":
                    self.onEvent?(.roomResumed(state: state))
                default:
                    self.onEvent?(.stateUpdated(
                        state: state ?? RoomState(),
                        expectedPositionMs: expectedPos,
                        nowMs: serverNow,
                        causedBy: causedBy
                    ))
                }

            case "room_closed":
                self.isConnected = false
                self.onEvent?(.roomClosed)

            case "control_result":
                let ok = (obj["ok"] as? Bool) ?? false
                let message = obj["message"] as? String
                if !ok { self.lastError = message }
                self.onEvent?(.controlResult(
                    ok: ok,
                    message: message,
                    causedBy: obj["causedBy"] as? [String: Any]
                ))

            case "np_pong", "pong":
                self.onEvent?(.pong(nowMs: serverNow))

            case "error":
                let msg = obj["message"] as? String ?? "unknown error"
                self.lastError = msg
                self.onEvent?(.error(msg))

            default:
                break
            }
        }
    }

    private static func decodeRoomState(_ value: Any?) -> RoomState? {
        guard let value = value,
              let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
        return try? JSONDecoder().decode(RoomState.self, from: data)
    }

    // MARK: - Control events
    /// Send a control event over the WebSocket. Only the controller can control;
    /// listeners use the REQUEST_* variants (the worker arbitrates them).
    private func sendEvent(_ type: String, extra: [String: Any] = [:]) {
        guard webSocket != nil else {
            lastError = LTWError.notConnected.errorDescription
            return
        }
        eventCounter += 1
        var evt: [String: Any] = [
            "type": type,
            "eventId": "\(userUuid)-\(Date().timeIntervalSince1970)-\(eventCounter)",
            "clientTimeMs": Int64(Date().timeIntervalSince1970 * 1000),
            "clientInstanceId": userUuid,
            "clientSequence": eventCounter
        ]
        for (k, v) in extra { evt[k] = v }
        guard let data = try? JSONSerialization.data(withJSONObject: evt),
              let text = String(data: data, encoding: .utf8) else { return }
        webSocket?.send(.string(text)) { [weak self] error in
            if let error {
                Task { @MainActor in self?.lastError = error.localizedDescription }
            }
        }
    }

    /// Controller-only events
    func play(positionMs: Int, track: Track?, queue: [Track], currentIndex: Int,
              repeatMode: Int, shuffleEnabled: Bool) {
        sendEvent("PLAY", extra: controlExtra(
            positionMs: positionMs, track: track, queue: queue,
            currentIndex: currentIndex, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled))
    }

    func pause(positionMs: Int, track: Track?, queue: [Track], currentIndex: Int,
               repeatMode: Int, shuffleEnabled: Bool) {
        sendEvent("PAUSE", extra: controlExtra(
            positionMs: positionMs, track: track, queue: queue,
            currentIndex: currentIndex, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled))
    }

    func seek(positionMs: Int, track: Track?, queue: [Track], currentIndex: Int,
              repeatMode: Int, shuffleEnabled: Bool) {
        var extra = controlExtra(positionMs: positionMs, track: track, queue: queue,
                                 currentIndex: currentIndex, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        extra["requestTrackStableKey"] = track?.stableKey ?? ""
        sendEvent("SEEK", extra: extra)
    }

    func setTrack(_ track: Track, queue: [Track], index: Int, positionMs: Int,
                  shouldPlay: Bool, repeatMode: Int, shuffleEnabled: Bool) {
        var extra = controlExtra(positionMs: positionMs, track: track, queue: queue,
                                 currentIndex: index, repeatMode: repeatMode, shuffleEnabled: shuffleEnabled)
        extra["shouldPlay"] = shouldPlay
        sendEvent("SET_TRACK", extra: extra)
    }

    func trackFinished(queue: [Track], nextIndex: Int, repeatMode: Int, shuffleEnabled: Bool) {
        sendEvent("TRACK_FINISHED", extra: [
            "queue": encodeArray(queue),
            "currentIndex": nextIndex,
            "repeatMode": repeatMode,
            "shuffleEnabled": shuffleEnabled
        ])
    }

    func updateSettings(_ settings: RoomSettings) {
        sendEvent("UPDATE_SETTINGS", extra: ["settings": encodeDict(settings)])
    }

    /// Listener requests (arbitrated by worker when allowMemberControl=true)
    func requestPlay(track: Track?, positionMs: Int) {
        var extra = baseRequestExtra(track: track, positionMs: positionMs)
        extra["requestTrackStableKey"] = track?.stableKey ?? ""
        sendEvent("REQUEST_PLAY", extra: extra)
    }

    func requestPause(track: Track?, positionMs: Int) {
        var extra = baseRequestExtra(track: track, positionMs: positionMs)
        extra["requestTrackStableKey"] = track?.stableKey ?? ""
        sendEvent("REQUEST_PAUSE", extra: extra)
    }

    func requestSeek(positionMs: Int, track: Track?) {
        var extra = baseRequestExtra(track: track, positionMs: positionMs)
        extra["requestTrackStableKey"] = track?.stableKey ?? ""
        sendEvent("REQUEST_SEEK", extra: extra)
    }

    private func baseRequestExtra(track: Track?, positionMs: Int) -> [String: Any] {
        var e: [String: Any] = ["positionMs": positionMs]
        if let track { e["track"] = encodeDict(track) }
        return e
    }

    private func controlExtra(positionMs: Int, track: Track?, queue: [Track], currentIndex: Int,
                              repeatMode: Int, shuffleEnabled: Bool) -> [String: Any] {
        var e: [String: Any] = [
            "positionMs": positionMs,
            "queue": encodeArray(queue),
            "currentIndex": currentIndex,
            "repeatMode": repeatMode,
            "shuffleEnabled": shuffleEnabled
        ]
        if let track { e["track"] = encodeDict(track) }
        return e
    }

    // MARK: - Heartbeat
    /// Controller must heartbeat every <45s or room suspends. 15s is safe.
    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                let state = self.roomState
                self.sendEvent("HEARTBEAT", extra: [
                    "positionMs": Int(self.correctedPositionMs),
                    "repeatMode": state?.playback?.repeatMode ?? 0,
                    "shuffleEnabled": state?.playback?.shuffleEnabled ?? false
                ])
            }
        }
    }

    /// Server clock sync via np_ping (also refreshes controller liveness).
    func ping() {
        webSocket?.send(.string("{\"type\":\"np_ping\",\"t\":\(Int64(Date().timeIntervalSince1970 * 1000))}")) { _ in }
    }

    // MARK: - HTTP helper
    private func post<T: Decodable>(path: String, body: [String: Any]) async throws -> T {
        guard let url = URL(string: serverBase + path) else { throw LTWError.invalidServerURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await urlSession.dataTask(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status < 200 || status >= 300 {
            let msg = String(data: data, encoding: .utf8)
            throw LTWError.httpError(status, msg)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw LTWError.badMessage
        }
    }

    // MARK: - JSON helpers
    private func encodeDict<T: Encodable>(_ value: T) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(value),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    private func encodeArray<T: Encodable>(_ value: [T]) -> [[String: Any]] {
        guard let data = try? JSONEncoder().encode(value),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr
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
        Task { @MainActor in self.isConnected = true }
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                                didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        Task { @MainActor in self.isConnected = false }
    }
}
