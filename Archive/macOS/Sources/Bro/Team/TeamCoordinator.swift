import Foundation
import Combine
import BroStorage

/// 每个布洛工作区只有一个网络入口，插件与原生会话都通过这个对象访问团队。
@MainActor
final class TeamCoordinator: ObservableObject {
    let desk = TeamAnswerDesk()
    weak var model: WorkspaceModel?
    @Published var local: TeamLocalState?
    @Published var members: [TeamMember] = []
    @Published var pending: [TeamJoinRequest] = []
    @Published var nearby: [LANService] = []
    @Published var connected = false
    @Published var busy = false
    @Published var browsing = false
    @Published var status = ""
    @Published var issue = ""
    @Published var invite = ""
    @Published var inviteExpiry: Date?
    @Published var joinCode = ""
    @Published var applyingTo: LANListing?
    @Published var applicantConfirmed = false
    var settings: TeamIdentity? { local?.identity }
    var storageFailed = false
    var published: Set<String> { published(in: defaultProject) }
    var paused: Bool { local?.paused ?? false }
    var autoConsult: Bool { automaticallyConsults(defaultProject) }
    var policy: ProjectPolicy { policy(for: defaultProject) }
    var visibility: GroupVisibility { local?.groupVisibility ?? .invitation }
    var broName: String { local?.effectiveName ?? "" }

    func setBroName(_ raw: String) throws {
        guard raw.isEmpty || TeamCheck.line(raw, max: 24) else {
            throw BroError.message("布洛名字请用 1 至 24 个字，留空使用默认名字。")
        }
        guard change({ $0.broName = raw.isEmpty ? nil : raw }) else {
            throw BroError.message("未能保存名字，请先加入项目组。")
        }
        updatePublications()
    }

    func setVisibility(_ value: GroupVisibility) throws {
        guard settings?.isHost == true else { throw BroError.message("只有本机管理员可以设置项目组的可见范围。") }
        guard value != .listed || projects.contains(where: { $0.id == settings?.teamID }) else {
            throw BroError.message("原入组项目已停止协作。当前团队可以仅显示团队名或隐藏。")
        }
        guard change({ $0.visibility = value }) else { throw BroError.message("可见范围未保存。") }
        configureDiscovery()
    }
    func usesProjectPolicy(_ id: String, project: String? = nil) -> Bool {
        id == TeamRole.contactID || preferences(for: project ?? defaultProject)?.projectRoles.contains(id) == true
    }
    func setPolicy(_ policy: ProjectPolicy, project: String? = nil) throws {
        guard policy.purpose.count <= 600, policy.purpose.utf8.count <= 3600,
              !policy.purpose.contains("\0") else { throw BroError.message("项目职责请控制在 600 字内。") }
        guard changeProject(project ?? defaultProject, { $0.policy = policy }) else { throw BroError.message("请先加入团队。") }
        desk.revalidate()
        updatePublications()
    }
    var endpoint: String {
        guard let info = local, info.port > 0 else { return "" }
        let address = info.identity.isHost ? Self.localAddress() : info.address
        return address.contains(":") ? "[\(address)]:\(info.port)" : "\(address):\(info.port)"
    }
    var active: Bool { model?.isDemo == false }
    var host: LANHost?
    var hub: TeamHub?
    var channel: LANChannel?
    var discovery: LANDiscovery?
    var reconnectBrowser: LANDiscovery?
    var retry: Task<Void, Never>?
    var timeout: Task<Void, Never>?
    var lastSignal = Date()
    var waiting = [String: Outgoing]()
    var loopbackOnly = false
    var lastAttemptWasDiscovery = false
    var generation = UUID()
    var hostReady: Bool { connected && settings?.isHost == true }

    func clearIssue() { issue = "" }

    func bind(_ model: WorkspaceModel) {
        self.model = model
        storageFailed = false
        local = nil
        members = []
        issue = ""
        status = ""
        desk.mayAnswer = { [weak self] team, project, person, role in
            guard let self, self.connected, !self.paused, let local = self.local,
                  local.identity.teamID == team, self.allows(person, in: project),
                  person != local.identity.memberID, self.members.contains(where: { $0.id == person }) else { return false }
            if role == TeamRole.contactID { return self.active && self.publishedDirectory.contains(where: \.isContact) }
            guard let agent = self.model?.agents.first(where: { $0.id == role && $0.isMine && $0.enabled }) else { return false }
            return self.active && self.preferences(for: project)?.publications[role] == agent.revision
        }
        desk.onReview = { [weak self] id in
            guard let self else { return }
            self.outbound(.review(id))
            self.model?.announce("有一条团队咨询等你确认，请查看「收到的咨询」")
        }
        desk.bind(model)
        guard active else { return }
        do {
            local = try model.store.get(TeamLocalState.self, from: .settings, id: TeamLocalState.key)
            if let local {
                members = fallbackMembers(local)
                if local.resume && !model.usesBro { start() } else { status = "已停止" }
            }
        } catch { storageFailed = true; issue = "团队设置读取失败。请检查个人工作区，原有设置未更改。" }
    }

    private func fallbackMembers(_ info: TeamLocalState) -> [TeamMember] {
        let me = info.identity
        return [TeamMember(id: me.memberID, name: me.displayName, online: false, isHost: me.isHost,
                           paused: info.paused, roles: publishedDirectory)] + info.accounts.map {
            TeamMember(id: $0.id, name: $0.name, online: false, isHost: false, paused: false, roles: [], savedBroName: $0.broName)
        }
    }

    func persist(_ info: TeamLocalState) throws {
        guard let model, !model.isDemo else { throw BroError.message("请先切换到我的工作区。") }
        let added = info.projects?.map(\.name) ?? (info.identity.isHost ? [info.identity.project] : [])
        let newProjects = added.filter { !model.projects.contains($0) }
        try model.store.transaction {
            try model.store.put(info, in: .settings, id: TeamLocalState.key)
            for name in newProjects {
                try model.store.put(ProjectRecord(name: name), in: .projects, id: name)
            }
        }
        if !newProjects.isEmpty { model.projects.append(contentsOf: newProjects) }
        let before = projects
        local = info
        if before != projects {
            pruneAuthorizations(previous: before)
            model.objectWillChange.send()
        }
    }

    @discardableResult
    func change(_ work: (inout TeamLocalState) -> Void) -> Bool {
        guard var state = local, active else { return false }
        work(&state)
        do { try persist(state); return true }
        catch { issue = "团队设置未保存，已中止此次更改。"; return false }
    }

    func create(name: String, project: String, displayName: String, policy: ProjectPolicy = ProjectPolicy(),
                broName: String = "", visibility: GroupVisibility = .listed) {
        guard active, !busy, !storageFailed, local == nil else { return }
        guard broName.isEmpty || TeamCheck.line(broName, max: 24) else { issue = "布洛名字最多 24 字。"; return }
        guard TeamCheck.line(name, max: 24), name.utf8.count <= 63,
              TeamCheck.line(project, max: 48), project.utf8.count <= 240, TeamCheck.line(displayName, max: 24) else {
            issue = "请填写单行团队名、项目名和显示名。团队名最多 24 字、63 字节。"
            return
        }
        stopBrowsing()
        let identity = TeamIdentity(teamID: UUID().uuidString, name: name, project: project,
                                    memberID: UUID().uuidString, displayName: displayName, isHost: true)
        var state = TeamLocalState(identity: identity, address: Self.localAddress(), port: 0, pin: "",
                                   projectPolicy: policy, broName: broName.isEmpty ? nil : broName, visibility: visibility)
        state.projects = [.original(identity, members: [])]
        do {
            try persist(state)
            members = fallbackMembers(state)
            start()
        } catch { issue = "无法在个人工作区创建团队，请检查存储空间。" }
    }

    func start() {
        guard active, !busy, !connected, let info = local else { return }
        resetNetwork()
        lastAttemptWasDiscovery = false
        busy = true
        clearIssue()
        if info.identity.isHost {
            startHost(info)
        } else {
            connectSaved(info)
        }
    }

    func stop() {
        if local != nil { change { $0.resume = false } }
        resetNetwork()
        status = settings == nil ? "" : "已停止"
    }

    func resetNetwork() {
        generation = UUID()
        retry?.cancel()
        retry = nil
        timeout?.cancel()
        timeout = nil
        stopBrowsing()
        reconnectBrowser?.stop()
        reconnectBrowser = nil
        hub?.stop()
        hub = nil
        host?.stop()
        host = nil
        channel?.onClose = nil
        channel?.close()
        channel = nil
        cancelInvite()
        pending = []
        joinCode = ""
        applyingTo = nil
        applicantConfirmed = false
        busy = false
        connected = false
        if model?.usesBro != true { desk.cancelAll() }
        for id in Array(waiting.keys) { resolve(id, reply: .init(status: .unavailable)) }
        members = members.map { var value = $0; value.online = false; return value }
        model?.objectWillChange.send()
    }

    func leave() {
        guard let model, let info = local, active else { return }
        do {
            try model.store.delete(from: .settings, id: TeamLocalState.key)
        } catch { issue = "移除本机团队设置失败，请重试。"; return }
        if !info.identity.isHost, let active = channel, connected {
            channel = nil
            active.onClose = nil
            active.transmit(.leave)
            active.closeAfterSending()
        }
        resetNetwork()
        for rule in desk.rules where rule.teamID == info.identity.teamID && rule.revokedAt == nil { desk.revoke(rule.id) }
        desk.revokeShares(teamID: info.identity.teamID)
        model.memberProject = nil
        model.memberEditor = nil
        local = nil
        members = []
        issue = ""
        status = ""
        model.announce(info.identity.isHost ? "团队已解散，本机记录保留" : "已移除此设备的团队身份，本机记录保留")
    }

    func makeInvite() {
        guard hostReady, let info = local, let hub, pending.isEmpty else { return }
        let token = TeamInvite(teamID: info.identity.teamID, host: Self.localAddress(), port: info.port,
                               pin: info.pin, secret: TeamCheck.newSecret(), expiry: Date().addingTimeInterval(600))
        do {
            invite = try token.encoded()
            inviteExpiry = token.expiry
            hub.setInvite(token)
        } catch { issue = "生成邀请失败，请重试。" }
    }

    /// 切换网络后再次复制时，旧地址不再有效。两端使用同一份、仍未被消费的邀请。
    func invitationForClipboard() -> String? {
        guard hostReady, pending.isEmpty, let info = local else { return nil }
        if let existing = try? TeamInvite.decode(invite), existing.host == Self.localAddress(),
           existing.teamID == info.identity.teamID, existing.pin == info.pin, existing.port == info.port {
            return invite
        }
        cancelInvite()
        makeInvite()
        return invite.isEmpty ? nil : invite
    }

    func cancelInvite() {
        hub?.setInvite(nil)
        invite = ""
        inviteExpiry = nil
    }

    func decide(_ id: String, approve: Bool, projectID: String? = nil) {
        if hostReady { hub?.decide(id, approve: approve, projectID: projectID) }
    }
    func remove(_ id: String) { if hostReady { hub?.remove(id) } }

    var ownRoles: [TeamRole] {
        guard let local, let model, !model.isDemo else { return [] }
        let options = projects.map { ($0.id, local.preferences(for: $0)) }
        return model.agents.compactMap { agent in
            guard agent.isMine, agent.enabled else { return nil }
            var access: [String: Bool] = [:]
            for (id, value) in options where value.publications[agent.id] == agent.revision {
                access[id] = value.projectRoles.contains(agent.id) ? value.policy.work == .automatic : true
            }
            guard !access.isEmpty else { return nil }
            return TeamRole(id: agent.id, role: agent.role.trimmed, summary: String(agent.summary.singleLine.prefix(240)),
                            revision: agent.revision, allowsProjectAI: access[local.identity.teamID] ?? access.values.first,
                            projectAccess: local.projects == nil ? nil : access)
        }
    }

    var publishedDirectory: [TeamRole] {
        if let model, model.usesBro {
            var marker = TeamRole.contact
            marker.transfer = model.bro.network.card
            marker.broName = local?.broName
            marker.allowsProjectAI = false
            return [marker]
        }
        let roles = ownRoles
        var contact = TeamRole.contact
        contact.broName = local?.broName
        contact.allowsProjectAI = policy.work == .automatic
        contact.summary = "本项目 · " + policy.work.title
        if let local, local.projects != nil {
            contact.projectAccess = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, local.preferences(for: $0).policy.work == .automatic) })
        }
        return roles.count < 16 ? roles + [contact] : roles
    }

    func publish(_ roleID: String, enabled: Bool, projectScope: Bool = false, project: String? = nil) {
        let name = project ?? defaultProject
        guard let role = model?.agents.first(where: { $0.id == roleID && $0.isMine }),
              role.enabled || !enabled else { issue = "请选择自己已启用的角色。"; return }
        let item = TeamRole(id: role.id, role: role.role.trimmed, summary: String(role.summary.singleLine.prefix(240)), revision: role.revision)
        if enabled && !ownRoles.contains(where: { $0.id == roleID }) && ownRoles.count >= 15 {
            issue = "名额已满。每人保留一个项目问答入口，另可发布 15 个角色。"
            return
        }
        if enabled && !TeamCheck.valid(ownRoles.filter { $0.id != roleID } + [item]) {
            issue = "角色名称请控制在 48 字内，每人最多另发 15 个角色。"
            return
        }
        guard changeProject(name, {
            $0.publications[roleID] = enabled ? role.revision : nil
            if enabled && projectScope { $0.projectRoles.insert(roleID) } else { $0.projectRoles.remove(roleID) }
        }) else { return }
        if !enabled { revoke(role: roleID, project: name) }
        updatePublications()
    }

    private func revoke(role: String, project: String) {
        for rule in desk.rules where rule.teamID == settings?.teamID && rule.project == project &&
            rule.roleID == role && rule.revokedAt == nil { desk.revoke(rule.id) }
    }

    func refreshRoles() {
        if model?.usesBro == true { desk.revalidate(); return }
        guard let local, let model else { return }
        for group in projects {
            let old = local.preferences(for: group).publications
            let valid = old.filter { id, rev in model.agents.contains { $0.id == id && $0.isMine && $0.enabled && $0.revision == rev } }
            if valid != old {
                guard changeProject(group.name, { $0.publications = valid; $0.projectRoles.formIntersection(valid.keys) })
                    else { resetNetwork(); return }
                for id in old.keys where valid[id] == nil { revoke(role: id, project: group.name) }
                updatePublications()
            }
        }
        desk.revalidate()
    }

    func setPaused(_ value: Bool) {
        if change({ $0.paused = value }) { updatePublications() }
    }

    func setAutoConsult(_ enabled: Bool, project: String? = nil) {
        if changeProject(project ?? defaultProject, { $0.autoConsult = enabled }) { model?.objectWillChange.send() }
    }

    func updatePublications() {
        desk.revalidate()
        if connected { outbound(.publish(roles: publishedDirectory, paused: paused)) }
    }

    func ask(memberID: String, roleID: String, project: String? = nil) {
        let name = project ?? defaultProject
        guard let model, let info = identity(for: name), connected,
              let member = participants(in: name).first(where: { $0.id == memberID && $0.online && !$0.paused && $0.id != info.memberID }),
              member.roles.contains(where: { $0.id == roleID }) else {
            issue = "该角色已下架、暂停或离线。"
            return
        }
        if model.session.project != info.project || model.isRunning {
            model.newSession(project: info.project)
        }
        guard model.session.project == info.project, !model.isRunning else { return }
        model.updateSession(model.session.id) {
            let id = remoteID(memberID, roleID, project: name)
            $0.targetIDs = [id]
            $0.excludedIDs.removeAll { $0 == id }
            $0.mode = .direct
        }
        model.page = .chat
    }
}
