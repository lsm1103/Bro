import Foundation
import BroStorage

/// 同一团队共享设备身份和连接，每个项目独立维护成员。重新加入生成新编号，避免旧授权复活。
struct TeamProject: Codable, Hashable, Identifiable {
    static let limit = 64
    var id: String
    var name: String
    var revision: String
    var memberships: [String: String]

    var memberIDs: Set<String> { Set(memberships.keys) }
    func includes(_ member: String) -> Bool { memberships[member] != nil }

    static func original(_ identity: TeamIdentity, members: Set<String>) -> Self {
        var all = members
        all.insert(identity.memberID)
        return Self(id: identity.teamID, name: identity.project, revision: identity.teamID,
                    memberships: Dictionary(uniqueKeysWithValues: all.map { ($0, $0) }))
    }

    static func valid(_ groups: [Self], me: String, host: String, members: Set<String>) -> Bool {
        groups.count <= limit && Set(groups.map(\.id)).count == groups.count &&
        Set(groups.map(\.name)).count == groups.count && groups.allSatisfy { group in
            UUID(uuidString: group.id) != nil && UUID(uuidString: group.revision) != nil &&
            TeamCheck.line(group.name, max: 48) && group.includes(me) && group.includes(host) &&
            group.memberIDs.isSubset(of: members) &&
            group.memberships.values.allSatisfy { UUID(uuidString: $0) != nil }
        }
    }

    mutating func setMembers(_ members: Set<String>) {
        guard memberIDs != members else { return }
        revision = UUID().uuidString
        memberships = memberships.filter { members.contains($0.key) }
        for id in members where memberships[id] == nil { memberships[id] = UUID().uuidString }
    }
}

struct TeamProjectPreferences: Codable, Equatable {
    var policy: ProjectPolicy
    var autoConsult = false
    var publications: [String: Int] = [:]
    var projectRoles: Set<String> = []
}

extension TeamLocalState {
    func directory(members: [TeamMember]) -> [TeamProject] {
        if let projects { return projects }
        let known = Set(accounts.map(\.id) + members.map(\.id))
        return [.original(identity, members: known)]
    }

    func preferences(for group: TeamProject) -> TeamProjectPreferences {
        if group.id == identity.teamID {
            return .init(policy: projectPolicy ?? .unconfirmed, autoConsult: autoConsult,
                         publications: publications, projectRoles: projectRoles ?? [])
        }
        if let key = group.memberships[identity.memberID], let value = projectPreferences?[key] { return value }
        // 新项目不继承职责、例外、外发开关或角色发布。沿用本人已选择的回答方式。
        return .init(policy: ProjectPolicy(work: projectPolicy?.work ?? .manual))
    }

    mutating func update(_ group: TeamProject, _ edit: (inout TeamProjectPreferences) -> Void) {
        guard let key = group.memberships[identity.memberID] else { return }
        var value = preferences(for: group)
        edit(&value)
        if group.id == identity.teamID {
            projectPolicy = value.policy
            autoConsult = value.autoConsult
            publications = value.publications
            projectRoles = value.projectRoles
        } else {
            var saved = projectPreferences ?? [:]
            saved[key] = value
            projectPreferences = saved
        }
    }

    mutating func acceptProjects(_ new: [TeamProject]) {
        let keys = Set(new.compactMap { $0.memberships[identity.memberID] })
        var saved = projectPreferences?.filter { keys.contains($0.key) } ?? [:]
        for group in new where group.id != identity.teamID {
            if let key = group.memberships[identity.memberID], saved[key] == nil {
                saved[key] = TeamProjectPreferences(policy: ProjectPolicy(work: projectPolicy?.work ?? .manual))
            }
        }
        projectPreferences = saved.isEmpty ? nil : saved
        if let before = projects?.first(where: { $0.id == identity.teamID }),
           before.memberships[identity.memberID] != new.first(where: { $0.id == identity.teamID })?.memberships[identity.memberID] {
            publications = [:]
            projectRoles = []
            autoConsult = false
            projectPolicy = .init(work: projectPolicy?.work ?? .manual)
        }
        projects = new
        if identity.isHost, !new.contains(where: { $0.id == identity.teamID }), groupVisibility == .listed {
            visibility = .invitation
        }
    }
}

extension TeamCoordinator {
    var projects: [TeamProject] { local?.directory(members: members) ?? [] }
    var defaultProject: String { projects.first?.name ?? "" }
    func project(_ name: String) -> TeamProject? { projects.first { $0.name == name } }
    func identity(for project: String) -> TeamIdentity? {
        guard var value = settings, self.project(project) != nil else { return nil }
        value.project = project
        return value
    }
    func participants(in name: String) -> [TeamMember] {
        guard let group = project(name), let me = settings else { return [] }
        return members.filter { group.includes($0.id) }.map { member in
            var row = member
            row.roles = row.roles.filter { $0.isPublished(in: group.id, teamID: me.teamID) }
            return row
        }
    }
    func preferences(for name: String) -> TeamProjectPreferences? {
        guard let group = project(name) else { return nil }
        return local?.preferences(for: group)
    }
    func automaticallyConsults(_ name: String) -> Bool { preferences(for: name)?.autoConsult == true }
    func policy(for name: String) -> ProjectPolicy { preferences(for: name)?.policy ?? .unconfirmed }
    func published(in name: String) -> Set<String> { Set(preferences(for: name)?.publications.keys.map { $0 } ?? []) }
    func allows(_ member: String, in name: String) -> Bool {
        guard let me = settings, let group = project(name) else { return false }
        return group.includes(me.memberID) && group.includes(member)
    }

    func changeProject(_ name: String, _ edit: (inout TeamProjectPreferences) -> Void) -> Bool {
        guard let group = project(name) else { issue = "你尚未加入这个项目。"; return false }
        return change { $0.update(group, edit) }
    }

    /// 主机校验当前版本和设备成员编号，允许为已配对但暂时离线的同事分配项目。
    func setMembers(_ selected: Set<String>, in name: String, revision: String?, ending: Bool = false) throws {
        guard let me = settings, me.isHost, hostReady, let hub, let model,
              model.projects.contains(name), TeamCheck.line(name, max: 48) else {
            throw BroError.message("请使用在线的团队管理员账号选择已有项目，项目名最多 48 字。")
        }
        guard !selected.contains(me.memberID) else { throw BroError.message("管理员已在项目中。") }
        try hub.updateMembers(selected, project: name, revision: revision, ending: ending)
        configureDiscovery()
        updatePublications()
    }

    func leaveProject(_ name: String, revision: String) throws {
        guard let me = settings, !me.isHost, connected, local?.projects != nil, let group = project(name),
              group.revision == revision, outbound(.leaveProject(id: group.id, revision: revision)) else {
            throw BroError.message("请连接支持多项目的主机，刷新项目后重试。")
        }
    }

    func pruneAuthorizations(previous: [TeamProject]? = nil) {
        if model?.usesBro == true { return }
        guard let identity = settings else { return }
        // 即使两次上线之间完成了移出又重新加入，旧的个人授权也不得被新成员身份继承。
        func stillAllowed(_ person: String, in name: String) -> Bool {
            guard allows(person, in: name), let now = project(name) else { return false }
            guard let old = previous?.first(where: { $0.name == name }) else { return true }
            // 旧版成员端只持久化本人身份，没有离线通讯录。原项目首次升级时沿用原设备编号。
            let original = old.id == identity.teamID && old.revision == identity.teamID
            let formerKey = old.memberships[person] ?? (original ? person : nil)
            return old.id == now.id &&
                old.memberships[identity.memberID] == now.memberships[identity.memberID] &&
                formerKey == now.memberships[person]
        }
        for rule in desk.rules where rule.teamID == identity.teamID && rule.revokedAt == nil &&
            !stillAllowed(rule.requesterID, in: rule.project) { desk.revoke(rule.id) }
        for share in desk.shares where share.teamID == identity.teamID && share.active &&
            !stillAllowed(share.memberID ?? identity.memberID, in: share.project) {
            desk.revokeShare(share.id, reason: "项目成员范围已变化")
        }
        desk.revalidate()
    }
}

struct MemberEditorRequest: Identifiable {
    let id = UUID()
    let project: String
    let teamID: String
    let original: TeamProject?
}

extension WorkspaceModel {
    var managedProject: String {
        if usesBro { return memberProject ?? (bro.project(named: session.project) != nil ? session.project : bro.projects.first?.name ?? "") }
        if let memberProject, team.project(memberProject) != nil { return memberProject }
        if team.project(session.project) != nil { return session.project }
        return team.defaultProject
    }

    func openMembers(for name: String) {
        guard !isDemo, projects.contains(name) else { return }
        memberProject = name
        if usesBro { page = .projects; return }
        guard let identity = team.settings else { page = .team; return }
        memberEditor = MemberEditorRequest(project: name, teamID: identity.teamID, original: team.project(name))
    }
}
