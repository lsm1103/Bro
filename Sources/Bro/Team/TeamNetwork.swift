import Foundation
import CryptoKit

extension TeamCoordinator {
    static func localAddress() -> String { LANAddress.localAddress() }

    func browse() {
        guard active, !browsing, !busy, local == nil else { return }
        clearIssue()
        let finder = LANDiscovery()
        discovery = finder
        browsing = true
        finder.onChange = { [weak self] in self?.nearby = $0 }
        finder.onNotice = { [weak self] in self?.issue = $0 }
        finder.onError = { [weak self] error in self?.stopBrowsing(); self?.issue = error }
        // 宿主可能直接销毁入口页，不会向客户端发送离开事件。
        Task { [weak self, weak finder] in
            try? await Task.sleep(for: .seconds(120))
            guard let self, let finder, self.discovery === finder else { return }
            self.stopBrowsing()
        }
        do { try finder.start() }
        catch { stopBrowsing(); issue = "无法发现团队，请粘贴完整邀请直接连接。" }
    }

    func stopBrowsing() {
        discovery?.stop()
        discovery = nil
        nearby = []
        browsing = false
    }

    func configureDiscovery() {
        guard let identity = settings, identity.isHost, let host, let hub else { return }
        if model?.usesBro == true {
            hub.setListing(nil)
            host.configureDiscovery(visible: visibility != .hidden, listing: nil)
            return
        }
        let listing = visibility == .listed && projects.contains(where: { $0.id == identity.teamID })
            ? LANListing(teamID: identity.teamID, name: identity.name, project: identity.project, pin: host.pin)
            : nil
        hub.setListing(listing)
        host.configureDiscovery(visible: visibility != .hidden, listing: listing)
        if visibility == .listed, listing == nil { issue = "项目名称过长，附近只能看到团队名。请使用一次性邀请。" }
    }

    func startHost(_ info: TeamLocalState) {
        guard let model, active else { return }
        status = "正在启动团队服务"
        do {
            let service = try LANHost(directory: model.store.directory)
            guard info.pin.isEmpty || info.pin == service.pin else {
                throw BroError.message("主机密钥已改变。请恢复原密钥，或解散旧团队后重新邀请。")
            }
            let router = TeamHub(team: info.identity, accounts: info.accounts, projects: info.directory(members: members))
            router.migrationOnly = model.usesBro
            hub = router
            host = service
            configureDiscovery()
            router.onLocal = { [weak self] in self?.process($0) }
            router.onPending = { [weak self] requests in
                self?.pending = requests
                if !requests.isEmpty { self?.model?.announce("有一位同事申请加入，请在团队页核对") }
            }
            router.onTokenUsed = { [weak self] in self?.cancelInvite() }
            router.onStore = { [weak self] accounts, projects in
                guard let self, var value = self.local, self.hostReady else { throw BroError.message("主机已停止。") }
                value.accounts = accounts
                value.acceptProjects(projects)
                try self.persist(value)
            }
            router.onIssue = { [weak self] in self?.issue = $0 }
            service.onReady = { [weak self, weak service] port in
                guard let self, let service, self.host === service else { return }
                guard self.change({ current in
                    current.address = Self.localAddress()
                    current.port = port
                    current.pin = service.pin
                    current.resume = true
                }) else { self.resetNetwork(); return }
                self.busy = false
                self.connected = true
                self.status = "团队服务运行中"
                self.refreshRoles()
                self.updatePublications()
            }
            service.onAccept = { [weak router] channel in router?.accept(channel) }
            service.onNotice = { [weak self] in self?.issue = $0 }
            service.onError = { [weak self, weak service] message in
                guard let self, self.host === service else { return }
                self.resetNetwork()
                self.status = "服务未启动"
                self.issue = message
            }
            let serviceName = model.usesBro ? "布洛迁移-" + info.identity.teamID : info.identity.name
            try service.start(name: serviceName, port: info.port, loopbackOnly: loopbackOnly)
        } catch {
            resetNetwork()
            status = "服务未启动"
            issue = error.localizedDescription
        }
    }

    func join(invite: String, displayName: String, service: LANService? = nil, address: String = "",
              policy: ProjectPolicy = ProjectPolicy(), broName: String = "") {
        guard active, !busy, local == nil else { return }
        guard broName.isEmpty || TeamCheck.line(broName, max: 24) else { issue = "布洛名字最多 24 字。"; return }
        guard TeamCheck.line(displayName, max: 24) else { issue = "请填写 1 至 24 字的单行显示名。"; return }
        do {
            let token = try TeamInvite.decode(invite)
            let endpoint = try Self.destination(address, token: token)
            let connection = try service.map { try LANChannel(service: $0, pin: token.pin) }
                ?? LANChannel(host: endpoint.0, port: endpoint.1, pin: token.pin)
            resetNetwork()
            clearIssue()
            let identity = TeamIdentity(teamID: token.teamID, name: "", project: "", memberID: "",
                                        displayName: displayName, isHost: false)
            let state = TeamLocalState(identity: identity, address: endpoint.0, port: endpoint.1, pin: token.pin,
                                       privateKey: Curve25519.Signing.PrivateKey().rawRepresentation, projectPolicy: policy,
                                       broName: broName.isEmpty ? nil : broName)
            attach(connection, info: state, inviteKey: token.secret)
        } catch { issue = error.localizedDescription }
    }

    func applyNearby(id: String, displayName: String, policy: ProjectPolicy = ProjectPolicy(), broName: String = "") {
        guard active, !busy, local == nil else { return }
        guard let service = nearby.first(where: { $0.id == id }), let listing = service.listing else {
            issue = "项目已不在附近，或需要一次性邀请。"
            return
        }
        do {
            let link = try LANChannel(service: service, pin: listing.pin)
            beginApplication(listing, link: link, displayName: displayName, policy: policy, broName: broName)
        } catch { issue = error.localizedDescription }
    }

    func beginApplication(_ listing: LANListing, link: LANChannel, displayName: String,
                          policy: ProjectPolicy = ProjectPolicy(), broName: String = "") {
        guard active, !busy, local == nil else { return }
        guard TeamCheck.line(displayName, max: 24), broName.isEmpty || TeamCheck.line(broName, max: 24) else {
            issue = "请填写显示名。显示名和布洛名字均为单行，最多 24 字。"
            return
        }
        resetNetwork()
        clearIssue()
        applyingTo = listing
        let identity = TeamIdentity(teamID: listing.teamID, name: listing.name, project: listing.project,
                                    memberID: "", displayName: displayName, isHost: false)
        let info = TeamLocalState(identity: identity, address: "", port: 0, pin: listing.pin,
                                  privateKey: Curve25519.Signing.PrivateKey().rawRepresentation, projectPolicy: policy,
                                  broName: broName.isEmpty ? nil : broName)
        attach(link, info: info, inviteKey: nil, listing: listing)
    }

    func confirmApplication(code: String) {
        guard busy, !connected, applyingTo != nil, !applicantConfirmed, !joinCode.isEmpty, code == joinCode,
              let channel else { issue = "核对号码已变更，请重新核对。"; return }
        guard channel.transmit(.confirmNearby) else { return abortConnection("未能发送确认，请重新申请。") }
        applicantConfirmed = true
        clearIssue()
        status = "等待管理员确认"
    }

    private static func destination(_ address: String, token: TeamInvite) throws -> (String, UInt16) {
        let input = address.trimmed
        if input.isEmpty { return (token.host, token.port) }
        let parts = input.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2 {
            guard let port = UInt16(parts[1]), port != 0 else { throw BroError.message("请填写有效的主机端口。") }
            return (String(parts[0]), port)
        }
        if input.hasPrefix("["), let end = input.firstIndex(of: "]") {
            let host = String(input[input.index(after: input.startIndex)..<end])
            let rest = input[input.index(after: end)...]
            if rest.isEmpty { return (host, token.port) }
            guard rest.first == ":", let port = UInt16(rest.dropFirst()), port > 0 else {
                throw BroError.message("主机地址的端口格式有误。")
            }
            return (host, port)
        }
        return (input, token.port)
    }

    func connectSaved(_ info: TeamLocalState, service: LANService? = nil) {
        lastAttemptWasDiscovery = service != nil
        guard active, let key = info.privateKey, key.count == 32 else {
            busy = false
            issue = "未找到此设备的原始身份，请重新加入。"
            return
        }
        do {
            let link = try service.map { try LANChannel(service: $0, pin: info.pin) }
                ?? LANChannel(host: info.address, port: info.port, pin: info.pin)
            attach(link, info: info, inviteKey: nil)
        } catch {
            busy = false
            issue = error.localizedDescription
        }
    }

    private func attach(_ link: LANChannel, info: TeamLocalState, inviteKey: Data?, listing: LANListing? = nil) {
        guard let rawKey = info.privateKey, let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawKey) else {
            busy = false
            issue = "无法建立本机设备身份。"
            return
        }
        channel = link
        lastSignal = Date()
        busy = true
        status = "正在验证团队服务"
        let identity = info.identity
        var didRespond = false
        var pairing: (challenge: Data, proof: Data)?
        link.onFrame = { [weak self, weak link] data in
            guard let self, let link, self.channel === link, self.active else { return }
            guard let message = try? JSONDecoder().decode(TeamFrame.self, from: data) else {
                return self.abortConnection("主机返回了无效数据。")
            }
            self.lastSignal = Date()
            switch message {
            case let .challenge(teamID, nonce):
                guard teamID == identity.teamID, nonce.count == 32, !self.connected, !didRespond else {
                    return self.abortConnection("团队身份与邀请不一致。")
                }
                didRespond = true
                if let listing {
                    guard link.peerAddress != nil else { return self.abortConnection("未能确认局域网地址，请使用邀请加入。") }
                    let bytes = TeamClaim.nearbyBytes(listing, challenge: nonce, name: identity.displayName)
                    guard let proof = try? key.signature(for: bytes) else { return self.abortConnection("签名失败。") }
                    pairing = (nonce, proof)
                    let claim = TeamClaim(name: identity.displayName, deviceKey: key.publicKey.rawRepresentation, proof: proof, multiProject: true)
                    if !link.transmit(.applyNearby(claim)) { self.abortConnection("申请未发送。") }
                    return
                }
                let id = inviteKey == nil ? identity.memberID : nil
                let bytes = TeamClaim.signedBytes(teamID: teamID, challenge: nonce, memberID: id, name: identity.displayName)
                guard let proof = try? key.signature(for: bytes) else { return self.abortConnection("无法验证本机身份。") }
                let claim = TeamClaim(memberID: id, name: identity.displayName,
                                      deviceKey: key.publicKey.rawRepresentation, proof: proof, invite: inviteKey, multiProject: true)
                if !link.transmit(.claim(claim)) { self.abortConnection("身份验证未完成。") }
            case .nearbyReview(let salt):
                guard let pair = pairing, listing != nil, !self.connected, self.joinCode.isEmpty,
                      salt.count == 32, TeamClaim.commitment(salt) == pair.challenge else {
                    return self.abortConnection("申请信息不匹配，请重新核对项目。")
                }
                pairing = nil
                self.joinCode = TeamClaim.checkCode(salt: salt, proof: pair.proof)
                self.status = "请与管理员核对号码"
            case .waiting(let code):
                guard !self.connected, didRespond, inviteKey != nil, self.joinCode.isEmpty,
                      code.count == 6, code.allSatisfy(\.isNumber) else { return self.abortConnection("入组核对码无效。") }
                self.joinCode = code
                self.status = "等待发起人核对"
            case .welcome(let joined):
                let validJoin: Bool
                if let listing {
                    validJoin = self.applicantConfirmed && !self.joinCode.isEmpty &&
                        joined.name == listing.name && joined.project == listing.project && link.peerAddress != nil
                } else {
                    validJoin = inviteKey != nil ? !self.joinCode.isEmpty :
                        joined.memberID == identity.memberID && joined.name == identity.name &&
                        (joined.project == identity.project || joined.project == identity.name || self.local?.projects != nil)
                }
                guard !self.connected, didRespond, !joined.isHost, joined.teamID == identity.teamID,
                      joined.displayName == identity.displayName, UUID(uuidString: joined.memberID) != nil,
                      TeamCheck.line(joined.project, max: 48), TeamCheck.line(joined.name, max: 24),
                      validJoin else {
                    return self.abortConnection("返回的成员身份不匹配，请重新加入。")
                }
                // 等待重连期间可能已经暂停、撤销或下架，不能用旧连接的快照覆盖新选择。
                var current = self.local ?? info
                if let address = link.peerAddress { (current.address, current.port) = address }
                current.identity = joined
                current.resume = true
                do { try self.persist(current) }
                catch { return self.abortConnection("本机未能保存入组信息。") }
                self.lastAttemptWasDiscovery = false
                self.busy = false
                self.connected = true
                self.issue = ""
                self.joinCode = ""
                self.applyingTo = nil
                self.applicantConfirmed = false
                self.status = "已连接团队"
                self.refreshRoles()
                self.updatePublications()
            case .refused(let message):
                self.abortConnection(message.singleLine.shortened(100))
            default:
                guard self.connected else { return self.abortConnection("设备身份未通过验证。") }
                self.process(message)
            }
        }
        link.onClose = { [weak self, weak link] error in
            guard let self, self.channel === link else { return }
            self.abortConnection(error.isEmpty ? "团队连接已断开。" : error, retry: self.local?.resume == true)
        }
        link.start()
        timeout = Task { [weak self, weak link] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                guard let self, let link, self.channel === link else { return }
                let limit: TimeInterval = self.connected ? 55 : (self.joinCode.isEmpty ? 20 : 130)
                if Date().timeIntervalSince(self.lastSignal) > limit {
                    self.abortConnection("团队连接超时。", retry: self.local?.resume == true)
                    return
                }
            }
        }
    }

    func abortConnection(_ message: String, retry shouldRetry: Bool = false) {
        resetNetwork()
        status = "未连接"
        issue = message
        guard shouldRetry, let local, active, !local.identity.isHost else { return }
        let expected = generation
        status = "等待主机恢复"
        // 先按 Bonjour 服务名查找主机的新地址，仍必须匹配最初固定的公钥和团队标识。
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard let self, self.generation == expected, !self.busy, let current = self.local else { return }
            if self.lastAttemptWasDiscovery {
                self.connectSaved(current)
                return
            }
            let browser = LANDiscovery()
            self.reconnectBrowser = browser
            browser.onChange = { [weak self] items in
                guard let self, self.generation == expected, !self.busy, !self.connected,
                      let found = items.first(where: { service in
                          if let listing = service.listing { return listing.teamID == local.identity.teamID && listing.pin == local.pin }
                          return service.name == local.identity.name || service.name == "布洛迁移-" + local.identity.teamID
                      }) else { return }
                self.reconnectBrowser?.stop()
                self.reconnectBrowser = nil
                self.connectSaved(local, service: found)
            }
            try? browser.start()
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard self.reconnectBrowser === browser, self.generation == expected, !self.busy, !self.connected else { return }
            browser.stop()
            self.reconnectBrowser = nil
            self.connectSaved(local)
        }
    }

    @discardableResult
    func outbound(_ frame: TeamFrame) -> Bool {
        guard connected else { return false }
        if let hub { hub.local(frame); return true }
        guard let channel, channel.transmit(frame) else { abortConnection("发送失败，团队连接已断开。", retry: true); return false }
        return true
    }
}
