import Foundation
import BroStorage

/// 删除只作用于本机工作区。清除会话不会抹掉授权审计、已保存的 Markdown 或宿主对话。
extension WorkspaceModel {
    @discardableResult
    func deleteSession(_ id: String) -> Bool {
        guard let item = allSessions.first(where: { $0.id == id }) else { return false }
        return removeFromWorkspace([item], project: nil)
    }

    @discardableResult
    func clearEmptySessions(in project: String) -> Bool {
        let items = emptySessions.filter { $0.project == project }
        guard !items.isEmpty else { return false }
        return removeFromWorkspace(items, project: nil)
    }

    @discardableResult
    func deleteProject(_ name: String) -> Bool {
        guard projects.contains(name) else { return false }
        guard (bro.enabled ? !bro.protects(name) : team.project(name) == nil), !team.storageFailed else {
            errorMessage = "这个项目仍在协作。请先在项目成员页停止协作或退出项目，再删除本机项目。"
            return false
        }
        return removeFromWorkspace(allSessions.filter { $0.project == name }, project: name)
    }

    private func removeFromWorkspace(_ items: [ChatSession], project: String?) -> Bool {
        let ids = Set(items.map(\.id))
        guard ids.isDisjoint(with: tasks.keys), ids.isDisjoint(with: codexJobs) else {
            errorMessage = "有会话仍在运行，请先停止回复或等待完成。"
            return false
        }
        let remaining = projects.filter { $0 != project }
        var settings = prefs
        settings.drafts = settings.editors.filter { !ids.contains($0.id) && $0.project != project }
        let replacingCurrent = ids.contains(session.id) || session.project == project
        if replacingCurrent {
            let target = remaining.contains(session.project) ? session.project : remaining.first ?? ""
            if let next = sessions.first(where: { !ids.contains($0.id) && $0.project == target }) {
                settings.select(next, saved: savedSessions.contains { $0.id == next.id })
            } else {
                settings.select(ChatSession(project: target, participantIDs: [primary.id]), saved: false)
            }
        }
        var changed = grants
        var revoked = Set<String>()
        for i in changed.indices where changed[i].active {
            guard changed[i].project == project || ids.contains(changed[i].source.sessionID ?? "") else { continue }
            changed[i].revokedAt = Date()
            changed[i].reason = project == nil ? "来源会话已删除" : "来源项目已删除"
            revoked.insert(changed[i].id)
        }
        guard perform({
            try store.transaction {
                for item in items { try store.deleteSession(id: item.id) }
                for rule in changed where revoked.contains(rule.id) {
                    try store.put(rule, in: .grants, id: rule.id)
                }
                if let project { try store.delete(from: .projects, id: project) }
                try store.put(settings, in: .settings, id: FirstRun.settingsID)
            }
        }) else { return false }

        for (id, dependencies) in runGrants where !dependencies.isDisjoint(with: revoked) {
            tasks[id]?.cancel()
        }
        for id in ids {
            histories[id] = nil
            statuses[id] = nil
            runGrants[id] = nil
        }
        grants = changed
        savedSessions.removeAll { ids.contains($0.id) }
        projects = remaining
        prefs = settings
        if replacingCurrent {
            resetInspection()
            inspectorVisible = false
        }
        if let project {
            if memberProject == project { memberProject = nil }
        }
        team.desk.revalidate()
        announce(project != nil ? "已删除本机项目和所属会话" : items.count == 1 ? "已删除会话" : "已清理 \(items.count) 条空会话")
        return true
    }
}
