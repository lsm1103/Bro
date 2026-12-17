import Foundation
import Network
import Security
import CryptoKit

/// 只有管理员主动选择「可申请」才发布这些字段。目录里没有成员或邀请凭据。
struct LANListing: Hashable {
    let teamID: String
    let name: String
    let project: String
    let pin: String

    init?(teamID: String, name: String, project: String, pin: String) {
        func valid(_ text: String, limit: Int, bytes: Int) -> Bool {
            !text.isEmpty && text.utf8.count <= bytes && text.count <= limit &&
            text == text.trimmingCharacters(in: .whitespacesAndNewlines) &&
            !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
        }
        guard UUID(uuidString: teamID) != nil, valid(name, limit: 24, bytes: 63),
              valid(project, limit: 48, bytes: 240), pin.utf8.count == 64,
              pin.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        self.teamID = teamID
        self.name = name
        self.project = project
        self.pin = pin
    }

    var fields: [String: String] { ["v":"6", "team":teamID, "name":name, "project":project, "pin":pin] }

    init?(_ txt: [String: String]) {
        guard txt["v"] == "6", let id = txt["team"], let name = txt["name"],
              let project = txt["project"], let pin = txt["pin"] else { return nil }
        self.init(teamID: id, name: name, project: project, pin: pin)
    }

    var selectionID: String {
        let input = [teamID, name, project, pin].joined(separator: "\n")
        return SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

@MainActor
final class LANHost: NSObject, NetServiceDelegate {
    let pin: String
    var onReady: ((UInt16) -> Void)?
    var onAccept: ((LANChannel) -> Void)?
    var onError: ((String) -> Void)?
    var onNotice: ((String) -> Void)?
    private let identity: LANIdentity
    private var listener: NWListener?
    private var advertisement: NetService?
    private var serviceName = ""
    private var discoverable = true
    private var listing: LANListing?
    private var advertisedPort: UInt16?
    private var connections: [UUID: LANChannel] = [:]

    init(directory: URL) throws {
        identity = try LANIdentity(directory: directory)
        pin = identity.pin
    }

    init(identity: LANIdentity) {
        self.identity = identity
        pin = identity.pin
    }

    func start(name: String, port: UInt16 = 0, loopbackOnly: Bool = false) throws {
        guard listener == nil else { throw LANError("团队服务已启动。") }
        let service = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !service.isEmpty, service.utf8.count <= 63,
              !service.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let port = NWEndpoint.Port(rawValue: port)
        else { throw LANError("请提供简短的团队名称和有效端口。") }
        let tls = LANChannel.tlsOptions()
        serviceName = service
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity.value)
        let parameters = LANChannel.parameters(tls: tls)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        if loopbackOnly {
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        }
        // 指定 requiredLocalEndpoint 后再传具体端口，Network 会在服务重启时拒绝重复的绑定条件。
        let server = try NWListener(using: parameters, on: loopbackOnly ? .any : port)
        listener = server
        server.newConnectionHandler = { [weak self, weak server] connection in
            MainActor.assumeIsolated {
                guard let self, let server, self.listener === server,
                      self.connections.count < 24 else { connection.cancel(); return }
                self.accept(connection)
            }
        }
        server.stateUpdateHandler = { [weak self, weak server] state in
            MainActor.assumeIsolated {
                guard let self, let server, self.listener === server else { return }
                switch state {
                case .ready:
                    guard let actual = server.port?.rawValue else { return }
                    if !loopbackOnly {
                        self.advertisedPort = actual
                        self.advertiseIfNeeded()
                    }
                    self.onReady?(actual)
                case .failed, .cancelled:
                    self.stop()
                    self.onError?("无法启动团队服务。请检查端口占用和本地网络权限。")
                case .waiting:
                    self.onError?("团队服务正在等待局域网连接，请检查本地网络权限。")
                default: break
                }
            }
        }
        server.start(queue: .main)
    }

    /// 分开监听与发布。系统禁止发布 Bonjour 时，已获准直连的客户端仍可使用邀请地址。
    func configureDiscovery(visible: Bool, listing: LANListing?) {
        guard discoverable != visible || self.listing != listing else { return }
        discoverable = visible
        self.listing = listing
        withdraw()
        advertiseIfNeeded()
    }

    private func withdraw() {
        advertisement?.delegate = nil
        advertisement?.stop()
        advertisement = nil
    }

    private func advertiseIfNeeded() {
        guard discoverable, advertisement == nil, let port = advertisedPort else { return }
        let publication = NetService(domain: "local.", type: LANService.kind + ".", name: serviceName, port: Int32(port))
        if let listing {
            let txt = NetService.data(fromTXTRecord: listing.fields.mapValues { Data($0.utf8) })
            guard publication.setTXTRecord(txt) else {
                onNotice?("项目未能在附近显示，仍可通过邀请加入。")
                return
            }
        }
        advertisement = publication
        publication.delegate = self
        publication.includesPeerToPeer = false
        publication.publish()
    }

    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        MainActor.assumeIsolated {
            guard sender === advertisement else { return }
            onNotice?("团队服务可通过邀请地址连接。附近发现不可用，请检查本地网络权限后重新启动服务。")
        }
    }

    private func accept(_ connection: NWConnection) {
        let channel = LANChannel(connection: connection)
        let id = channel.id
        connections[id] = channel
        channel.onEnded = { [weak self] in self?.connections[id] = nil }
        channel.onReady = { [weak self, weak channel] in
            guard let channel else { return }
            guard let accepted = self?.onAccept else { channel.close(); return }
            channel.onReady = nil
            accepted(channel)
        }
        channel.start()
    }

    func stop() {
        advertisedPort = nil
        withdraw()
        listener?.cancel()
        listener = nil
        let current = Array(connections.values)
        connections.removeAll()
        for connection in current { connection.close() }
    }

    deinit {
        advertisement?.stop()
        listener?.cancel()
    }
}

struct LANService: Identifiable, Hashable {
    static let kind = "_bro-team._tcp"
    let name: String
    let endpoint: NWEndpoint
    let listing: LANListing?
    var id: String { listing?.selectionID ?? name }

    init?(_ endpoint: NWEndpoint, metadata: [String: String] = [:]) {
        guard case let .service(name, type, domain, _) = endpoint,
              type == Self.kind || type == Self.kind + ".",
              domain == "local." || domain == "local",
              !name.isEmpty, name.utf8.count <= 63,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        self.name = name
        self.endpoint = endpoint
        self.listing = LANListing(metadata)
    }
}

/// 每个客户端只有一个发现器。启动后仅浏览布洛服务，选择团队前不发起连接。
@MainActor
final class LANDiscovery {
    var onChange: (([LANService]) -> Void)?
    var onError: ((String) -> Void)?
    var onNotice: ((String) -> Void)?
    private var browser: NWBrowser?

    func start() throws {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: LANService.kind, domain: "local."), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                var teams: [String: LANService] = [:]
                for result in results {
                    var fields: [String: String] = [:]
                    if case let .bonjour(txt) = result.metadata { fields = txt.dictionary }
                    guard let team = LANService(result.endpoint, metadata: fields) else { continue }
                    teams[team.id] = team
                    if teams.count >= 128 { break }
                }
                self.onChange?(teams.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .failed, .cancelled:
                    self.stop()
                    self.onError?("无法查找附近团队，请在系统设置中允许布洛访问本地网络，或手填地址。")
                case .waiting(.dns(-65570)):
                    self.onNotice?("请在「系统设置 → 隐私与安全性 → 本地网络」允许布洛访问局域网。")
                case .waiting:
                    self.onNotice?("正在等待局域网连接。若发现不可用，可粘贴邀请或手填地址。")
                default: break
                }
            }
        }
        browser.start(queue: .main)
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }

    deinit { browser?.cancel() }
}
