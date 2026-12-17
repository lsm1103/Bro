import Combine
import Foundation
import BroStorage
import BroACP

/// 个人身份、联系人与项目只有一份。插件和原生窗口均通过此对象操作同一个工作区。
@MainActor
final class BroDirectory: ObservableObject {
    weak var model: WorkspaceModel?
    @Published private(set) var network = PeerNetwork()
    @Published private(set) var ready = false
    @Published var settings = BroPreferences()
    @Published var error = ""
    private var updates: AnyCancellable?
    var importingMemory = false
    var migrating = false
    private var announcedCard: PeerCard?
    private var synchronizing = false
    var closingBridge: Task<Void, Never>?
    var localOnly = false
    var intents: [String: Task<Void, Never>] = [:]
    var waitingForRoute: [String: TeamInquiry] = [:]
    var enabled: Bool { model?.usesBro == true && model?.isDemo == false }
    var myID: String { network.me.id }
    var name: String { network.me.name }
    var broName: String { network.me.broName }
    var visible: Bool { network.visible }
    var paused: Bool { settings.paused }
    var issue: String { error.isEmpty ? network.issue : error }
    var busy: Bool { importingMemory || network.hasPendingWork || !intents.isEmpty || model?.team.desk.inbox.contains { $0.finishedAt == nil } == true }

    /// 旧配对在对端未升级时保留为离线联系人；从未把同一项目的其他成员自动变成联系人。
    var contacts: [PeerPerson] {
        var result = network.contacts
        if !settings.migrationDone, let old = model?.team.local {
            let paired = old.identity.isHost
                ? old.accounts.map { PeerPerson(id: $0.id, name: $0.name, broName: Self.alias($0.broName, $0.name)) }
                : model?.team.members.filter(\.isHost).map(Self.person) ?? []
            let known = Set(result.map(\.id)).union(settings.migratedContacts)
            result += paired.filter { !known.contains($0.id) && $0.id != myID }
        }
        return result
    }

    var projects: [BroProject] {
        network.projects.compactMap { p in
            guard let link = settings.links[p.id], p.ownerID == link.owner,
                  let myKey = p.memberships[myID], myKey == link.memberships[myID] else { return nil }
            return BroProject(id: p.id, name: link.name, ownerID: p.ownerID, revision: p.revision,
                              members: p.members, policy: link.policy, autoConsult: link.autoConsult,
                              mine: p.ownerID == myID, authority: link.authority)
        }
    }

    func project(named name: String) -> BroProject? { projects.first { $0.name == name } }

    func online(_ id: String, project name: String? = nil) -> Bool {
        if let name {
            guard let p = project(named: name) else { return false }
            return network.isOnline(id, projectID: p.id)
        }
        return network.isOnline(id)
    }

    func value(_ field: BroField) -> String {
        field.live ? field.currentValue() : settings.grants[field.rawValue]?.value ?? ""
    }

    func audience(_ field: BroField) -> String { settings.grants[field.rawValue]?.audience ?? "none" }

    func recipients(_ field: BroField) -> Set<String> {
        Set((settings.grants[field.rawValue]?.recipients ?? [:]).compactMap {
            network.bindingID($0.key) == $0.value ? $0.key : nil
        })
    }

    func allows(_ field: BroField, to peer: String) -> Bool {
        guard ready, network.bindingID(peer) != nil, !paused, let grant = settings.grants[field.rawValue] else { return false }
        return (grant.audience == "all" || (grant.audience == "selected" && recipients(field).contains(peer))) &&
            (field.live || !grant.value.trimmed.isEmpty)
    }

    func bind(_ model: WorkspaceModel, loopback: Bool) {
        shutdown()
        self.model = model
        localOnly = loopback
        settings = BroPreferences()
        error = ""
        network = PeerNetwork()
        guard enabled else { return }
        network.onChange = { [weak self] in self?.changed() }
        network.onInquiry = { [weak self] inquiry, automatic in self?.receive(inquiry, automatic: automatic) }
        network.onCancel = { [weak self] id in self?.cancel(id) }
        updates = network.objectWillChange.sink { [weak self] in
            self?.objectWillChange.send()
            self?.model?.objectWillChange.send()
        }
        model.team.desk.mayAnswer = { [weak self] authority, project, sender, role in
            guard let self, self.ready, !self.paused, role == TeamRole.contactID,
                  let group = self.project(named: project), group.authority == authority,
                  sender != self.myID, group.includes(sender) else { return false }
            return self.online(sender, project: project)
        }
        model.team.desk.onReview = { [weak self] id in
            self?.network.review(id)
            InquiryNotifications.shared.post(id)
            self?.model?.announce("有一条咨询等你确认，请查看「收到的咨询」")
        }
        do {
            guard !model.team.storageFailed else { throw BroError.message("旧版身份无法读取，已暂停迁移。") }
            let saved = try model.store.get(BroPreferences.self, from: .settings, id: BroPreferences.storageKey)
            let old = model.team.local
            let ledger = try model.store.get(PeerLedger.self, from: .settings, id: PeerLedger.storageKey)
            guard saved == nil || ledger != nil else { throw BroError.message("联系人资料不完整，已暂停连接。请恢复原有工作区。") }
            settings = saved ?? BroPreferences(paused: old?.paused ?? false, running: old?.resume ?? true)
            guard let display = ledger?.me.name ?? old?.identity.displayName else { return }
            try configure(name: display, alias: ledger?.me.broName ?? Self.alias(old?.broName, display), visible: false)
        } catch { fail(error) }
    }

    func configure(name: String, alias: String, visible: Bool) throws {
        guard let model, enabled, !model.team.storageFailed else { throw BroError.message("请切换到个人工作区。") }
        let legacy = model.team.local
        let id = legacy?.identity.memberID
        try network.configure(store: model.store, id: id, name: name, broName: alias, visible: visible, loopbackOnly: localOnly)
        guard (settings.owner.isEmpty || settings.owner == myID), (id == nil || id == myID) else {
            throw BroError.message("本人身份与存储的授权不一致，已停止连接。")
        }
        try edit { $0.owner = myID }
        ready = true
        try migrate()
        try synchronize()
        if settings.running { try connect() }
    }

    func connect() throws {
        guard ready, let model else { throw BroError.message("请先设置我的布洛。") }
        if !network.running { try network.start() }
        if !settings.migrationDone, model.team.local != nil, !model.team.connected {
            model.team.loopbackOnly = localOnly
            model.team.start()
        }
    }

    func shutdown() {
        closingBridge?.cancel()
        closingBridge = nil
        announcedCard = nil
        updates?.cancel()
        ready = false
        network.onChange = nil
        network.onInquiry = nil
        network.onCancel = nil
        cancelPending()
        network.stop()
    }

    private func fail(_ cause: Error) {
        error = cause.localizedDescription
        ready = false
        cancelPending()
        network.stop()
        model?.team.resetNetwork()
    }

    func edit(_ change: (inout BroPreferences) -> Void) throws {
        guard let model, enabled else { throw BroError.message("演示区不能修改个人设置。") }
        var next = settings
        change(&next)
        guard next != settings else { return }
        try model.store.put(next, in: .settings, id: BroPreferences.storageKey)
        settings = next
    }

    func changed() {
        guard ready, !synchronizing, !migrating, let model else { return }
        do {
            try synchronize()
            if !settings.migrationDone, model.team.local != nil {
                if announcedCard != network.card {
                    announcedCard = network.card
                    if model.team.connected { model.team.updatePublications() }
                }
                try closeBridgeIfReady()
            }
        } catch { fail(error) }
        model.objectWillChange.send()
    }

    // 不能从网络名称推断授权。新收到的同名项目使用本机别名，永不自动匹配旧项目或其文档。
    private func localName(for p: PeerProject, excluding used: Set<String>) -> String {
        let proposed = p.name
        if !used.contains(proposed) { return proposed }
        let owner = p.members.first { $0.id == p.ownerID }?.name ?? "协作"
        let stem = String(proposed.prefix(32)) + " · " + String(owner.prefix(8))
        var candidate = stem
        var i = 2
        while used.contains(candidate) { candidate = "\(stem) \(i)"; i += 1 }
        return candidate
    }

    private func revoke(_ link: BroProjectLink, except current: [String:String]) {
        guard let desk = model?.team.desk else { return }
        func retained(_ other: String) -> Bool {
            current[myID] != nil && link.memberships[myID] == current[myID] &&
            current[other] != nil && link.memberships[other] == current[other]
        }
        // 从联系人直问转入项目的提问也必须跟随原成员资格失效。
        for item in desk.inbox where item.finishedAt == nil && item.teamID == link.authority &&
            item.project == link.name && !retained(item.requesterID) {
            desk.cancel(item.id)
        }
        for item in desk.shares where item.active && item.teamID == link.authority && item.project == link.name {
            if !retained(item.memberID ?? myID) { desk.revokeShare(item.id, reason: "项目成员授权已变化") }
        }
        for item in desk.rules where item.revokedAt == nil && item.teamID == link.authority && item.project == link.name {
            if !retained(item.requesterID) { desk.revoke(item.id) }
        }
    }

    func synchronize() throws {
        guard !synchronizing, let model, ready else { return }
        synchronizing = true
        defer { synchronizing = false }
        var next = settings
        var added: [String] = []
        let ids = Set(network.projects.map(\.id))
        for (id, link) in settings.links where !ids.contains(id) {
            revoke(link, except: [:])
            next.links[id] = nil
        }
        for p in network.projects {
            guard p.valid, let mine = p.memberships[myID] else { throw BroError.message("项目身份无效，已停止访问。") }
            var link: BroProjectLink
            if let old = settings.links[p.id] {
                guard old.owner == p.ownerID else { throw BroError.message("原项目的创建人已变更，已停止访问。") }
                link = old
                if p.memberships != old.memberships {
                    revoke(old, except: p.memberships)
                    if old.memberships[myID] != mine {
                        link.policy = ProjectPolicy()
                        link.autoConsult = false
                        link.authority = p.id + "." + mine
                    }
                    link.memberships = p.memberships
                }
            } else {
                let names = Set(model.projects + added)
                let name = p.ownerID == myID && !next.links.values.contains(where: { $0.name == p.name })
                    ? p.name : localName(for: p, excluding: names)
                link = BroProjectLink(name: name, owner: p.ownerID, authority: p.id + "." + mine,
                                      memberships: p.memberships, policy: ProjectPolicy())
            }
            if !model.projects.contains(link.name) && !added.contains(link.name) { added.append(link.name) }
            next.links[p.id] = link
        }
        for (key, grant) in settings.grants where grant.audience == "selected" {
            let active = grant.recipients.filter { network.bindingID($0.key) == $0.value }
            if active != grant.recipients {
                next.grants[key]?.recipients = active
                if active.isEmpty { next.grants[key]?.audience = "none" }
            }
        }
        if next != settings || !added.isEmpty {
            try model.store.transaction {
                for name in added { try model.store.put(ProjectRecord(name: name), in: .projects, id: name) }
                try model.store.put(next, in: .settings, id: BroPreferences.storageKey)
            }
            settings = next
            if !added.isEmpty { model.projects.append(contentsOf: added) }
            model.team.desk.revalidate()
        }
    }
}
