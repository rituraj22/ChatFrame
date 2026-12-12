import Foundation

public struct TwitchAccount: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var username: String
    public var displayName: String
    public var userID: String
    public var isAnonymous: Bool
    public var authMethod: TwitchAuthMethod
    public var clientID: String?
    public var tokenExpiresAt: Date?
    public var scopes: [String]

    public init(
        id: UUID = UUID(),
        username: String,
        displayName: String? = nil,
        userID: String = "",
        isAnonymous: Bool = false,
        authMethod: TwitchAuthMethod? = nil,
        clientID: String? = nil,
        tokenExpiresAt: Date? = nil,
        scopes: [String] = []
    ) {
        self.id = id
        self.username = username.lowercased()
        self.displayName = displayName ?? username
        self.userID = userID
        self.isAnonymous = isAnonymous
        self.authMethod = authMethod ?? (isAnonymous ? .anonymous : .manualToken)
        self.clientID = clientID
        self.tokenExpiresAt = tokenExpiresAt
        self.scopes = scopes
    }

    /// Resilient decoding so previously saved accounts upgrade cleanly without losing login state.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        username = (try c.decodeIfPresent(String.self, forKey: .username) ?? "").lowercased()
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? username
        userID = try c.decodeIfPresent(String.self, forKey: .userID) ?? ""
        isAnonymous = try c.decodeIfPresent(Bool.self, forKey: .isAnonymous) ?? false
        authMethod = try c.decodeIfPresent(TwitchAuthMethod.self, forKey: .authMethod) ?? (isAnonymous ? .anonymous : .manualToken)
        clientID = try c.decodeIfPresent(String.self, forKey: .clientID)
        tokenExpiresAt = try c.decodeIfPresent(Date.self, forKey: .tokenExpiresAt)
        scopes = try c.decodeIfPresent([String].self, forKey: .scopes) ?? []
    }

    public static func anonymous() -> TwitchAccount {
        let num = Int.random(in: 10000...99999)
        return TwitchAccount(username: "justinfan\(num)", displayName: "Anonymous", isAnonymous: true, authMethod: .anonymous)
    }
}

public enum TwitchIRCEvent: Sendable {
    case connectionStateChanged(ConnectionStatus)
    case messages([IRCMessage])
    case notice(channel: String?, text: String)
    case authenticated(username: String, isAnonymous: Bool)
}

/// Asynchronous Twitch IRC over WebSocket client (`wss://irc-ws.chat.twitch.tv:443`).
/// Supports anonymous read-only connections and authenticated OAuth connections, automatic
/// heartbeat PING/PONG, exponential-backoff reconnect, rate-limited JOIN batching, and replies.
public actor TwitchIRCClient {
    private static let endpoint = URL(string: "wss://irc-ws.chat.twitch.tv:443")!

    private let session: URLSession
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var handshakeTask: Task<Void, Never>?
    private var rejoinTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var pongTimeoutTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var awaitingPong: Bool = false

    private var account: TwitchAccount
    private var oauthToken: String?
    private var joinedChannels: Set<String> = []
    private var status: ConnectionStatus = .disconnected
    private var reconnectAttempt: Int = 0
    private var intentionalDisconnect: Bool = false

    private var onEvent: (@Sendable (TwitchIRCEvent) -> Void)?

    public init(account: TwitchAccount = .anonymous(), oauthToken: String? = nil) {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: config)
        self.account = account
        self.oauthToken = oauthToken
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func setEventHandler(_ handler: @escaping @Sendable (TwitchIRCEvent) -> Void) {
        self.onEvent = handler
    }

    public func updateCredentials(account: TwitchAccount, oauthToken: String?) {
        self.account = account
        self.oauthToken = oauthToken
        if status == .connected || status == .connecting || status == .reconnecting {
            disconnect()
            connect()
        }
    }

    public func connect() {
        intentionalDisconnect = false
        reconnectTask?.cancel()
        reconnectTask = nil

        // Prevent duplicate WebSocket connections if a socket is already active or connecting.
        guard webSocketTask == nil, status != .connected, status != .connecting else { return }
        setStatus(reconnectAttempt > 0 ? .reconnecting : .connecting)

        let task = session.webSocketTask(with: Self.endpoint)
        task.maximumMessageSize = 1024 * 1024 * 4
        self.webSocketTask = task
        task.resume()

        // Start receive loop immediately
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            await self?.runReceiveLoop(task: task)
        }

        // Send IRCv3 capability request + auth handshake
        handshakeTask?.cancel()
        handshakeTask = Task { [weak self] in
            await self?.performHandshake(on: task)
        }
    }

    public func disconnect() {
        intentionalDisconnect = true
        reconnectAttempt = 0
        awaitingPong = false
        reconnectTask?.cancel()
        reconnectTask = nil
        handshakeTask?.cancel()
        handshakeTask = nil
        rejoinTask?.cancel()
        rejoinTask = nil
        pingTask?.cancel()
        pingTask = nil
        pongTimeoutTask?.cancel()
        pongTimeoutTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        setStatus(.disconnected)
    }

    public func join(channel: String) async {
        guard let clean = TwitchChannel.validLogin(channel) else { return }
        let inserted = joinedChannels.insert(clean).inserted
        if inserted && status == .connected {
            _ = await sendRaw("JOIN #\(clean)")
        }
    }

    public func part(channel: String) async {
        guard let clean = TwitchChannel.validLogin(channel) else { return }
        guard joinedChannels.remove(clean) != nil else { return }
        if status == .connected {
            _ = await sendRaw("PART #\(clean)")
        }
    }

    public func sendMessage(channel: String, text: String, replyParentMessageID: String? = nil) async -> Bool {
        guard !account.isAnonymous, status == .connected else { return false }
        guard let cleanChannel = TwitchChannel.validLogin(channel) else { return false }
        let sanitized = text
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !sanitized.isEmpty else { return false }

        if let replyID = replyParentMessageID, TwitchChannel.isValidIRCTagValue(replyID) {
            return await sendRaw("@reply-parent-msg-id=\(replyID) PRIVMSG #\(cleanChannel) :\(sanitized)")
        } else {
            return await sendRaw("PRIVMSG #\(cleanChannel) :\(sanitized)")
        }
    }

    private func performHandshake(on task: URLSessionWebSocketTask) async {
        guard webSocketTask === task, !Task.isCancelled else { return }
        let safeNick = TwitchChannel.sanitizeUsername(account.username)
        let effectiveNick = safeNick.isEmpty ? TwitchAccount.anonymous().username : safeNick

        guard await sendRaw("CAP REQ :twitch.tv/tags twitch.tv/commands twitch.tv/membership", on: task) else { return }
        if !account.isAnonymous, let rawToken = oauthToken {
            let trimmed = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  !trimmed.contains("\r"), !trimmed.contains("\n"), !trimmed.contains(" ") else {
                return
            }
            let formatted = trimmed.lowercased().hasPrefix("oauth:")
                ? "oauth:\(trimmed.dropFirst(6))"
                : "oauth:\(trimmed)"
            guard await sendRaw("PASS \(formatted)", on: task) else { return }
            _ = await sendRaw("NICK \(effectiveNick)", on: task)
        } else {
            guard await sendRaw("PASS SCHMOOPIIE", on: task) else { return }
            _ = await sendRaw("NICK \(effectiveNick)", on: task)
        }
    }

    private func runReceiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled && webSocketTask === task {
            do {
                let message = try await task.receive()
                guard webSocketTask === task else { return }
                switch message {
                case .string(let text):
                    await handleRawPayload(text, from: task)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        await handleRawPayload(text, from: task)
                    }
                @unknown default:
                    break
                }
            } catch {
                guard webSocketTask === task else { return }
                if !intentionalDisconnect && !Task.isCancelled {
                    await handleDisconnect()
                }
                return
            }
        }
    }

    private func handleRawPayload(_ payload: String, from task: URLSessionWebSocketTask) async {
        let parsed = IRCMessage.parseBatch(payload)
        guard !parsed.isEmpty else { return }

        var forwardBatch: [IRCMessage] = []
        forwardBatch.reserveCapacity(parsed.count)

        for msg in parsed {
            switch msg.command {
            case "PING":
                let rawToken = msg.params.first ?? "tmi.twitch.tv"
                let safeToken = rawToken
                    .replacingOccurrences(of: "\r", with: "")
                    .replacingOccurrences(of: "\n", with: "")
                _ = await sendRaw("PONG :\(safeToken)", on: task)
            case "PONG":
                awaitingPong = false
                pongTimeoutTask?.cancel()
                pongTimeoutTask = nil
            case "001":
                // Successfully registered with Twitch IRC
                reconnectAttempt = 0
                awaitingPong = false
                setStatus(.connected)
                onEvent?(.authenticated(username: account.username, isAnonymous: account.isAnonymous))
                startHeartbeat()
                rejoinTask?.cancel()
                rejoinTask = Task { [weak self] in
                    await self?.rejoinAllChannels(on: task)
                }
            case "RECONNECT":
                await handleDisconnect()
                return
            case "NOTICE":
                if let text = msg.trailingText {
                    onEvent?(.notice(channel: msg.channel, text: text))
                }
                forwardBatch.append(msg)
            default:
                forwardBatch.append(msg)
            }
        }

        if !forwardBatch.isEmpty {
            onEvent?(.messages(forwardBatch))
        }
    }

    private func rejoinAllChannels(on task: URLSessionWebSocketTask) async {
        let channels = Array(joinedChannels)
        // Batch joins in chunks of 15 to respect Twitch rate limits (20 joins / 10s)
        var index = 0
        while index < channels.count {
            guard !Task.isCancelled, webSocketTask === task, status == .connected else { return }
            let end = min(index + 15, channels.count)
            let chunk = channels[index..<end].map { "#\($0)" }.joined(separator: ",")
            _ = await sendRaw("JOIN \(chunk)", on: task)
            index = end
            if index < channels.count {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func startHeartbeat() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 180_000_000_000) // 3 minutes
                guard !Task.isCancelled else { return }
                await self?.sendPing()
            }
        }
    }

    private func sendPing() async {
        guard status == .connected, let currentTask = webSocketTask else { return }
        awaitingPong = true
        let sent = await sendRaw("PING :chatter-heartbeat", on: currentTask)
        if !sent {
            await handleDisconnect()
            return
        }
        pongTimeoutTask?.cancel()
        pongTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000) // 20s PONG timeout
            guard !Task.isCancelled else { return }
            await self?.checkPongTimeout(expectedTask: currentTask)
        }
    }

    private func checkPongTimeout(expectedTask: URLSessionWebSocketTask) async {
        guard awaitingPong, webSocketTask === expectedTask else { return }
        await handleDisconnect()
    }

    private func handleDisconnect() async {
        awaitingPong = false
        handshakeTask?.cancel()
        handshakeTask = nil
        rejoinTask?.cancel()
        rejoinTask = nil
        pingTask?.cancel()
        pingTask = nil
        pongTimeoutTask?.cancel()
        pongTimeoutTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        webSocketTask?.cancel(with: .abnormalClosure, reason: nil)
        webSocketTask = nil
        guard !intentionalDisconnect else { return }

        setStatus(.reconnecting)
        reconnectAttempt += 1
        let delaySeconds = min(30.0, pow(1.8, Double(min(reconnectAttempt, 6))))
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.connect()
        }
    }

    @discardableResult
    private func sendRaw(_ line: String, on explicitTask: URLSessionWebSocketTask? = nil) async -> Bool {
        // Defense-in-depth: never allow embedded CRLF or NUL into raw IRC lines.
        guard !line.contains("\r"), !line.contains("\n"), !line.contains("\0") else { return false }
        let targetTask = explicitTask ?? webSocketTask
        guard let task = targetTask, task === webSocketTask else { return false }
        do {
            try await task.send(.string(line + "\r\n"))
            return true
        } catch {
            return false
        }
    }

    private func setStatus(_ newStatus: ConnectionStatus) {
        guard status != newStatus else { return }
        status = newStatus
        onEvent?(.connectionStateChanged(newStatus))
    }
}
