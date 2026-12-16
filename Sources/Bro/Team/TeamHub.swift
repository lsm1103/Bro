import Foundation
import CryptoKit

@MainActor
extension LANChannel {
    @discardableResult
    func transmit(_ frame: TeamFrame) -> Bool {
        guard let bytes = try? JSONEncoder().encode(frame) else { return false }
        return send(bytes)
    }
}

/// 可信的局域网中转。成员身份一律来自已验证的通道。正文不写服务器日志和成员库。
@MainActor
final class TeamHub {
    private final class Peer {
        let channel: LANChannel
        let salt = TeamCheck.newSecret()
        lazy var nonce = TeamClaim.commitment(salt)
        var confirmed = false
        var memberID: String?
        var request: TeamJoinRequest?
        var candidate: TeamAccount?
        var lastSeen = Date()
        var deadline = Date().addingTimeInterval(12)

        init(_ channel: LANChannel) { self.channel = channel }
    }

    private struct Route {
        let from: String
        let to: String
        let role: String
        let revision: Int
        let deadline: Date
    }

    private let team: TeamIdentity
    private var accounts: [TeamAccount]
    private var members: [TeamMember]
    private var peers = [UUID: Peer]()
    private var token: TeamInvite?
    private var listing: LANListing?
    private var recentApplications: [Date] = []
    private var routes = [String: Route]()
    private var recent = [String: Date]()
    private var attempts = [String: [Date]]()
    private var heartbeat: Task<Void, Never>?
    private var lastPing = Date()

    var onLocal: ((TeamFrame) -> Void)?
    var onPending: (([TeamJoinRequest]) -> Void)?
    var onTokenUsed: (() -> Void)?
    var onStore: (([TeamAccount]) throws -> Void)?
    var onIssue: ((String) -> Void)?

    init(team: TeamIdentity, accounts: [TeamAccount]) {
        self.team = team
        self.accounts = accounts
        members = [.init(id: team.memberID, name: team.displayName, online: true, isHost: true, paused: false, roles: [])]
        members += accounts.map {
            .init(id: $0.id, name: $0.name, online: false, isHost: false, paused: false, roles: [], savedBroName: $0.broName)
        }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
                guard let self else { break }
                self.tick(Date())
            }
        }
    }

    func stop() {
        heartbeat?.cancel()
        heartbeat = nil
        let previous = Array(peers.values)
        peers.removeAll()
        routes.removeAll()
        token = nil
        for peer in previous {
            peer.channel.onClose = nil
            peer.channel.close()
        }
    }

    func setInvite(_ value: TeamInvite?) { token = value }

    func setListing(_ value: LANListing?) {
        guard listing != value else { return }
        listing = value
        for peer in Array(peers.values) where peer.request?.nearby == true {
            drop(peer, "项目已停止接受附近申请。请向管理员索取邀请。")
        }
    }

    func accept(_ channel: LANChannel) {
        let peer = Peer(channel)
        peers[channel.id] = peer
        channel.onFrame = { [weak self, weak peer] data in
            guard let self, let peer, self.peers[peer.channel.id] === peer else { return }
            guard data.count <= 128 * 1024, let message = try? JSONDecoder().decode(TeamFrame.self, from: data) else {
                return self.drop(peer)
            }
            peer.lastSeen = Date()
            if let id = peer.memberID {
                self.receive(message, from: id)
            } else if case .claim(let claim) = message, !peer.nonce.isEmpty, Date() < peer.deadline {
                self.authenticate(peer, claim)
            } else if case .applyNearby(let claim) = message, !peer.nonce.isEmpty, Date() < peer.deadline {
                self.applyNearby(peer, claim)
            } else if case .confirmNearby = message, let request = peer.request, request.nearby,
                      self.listing != nil, !peer.confirmed, Date() < peer.deadline {
                peer.confirmed = true
                if request.approved { self.decide(request.id, approve: true) }
            } else {
                self.drop(peer, "入组请求无效，请重新申请。")
            }
        }
        channel.onClose = { [weak self, weak peer] _ in
            guard let peer else { return }
            self?.drop(peer)
        }
        if !channel.transmit(.challenge(teamID: team.teamID, nonce: peer.nonce)) { drop(peer) }
    }

    private func applyNearby(_ peer: Peer, _ claim: TeamClaim) {
        let challenge = peer.nonce
        peer.nonce.removeAll()
        let now = Date()
        recentApplications.removeAll { now.timeIntervalSince($0) > 60 }
        guard let listing, listing.teamID == team.teamID, listing.name == team.name,
              listing.project == team.project, claim.memberID == nil, claim.invite == nil,
              TeamCheck.line(claim.name, max: 24), claim.deviceKey.count == 32, claim.proof.count == 64,
              recentApplications.count < 12, peers.values.filter({ $0.request?.nearby == true }).count < 4,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: claim.deviceKey),
              key.isValidSignature(claim.proof, for: TeamClaim.nearbyBytes(listing, challenge: challenge, name: claim.name))
        else { return drop(peer, "暂时无法申请，请稍后重试或向管理员索取邀请。") }
        recentApplications.append(now)
        let code = TeamClaim.checkCode(salt: peer.salt, proof: claim.proof)
        peer.request = TeamJoinRequest(id: UUID().uuidString, name: claim.name, code: code, nearby: true)
        peer.candidate = TeamAccount(id: UUID().uuidString, name: claim.name, key: claim.deviceKey)
        peer.deadline = now.addingTimeInterval(120)
        guard peer.channel.transmit(.nearbyReview(salt: peer.salt)) else { return drop(peer) }
        notifyPending()
    }

    private func authenticate(_ peer: Peer, _ claim: TeamClaim) {
        let nonce = peer.nonce
        peer.nonce.removeAll()
        let fail = "身份验证未通过。请确认设备仍在团队中，或重新索取有效邀请。"
        guard TeamCheck.line(claim.name, max: 24), claim.deviceKey.count == 32, claim.proof.count == 64,
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: claim.deviceKey),
              key.isValidSignature(claim.proof, for: TeamClaim.signedBytes(teamID: team.teamID, challenge: nonce,
                                                                       memberID: claim.memberID, name: claim.name)) else {
            return drop(peer, fail)
        }
        if let id = claim.memberID {
            guard claim.invite == nil, let account = accounts.first(where: { $0.id == id }),
                  account.key == claim.deviceKey, account.name == claim.name else { return drop(peer, fail) }
            if let old = connection(id) { drop(old, "此设备已重新连接。") }
            admit(peer, account)
        } else {
            guard let token, token.expiry > Date(), token.teamID == team.teamID, claim.invite == token.secret else {
                return drop(peer, fail)
            }
            guard accounts.count < 15, !members.contains(where: { $0.name.caseInsensitiveCompare(claim.name) == .orderedSame }),
                  !accounts.contains(where: { $0.key == claim.deviceKey }),
                  !peers.values.contains(where: { $0.request?.nearby == false }) else {
                return drop(peer, "显示名已被使用、设备已加入或已有申请待处理，请联系发起人。")
            }
            self.token = nil
            onTokenUsed?()
            let request = TeamJoinRequest(id: UUID().uuidString, name: claim.name, code: String(format: "%06d", Int.random(in: 0..<1_000_000)))
            peer.request = request
            peer.candidate = TeamAccount(id: UUID().uuidString, name: claim.name, key: claim.deviceKey)
            peer.deadline = Date().addingTimeInterval(120)
            guard peer.channel.transmit(.waiting(code: request.code)) else { return drop(peer) }
            notifyPending()
        }
    }

    func decide(_ requestID: String, approve: Bool) {
        guard let peer = peers.values.first(where: { $0.request?.id == requestID }),
              let account = peer.candidate else { return }
        guard approve, peer.deadline > Date() else { return drop(peer, "申请未通过或已经过期。") }
        if peer.request?.nearby == true {
            guard listing != nil else { return drop(peer, "管理员已关闭申请。") }
            if !peer.confirmed {
                peer.request?.approved = true
                notifyPending()
                return
            }
        }
        guard accounts.count < 15,
              !members.contains(where: { $0.name.caseInsensitiveCompare(account.name) == .orderedSame }),
              !accounts.contains(where: { $0.key == account.key }) else {
            return drop(peer, "项目已满、显示名已被使用或此设备已加入。请联系管理员。")
        }
        guard save(accounts + [account]) else { return drop(peer, "主机无法保存成员，本次未加入。") }
        members.append(.init(id: account.id, name: account.name, online: false, isHost: false, paused: false, roles: []))
        admit(peer, account)
    }

    private func save(_ updated: [TeamAccount]) -> Bool {
        do {
            guard let onStore else { return false }
            try onStore(updated)
            accounts = updated
            return true
        } catch {
            onIssue?("成员变更未保存，请检查本机磁盘后重试。")
            return false
        }
    }

    private func admit(_ peer: Peer, _ account: TeamAccount) {
        guard let index = members.firstIndex(where: { $0.id == account.id }) else { return drop(peer) }
        var mine = team
        mine.isHost = false
        mine.memberID = account.id
        mine.displayName = account.name
        peer.memberID = account.id
        peer.request = nil
        peer.candidate = nil
        peer.lastSeen = Date()
        members[index].online = true
        members[index].roles = []
        notifyPending()
        guard peer.channel.transmit(.welcome(mine)) else { return drop(peer) }
        roster()
    }

    private func notifyPending() { onPending?(peers.values.compactMap(\.request)) }

    private func drop(_ peer: Peer, _ message: String? = nil) {
        guard peers.removeValue(forKey: peer.channel.id) != nil else { return }
        peer.channel.onClose = nil
        if let message, peer.channel.transmit(.refused(message)) { peer.channel.closeAfterSending() }
        else { peer.channel.close() }
        if peer.request != nil { notifyPending() }
        if let id = peer.memberID {
            if let index = members.firstIndex(where: { $0.id == id }) { members[index].online = false }
            abandon(id)
            roster()
        }
    }

    func remove(_ id: String) {
        guard id != team.memberID, accounts.contains(where: { $0.id == id }),
              save(accounts.filter { $0.id != id }) else { return }
        members.removeAll { $0.id == id }
        if let peer = connection(id) { drop(peer, "此设备已退出团队，旧身份已失效。") }
        else { abandon(id); roster() }
    }

    private func connection(_ id: String) -> Peer? { peers.values.first { $0.memberID == id } }

    private func roster() {
        let data = TeamFrame.roster(members)
        onLocal?(data)
        for peer in Array(peers.values) where peer.memberID != nil {
            if !peer.channel.transmit(data) { drop(peer); return }
        }
    }

    @discardableResult
    private func send(_ frame: TeamFrame, to id: String) -> Bool {
        if id == team.memberID { onLocal?(frame); return true }
        guard let peer = connection(id) else { return false }
        if !peer.channel.transmit(frame) { drop(peer); return false }
        return true
    }

    private func canReceive(_ id: String, role: String, revision: Int) -> Bool {
        members.contains { member in
            member.id == id && member.online && !member.paused &&
            member.roles.contains { $0.id == role && $0.revision == revision }
        }
    }

    func local(_ frame: TeamFrame) { receive(frame, from: team.memberID) }

    private func receive(_ frame: TeamFrame, from sender: String) {
        guard let index = members.firstIndex(where: { $0.id == sender && $0.online }) else { return }
        switch frame {
        case .publish(let roles, let paused):
            guard TeamCheck.valid(roles) else { return }
            // 重启后离线同事仍显示上次设置的昵称，已发布角色须本人上线后再提供。
            if let contact = roles.first(where: \.isContact) {
                if let position = accounts.firstIndex(where: { $0.id == sender }),
                   accounts[position].broName != contact.broName {
                    var updated = accounts
                    updated[position].broName = contact.broName
                    _ = save(updated)
                }
                members[index].savedBroName = contact.broName
            }
            members[index].roles = roles
            members[index].paused = paused
            for (id, route) in routes where route.to == sender && !canReceive(sender, role: route.role, revision: route.revision) {
                finish(id, .init(status: .unavailable), cancel: true)
            }
            roster()
        case let .ask(id, project, target, role, revision, question):
            guard UUID(uuidString: id) != nil, id.utf8.count == 36, TeamCheck.question(question) else { return }
            guard routes[id] == nil else { return }
            let now = Date()
            let rate = (attempts[sender] ?? []).filter { now.timeIntervalSince($0) < 60 }
            guard project == team.project, sender != target, rate.count < 24, recent[id] == nil,
                  routes.values.filter({ $0.from == sender }).count < 4,
                  canReceive(target, role: role, revision: revision) else {
                send(.reply(id, TeamResponse(status: .unavailable)), to: sender)
                return
            }
            attempts[sender] = rate + [now]
            recent[id] = now
            routes[id] = Route(from: sender, to: target, role: role, revision: revision, deadline: now.addingTimeInterval(150))
            let inquiry = TeamInquiry(id: id, teamID: team.teamID, project: team.project, requesterID: sender,
                                      requesterName: members[index].name, roleID: role, question: question)
            if !send(.deliver(inquiry, revision: revision), to: target) { finish(id, .init(status: .unavailable)) }
        case .review(let id):
            if let route = routes[id], route.to == sender { send(.review(id), to: route.from) }
        case .reply(let id, let reply):
            guard let route = routes[id], route.to == sender else { return }
            guard reply.valid, route.deadline > Date(), canReceive(sender, role: route.role, revision: route.revision) else {
                finish(id, .init(status: .unavailable))
                return
            }
            finish(id, reply.status == .answered ? reply : .init(status: reply.status))
        case .cancel(let id):
            if routes[id]?.from == sender { finish(id, .init(status: .cancelled), cancel: true) }
        case .leave: remove(sender)
        case .pong: break
        default: if let peer = connection(sender) { drop(peer) }
        }
    }

    private func finish(_ id: String, _ reply: TeamResponse, cancel: Bool = false) {
        guard let route = routes.removeValue(forKey: id) else { return }
        if cancel { send(.cancel(id), to: route.to) }
        send(.reply(id, reply), to: route.from)
    }

    private func abandon(_ member: String) {
        for (id, route) in routes where route.from == member || route.to == member {
            finish(id, .init(status: .unavailable), cancel: true)
        }
    }

    func tick(_ now: Date) {
        let ping = now.timeIntervalSince(lastPing) > 12
        if ping { lastPing = now }
        for peer in Array(peers.values) {
            if let member = peer.memberID {
                if now.timeIntervalSince(peer.lastSeen) > 48 { drop(peer) }
                else if ping { send(.ping, to: member) }
            } else if peer.deadline < now { drop(peer, "申请已超时，请重新申请。") }
        }
        for (id, route) in routes where route.deadline < now {
            finish(id, .init(status: .cancelled), cancel: true)
        }
        if let token, token.expiry <= now { self.token = nil; onTokenUsed?() }
        recent = recent.filter { now.timeIntervalSince($0.value) < 600 }
    }
}
