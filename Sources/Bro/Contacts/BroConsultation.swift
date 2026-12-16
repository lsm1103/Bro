import Foundation
import BroACP

extension BroDirectory {
    /// 每个人的布洛只列一次。同名的人仍用不同的设备身份寻址。
    var people: [PeerPerson] {
        var seen: Set<String> = [myID]
        return (contacts + projects.flatMap(\.members)).filter { seen.insert($0.id).inserted }
            .sorted(by: PeerPerson.ordered)
    }

    func profile(for person: PeerPerson, online: Bool) -> AgentProfile {
        let id = TeamCoordinator.remoteID(person.id, TeamRole.contactID)
        return AgentProfile(id: id, personID: "lan." + person.id, name: person.name, role: person.broName,
                            summary: "仅接收本次发给本人的问题，按本人授权答复。", isMine: false,
                            enabled: ready && online, provider: .codex, configuration: .init(executable: "", arguments: []))
    }

    func roles(in name: String) -> [AgentProfile] {
        guard ready else { return [] }
        if name.isEmpty {
            return contacts.map { profile(for: $0, online: online($0.id)) }
        }
        guard let p = project(named: name) else { return [] }
        return p.members.filter { $0.id != myID }.map { profile(for: $0, online: network.isOnline($0.id, projectID: p.id)) }
    }

    func role(_ id: String, in name: String) -> AgentProfile? {
        let roster = roles(in: name)
        if let current = roster.first(where: { $0.id == id }) { return current }
        // 仅接受旧版同一项目、同一人的直问标识。历史会话中的自定义角色不会自动得到新权限。
        guard let p = project(named: name), settings.imported.contains(p.id) else { return nil }
        return roster.first { $0.personID + "." + p.id + "." + TeamRole.contactID == id }
    }

    func canAuto(_ person: AgentProfile, project name: String) -> Bool {
        guard project(named: name)?.autoConsult == true,
              let current = role(person.id, in: name) else { return false }
        return current.enabled && current.personID == person.personID
    }

    func request(id: String, project name: String, role person: AgentProfile, question: String,
                 automatic: Bool, review: @escaping () -> Void) async throws -> TeamResponse {
        guard ready, let current = role(person.id, in: name), current.enabled,
              current.personID == person.personID else {
            throw BroError.message("对方不在线，或你们没有这项联系权限。请刷新联系人和项目。")
        }
        guard !automatic || canAuto(current, project: name) else {
            throw BroError.message("请在项目中开启自动咨询，或直接点名提问。")
        }
        let member = String(current.personID.dropFirst("lan.".count))
        return try await network.request(id: id, memberID: member, projectID: project(named: name)?.id,
                                         question: question, automatic: automatic, review: review)
    }
}
