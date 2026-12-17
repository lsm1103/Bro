import CryptoKit
import Foundation

@MainActor
final class PeerConnection {
    let channel: LANChannel
    var target: PeerEndpoint?
    var codePin: String?
    var codeAuth: CodeAuthenticator?
    var codeTicket: String?
    var checkingCode = false
    var incoming: Bool { target == nil }
    var personID: String? { remote?.person.id ?? target?.person.id }
    var id: String { channel.id.uuidString }
    var pairing: Bool
    var remote: PeerCard?
    var challenge: Data?
    var commitment: Data?
    var signature: Data?
    var pairingToken: String?
    var peerConfirmed = false
    var active = false
    var publicKey: PeerEnvelopeKey?
    var scopes: [String: PeerScope]?
    var eventReceipt = Set<String>()
    var receivedGenerations = [String: UInt64]()
    var rosterReceipt = [String: UInt64]()
    var synchronized = false
    var receipt = ""
    var expiry = Date().addingTimeInterval(16)
    var pingAt = Date().addingTimeInterval(10)

    init(_ channel: LANChannel, target: PeerEndpoint?, pairing: Bool) {
        self.channel = channel
        self.target = target
        self.pairing = pairing
    }

    @discardableResult
    func send(_ frame: PeerFrame) -> Bool {
        if let packet = try? JSONEncoder().encode(frame), channel.send(packet) { return true }
        channel.close()
        return false
    }
}

extension PeerNetwork {
    func requestBinding(_ personID: String) throws {
        guard running, let target = endpoints[personID], bindingID(personID) == nil,
              ledger?.reserved(personID) == false else {
            throw Issue.message("对方目前不在附近或已经与你绑定。")
        }
        guard !sessions.values.contains(where: { $0.pairing && $0.personID == personID }) else {
            throw Issue.message("已有待处理的绑定申请。")
        }
        guard sessions.count < 48, requests.count < 10 else { throw Issue.message("当前申请过多，请稍后再试。") }
        issue = ""
        do { try connect(target: target, pairing: true) }
        catch { throw Issue.message("无法连接对方，请确认对方仍允许附近的人发现。") }
    }

    func confirmBinding(_ requestID: String, code: String) throws {
        guard requests.contains(where: { $0.id == requestID && !$0.viaCode }) else {
            throw Issue.message("请重新打开申请。")
        }
        try acceptBinding(requestID, code: code)
    }

    func approveCode(_ requestID: String) throws {
        guard requests.contains(where: { $0.id == requestID && $0.incoming && $0.viaCode }) else {
            throw Issue.message("邀请码申请不存在或已过期。")
        }
        try acceptBinding(requestID, code: "")
    }

    private func acceptBinding(_ requestID: String, code: String) throws {
        guard let row = requests.firstIndex(where: { $0.id == requestID }),
              requests[row].code == code, !requests[row].confirmed,
              let connection = sessions.values.first(where: { $0.id == requestID && !$0.active }),
              connection.expiry > Date() else {
            throw Issue.message("核对码有变化或请求已过期，请重新确认。")
        }
        requests[row].confirmed = true
        guard connection.send(.confirm) else { throw Issue.message("连接已断开，请重新申请。") }
        if connection.peerConfirmed { try activate(connection) }
        changed()
    }

    func rejectBinding(_ requestID: String) throws {
        guard let row = requests.firstIndex(where: { $0.id == requestID }),
              let connection = sessions.values.first(where: { $0.id == requestID && !$0.active }) else {
            throw Issue.message("绑定请求已结束。")
        }
        requests.remove(at: row)
        connection.pairing = false
        _ = connection.send(.declined)
        connection.channel.closeAfterSending()
        changed()
    }

    static func migrationBinding(_ left: String, _ a: String, _ right: String, _ b: String) -> String {
        let sides = [left + "." + a, right + "." + b].sorted()
        let bytes = Data((["bro-migrate-8"] + sides).joined(separator: "\n").utf8)
        return token(for: bytes)
    }

    /// 即使一端重复使用上一次的确认值，另一端的新随机数也会改变授权轮次。
    nonisolated static func membership(for invite: PeerInvitation, consent: String, owner: String, member: String) -> String {
        let fields = ["bro-join-8", invite.projectID, owner, member, invite.id, consent]
        return token(for: Data(fields.joined(separator: "\n").utf8))
    }

    nonisolated private static func token(for value: Data) -> String {
        let hex = SHA256.hash(data: value).prefix(16).map { String(format: "%02x", $0) }
        return [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]]
            .map { $0.joined() }.joined(separator: "-").uppercased()
    }

    func connect(target: PeerEndpoint, pairing: Bool) throws {
        let channel = try target.open()
        let link = PeerConnection(channel, target: target, pairing: pairing)
        // 旧地址可能正在等待系统重试。短时间未握手便轮换地址，核对绑定仍按原时限。
        if !pairing { link.expiry = Date().addingTimeInterval(3) }
        install(link)
        channel.start()
    }

    func install(_ link: PeerConnection) {
        let channel = link.channel
        sessions[channel.id] = link
        channel.onFrame = { [weak self, weak link] packet in
            guard let self, let link, self.sessions[link.channel.id] === link else { return }
            guard (link.active || packet.count <= 32_768), let frame = try? JSONDecoder().decode(PeerFrame.self, from: packet) else {
                link.channel.close()
                return
            }
            do { try self.receive(frame, on: link) }
            catch {
                if link.pairing { self.issue = "未能核对对方身份，请双方重新申请绑定。" }
                link.channel.close()
            }
        }
        channel.onClose = { [weak self, weak link] _ in
            guard let self, let link else { return }
            self.closed(link)
        }
        if link.incoming {
            let nonce = TeamCheck.newSecret(), salt = TeamCheck.newSecret()
            link.challenge = nonce
            link.commitment = salt
            link.send(.challenge(nonce, TeamClaim.commitment(salt)))
        }
    }

    private func closed(_ link: PeerConnection) {
        guard sessions.removeValue(forKey: link.channel.id) != nil else { return }
        requests.removeAll { $0.id == link.id }
        if let id = link.personID, direct[id] === link {
            direct[id] = nil
            cancelQueries(via: id)
            backoff(id)
        } else if let id = link.personID, !link.incoming && !link.pairing && direct[id] == nil {
            backoff(id)
        }
        if link.codeTicket != nil && !link.active && !link.incoming && link.codePin == nil {
            link.pairing = false
            if codeSearch?.attempt == link.id { codeSearch?.attempt = nil }
        }
        if link.pairing && !link.active && issue.isEmpty { issue = "绑定连接已关闭，请确认对方仍在附近。" }
        changed()
    }

    private func receive(_ frame: PeerFrame, on link: PeerConnection) throws {
        let invalid = Issue.message("设备身份或连接状态不一致。")
        if !link.active {
            guard link.expiry > Date(), let mine = card, let identity else { throw invalid }
            guard !link.checkingCode else { throw invalid }
            switch frame {
            case let .codeProof(ticket, pin, random, tag):
                try verifyCode(link, ticket: ticket, pin: pin, random: random, tag: tag)
            case let .codeAccepted(person, tag):
                guard !link.incoming, let auth = link.codeAuth, let target = link.target,
                      let nonce = link.challenge, let commitment = link.commitment,
                      person.valid, person.id != me.id, auth.accepts(tag, person: person),
                      ledger?.links[person.id].map({ $0.card.pin == target.pin }) ?? true,
                      bindingID(person.id) == nil, ledger?.reserved(person.id) == false,
                      codeSearch?.attempt == link.id else { throw invalid }
                link.codeAuth = nil
                link.codePin = target.pin
                link.target = PeerEndpoint(PeerCard(person: person, pin: target.pin, address: target.savedCard?.address ?? "", port: target.savedCard?.port ?? 0))
                link.challenge = nil
                codeSearch = nil
                try receive(.challenge(nonce, commitment), on: link)
            case .challenge(let nonce, let commitment):
                guard let target = link.target, link.signature == nil, nonce.count == 32,
                      commitment.count == 32, target.person.id != me.id else { throw invalid }
                if link.codeTicket != nil && link.codePin == nil {
                    try proveCode(link, nonce: nonce, commitment: commitment)
                    return
                }
                let transcript = PeerProof.transcript(nonce, target: target.person.id, pin: target.pin,
                                                      sender: me, port: mine.port, pairing: link.pairing)
                let proof = try identity.proof(for: transcript)
                link.expiry = Date().addingTimeInterval(16)
                link.signature = proof
                link.commitment = commitment
                let intro = link.pairing ? nil : ledger?.introduction(to: target.person.id, pin: target.pin)
                link.send(.proof(.init(person: me, port: mine.port, key: identity.publicKey,
                                       signature: proof, pairing: link.pairing, introduction: intro)))
            case .proof(let proof):
                guard link.incoming, link.remote == nil, let nonce = link.challenge, let salt = link.commitment,
                      proof.verifies(nonce, target: mine), proof.person.id != me.id, proof.pin != mine.pin,
                      let address = link.channel.peerAddress?.0 else { throw invalid }
                link.challenge = nil
                let peer = PeerCard(person: proof.person, pin: proof.pin, address: address, port: proof.port)
                guard peer.valid, !loopbackOnly || address == "127.0.0.1" else { throw invalid }
                if proof.pairing {
                    guard (link.codePin.map { $0 == peer.pin } ?? visible), requests.count < 10, bindingID(peer.person.id) == nil,
                          ledger?.reserved(peer.person.id) == false,
                          ledger?.links[peer.person.id].map({ $0.card.pin == peer.pin }) ?? true else { throw invalid }
                } else {
                    guard link.codePin == nil else { throw invalid }
                    if ledger?.uses(peer.person.id) != true, let intro = proof.introduction {
                        try commit(announce: false) { state in
                            guard state.projects.contains(where: { $0.id == intro.body.project.id }),
                                  state.merge(intro, from: peer.person.id, sourcePin: peer.pin),
                                  state.links[peer.person.id]?.card.pin == peer.pin, state.uses(peer.person.id)
                            else { throw invalid }
                        }
                    }
                    guard (ledger?.links[peer.person.id]?.card.pin == peer.pin && ledger?.uses(peer.person.id) == true)
                            || ledger?.acceptsLegacyPeer(peer.person.id, pin: peer.pin) == true else { throw invalid }
                }
                link.pairing = proof.pairing
                link.remote = peer
                guard link.send(.verified(me, mine.port, salt)) else { return }
                if proof.pairing {
                    try beginPairing(link, peer: peer, salt: salt, proof: proof.signature)
                } else { try activate(link) }
            case .verified(let person, let port, let salt):
                guard let target = link.target, link.remote == nil, let proof = link.signature,
                      person.id == target.person.id, salt.count == 32, link.commitment == TeamClaim.commitment(salt),
                      let address = link.channel.peerAddress?.0 ?? target.savedCard?.address else { throw invalid }
                let peer = PeerCard(person: person, pin: target.pin, address: address, port: port)
                guard peer.valid, !loopbackOnly || address == "127.0.0.1" else { throw invalid }
                link.remote = peer
                if link.pairing {
                    guard person == target.person else { throw invalid }
                    try beginPairing(link, peer: peer, salt: salt, proof: proof)
                } else { try activate(link) }
            case .confirm:
                guard link.pairing, !link.peerConfirmed, let request = requests.first(where: { $0.id == link.id }) else {
                    throw invalid
                }
                link.peerConfirmed = true
                if request.confirmed { try activate(link) }
            case .declined:
                guard link.pairing else { throw invalid }
                link.pairing = false
                issue = "对方没有接受这次绑定。"
                link.channel.close()
            default: throw invalid
            }
            return
        }
        guard let source = link.personID, direct[source] === link else { throw invalid }
        link.expiry = Date().addingTimeInterval(35)
        switch frame {
        case .directory(let update):
            try apply(update, from: source, on: link)
        case .delivered(let receipt):
            if link.receipt == receipt {
                link.receivedGenerations.merge(link.rosterReceipt, uniquingKeysWith: max)
                if ledger?.needsDelivery.contains(source) == true || !link.eventReceipt.isEmpty {
                    try commit(announce: false) { state in
                        state.needsDelivery.remove(source)
                        for key in link.eventReceipt { state.revocations?[key]?.pending.remove(source) }
                    }
                }
                if link.eventReceipt.count >= PeerMesh.batch || link.rosterReceipt.count == PeerMesh.rosterBatch {
                    sendDirectory(to: link)
                }
            }
            if ledger?.uses(source) != true { link.channel.closeAfterSending() }
        case .ask(let question):
            guard link.synchronized else { throw invalid }
            receiveQuestion(question, from: source)
        case .reply(let id, let response):
            receiveReply(id, response: response, from: source)
        case .sealedReply(let id, let ciphertext):
            receiveSealedReply(id, encrypted: ciphertext, from: source)
        case .review(let id): receiveReview(id, from: source)
        case .cancel(let id): receiveCancel(id, from: source)
        case .ping: link.send(.pong)
        case .pong: break
        default: throw invalid
        }
    }

    private func beginPairing(_ link: PeerConnection, peer: PeerCard, salt: Data, proof: Data) throws {
        if let other = sessions.values.first(where: { $0 !== link && $0.pairing && $0.personID == peer.person.id }) {
            // 同时点了申请时双方保留同一条连接，绝不沿用旧窗口上的确认。
            guard link.incoming != other.incoming, link.incoming == (me.id > peer.person.id) else {
                link.pairing = false
                link.channel.close()
                return
            }
            other.pairing = false
            other.channel.close()
        }
        link.expiry = Date().addingTimeInterval(120)
        link.pairingToken = Self.token(for: Data("bro-bind-8\n".utf8) + salt + proof)
        let viaCode = link.codePin != nil
        requests.append(.init(id: link.id, person: peer.person,
                              code: viaCode ? "" : TeamClaim.checkCode(salt: salt, proof: proof),
                              incoming: link.incoming, confirmed: false, viaCode: viaCode))
        if viaCode && !link.incoming { try acceptBinding(link.id, code: "") }
        changed()
    }

    private func activate(_ link: PeerConnection) throws {
        guard let peer = link.remote else { throw Issue.message("无法核对联系人。") }
        let id = peer.person.id
        if let old = direct[id], !link.pairing {
            guard old.incoming != link.incoming, link.incoming == (me.id > id) else {
                link.channel.close()
                return
            }
        }
        if link.pairing {
            guard let key = link.pairingToken, link.peerConfirmed,
                  ledger?.reserved(id) == false,
                  requests.contains(where: { $0.id == link.id && $0.confirmed }), bindingID(id) == nil else {
                throw Issue.message("需要双方确认同一组号码。")
            }
            try commit(announce: false) { state in
                state.links[id] = PeerLink(card: peer, bindingID: key)
                state.updatePerson(peer.person)
            }
        } else {
            try commit(announce: false) { state in
                if state.links[id]?.card.pin == peer.pin && state.uses(id) {
                    state.links[id]?.card = peer
                } else if state.acceptsLegacyPeer(id, pin: peer.pin) {
                    state.links[id] = PeerLink(card: peer, bindingID: nil)
                } else { throw Issue.message("设备身份已变化。") }
                state.updatePerson(peer.person)
            }
        }
        let old = direct[id]
        direct[id] = link
        if let old {
            cancelQueries(via: id)
            old.channel.close()
        }
        requests.removeAll { $0.id == link.id }
        link.active = true
        link.pairing = false
        link.expiry = Date().addingTimeInterval(35)
        retry[id] = nil
        nextAttempt[id] = nil
        updateNearby()
        sendDirectory(to: link)
        changed()
    }
}
