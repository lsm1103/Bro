import Foundation
import Network

struct PeerEndpoint {
    let person: PeerPerson
    let pin: String
    let service: NWEndpoint?
    let savedCard: PeerCard?

    init(_ card: PeerCard) {
        person = card.person
        pin = card.pin
        savedCard = card
        service = nil
    }

    init?(_ row: NWBrowser.Result) {
        guard case .service(_, _, let domain, _) = row.endpoint, domain == "local." || domain == "local",
              case .bonjour(let txt) = row.metadata else { return nil }
        let values = txt.dictionary
        guard values["v"] == "8", let id = values["id"], let name = values["n"],
              let broName = values["b"], let pin = values["pin"], PeerCard.validPin(pin) else { return nil }
        let profile = PeerPerson(id: id, name: name, broName: broName)
        guard profile.valid else { return nil }
        self.person = profile
        self.pin = pin
        service = row.endpoint
        savedCard = nil
    }

    @MainActor
    func open() throws -> LANChannel {
        if let service { return try LANChannel(nearbyPerson: service, pin: pin) }
        guard let card = savedCard else { throw BroError.message("请重新选择要联系的人。") }
        return try LANChannel(host: card.address, port: card.port, pin: pin)
    }
}

/// 只发布经本人确认的显示名和设备指纹。浏览附近不产生绑定，不请求同事的通讯录或项目。
@MainActor
final class PeerBrowser: NSObject, NetServiceDelegate {
    static let kind = "_bro-peer._tcp"
    var onChange: (([PeerEndpoint]) -> Void)?
    var onNotice: ((String) -> Void)?
    private var browser: NWBrowser?
    private var advertisement: NetService?
    private var published: PeerCard?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.kind, domain: "local."), using: .tcp)
        self.browser = browser
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            MainActor.assumeIsolated {
                guard let self, self.browser === browser else { return }
                self.onChange?(results.prefix(128).compactMap(PeerEndpoint.init))
            }
        }
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, self.browser === browser else { return }
                switch state {
                case .failed, .cancelled:
                    self.browser = nil
                    self.onNotice?("无法查找附近的人，请检查本地网络权限。")
                case .waiting(.dns(-65570)):
                    self.onNotice?("请在「系统设置 → 隐私与安全性 → 本地网络」中允许布洛访问本地网络。")
                default: break
                }
            }
        }
        browser.start(queue: .main)
    }

    func advertise(_ card: PeerCard?) {
        guard card != published else { return }
        advertisement?.delegate = nil
        advertisement?.stop()
        advertisement = nil
        published = card
        guard let card else { return }
        let service = NetService(domain: "local.", type: Self.kind + ".",
                                 name: "布洛-" + card.person.id, port: Int32(card.port))
        let fields = ["v": "8", "id": card.person.id, "n": card.person.name, "b": card.person.broName, "pin": card.pin]
        guard service.setTXTRecord(NetService.data(fromTXTRecord: fields.mapValues { Data($0.utf8) })) else {
            onNotice?("暂时无法把你的布洛显示在附近。")
            return
        }
        advertisement = service
        service.delegate = self
        service.includesPeerToPeer = false
        service.publish()
    }

    nonisolated func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        MainActor.assumeIsolated {
            guard sender === advertisement else { return }
            onNotice?("附近的人暂时无法发现你的布洛，请确认已允许本地网络访问。")
        }
    }

    func stop() {
        advertisement?.delegate = nil
        advertisement?.stop()
        advertisement = nil
        browser?.cancel()
        browser = nil
        published = nil
    }

    deinit {
        advertisement?.stop()
        browser?.cancel()
    }
}

extension PeerNetwork {
    func start() throws {
        try start(retryPriorPort: true)
    }

    private func start(retryPriorPort: Bool) throws {
        guard listener == nil else { return }
        guard let identity, let state = ledger else { throw Issue.message("请先设置我的布洛。") }
        cipher = try PeerCipher(identity: identity, personID: state.me.id)
        issue = ""
        let host = LANHost(identity: identity)
        listener = host
        host.configureDiscovery(visible: false, listing: nil)
        host.onAccept = { [weak self, weak host] channel in
            guard let self, self.listener === host, self.running else { channel.close(); return }
            self.install(PeerConnection(channel, target: nil, pairing: false))
        }
        host.onReady = { [weak self, weak host] port in
            guard let self, self.listener === host else { return }
            do { try self.commit(announce: false) { $0.port = port } }
            catch { self.stop(); return }
            self.port = port
            self.running = true
            if !self.loopbackOnly {
                let browser = PeerBrowser()
                self.browser = browser
                browser.onChange = { [weak self] in self?.observe($0) }
                browser.onNotice = { [weak self] in self?.issue = $0 }
                browser.start()
                browser.advertise(self.visible ? self.card : nil)
            }
            self.reconnect()
            self.changed()
        }
        host.onError = { [weak self, weak host] _ in
            guard let self, let host, self.listener === host else { return }
            // 进程刚退出时系统可能尚未释放监听端口。先按旧地址重试，让同时重启且都隐藏的两人仍能重连。
            let retry = !self.running && self.ledger?.port != 0
            if retry && retryPriorPort {
                host.onError = nil
                host.stop()
                Task { @MainActor [weak self, weak host] in
                    try? await Task.sleep(for: .milliseconds(300))
                    guard let self, let host, self.listener === host else { return }
                    self.stop()
                    do { try self.start(retryPriorPort: false) }
                    catch { self.issue = "无法重启布洛连接，请检查本地网络访问权限。" }
                }
                return
            }
            self.stop()
            if retry {
                do {
                    try self.commit(announce: false) { $0.port = 0 }
                    try self.start()
                    return
                } catch { }
            }
            self.issue = "无法启动布洛连接，请检查本地网络访问权限。"
        }
        do {
            try host.start(name: "布洛", port: state.port, loopbackOnly: loopbackOnly)
        } catch {
            stop()
            throw Issue.message("无法启动布洛连接，请检查本地网络访问权限。")
        }
        clock = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { break }
                guard let self else { break }
                self.tick()
            }
        }
    }

    func stop() {
        clock?.cancel()
        clock = nil
        let host = listener
        listener = nil
        running = false
        codeInvitation = nil
        codeSearch = nil
        port = 0
        browser?.stop()
        browser = nil
        endpoints.removeAll()
        nearby = []
        requests = []
        let rows = Array(sessions.values)
        sessions.removeAll()
        direct.removeAll()
        cipher = nil
        nextAttempt.removeAll()
        retry.removeAll()
        for link in rows { link.channel.close() }
        host?.stop()
        cancelAllQueries()
        changed()
    }

    /// 回环测试只接受本机测试进程显式传来的通告，不访问真实局域网。
    func simulateNearby(_ cards: [PeerCard]) {
        guard loopbackOnly && running else { return }
        observe(cards.filter { $0.valid && $0.address == "127.0.0.1" }.map(PeerEndpoint.init))
    }

    private func observe(_ candidates: [PeerEndpoint]) {
        let candidates = candidates.filter { endpoint in
            guard endpoint.person.id != me.id, endpoint.pin != identity?.pin else { return false }
            if let old = ledger?.links[endpoint.person.id], old.card.pin != endpoint.pin { return false }
            return true
        }
        var updated = [String: PeerEndpoint]()
        for (id, group) in Dictionary(grouping: candidates, by: { $0.person.id }) {
            // 同编号多指纹不得自动选中，避免把未知设备当成已保存的人。
            guard Set(group.map(\.pin)).count == 1, let item = group.first else { continue }
            updated[id] = item
            if endpoints[id]?.service != item.service || endpoints[id]?.savedCard != item.savedCard || endpoints[id] == nil {
                for attempt in Array(sessions.values) where attempt.personID == id && !attempt.incoming &&
                    !attempt.pairing && !attempt.active && attempt.signature == nil {
                    attempt.channel.close()
                }
                nextAttempt[id] = nil
                retry[id] = nil
            }
        }
        endpoints = updated
        updateNearby()
        reconnect()
    }

    func updateNearby() {
        let next: [PeerPerson] = endpoints.values.compactMap { item in
            guard bindingID(item.person.id) == nil, ledger?.reserved(item.person.id) == false else { return nil }
            return item.person
        }
            .sorted(by: PeerPerson.ordered)
        if next != nearby { nearby = next; changed() }
    }

    func reconnect() {
        guard running, let ledger else { return }
        let now = Date()
        let known = Set(ledger.links.keys.filter(ledger.uses))
        let old = endpoints.compactMap { id, item in
            ledger.links[id] == nil && ledger.acceptsLegacyPeer(id, pin: item.pin) ? id : nil
        }
        for id in known.union(old) {
            guard direct[id] == nil, sessions.count < 48,
                  !sessions.values.contains(where: { $0.personID == id }),
                  nextAttempt[id] ?? .distantPast <= now else { continue }
            // 地址只是线索，始终用已保存的公钥验证对端。通告、上次直连和名单地址可互相补充。
            let n = retry[id, default: 0]
            var choices = [PeerEndpoint]()
            if let nearby = endpoints[id], ledger.links[id].map({ $0.card.pin == nearby.pin }) ?? true {
                choices.append(nearby)
            }
            if let saved = ledger.links[id]?.card {
                choices.append(PeerEndpoint(saved))
                for p in ledger.projects where ledger.canTalk(to: id, in: p) {
                    guard let hint = ledger.rosters?[p.id]?.body.cards[id], hint.pin == saved.pin,
                          !choices.contains(where: { $0.savedCard?.address == hint.address && $0.savedCard?.port == hint.port })
                    else { continue }
                    choices.append(PeerEndpoint(hint))
                }
            }
            if loopbackOnly { choices.removeAll { $0.savedCard?.address != "127.0.0.1" } }
            guard !choices.isEmpty else { continue }
            let destination = choices[n % choices.count]
            do { try connect(target: destination, pairing: false) }
            catch { backoff(id) }
        }
    }

    func backoff(_ id: String) {
        let count = retry[id, default: 0] + 1
        retry[id] = count
        nextAttempt[id] = Date().addingTimeInterval(TimeInterval(1 << min(4, count - 1)))
    }

    private func tick() {
        guard running else { return }
        let now = Date()
        for session in Array(sessions.values) {
            if session.expiry < now {
                if session.pairing { issue = "绑定请求已过期，请重新申请。" }
                session.channel.close()
            } else if session.active && session.pingAt <= now {
                session.pingAt = now.addingTimeInterval(10)
                _ = session.send(.ping)
            }
        }
        expireCodes(now)
        expireQueries(at: now)
        reconnect()
    }
}
