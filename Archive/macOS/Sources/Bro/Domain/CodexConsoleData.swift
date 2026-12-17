import Foundation
import BroStorage

extension CodexService {
    // 只在已获本机持续授权的组件中调用。控制凭据、目录和详情不进入 bro_status 与聊天结果。
    private func legacyManagement() -> Output {
        let team = model.team
        let identity = team.settings
        let desk = team.desk
        let roles: [Output] = model.agents.map { role in
            ["id": role.id, "name": role.name, "role": role.role, "summary": role.summary.shortened(240),
             "mine": role.isMine, "enabled": role.enabled, "primary": model.primary.id == role.id,
             "provider": role.provider.displayName, "providerID": role.provider.rawValue,
             "version": String(role.revision), "published": team.published.contains(role.id)]
        }
        func policyData(_ policy: ProjectPolicy) -> Output {
            ["work": policy.work.rawValue, "other": policy.other.rawValue, "files": policy.files.rawValue,
             "personal": policy.personal.rawValue, "purpose": policy.purpose]
        }
        let peers: [Output] = team.members.map { member in
            let entries: [Output] = member.roles.map { item in
                let role = item.isContact ? TeamRole.contact : item
                let visible = team.projects.filter { group in
                    group.includes(member.id) && item.isPublished(in: group.id, teamID: identity?.teamID ?? "")
                }
                let automatic = visible.filter { (item.projectAccess?[$0.id] ?? item.allowsProjectAI) == true }
                return ["id": team.remoteID(member.id, role.id, project: team.defaultProject), "role": role.role,
                        "summary": role.summary, "contact": role.isContact, "automatic": automatic.contains { $0.name == team.defaultProject },
                        "projects": visible.map(\.name), "automaticProjects": automatic.map(\.name)]
            }
            return ["id": member.id, "name": member.name, "broName": member.broName, "mine": member.id == identity?.memberID,
                    "admin": member.isHost, "online": member.online && team.connected,
                    "paused": member.paused, "roles": entries.filter { ($0["projects"] as? [String])?.contains(team.defaultProject) == true },
                    "projectRoles": entries]
        }
        let policyFields = policyData(team.policy)
        let nearby: [Output] = team.nearby.map { service in
            ["id": service.id, "name": service.listing?.name ?? service.name,
             "project": service.listing?.project ?? "", "canApply": service.listing != nil]
        }
        let applications: [Output] = team.pending.map {
            ["id": $0.id, "name": $0.name, "code": $0.code, "approved": $0.approved, "nearby": $0.nearby,
             "canChooseProject": $0.canChooseProject]
        }
        let network: Output = [
            "policy": policyFields,
            "connected": team.connected, "busy": team.busy, "status": team.status,
            "issue": team.issue.isEmpty ? desk.issue ?? "" : team.issue,
            "browsing": team.browsing, "nearby": team.nearby.map(\.name), "joinCode": team.joinCode,
            "nearbyProjects": nearby, "applying": team.applyingTo?.selectionID ?? "",
            "applyingProject": team.applyingTo?.project ?? "", "confirmed": team.applicantConfirmed,
            "visibility": team.visibility.rawValue, "broName": team.broName, "nickname": team.local?.broName ?? "",
            "pending": applications,
            "inviteExpiry": team.inviteExpiry?.timeIntervalSince1970 ?? 0, "me": identity?.displayName ?? "",
            "admin": identity?.isHost ?? false, "id": identity?.teamID ?? "", "name": identity?.name ?? "",
            "autoConsult": team.autoConsult, "paused": team.paused, "project": team.defaultProject,
            "multiProject": team.local?.projects != nil || identity?.isHost == true,
            "endpoint": team.endpoint, "members": peers
        ]
        let projects: [Output] = model.projects.map { name in
            let group = team.project(name)
            var row: Output = ["name": name, "team": group != nil, "members": group?.memberIDs.count ?? 1,
                               "sessions": model.sessions.filter { $0.project == name }.count,
                               "notes": model.documents.filter { $0.project == name }.count]
            if let group {
                row["groupID"] = group.id
                row["memberIDs"] = group.memberIDs.sorted()
                row["revision"] = group.revision
                row["policy"] = policyData(team.policy(for: name))
                row["autoConsult"] = team.automaticallyConsults(name)
                row["published"] = team.published(in: name).sorted()
            }
            return row
        }
        return ["consoleVersion": 5, "managed": true, "workspace": "personal", "context": consoleContext,
                "roles": roles, "team": network, "projects": projects]
    }

    func consoleState() -> Output {
        let desk = model.team.desk
        var state = model.bro.enabled ? broManagement() : legacyManagement()
        func authority(_ name: String) -> String? {
            if model.bro.enabled { return model.bro.project(named: name)?.authority }
            return model.team.settings?.teamID
        }
        let notes: [Output] = model.documents.prefix(400).map { d in
            ["id": d.id, "title": d.title.shortened(128), "project": d.project,
             "version": TeamSharedAnswer.version(of: d), "updated": d.updatedAt.timeIntervalSince1970,
             "shareable": desk.canShare(d), "length": d.body.count]
        }
        let grants: [Output] = desk.shares.prefix(240).map { s in
            ["id": s.id, "type": "share", "title": s.title, "recipient": s.audience, "project": s.project,
             "member": s.memberID ?? "all",
             "active": s.active && s.teamID == authority(s.project), "level": "已选知识",
             "reason": s.reason, "document": s.documentID, "date": s.createdAt.timeIntervalSince1970]
        }
        let rules: [Output] = desk.rules.prefix(240).map { r in
            ["id": r.id, "type": "rule", "title": r.roleLabel, "recipient": r.requesterName, "project": r.project,
             "active": r.active && r.teamID == authority(r.project), "trigger": r.topics.joined(separator: "、"),
             "level": r.level.title, "date": r.createdAt.timeIntervalSince1970, "expiry": r.expiresAt.timeIntervalSince1970,
             "used": r.used, "quota": r.quota, "reason": r.reason]
        }
        let local: [Output] = model.grants.reversed().prefix(240).map { r in
            ["id": r.id, "type": "local", "title": r.source.title.shortened(128), "recipient": r.recipient,
             "project": r.project, "active": r.active, "trigger": r.topics.joined(separator: "、").shortened(180),
             "level": r.disclosure, "reason": r.reason, "date": r.issuedAt.timeIntervalSince1970]
        }
        let logs = recordPage(0)
        state["knowledge"] = notes
        state["grants"] = grants + rules + local
        state["audit"] = logs["items"] ?? [Output]()
        state["auditTotal"] = desk.inbox.count + model.records.count
        state["waiting"] = desk.pendingCount
        return state
    }

    func recordPage(_ offset: Int) -> Output {
        let desk = model.team.desk
        let count = 80
        let end = offset + count
        let incoming: [Output] = desk.inbox.sorted { $0.createdAt > $1.createdAt }.prefix(end).map { r in
            ["id": r.id, "direction": "in", "person": r.requesterName, "project": r.project, "role": r.roleLabel,
             "date": r.createdAt.timeIntervalSince1970, "question": r.question.singleLine.shortened(130),
             "status": r.status, "setup": desk.setups[r.id]?.kind ?? "", "pending": r.canReview || desk.setups[r.id] != nil, "expiry": r.expiresAt.timeIntervalSince1970,
             "source": r.sourceTitle.shortened(128), "read": !r.sourceText.isEmpty, "method": r.method]
        }
        let outgoing: [Output] = model.records.prefix(end).map { r in
            ["id": r.id, "direction": "out", "person": r.recipient, "project": r.project, "role": r.stage.rawValue,
             "date": r.createdAt.timeIntervalSince1970, "question": r.question.singleLine.shortened(130),
             "status": r.outcome, "pending": false, "read": !r.sources.isEmpty, "method": r.teamSource ?? r.engine]
        }
        let ordered = (incoming + outgoing).sorted {
            let lhs = $0["date"] as? Double ?? 0
            let rhs = $1["date"] as? Double ?? 0
            return lhs == rhs ? ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "") : lhs > rhs
        }
        return ["items": Array(ordered.dropFirst(offset).prefix(count)), "total": model.records.count + desk.inbox.count]
    }

    func detail(_ input: BroControl) throws -> Output {
        let key = input.id
        let desk = model.team.desk
        switch input.fields["kind"] {
        case "logPage":
            guard let offset = Int(key), offset >= 0, offset <= model.records.count + desk.inbox.count else { throw staleConsole }
            return recordPage(offset)
        case "in":
            guard let item = desk.inbox.first(where: { $0.id == key }) else { throw staleConsole }
            return ["question": item.question, "answer": item.answer, "draft": desk.setups[key]?.draft ?? item.draft, "note": item.detail,
                    "setup": desk.setups[key]?.kind ?? "", "requester": item.requesterID,
                    "pending": item.canReview || desk.setups[key] != nil, "source": item.sourceTitle, "material": item.sourceText,
                    "usedModel": !item.sentText.isEmpty, "method": item.method, "expiry": item.expiresAt.timeIntervalSince1970,
                    "scope": item.scopeLabel ?? "", "catalog": item.catalogTitles ?? [],
                    "project": item.project, "status": item.status, "person": item.requesterName]
        case "out":
            guard let r = model.records.first(where: { $0.id == key }) else { throw staleConsole }
            return ["question": r.question, "answer": r.answer.shortened(16000), "note": r.events.suffix(10).joined(separator: "\n").shortened(1800),
                    "method": r.teamSource ?? r.engine, "status": r.outcome, "project": r.project, "person": r.recipient,
                    "sources": r.sources.map { $0.title.shortened(128) }, "remote": r.agentID.hasPrefix("lan.")]
        case "note":
            guard let doc = try model.store.document(id: key) else { throw staleConsole }
            return ["id": doc.id, "title": doc.title, "body": doc.body.shortened(48000),
                    "truncated": doc.body.count > 48000, "project": doc.project, "shareable": desk.canShare(doc),
                    "version": TeamSharedAnswer.version(of: doc)]
        case "agent":
            guard !model.bro.enabled, let role = model.agents.first(where: { $0.id == key && $0.isMine }) else { throw staleConsole }
            return ["soul": role.soul, "skills": role.skills.joined(separator: "、"), "version": String(role.revision)]
        case "share":
            guard let r = desk.shares.first(where: { $0.id == key }) else { throw staleConsole }
            return ["answer": r.excerpt, "material": r.title]
        case "rule":
            guard let r = desk.rules.first(where: { $0.id == key }) else { throw staleConsole }
            return ["answer": r.preview, "material": r.source?.title ?? "", "scope": r.summary.isEmpty ? "已选原文" : "仅指定摘要"]
        case "local":
            guard let r = model.grants.first(where: { $0.id == key }) else { throw staleConsole }
            return ["material": r.source.title, "scope": r.disclosure]
        default: throw staleConsole
        }
    }
}
