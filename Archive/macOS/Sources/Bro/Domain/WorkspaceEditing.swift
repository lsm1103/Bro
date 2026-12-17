import Foundation
import BroStorage
import BroACP

extension WorkspaceModel {
    func addPerson(_ name: String, role: String, description: String, provider: ACPProvider) {
        guard !bro.enabled else { return }
        guard !name.trimmed.isEmpty, !role.trimmed.isEmpty else { return }
        let person = Person(name: name.trimmed)
        let agent = AgentProfile.create(for: person, provider: provider, role: role.trimmed, summary: description.trimmed)
        if perform({
            try store.transaction {
                try store.put(person, in: .members, id: person.id)
                try store.put(agent, in: .agents, id: agent.id)
            }
        }) {
            people.append(person)
            agents.append(agent)
            panel = nil
            announce("角色已添加到本机")
        }
    }

    func saveAgent(_ edited: AgentProfile, asPrimary: Bool) {
        guard !bro.enabled || (edited.id == prefs.primaryID && edited.isMine) else { return }
        guard tasks.isEmpty else { errorMessage = "请先结束运行中的会话，再修改模型连接。"; return }
        guard !edited.isRemote else { return }
        var role = edited
        role.role = role.role.trimmed
        role.configuration.executable = role.configuration.executable.trimmed
        guard !role.role.isEmpty, !role.configuration.executable.isEmpty else { return }
        let existing = agent(role.id)
        let changing = existing != nil && role != existing
        if let existing, changing { role.revision = existing.revision + 1 }
        var settings = prefs
        let primaryChanged = asPrimary && role.isMine && role.enabled && role.id != primary.id
        if primaryChanged { settings.primaryID = role.id }
        guard role.id != settings.primaryID || role.enabled else { errorMessage = "请先指定另一个主 Agent。"; return }
        var updated = savedSessions + settings.editors
        for i in updated.indices {
            if !role.enabled {
                updated[i].targetIDs.removeAll { $0 == role.id }
                updated[i].participantIDs.removeAll { $0 == role.id }
                if updated[i].targetIDs.isEmpty && updated[i].mode != .solo { updated[i].mode = .auto }
                if updated[i].mode == .discuss && updated[i].targetIDs.count == 1 { updated[i].mode = .direct }
            }
            if primaryChanged {
                updated[i].excludedIDs.removeAll { $0 == role.id }
                updated[i].participantIDs.removeAll { $0 == role.id || $0 == prefs.primaryID }
                updated[i].participantIDs.insert(role.id, at: 0)
            }
        }
        let editorChanges = Array(updated.dropFirst(savedSessions.count))
        settings.drafts = editorChanges.isEmpty ? nil : editorChanges
        updated = Array(updated.prefix(savedSessions.count))
        let newGrants = changing ? revoking(grants, reason: "角色配置已更改") { $0.recipientID == role.id } : grants
        guard perform({
            try store.transaction {
                try store.put(role, in: .agents, id: role.id)
                try store.put(settings, in: .settings, id: FirstRun.settingsID)
                for (old, new) in zip(savedSessions, updated) where old != new { try store.put(new, in: .sessions, id: new.id) }
                try saveChangedGrants(newGrants)
            }
        }) else { return }
        if let idx = agents.firstIndex(where: { $0.id == role.id }) { agents[idx] = role } else { agents.append(role) }
        prefs = settings
        savedSessions = updated
        let removed = newGrants != grants
        grants = newGrants
        panel = nil
        team.refreshRoles()
        announce(removed ? "已保存，原配置的共享授权已撤销" : "已保存模型连接")
    }

    func inviteToCurrent(_ agent: AgentProfile) {
        guard agent.enabled else { return }
        if !session.targetIDs.contains(agent.id) { toggleTarget(agent.id) }
        page = .chat
    }

    func saveNote(_ doc: KnowledgeDocument) {
        guard !doc.title.trimmed.isEmpty, !doc.body.trimmed.isEmpty else { return }
        if perform({
            try store.saveDocument(doc)
            try synchronizeDocuments()
        }) { panel = nil; announce("已保存到本机知识库") }
    }

    func deleteNote(_ doc: KnowledgeDocument) {
        if perform({
            try store.deleteDocument(doc)
            try synchronizeDocuments()
        }) { panel = nil; announce("已删除文档并更新索引") }
    }

    func rebuildKnowledgeIndex() {
        if perform({
            try store.rebuildIndex()
            try synchronizeDocuments()
        }) { announce("已按 Markdown 原文重建索引") }
    }

    func synchronizeDocuments() throws {
        let current = try store.documents()
        let changed = revoking(grants, reason: "知识原文已变更或删除") { g in
            g.source.kind == .document && !current.contains { d in
                d.id == g.source.id && d.body == g.source.text && d.project == g.project && d.title == g.source.title
            }
        }
        if grants != changed { try commitRevocations(changed) }
        documents = current
        team.desk.revalidate()
    }

    func grantChoices(project: String) -> [SourceExcerpt] {
        let excerpts = sessions.flatMap { s -> [SourceExcerpt] in
            let messages = histories[s.id] ?? []
            let turns = Set(messages.filter { $0.kind == .user && ($0.broProject ?? s.project) == project }.map(\.turnID))
            let excluded = Set(messages.filter { $0.kind == .user && ($0.broProject ?? s.project) != project }.map(\.turnID))
            return messages.filter {
                (s.project == project ? !excluded.contains($0.turnID) : turns.contains($0.turnID)) &&
                    !$0.isStreaming && !$0.interrupted && $0.kind != .notice && !$0.text.trimmed.isEmpty
            }.map { m in
                SourceExcerpt(id: m.id, kind: .message, title: s.project == project ? s.title : "布洛协作",
                              text: m.text, sessionID: s.id, origin: m.authorLabel ?? agent(m.authorID)?.label ?? "我",
                              project: project, messageIDs: [m.id])
            }
        }
        return excerpts + documents.filter { $0.project == project }.map { doc in
            SourceExcerpt(id: doc.id, kind: .document, title: doc.title, text: doc.body, sessionID: doc.sourceSessionID,
                          origin: "知识库", project: doc.project)
        }
    }

    func authorize(excerpts: [SourceExcerpt], for recipient: AgentProfile, topics: [String], summary: String) {
        guard !excerpts.isEmpty, !topics.isEmpty, let project = excerpts.first?.project,
              !recipient.isRemote, agent(recipient.id) == recipient, recipient.enabled,
              excerpts.allSatisfy({ $0.project == project }),
              summary.trimmed.isEmpty || excerpts.count == 1 else { return }
        let rules = excerpts.map {
            Grant(project: project, recipientID: recipient.id, recipientRevision: recipient.revision,
                  recipient: recipient.label, source: $0, topics: topics, summary: summary.trimmed)
        }
        guard perform({
            try synchronizeDocuments()
            let choices = grantChoices(project: project)
            guard excerpts.allSatisfy({ choices.contains($0) }) else {
                throw BroError.message("所选内容已更改，请重新打开并确认原文。")
            }
            guard rules.allSatisfy({ $0.value.count <= 12_000 }) else {
                throw BroError.message("单段资料超过 12,000 字，请只选一段并填写可共享的摘要。")
            }
            guard !grants.contains(where: { previous in
                previous.active && previous.recipientID == recipient.id && previous.project == project &&
                excerpts.contains { $0.id == previous.source.id && $0.kind == previous.source.kind }
            }) else { throw BroError.message("有重复的授权，请先撤销该角色对应的旧规则。") }
            try store.transaction { for rule in rules { try store.put(rule, in: .grants, id: rule.id) } }
        }) else { return }
        grants += rules
        panel = nil
        announce("已授权 \(rules.count) 段资料")
    }

    private func revoking(_ original: [Grant], reason: String, where filter: (Grant) -> Bool) -> [Grant] {
        original.map { item in
            var copy = item
            if item.active && filter(item) { copy.revokedAt = Date(); copy.reason = reason }
            return copy
        }
    }

    private func saveChangedGrants(_ changed: [Grant]) throws {
        for (old, new) in zip(grants, changed) where old != new { try store.put(new, in: .grants, id: new.id) }
    }

    private func commitRevocations(_ changed: [Grant]) throws {
        try store.transaction { try saveChangedGrants(changed) }
        let forbidden = Set(changed.filter { !$0.active }.map(\.id))
        grants = changed
        for (sid, ids) in runGrants where !ids.isDisjoint(with: forbidden) { tasks[sid]?.cancel() }
    }

    func revoke(ids: Set<String>) {
        let changed = revoking(grants, reason: "本人撤销") { ids.contains($0.id) }
        if perform({ try commitRevocations(changed) }) {
            announce("已阻止后续读取，已发出的内容无法收回")
        }
    }

    /// 在每次请求发送前校验。配置、项目、原文或问题范围任一不符，均不带入请求。
    func matchingGrants(_ role: AgentProfile, session: ChatSession, question: String, subquestion: String) throws -> [Grant] {
        let relevant = grants.filter { rule in
            rule.active && rule.project == session.project && rule.recipientID == role.id &&
            rule.recipientRevision == role.revision && rule.topics.contains { keyword in
                !keyword.trimmed.isEmpty && question.localizedCaseInsensitiveContains(keyword) &&
                    subquestion.localizedCaseInsensitiveContains(keyword)
            }
        }
        guard !relevant.isEmpty else { return [] }
        if relevant.contains(where: { $0.source.kind == .document }) { try synchronizeDocuments() }
        return Array(relevant.filter { g in
            guard grants.contains(where: { $0.id == g.id && $0.active }) else { return false }
            if g.source.kind == .message {
                guard let sid = g.source.sessionID,
                      allSessions.contains(where: { $0.id == sid && $0.project == session.project && !$0.archived }),
                      let message = histories[sid]?.first(where: { $0.id == g.source.id }),
                      message.text == g.source.text, !message.interrupted, !message.isStreaming else { return false }
            }
            return true
        }.prefix(5))
    }
}
