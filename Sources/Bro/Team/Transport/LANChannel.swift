import Foundation
import Network
import Security

/// 运行在主队列的双向帧通道。包头是四字节大端长度，不把用户输入当作分隔符。
@MainActor
final class LANChannel {
    static let maximumFrameSize = 1 << 20
    let id = UUID()
    var onReady: (() -> Void)?
    var onFrame: ((Data) -> Void)?
    var onClose: ((String) -> Void)?
    var onEnded: (() -> Void)?

    private let connection: NWConnection
    var peerAddress: (String, UInt16)? {
        guard case let .hostPort(address, port) = connection.currentPath?.remoteEndpoint,
              Self.validLocalAddress(address), port.rawValue > 0 else { return nil }
        switch address {
        case .ipv4(let ip): return (IPv4Address(ip.rawValue)?.debugDescription ?? ip.debugDescription, port.rawValue)
        case .ipv6(let ip): return (ip.debugDescription, port.rawValue)
        case .name(let name, _): return (name, port.rawValue)
        @unknown default: return nil
        }
    }
    private let inbound: Bool
    private enum State { case idle, connecting, ready, draining, closed }
    private var state = State.idle
    private var deadline: Task<Void, Never>?
    private var inFlightBytes = 0
    private var inFlightFrames = 0
    private var length: Int?
    private var buffer = Data()
    private var firstFrame = true
    private var window: TimeInterval = 0
    private var receivedFrames = 0
    private var receivedBytes = 0

    convenience init(host: String, port: UInt16, pin: String) throws {
        let value = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count < 255,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { throw LANError("请填写有效的局域网地址。") }
        let address = NWEndpoint.Host(value)
        guard port != 0, let port = NWEndpoint.Port(rawValue: port),
              Self.validLocalAddress(address) else {
            throw LANError("请填写局域网地址和有效端口。")
        }
        try self.init(endpoint: .hostPort(host: address, port: port), pin: pin)
    }

    convenience init(service: LANService, pin: String) throws {
        try self.init(endpoint: service.endpoint, pin: pin)
    }

    convenience init(nearbyPerson endpoint: NWEndpoint, pin: String) throws {
        guard case let .service(_, type, domain, _) = endpoint,
              type == "_bro-peer._tcp" || type == "_bro-peer._tcp.",
              domain == "local." || domain == "local" else {
            throw LANError("没有找到本机附近的布洛。")
        }
        try self.init(endpoint: endpoint, pin: pin)
    }

    private convenience init(endpoint: NWEndpoint, pin: String) throws {
        guard pin.utf8.count == 64, pin.utf8.allSatisfy({
            (48...57).contains($0) || (97...102).contains($0)
        }) else { throw LANError("服务指纹无效，请向主持人索取完整邀请。") }
        let tls = Self.tlsOptions()
        sec_protocol_options_set_peer_authentication_required(tls.securityProtocolOptions, true)
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let reference = sec_trust_copy_ref(trust).takeRetainedValue()
            complete(LANIdentity.accepts(reference, pin: pin))
        }, DispatchQueue.global(qos: .userInitiated))
        let parameters = Self.parameters(tls: tls)
        self.init(connection: NWConnection(to: endpoint, using: parameters), inbound: false)
    }

    init(connection: NWConnection, inbound: Bool = true) {
        self.connection = connection
        self.inbound = inbound
    }

    static func tlsOptions() -> NWProtocolTLS.Options {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, false)
        return tls
    }

    static func parameters(tls: NWProtocolTLS.Options) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        parameters.preferNoProxies = true
        return parameters
    }

    private static func validLocalAddress(_ address: NWEndpoint.Host) -> Bool {
        switch address {
        case .ipv4(let ip):
            let bytes = [UInt8](ip.rawValue)
            return ip.isLoopback || ip.isLinkLocal || bytes[0] == 10 ||
                (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
                (bytes[0] == 192 && bytes[1] == 168)
        case .ipv6(let ip):
            return ip.isLoopback || ip.isLinkLocal || ip.rawValue.first.map { $0 & 0xfe == 0xfc } == true
        case .name(let host, _):
            let name = host.lowercased()
            if name == "localhost" { return true }
            guard name.hasSuffix(".local") || name.hasSuffix(".local."),
                  name.utf8.count < 255, !name.hasPrefix("."), !name.contains("..") else { return false }
            return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        @unknown default: return false
        }
    }

    func start() {
        guard state == .idle else { return }
        state = .connecting
        scheduleTimeout(seconds: 12, message: "连接团队服务超时，请确认双方在同一局域网且已允许本地网络访问。")
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.update(state) }
        }
        connection.start(queue: .main)
    }

    @discardableResult
    func send(_ data: Data) -> Bool {
        guard state == .ready, (1...Self.maximumFrameSize).contains(data.count),
              inFlightFrames < 64, inFlightBytes + data.count <= 4 * Self.maximumFrameSize
        else { return false }
        var count = UInt32(data.count).bigEndian
        var packet = withUnsafeBytes(of: &count) { Data($0) }
        packet.append(data)
        let size = data.count
        inFlightBytes += size
        inFlightFrames += 1
        connection.send(content: packet, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.state != .closed else { return }
                self.inFlightBytes -= size
                self.inFlightFrames -= 1
                if error != nil { self.finish("发送失败，团队连接已关闭。") }
                else if self.state == .draining && self.inFlightFrames == 0 { self.close() }
            }
        })
        return true
    }

    func closeAfterSending() {
        guard state == .ready, inFlightFrames > 0 else { close(); return }
        state = .draining
        // 退出团队时上层会立刻忘记连接，保活到最后一帧提交完成，最多两秒。
        deadline?.cancel()
        deadline = Task { @MainActor [self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            close()
        }
    }

    func close() { finish("已结束团队连接。") }

    private func update(_ next: NWConnection.State) {
        guard state != .closed else { return }
        switch next {
        case .ready:
            guard state == .connecting else { return }
            state = .ready
            if !inbound { deadline?.cancel() }
            onReady?()
            receive()
        case .waiting(.tls), .failed(.tls):
            finish("无法验证团队服务身份，请核对邀请和服务指纹。")
        case .failed:
            finish("无法连接团队服务，请检查局域网、主机地址和端口。")
        case .cancelled: close()
        case .waiting:
            if state != .connecting {
                finish("团队连接已中断。")
            } else if connection.currentPath?.unsatisfiedReason == .localNetworkDenied {
                scheduleTimeout(seconds: 12, message: "请在「系统设置 → 隐私与安全性 → 本地网络」允许布洛连接其他设备，然后重试。")
            }
        default: break
        }
    }

    private func receive() {
        guard state == .ready else { return }
        let remaining = (length ?? 4) - buffer.count
        connection.receive(minimumIncompleteLength: 1, maximumLength: min(65536, remaining)) {
            [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, self.state == .ready else { return }
                if let data, !data.isEmpty { self.consume(data) }
                if error != nil || complete { self.finish("对端已断开团队连接。") }
                else { self.receive() }
            }
        }
    }

    private func consume(_ bytes: Data) {
        if length == nil && buffer.isEmpty && !(inbound && firstFrame) {
            scheduleTimeout(seconds: 15, message: "接收团队消息超时。")
        }
        buffer.append(bytes)
        if let size = length {
            guard buffer.count == size else { return }
            deadline?.cancel()
            firstFrame = false
            length = nil
            let frame = buffer
            buffer = Data()
            onFrame?(frame)
        } else if buffer.count == 4 {
            let size = buffer.reduce(0) { ($0 << 8) | Int($1) }
            guard (1...Self.maximumFrameSize).contains(size) else {
                finish("收到无效长度的团队消息。")
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now - window >= 1 {
                window = now
                receivedFrames = 0
                receivedBytes = 0
            }
            receivedFrames += 1
            receivedBytes += size
            guard receivedFrames <= 240, receivedBytes <= 8 * Self.maximumFrameSize else {
                finish("团队消息过于频繁，连接已关闭。")
                return
            }
            length = size
            buffer = Data()
        }
    }

    private func scheduleTimeout(seconds: Int, message: String) {
        deadline?.cancel()
        deadline = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) }
            catch { return }
            guard !Task.isCancelled else { return }
            self?.finish(message)
        }
    }

    private func finish(_ message: String) {
        guard state != .closed else { return }
        state = .closed
        deadline?.cancel()
        connection.stateUpdateHandler = nil
        connection.cancel()
        let ended = onEnded, notify = onClose
        onEnded = nil
        onReady = nil
        onFrame = nil
        onClose = nil
        ended?()
        notify?(message)
    }

    deinit {
        deadline?.cancel()
        connection.cancel()
    }
}
