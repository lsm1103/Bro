import BroStorage
import Combine
import Foundation

@MainActor
final class PeerNetwork: ObservableObject {
    typealias Issue = BroError
    typealias Store = PeerLedger

    @Published private(set) var me = PeerPerson(id: "", name: "", broName: "")
    @Published private(set) var contacts: [PeerPerson] = []
    @Published var nearby: [PeerPerson] = []
    @Published var requests: [PeerBinding] = []
    @Published private(set) var projects: [PeerProject] = []
    @Published private(set) var invitations: [PeerInvitation] = []
    @Published private(set) var visible = false
    @Published var running = false
    @Published var issue = ""

    var onInquiry: ((TeamInquiry, Bool) -> Void)?
    var onCancel: ((String) -> Void)?
    var onChange: (() -> Void)?
    var hasPendingWork: Bool {
        codeSearch != nil || codeInvitation != nil || !requests.isEmpty || !outgoing.isEmpty || !incoming.isEmpty ||
            sessions.values.contains { $0.pairing }
    }

    private var store: LocalStore?
    private(set) var ledger: PeerLedger?
    private(set) var loopbackOnly = false
    @Published var codeInvitation: CodeInvitation?
    @Published var codeSearch: CodeSearch?
    var identity: LANIdentity?
    var cipher: PeerCipher?
    var listener: LANHost?
    var browser: PeerBrowser?
    var endpoints = [String: PeerEndpoint]()
    var port: UInt16 = 0
    var clock: Task<Void, Never>?
    var sessions = [UUID: PeerConnection]()
    var direct = [String: PeerConnection]()
    var nextAttempt = [String: Date]()
    var retry = [String: Int]()
    var outgoing = [String: PeerPending]()
    var incoming = [String: PeerRoute]()

    var card: PeerCard? {
        guard running, port > 0, let identity else { return nil }
        return PeerCard(person: me, pin: identity.pin, address: loopbackOnly ? "127.0.0.1" : LANAddress.localAddress(), port: port)
    }

    func bindingID(_ memberID: String) -> String? { ledger?.links[memberID]?.bindingID }

    func isOnline(_ id: String, projectID: String? = nil) -> Bool {
        guard running, let state = ledger else { return false }
        if let projectID {
            guard let project = projects.first(where: { $0.id == projectID }), project.includes(me.id) else { return false }
            if id == me.id { return true }
            guard let link = direct[id], link.synchronized, state.canTalk(to: id, in: project) else { return false }
            // 旧版只支持与创建者本人直连。新版还要核对双方已确认同一轮成员资格。
            guard let scopes = link.scopes else { return project.ownerID == me.id || project.ownerID == id }
            return scopes[projectID] == PeerScope(project, sender: id, recipient: me.id)
        }
        return id == me.id || (bindingID(id) != nil && direct[id]?.synchronized == true)
    }

    func configure(store: LocalStore, id: String? = nil, name: String, broName: String,
                   visible: Bool = false, loopbackOnly: Bool = false) throws {
        stop()
        self.store = nil
        ledger = nil
        identity = nil
        self.loopbackOnly = loopbackOnly
        let key = try LANIdentity(directory: store.directory.appendingPathComponent("Peers", isDirectory: true))
        var value: Store
        if let previous = try store.get(Store.self, from: .settings, id: Store.storageKey) {
            guard previous.me.valid, previous.pin == key.pin else {
                throw Issue.message("本机布洛身份与已保存的密钥不符，已保留原有联系人和项目。")
            }
            value = previous
            try value.sealChanges(since: previous, identity: key)
            if value != previous { try store.put(value, in: .settings, id: Store.storageKey) }
        } else {
            let person = PeerPerson(id: id ?? UUID().uuidString, name: name.trimmed, broName: broName.trimmed)
            guard person.valid else { throw Issue.message("请填写姓名和布洛名，分别不超过 24 个字。") }
            value = Store(me: person, pin: key.pin, visible: visible)
            try store.put(value, in: .settings, id: Store.storageKey)
        }
        self.store = store
        identity = key
        load(value)
        issue = ""
    }

    private func load(_ value: Store) {
        ledger = value
        if me != value.me { me = value.me }
        if visible != value.visible { visible = value.visible }
        if projects != value.projects { projects = value.projects }
        let people: [PeerPerson] = value.links.values.compactMap { $0.bindingID == nil ? nil : $0.card.person }
            .sorted(by: PeerPerson.ordered)
        if contacts != people { contacts = people }
        let pending = value.invitations.filter { value.decisions[$0.id] == nil }
        if invitations != pending { invitations = pending }
    }

    /// 先落盘后生效。失败时保留旧授权视图，不向其他人宣布尚未保存的更改。
    @discardableResult
    func commit(announce: Bool = true, _ body: (inout PeerLedger) throws -> Void) throws -> Bool {
        guard let previous = ledger, let store, let identity else { throw Issue.message("请先设置我的布洛。") }
        var state = previous
        try body(&state)
        guard state != previous else { return false }
        try state.sealChanges(since: previous, identity: identity)
        do { try store.put(state, in: .settings, id: Store.storageKey) }
        catch {
            issue = "无法保存联系人或项目，请检查本机存储空间。"
            throw Issue.message(issue)
        }
        load(state)
        if announce {
            revalidate()
            updateNearby()
            publishDirectories()
            changed()
        }
        return true
    }

    func changed() {
        objectWillChange.send()
        onChange?()
    }

    func update(name: String, broName: String, visible: Bool) throws {
        let person = PeerPerson(id: me.id, name: name.trimmed, broName: broName.trimmed)
        guard person.valid else { throw Issue.message("请填写姓名和布洛名，分别不超过 24 个字。") }
        try commit { state in state.updatePerson(person); state.visible = visible }
        if !visible {
            for request in requests where request.incoming { try? rejectBinding(request.id) }
        }
        browser?.advertise(visible ? card : nil)
    }

    // 只能用于从原连接中双向交换的身份。公钥不得静默替换，已解除的关系不得由迁移复活。
    func importContact(_ card: PeerCard) throws {
        guard let key = identity, card.valid, card.person.id != me.id, card.pin != key.pin else {
            throw Issue.message("原联系人的设备资料不完整。")
        }
        let id = card.person.id
        guard ledger?.links[id].map({ $0.card.pin == card.pin }) ?? true else {
            throw Issue.message("原联系人的设备身份发生变化，请重新确认后再绑定。")
        }
        guard ledger?.verifiedMigrations.contains(id) != true else { return }
        let token = Self.migrationBinding(me.id, key.pin, id, card.pin)
        try commit { state in
            let binding = state.retiredContacts.contains(id) ? nil : state.links[id]?.bindingID ?? token
            state.links[id] = PeerLink(card: card, bindingID: binding)
            state.updatePerson(card.person)
            state.verifiedMigrations.insert(id)
            for projectID in Array(state.awaitingMigration.keys) {
                state.awaitingMigration[projectID]?.remove(id)
                if state.awaitingMigration[projectID]?.isEmpty == true { state.awaitingMigration[projectID] = nil }
            }
        }
        reconnect()
    }

    /// 原项目允许有尚未升级的成员。保存原项目编号和成员轮次，不会替他们建立私人绑定。
    func importProject(_ project: PeerProject) throws {
        guard project.valid, project.includes(me.id) else { throw Issue.message("原项目成员资料不完整。") }
        guard ledger?.importedProjects.contains(project.id) != true else { return }
        try commit { state in
            if let old = state.projects.first(where: { $0.id == project.id }) {
                guard old.ownerID == project.ownerID, old.name == project.name else {
                    throw Issue.message("项目编号存在冲突，未修改原项目。")
                }
            } else {
                guard state.projects.count < Store.projectLimit else { throw Issue.message("本机协作项目数量已达上限。") }
                state.projects.append(project)
            }
            state.importedProjects.insert(project.id)
            let directIDs = project.ownerID == me.id ? project.memberIDs.subtracting([me.id]) : Set([project.ownerID])
            let unverified = directIDs.subtracting(state.verifiedMigrations)
            if !unverified.isEmpty { state.awaitingMigration[project.id] = unverified }
        }
    }

    func unbind(_ personID: String) throws {
        guard bindingID(personID) != nil else { throw Issue.message("你们已经解除了绑定。") }
        try commit { state in
            state.unbind(personID)
            state.needsDelivery.insert(personID)
        }
    }

    @discardableResult
    func createProject(_ name: String) throws -> PeerProject {
        let title = name.trimmed
        guard TeamCheck.line(title, max: 48) else { throw Issue.message("请输入不超过 48 个字的项目名。") }
        let project = PeerProject(id: UUID().uuidString, name: title, ownerID: me.id, members: [me],
                                  revision: UUID().uuidString, memberships: [me.id: UUID().uuidString])
        try commit { state in
            guard state.projects.count < Store.projectLimit else { throw Issue.message("本机协作项目数量已达上限。") }
            state.projects.append(project)
        }
        return project
    }

    func invite(_ personID: String, to projectID: String) throws {
        try commit { state in
            guard let project = state.projects.first(where: { $0.id == projectID && $0.ownerID == me.id }),
                  let link = state.links[personID], link.bindingID != nil else {
                throw Issue.message("只能由项目创建者邀请已经绑定的联系人。")
            }
            let pending = state.invitations.filter { $0.projectID == projectID }
            guard !project.includes(personID), !pending.contains(where: { $0.person.id == personID }) else {
                throw Issue.message("对方已加入或已收到本项目的邀请。")
            }
            guard project.members.count + pending.count < Store.memberLimit,
                  state.invitations.count < Store.invitationLimit else {
                throw Issue.message("项目成员或待处理邀请数量已达上限。")
            }
            state.invitations.append(.init(id: UUID().uuidString, projectID: projectID, project: project.name,
                                           person: link.card.person, incoming: false))
        }
        reconnect()
    }

    func decideInvitation(_ id: String, accept: Bool) throws {
        try commit { state in
            guard let invitation = state.invitations.first(where: { $0.id == id && $0.incoming }),
                  state.decisions[id] == nil, state.links[invitation.person.id]?.bindingID != nil else {
                throw Issue.message("项目邀请已失效，请刷新后再试。")
            }
            if accept {
                guard state.projects.count + state.decisions.values.filter({ !$0.isEmpty }).count < Store.projectLimit,
                      !state.projects.contains(where: { $0.id == invitation.projectID }) else {
                    throw Issue.message("项目已存在或本机协作项目数量已达上限。")
                }
            }
            state.decisions[id] = accept ? UUID().uuidString : ""
        }
    }

    func cancelInvitation(_ id: String) throws {
        try commit { state in
            guard state.invitations.contains(where: { $0.id == id && !$0.incoming }) else {
                throw Issue.message("邀请已被处理，请刷新项目成员。")
            }
            state.invitations.removeAll { $0.id == id }
        }
    }

    func removeMember(_ personID: String, from projectID: String) throws {
        try commit { state in
            guard personID != me.id,
                  let index = state.projects.firstIndex(where: { $0.id == projectID && $0.ownerID == me.id }),
                  state.projects[index].includes(personID) else { throw Issue.message("无法移除此项目成员。") }
            state.projects[index].remove(personID)
            state.awaitingMigration[projectID]?.remove(personID)
            state.needsDelivery.insert(personID)
        }
    }

    func leaveProject(_ projectID: String) throws {
        try commit { state in
            guard let identity, let project = state.projects.first(where: { $0.id == projectID }),
                  project.ownerID != me.id, let token = project.memberships[me.id] else {
                throw Issue.message("创建者可在项目设置里停止协作。")
            }
            try state.signNotice(.leave, member: me.id, in: project, identity: identity)
            state.departures.append(.init(ownerID: project.ownerID, projectID: projectID, membership: token))
            state.retire(projectID)
        }
    }

    func stopProject(_ projectID: String) throws {
        try commit { state in
            guard state.projects.contains(where: { $0.id == projectID && $0.ownerID == me.id }) else {
                throw Issue.message("只有项目创建者可以停止协作。")
            }
            state.retire(projectID)
        }
    }

    deinit { clock?.cancel() }
}
