import Foundation
import BroACP
import BroStorage

struct ConsultationRequest: Codable, Hashable {
    var id: String
    var question: String
}

struct Plan: Codable, Equatable {
    var answer: String?
    var requests: [ConsultationRequest]?

    /// 模型输出只决定在本轮候选集中向谁提问，不得指定路径、权限或任意可执行程序。
    static func parse(_ text: String, candidates: [AgentProfile]) throws -> Plan {
        var content = text.trimmed
        if content.hasPrefix("~~~") || content.hasPrefix(String(repeating: "\u{60}", count: 3)) {
            content = content.components(separatedBy: .newlines).dropFirst().dropLast().joined(separator: "\n").trimmed
        }
        guard let plan = try? JSONDecoder().decode(Self.self, from: Data(content.utf8)) else {
            guard !content.hasPrefix("{"), !content.hasPrefix("["), !content.isEmpty else {
                throw BroError.message("主 Agent 没有返回有效的咨询计划。本轮未向其他角色发送内容。")
            }
            return Plan(answer: content)
        }
        let allowed = Set(candidates.filter(\.enabled).map(\.id))
        var seen = Set<String>()
        let requests = (plan.requests ?? []).filter { item in
            allowed.contains(item.id) && !item.question.trimmed.isEmpty &&
                item.question.count <= 2000 && seen.insert(item.id).inserted
        }
        if !requests.isEmpty { return Plan(requests: Array(requests.prefix(3))) }
        guard let answer = plan.answer?.trimmed, !answer.isEmpty else {
            throw BroError.message("主 Agent 未选出可用的角色或直接回答。可用 @ 指定本轮对象。")
        }
        return Plan(answer: answer)
    }
}

struct TurnContext {
    let session: ChatSession
    let id: String
    let question: String
    let host: AgentProfile
    let choices: [AgentProfile]
    let targets: [AgentProfile]
    let prior: [SourceExcerpt]
    let priorGrants: Set<String>
}

struct TurnReply {
    let role: AgentProfile
    let text: String
    let logID: String
    let audience: ReplyAudience
}

/// 主持人可选出原话中的一小段。编号只在本次候选清单内有效，没有自由文本转发通道。
struct RelayPlan: Codable {
    struct Link: Codable {
        let from: Int
        let to: Int
        let quote: String
    }

    let links: [Link]

    static func selections(_ input: String, among replies: [TurnReply]) -> [(target: TurnReply, excerpt: TurnReply)] {
        guard let plan = try? JSONDecoder().decode(Self.self, from: Data(input.utf8)) else { return [] }
        var result: [(TurnReply, TurnReply)] = []
        var used = Set<String>()
        for link in plan.links {
            guard link.from > 0, link.from <= replies.count, link.to > 0, link.to <= replies.count else { continue }
            let sender = replies[link.from - 1]
            let recipient = replies[link.to - 1]
            let quote = link.quote.trimmed
            guard sender.audience == .selected, recipient.audience == .selected,
                  sender.role.id != recipient.role.id, !quote.isEmpty, quote.count <= 240,
                  sender.text.prefix(4000).contains(quote), used.insert(recipient.role.id).inserted else { continue }
            result.append((recipient, TurnReply(role: sender.role, text: quote, logID: sender.logID, audience: .selected)))
            if result.count == 2 { break }
        }
        return result
    }
}

extension WorkspaceModel {
    func send() {
        guard canSend else { return }
        if grants.contains(where: { $0.active && $0.source.kind == .document && $0.project == session.project }) {
            // 先使外部修改过的资料失效，然后再计算本轮可用历史。
            guard perform({ try synchronizeDocuments() }) else { return }
        }
        let original = session
        let question = original.draft.trimmed
        let host = primary
        let turnID = UUID().uuidString
        let candidates = availableAgents.filter {
            $0.id != host.id && !original.excludedIDs.contains($0.id) &&
                (!$0.isRemote || original.mode != .auto || (bro.enabled ? bro.canAuto($0, project: original.project) :
                    (team.automaticallyConsults(original.project) && team.canConsultAutomatically($0, project: original.project))))
        }
        let needsHistory = original.mode != .direct || targets.first?.id == host.id
        let prior = needsHistory ? hostContext(for: original) : []
        let priorIDs = Set(prior.map(\.id))
        let turns = Set(messages.filter { priorIDs.contains($0.id) }.map(\.turnID))
        let related = records.filter { $0.sessionID == original.id && turns.contains($0.turnID) }
        let dependencies = Set(related.flatMap(\.dependentGrants))
        let ctx = TurnContext(session: original, id: turnID, question: question, host: host,
                              choices: candidates, targets: targets, prior: prior, priorGrants: dependencies)
        var next = original
        if messages.isEmpty && next.title == "新会话" { next.title = question.singleLine.shortened(25) }
        next.draft = ""
        next.updatedAt = Date()
        // 点名与多方讨论都只影响本轮；手动开启的「仅自己」保留到本人关闭。
        if next.mode != .solo { next.mode = .auto }
        next.targetIDs = []
        let user = ChatMessage(sessionID: next.id, turnID: turnID, text: question, kind: .user, mode: original.mode)
        guard perform({ try upsert(user, updating: next) }) else { return }
        resetInspection()
        let sid = next.id
        statuses[sid] = "正在准备"
        runGrants[sid] = dependencies
        tasks[sid] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.statuses[sid] = nil
                self.tasks[sid] = nil
                self.runGrants[sid] = nil
            }
            do {
                try Task.checkCancellation()
                try await self.execute(ctx)
            } catch {
                let note = (Task.isCancelled || error is CancellationError) ? "本轮已停止" : error.localizedDescription
                self.appendNotice(note, to: ctx)
            }
        }
    }

    func cancel() { tasks[prefs.currentID]?.cancel() }

    func cancelAll() { for task in tasks.values { task.cancel() } }

    private func hostContext(for s: ChatSession) -> [SourceExcerpt] {
        let inactive = Set(grants.filter { !$0.active }.map(\.id))
        var blockedTurns = Set(records.filter {
            $0.sessionID == s.id && !$0.dependentGrants.isDisjoint(with: inactive)
        }.map(\.turnID))
        blockedTurns.formUnion((histories[s.id] ?? []).filter {
            $0.kind == .user && ($0.broProject ?? s.project) != s.project
        }.map(\.turnID))
        // 仅当前会话的可见问答。忽略隐藏咨询、草稿、中断、已撤销授权关联的轮次。
        let completed = Set((histories[s.id] ?? []).filter { $0.kind == .answer && !$0.interrupted && !$0.isStreaming }.map(\.turnID))
        return (histories[s.id] ?? []).filter {
            ($0.kind == .user || $0.kind == .answer) && !blockedTurns.contains($0.turnID) && completed.contains($0.turnID)
        }.suffix(12).map { m in
            SourceExcerpt(id: m.id, kind: .message, title: s.title, text: m.text.shortened(1600), sessionID: s.id,
                          origin: m.kind == .user ? "我" : (m.authorLabel ?? "答复"), project: s.project, messageIDs: [m.id])
        }
    }

    private func execute(_ ctx: TurnContext) async throws {
        switch ctx.session.mode {
        case .solo:
            _ = try await ask(ctx, role: ctx.host, question: ctx.question, stage: .solo)
        case .direct:
            guard let target = ctx.targets.first else { throw BroError.message("请指定直接对话的角色。") }
            _ = try await ask(ctx, role: target, question: ctx.question, stage: .direct)
        case .auto:
            if ctx.choices.isEmpty {
                _ = try await ask(ctx, role: ctx.host, question: ctx.question, stage: .solo)
                return
            }
            let result = try await ask(ctx, role: ctx.host, question: ctx.question, stage: .plan)
            let plan = try Plan.parse(result.text, candidates: ctx.choices)
            if let direct = plan.answer {
                // 分配任务的请求不加载授权原文。若需要这些材料，交由独立的答复请求读取。
                let rules = try matchingGrants(ctx.host, session: ctx.session, question: ctx.question, subquestion: ctx.question)
                if !rules.isEmpty {
                    _ = try await ask(ctx, role: ctx.host, question: ctx.question, stage: .solo)
                    return
                }
                let answer = makeMessage(ctx, role: ctx.host, question: ctx.question, logID: result.logID, kind: .answer, text: direct)
                try upsert(answer)
                return
            }
            let pairs: [(AgentProfile, String)] = (plan.requests ?? []).compactMap { r in
                guard let role = ctx.choices.first(where: { $0.id == r.id }) else { return nil }
                return (role, r.question.trimmed)
            }
            try await consult(ctx, pairs: pairs)
        case .discuss:
            try await consult(ctx, pairs: ctx.targets.map { ($0, ctx.question) })
        }
    }

    private func consult(_ ctx: TurnContext, pairs: [(AgentProfile, String)]) async throws {
        var replies: [TurnReply] = []
        var unavailable: [String] = []
        for (role, text) in pairs {
            try Task.checkCancellation()
            do {
                let discussion = ctx.session.mode == .discuss
                let earlier = discussion ? replies.filter { $0.audience == .participants } : []
                let reply = try await ask(ctx, role: role, question: text, stage: discussion ? .discuss : .consult,
                                          replies: earlier)
                replies.append(reply)
            } catch {
                try Task.checkCancellation()
                unavailable.append(role.label)
                appendNotice("\(role.label) 未完成回复。\(error.localizedDescription)", to: ctx)
            }
        }
        try Task.checkCancellation()
        guard !replies.isEmpty else { throw BroError.message("没有收到有效答复。请检查参与角色的连接配置。") }
        if ctx.session.mode == .discuss {
            replies += try await respondToDiscussion(ctx, initial: replies)
        } else if ctx.session.mode == .auto {
            replies += try await followUp(ctx, input: pairs, initial: replies)
        }
        _ = try await ask(ctx, role: ctx.host, question: ctx.question, stage: .summarize,
                          replies: replies, unavailable: unavailable)
    }

    /// 只对后续出现的新公开意见给一次回应机会。补充发言不再触发下一轮。
    func respondToDiscussion(_ ctx: TurnContext, initial: [TurnReply]) async throws -> [TurnReply] {
        let shared = initial.filter { $0.audience == .participants }
        var additional = [TurnReply]()
        for (index, earlier) in initial.enumerated() {
            guard !earlier.role.isRemote, initial.dropFirst(index + 1).contains(where: { $0.audience == .participants }) else { continue }
            do {
                let reply = try await ask(ctx, role: earlier.role, question: ctx.question, stage: .respond, replies: shared)
                if reply.text.trimmed != "无补充" { additional.append(reply) }
            } catch {
                try Task.checkCancellation()
                appendNotice("\(earlier.role.label) 未能补充意见。已保留首次发言。", to: ctx)
            }
        }
        return additional
    }

    /// 先独立咨询。主持人最多为两位已回复的角色各选一个片段，无需确认时不做转述。
    private func followUp(_ ctx: TurnContext, input: [(AgentProfile, String)], initial: [TurnReply]) async throws -> [TurnReply] {
        let eligible = initial.filter { $0.audience == .selected }
        guard eligible.count > 1 else { return [] }
        let decision: TurnReply
        do {
            decision = try await ask(ctx, role: ctx.host, question: ctx.question, stage: .coordinate, replies: eligible)
        } catch {
            try Task.checkCancellation()
            appendNotice("未能决定哪些片段需要转述，直接汇总已收到的答复。", to: ctx)
            return []
        }
        var additional = [TurnReply]()
        for (target, excerpt) in RelayPlan.selections(decision.text, among: eligible) {
            guard let question = input.first(where: { $0.0.id == target.role.id })?.1,
                  agent(excerpt.role.id, project: ctx.session.project) == excerpt.role else { continue }
            do {
                let reply = try await ask(ctx, role: target.role, question: question,
                                          stage: .relay, replies: [target, excerpt])
                if reply.text.trimmed != "无补充" { additional.append(reply) }
            } catch {
                try Task.checkCancellation()
                appendNotice("\(target.role.label) 未能完成追问，已保留首次答复。", to: ctx)
            }
        }
        return additional
    }

    private func makeMessage(_ ctx: TurnContext, role: AgentProfile, question: String, logID: String,
                             kind: MessageKind, text: String = "") -> ChatMessage {
        ChatMessage(sessionID: ctx.session.id, turnID: ctx.id, text: text, authorID: role.id, kind: kind,
                    mode: ctx.session.mode, auditID: logID, question: question,
                    authorRevision: role.revision, authorLabel: role.label)
    }

    func ask(_ ctx: TurnContext, role: AgentProfile, question: String, stage: RunStage,
                     replies: [TurnReply] = [], unavailable: [String] = []) async throws -> TurnReply {
        try Task.checkCancellation()
        let sid = ctx.session.id
        let title = allSessions.first { $0.id == sid }?.title ?? ctx.session.title
        guard agent(role.id, project: ctx.session.project) == role, role.enabled else { throw BroError.message("该角色已停用或配置已变更。") }
        if role.isRemote {
            return try await askRemote(ctx, role: role, question: question, stage: stage)
        }
        let internalStep = stage == .plan || stage == .coordinate
        let followUp = stage == .respond || stage == .relay
        let rules = internalStep ? [] : try matchingGrants(role, session: ctx.session, question: ctx.question, subquestion: question)
        try Task.checkCancellation()
        let audience: ReplyAudience
        if !rules.isEmpty { audience = .host }
        else if stage == .discuss { audience = .participants }
        else if stage == .consult && !ctx.choices.isEmpty { audience = .selected }
        else { audience = .host }
        let hostOnly = [.plan, .solo, .summarize].contains(stage) || (stage == .direct && role.id == ctx.host.id)
        var excerpts = hostOnly ? ctx.prior : []
        for rule in rules {
            var provided = rule.source
            provided.text = rule.value
            provided.origin = "共享授权 · " + rule.disclosure
            excerpts.append(provided)
        }
        for (index, response) in replies.enumerated() {
            let origin: String
            switch stage {
            case .coordinate:
                guard response.audience == .selected else { continue }
                origin = "编号 \(index + 1) · \(response.role.label)"
            case .discuss, .respond:
                guard response.audience == .participants else { continue }
                origin = response.role.id == role.id ? "自己的首次发言" : "本轮公开发言 · \(response.role.label)"
            case .relay:
                guard response.audience == .selected else { continue }
                origin = response.role.id == role.id ? "自己的首次答复" : "主 Agent 转述 · \(response.role.label)"
            default: origin = response.role.label
            }
            excerpts.append(.init(id: response.logID, kind: .message, title: title, text: response.text.shortened(4000), sessionID: sid,
                                  origin: origin, project: ctx.session.project))
        }
        let prompt = PromptFactory.make(ctx, role: role, question: question, stage: stage, excerpts: excerpts, unavailable: unavailable, audience: audience)
        var log = ReadRecord(sessionID: sid, sessionTitle: title, project: ctx.session.project, turnID: ctx.id,
                             agentID: role.id, recipient: role.label, engine: isDemo ? "离线演示" : role.provider.displayName,
                             stage: stage, question: question, sentText: prompt, sources: excerpts, grantIDs: rules.map(\.id))
        let kind: MessageKind = [.discuss, .consult, .respond, .relay].contains(stage) ? .consultation : .answer
        if kind == .consultation { log.audience = audience }
        if hostOnly && !ctx.priorGrants.isEmpty { log.inheritedGrantIDs = ctx.priorGrants.sorted() }
        if stage == .relay { log.relaySourceID = replies.first { $0.role.id != role.id }?.logID }
        var message = makeMessage(ctx, role: role, question: question, logID: log.id, kind: kind)
        message.isStreaming = true
        // 先写入审计请求；记录失败时，不把问题交给外部进程。
        try saveRecord(log)
        runGrants[sid, default: []].formUnion(log.grantIDs)
        if !internalStep {
            updateSession(sid) {
                if !$0.participantIDs.contains(role.id) { $0.participantIDs.append(role.id) }
            }
        }
        var content = ""
        let label = "\(role.role) · "
        statuses[sid] = label + stage.rawValue
        do {
            let events = isDemo
                ? DemoProvider.stream(ctx, role: role, question: question, stage: stage, replies: replies, sources: excerpts)
                : transport(prompt, role.configuration)
            var lastUpdate = Date.distantPast
            for try await event in events {
                try Task.checkCancellation()
                switch event {
                case .text(let delta):
                    content += delta
                    if !internalStep && !followUp && Date().timeIntervalSince(lastUpdate) >= 0.06 {
                        lastUpdate = Date()
                        message.text = content
                        try upsert(message)
                    }
                case .status(let state): statuses[sid] = label + state
                case .permissionDenied(let event): log.events.append(event)
                }
            }
            try Task.checkCancellation()
            guard !content.trimmed.isEmpty else { throw BroError.message("未收到可见的文字回复。") }
            log.outcome = isDemo ? "演示完成" : "已完成"
            log.answer = content
            log.finishedAt = Date()
            try saveRecord(log)
            if !internalStep && !(followUp && content.trimmed == "无补充") {
                message.text = content.trimmed
                message.isStreaming = false
                try upsert(message)
            }
            return TurnReply(role: role, text: content, logID: log.id, audience: audience)
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError
            log.outcome = cancelled ? "已停止" : "未完成"
            log.answer = content
            if !cancelled { log.events.append(error.localizedDescription) }
            log.finishedAt = Date()
            try saveRecord(log)
            if !internalStep && !content.isEmpty {
                message.text = content.trimmed + "\n（回复已中断）"
                message.isStreaming = false
                message.interrupted = true
                try upsert(message)
            }
            throw error
        }
    }

    // 团队请求独走网络通道。不得给远端角色套用本机的授权、上下文或 ACP 配置。
    private func askRemote(_ ctx: TurnContext, role: AgentProfile, question: String, stage: RunStage) async throws -> TurnReply {
        guard !isDemo, [.direct, .consult, .discuss].contains(stage), bro.enabled || team.project(ctx.session.project) != nil else {
            throw BroError.message("对方仅能接收单独发给本人的问题。")
        }
        let sid = ctx.session.id
        var log = ReadRecord(sessionID: sid, sessionTitle: ctx.session.title, project: ctx.session.project,
                             turnID: ctx.id, agentID: role.id, recipient: role.label, engine: "局域网 · 布洛",
                             stage: stage, question: question, sentText: question, sources: [], grantIDs: [])
        log.audience = .host
        try saveRecord(log)
        updateSession(sid) { if !$0.participantIDs.contains(role.id) { $0.participantIDs.append(role.id) } }
        statuses[sid] = "正在咨询 \(role.label)"
        do {
            let result = try await team.request(id: log.id, project: ctx.session.project, role: role, question: question,
                                                automatic: ctx.session.mode == .auto) { [weak self] in
                self?.statuses[sid] = "等待 \(role.name) 确认答复"
            }
            try Task.checkCancellation()
            let kind: MessageKind = stage == .direct ? .answer : .consultation
            var message = makeMessage(ctx, role: role, question: question, logID: log.id, kind: kind, text: result.text)
            let source = result.source.isEmpty ? "布洛回复" : result.source.singleLine
            message.teamSource = source
            log.answer = result.text
            log.outcome = source
            log.teamSource = source
            log.finishedAt = Date()
            try saveRecord(log)
            try upsert(message)
            return TurnReply(role: role, text: result.text, logID: log.id, audience: .host)
        } catch {
            log.outcome = Task.isCancelled ? "已停止" : "未完成"
            log.events.append(Task.isCancelled ? "本轮已停止" : error.localizedDescription)
            log.finishedAt = Date()
            try saveRecord(log)
            throw error
        }
    }

    func upsert(_ message: ChatMessage, updating next: ChatSession? = nil) throws {
        let sid = message.sessionID
        let draft = prefs.editors.first { $0.id == sid }
        var settings = prefs
        var committed = next ?? draft
        guard next?.id == nil || next?.id == sid,
              draft != nil || savedSessions.contains(where: { $0.id == sid }) else {
            throw BroError.message("找不到对应的会话，已停止写入。")
        }
        if let draft {
            settings.drafts = settings.editors.filter { $0.id != draft.id }
            if next == nil && draft.title == "新会话" { committed?.title = message.text.singleLine.shortened(25) }
        }
        if let committed {
            try store.transaction {
                if draft != nil { try store.put(settings, in: .settings, id: FirstRun.settingsID) }
                try store.put(committed, in: .sessions, id: sid)
                try store.put(message, in: .messages, id: message.id, sessionID: sid)
            }
            if draft != nil { prefs = settings }
            replaceSession(committed)
        } else {
            try store.put(message, in: .messages, id: message.id, sessionID: sid)
        }
        if let i = histories[sid]?.firstIndex(where: { $0.id == message.id }) { histories[sid]?[i] = message }
        else { histories[sid, default: []].append(message) }
    }

    private func saveRecord(_ record: ReadRecord) throws {
        try store.put(record, in: .audits, id: record.id, sessionID: record.sessionID)
        if let i = records.firstIndex(where: { $0.id == record.id }) { records[i] = record }
        else { records.insert(record, at: 0) }
    }

    func appendNotice(_ text: String, to ctx: TurnContext) {
        let note = ChatMessage(sessionID: ctx.session.id, turnID: ctx.id, text: text, kind: .notice, mode: ctx.session.mode)
        perform { try upsert(note) }
    }
}
