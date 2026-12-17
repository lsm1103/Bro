import Foundation
import BroACP

extension CodexService {
    /// 一轮一个范围。选错项目不会偷偷改用私人通道，未指定范围时也不沿用上一轮的权限。
    func questionProject(_ r: CodexRequest, queries: [ConsultationRequest], mode: ChatMode) throws -> String {
        let bro = model.bro
        if !bro.enabled {
            guard let name = r.project, model.projects.contains(name) else { throw BroError.message("请选择已有的项目。") }
            return name
        }
        if let name = r.project, !name.isEmpty {
            guard bro.project(named: name) != nil else {
                throw BroError.message("当前项目尚未协作，或你已退出项目。请刷新项目目录。")
            }
            return name
        }
        let ids = Set(queries.map(\.id))
        if mode == .direct, ids.isSubset(of: Set(bro.roles(in: "").map(\.id))) { return "" }
        guard r.project == nil else { throw BroError.message("联系人直问需先互相绑定。项目成员可指定共同项目后直接提问。") }
        let shared = bro.projects.filter { p in
            ids.isSubset(of: Set(bro.roles(in: p.name).map(\.id)))
        }
        guard shared.count == 1 else {
            throw BroError.message(shared.isEmpty ? "请先绑定联系人，或在你们共同参加的项目里提问。" : "你们有多个共同项目，请说明要问哪个项目。")
        }
        return shared[0].name
    }

    // 聊天工具只有可联络的名片和共同项目，不包含附近的人、验证码、个人字段、笔记或授权正文。
    func broDirectory(full: Bool, scope: String?, host: ACPProvider) -> Output {
        let bro = model.bro
        let projects = bro.projects
        let rows: [Output] = bro.people.map { person in
            let shared = projects.filter { $0.includes(person.id) }
            let available = shared.filter { bro.online(person.id, project: $0.name) }
            let direct = bro.online(person.id)
            let profile = bro.profile(for: person, online: direct || !available.isEmpty)
            return ["id": profile.id, "name": person.name, "role": person.broName, "broName": person.broName,
                    "enabled": profile.enabled, "online": profile.enabled, "remote": true, "mine": false,
                    "contact": true, "bound": bro.network.bindingID(person.id) != nil, "direct": direct,
                    "projects": shared.map(\.name), "canAskIn": available.map(\.name),
                    "autoProjects": available.filter(\.autoConsult).map(\.name)]
        }
        let catalog: [Output] = projects.map { p in
            ["name": p.name, "mine": p.mine, "members": p.members.map(\.name), "autoConsult": p.autoConsult]
        }
        var output: Output = [
            "workspace": "personal", "projects": model.projects, "collaboration": catalog,
            "me": bro.name, "broName": bro.broName, "connected": bro.network.running, "ready": bro.ready,
            "roles": rows, "paused": bro.paused
        ]
        if let scope, let s = model.sessions.first(where: { $0.codexScope == scope && ($0.pluginHost ?? .codex) == host }) {
            output["session"] = s.codexKey
            output["project"] = model.histories[s.id]?.last(where: { $0.codexRequestID != nil })?.broProject ?? s.project
        }
        if full {
            output["consoleVersion"] = 8
            output["managed"] = model.managedByCodex
        }
        return output
    }

    /// 仅响应用户打开的本机管理页。目录里不带知识正文，详情按点击单独读取。
    func broManagement() -> Output {
        let bro = model.bro
        let live = bro.network
        let desk = model.team.desk
        let groups = bro.projects
        func person(_ p: PeerPerson, project: String? = nil) -> Output {
            ["id": p.id, "name": p.name, "broName": p.broName, "mine": p.id == bro.myID,
             "online": bro.online(p.id, project: project), "bound": live.bindingID(p.id) != nil,
             "projects": groups.filter { $0.includes(p.id) }.map(\.name)]
        }
        let profile: Output = [
            "id": bro.myID, "name": bro.name, "broName": bro.broName, "visible": bro.visible, "ready": bro.ready,
            "paused": bro.paused, "running": live.running, "provider": model.primary.provider.displayName, "providerID": model.primary.provider.rawValue,
            "issue": bro.issue.isEmpty ? desk.issue ?? "" : bro.issue,
            "migrating": model.team.local != nil && !bro.settings.migrationDone
        ]
        let permissions: [Output] = BroField.allCases.map { field in
            ["id": field.id, "title": field.title, "detail": field.detail, "live": field.live,
             "value": field.live ? "" : bro.value(field), "audience": bro.audience(field),
             "members": bro.recipients(field).sorted()]
        }
        let requests: [Output] = live.requests.map { q in
            ["id": q.id, "person": person(q.person), "code": q.code, "incoming": q.incoming, "confirmed": q.confirmed, "viaCode": q.viaCode]
        }
        let invitations: [Output] = live.invitations.map { q in
            ["id": q.id, "person": person(q.person), "project": q.project, "incoming": q.incoming, "projectID": q.projectID]
        }
        let projects: [Output] = model.projects.map { name in
            let item = groups.first { $0.name == name }
            var row: Output = [
                "name": name, "shared": item != nil, "mine": item?.mine ?? true, "revision": item?.revision ?? "",
                "memberIDs": item?.members.map(\.id) ?? [bro.myID], "id": item?.id ?? "",
                "protected": bro.protects(name), "members": item?.members.map { person($0, project: name) } ?? [person(live.me)],
                "sessions": model.sessions.filter { $0.project == name }.count,
                "notes": model.documents.filter { $0.project == name }.count
            ]
            if let item {
                let p = item.policy
                row["ownerID"] = item.ownerID
                row["autoConsult"] = item.autoConsult
                row["policy"] = ["work": p.work.rawValue, "other": p.other.rawValue, "files": p.files.rawValue,
                                 "personal": p.personal.rawValue, "purpose": p.purpose]
            }
            return row
        }
        return [
            "consoleVersion": 8, "managed": true, "workspace": "personal", "context": consoleContext,
            "profile": profile, "personalFields": permissions, "projects": projects, "roles": [Output](),
            "contacts": bro.contacts.map { person($0) }, "nearby": live.nearby.map { person($0) },
            "shortInvite": ["digits": live.codeInvitation?.digits ?? "",
                            "expires": live.codeInvitation?.expiry.timeIntervalSince1970 ?? 0,
                            "searching": live.codeSearch != nil] as Output,
            "invitations": invitations, "requests": requests, "update": model.updates.info
        ]
    }
}
