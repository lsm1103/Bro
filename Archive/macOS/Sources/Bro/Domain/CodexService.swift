import AppKit
import BroStorage
import BroACP

/// 宿主只提供具体的子问题、摘录和最终结论。模型提示、路径、授权 ID 不在协议中。
struct CodexRequest: Codable {
    struct Link: Codable {
        var from: String
        var to: String
        var quote: String
    }
    var action: String
    var workspace: String?
    var scope: String?
    var session: String?
    var project: String?
    var mode: String?
    var questions: [ConsultationRequest]?
    var requestId: String?
    var turn: String?
    var links: [Link]?
    var conclusion: String?
    var page: String?
    var control: BroControl?
    var pluginHost: ACPProvider?
    var background: Bool?
    var consoleVersion: Int?
    var host: ACPProvider { pluginHost ?? .codex }
}

/// 和 macOS 窗口使用完全相同的 WorkspaceModel。只有创建于本接入点的轮次可以返回给宿主。
@MainActor
final class CodexService {
    nonisolated static let hostID = "bro.host.codex"
    typealias Output = [String: Any]
    let model: WorkspaceModel
    private var workspace: String { model.isDemo ? "demo" : "personal" }
    private var inactive: Set<String> { Set(model.grants.filter { !$0.active }.map(\.id)) }
    private var denied: BroError { .message("本次协作不存在、已归档或不属于当前会话。") }

    init(model: WorkspaceModel) { self.model = model }

    func run(_ r: CodexRequest) async throws -> Output {
        try Task.checkCancellation()
        guard r.host == .codex || ["status","open","ask","relay","finish","session"].contains(r.action) else { throw denied }
        if r.action == "control", let input = r.control {
            if input.op == "update", input.fields["kind"]?.hasPrefix("history") == true {
                guard model.bro.enabled, !model.isDemo, r.workspace == "personal", model.managedByCodex,
                      input.context == consoleContext else { throw staleConsole }
                return try await history(input.fields)
            }
            if input.op == "provider" {
                guard model.bro.enabled, !model.isDemo, r.workspace == "personal",
                      model.managedByCodex, input.context == consoleContext,
                      let provider = ACPProvider(rawValue: input.fields["provider"] ?? "") else { throw staleConsole }
                var primary = model.primary
                if primary.provider != provider {
                    primary.provider = provider
                    primary.configuration = provider.configuration
                }
                if input.fields["kind"] == "test" {
                    try await ACPClient.probe(configuration: primary.configuration)
                    guard model.managedByCodex, input.context == consoleContext else { throw staleConsole }
                } else {
                    guard input.fields.count == 1, model.tasks.isEmpty, model.codexJobs.isEmpty, !model.bro.busy else {
                        throw BroError.message("请等当前任务和咨询完成后再切换模型。")
                    }
                    if primary.provider != model.primary.provider { model.saveAgent(primary, asPrimary: true) }
                    guard model.primary.provider == provider else { throw BroError.message("未能保存模型连接。") }
                }
                return consoleState()
            }
            return try manage(input, expected: r.workspace)
        }
        if let expected = r.workspace, expected != workspace {
            throw BroError.message("当前布洛工作区与指定的工作区不符。请在布洛设置里切换。")
        }
        if let scope = r.scope, scope.count != 64 || !scope.allSatisfy(\.isHexDigit) { throw denied }
        if r.action == "open", r.session == nil { return try open(r) }
        try authorize(r.host)
        switch r.action {
        case "status", "workspace":
            return directory(full: r.action == "workspace", scope: r.scope, host: r.host)
        case "thread", "session":
            guard let s = try bound(r) else {
                return ["workspace": workspace, "turns": [], "message": "当前对话尚未关联布洛协作。"]
            }
            if let turn = r.turn {
                guard r.session != nil, r.workspace == workspace,
                      let user = model.histories[s.id]?.first(where: { $0.turnID == turn && $0.codexRequestID != nil })
                else { throw denied }
                return common(s).merging(turnContent(user, in: s, trim: false)) { _, value in value }
            }
            var output = common(s)
            let history = (model.histories[s.id] ?? []).filter { $0.codexRequestID != nil }
            output["totalTurns"] = history.count
            output["turns"] = history.suffix(12).map {
                turnContent($0, in: s, trim: true)
            }
            output["running"] = model.tasks[s.id] != nil
            return output
        case "open": return try open(r)
        case "ask", "relay", "finish":
            guard r.workspace == workspace else { throw BroError.message("请明确指定工作区。") }
            if r.action == "ask" { return try await start(r) }
            guard let s = try bound(r), let turn = r.turn,
                  let line = model.histories[s.id]?.last(where: { $0.codexRequestID != nil }),
                  line.turnID == turn, line.mode != .direct, model.tasks[s.id] == nil else { throw denied }
            let messages = model.histories[s.id] ?? []
            guard messages.last?.turnID == turn, hasReply(line, in: s), !blocked(line, in: s) else {
                throw BroError.message("本轮没有可用回复、已结束或授权已经撤销。请重新提问。")
            }
            let existing = messages.first { $0.turnID == turn && $0.authorID == Self.hostID }
            if r.action == "finish" {
                guard let text = r.conclusion?.trimmed, !text.isEmpty, text.count <= 4000 else {
                    throw BroError.message("请提供不超过 4000 字的结论。")
                }
                if let existing {
                    guard existing.text == text else { throw BroError.message("本轮已记录结论，不可覆盖。") }
                } else {
                    let final = ChatMessage(sessionID: s.id, turnID: turn, text: text, authorID: Self.hostID,
                                            kind: .answer, mode: line.mode, authorLabel: r.host.displayName + " · 主持")
                    try model.upsert(final)
                    model.updateSession(s.id) { $0.updatedAt = Date() }
                }
                return ["workspace": workspace, "message": "主持结论已记入布洛。"]
            }
            guard existing == nil, line.mode == .auto else { throw denied }
            return try await relay(r, line, in: s)
        default: throw BroError.message("不支持此操作。")
        }
    }

    private func authorize(_ host: ACPProvider) throws {
        guard model.pluginAllowed(host) else {
            throw BroError.message("布洛连接已关闭。请在布洛工作区设置里开启「允许本机 \(host.displayName) 连接」，或进入离线演示。")
        }
    }

    private func bound(_ r: CodexRequest) throws -> ChatSession? {
        if let key = r.session {
            guard let s = model.sessions.first(where: { $0.codexKey == key }),
                  (s.pluginHost ?? .codex) == r.host,
                  s.codexScope == nil || s.codexScope == r.scope else { throw denied }
            return s
        }
        guard let scope = r.scope else { return nil }
        let matches = model.sessions.filter { $0.codexScope == scope && $0.codexKey != nil && ($0.pluginHost ?? .codex) == r.host }
        guard matches.count <= 1 else { throw denied }
        return matches.first
    }

    private func directory(full: Bool, scope: String?, host: ACPProvider) -> Output {
        if model.bro.enabled { return broDirectory(full: full, scope: scope, host: host) }
        var output: Output = ["workspace": workspace, "projects": model.projects]
        let team = model.team
        let boundProject = scope.flatMap { key in
            model.sessions.first { $0.codexScope == key && ($0.pluginHost ?? .codex) == host }?.project
        }
        let preferred = boundProject ?? (team.project(model.session.project) != nil ? model.session.project : team.defaultProject)
        if let identity = team.settings {
            let catalog: [Output] = team.projects.map { group in
                ["name": group.name, "autoConsult": team.automaticallyConsults(group.name),
                 "members": team.participants(in: group.name).map(\.name)]
            }
            let members: [Output] = team.members.map { member in
                let permitted = team.projects.filter { $0.includes(member.id) }.map(\.name)
                let canAsk = permitted.filter { name in
                    team.directoryProfiles(for: name).contains { $0.enabled && $0.personID == "lan." + member.id }
                }
                return ["name": member.name, "broName": member.broName, "mine": member.id == identity.memberID,
                        "online": team.connected && member.online, "paused": member.paused,
                        "projects": permitted, "canAsk": canAsk.contains(preferred), "canAskIn": canAsk]
            }
            output["team"] = ["name": identity.name, "project": team.project(preferred)?.name ?? "",
                              "connected": team.connected, "autoConsult": team.automaticallyConsults(preferred),
                              "me": identity.displayName, "members": members, "projects": catalog] as Output
        }
        func entry(_ role: AgentProfile, project: String?) -> Output {
            var row: Output = ["id": role.id, "name": role.name, "role": role.role,
                               "mine": role.isMine, "summary": role.summary.shortened(160)]
            if let project {
                row["remote"] = true
                row["contact"] = role.isContact
                if let member = team.members.first(where: { "lan." + $0.id == role.personID }) {
                    row["broName"] = member.broName
                }
                row["automatic"] = team.canConsultAutomatically(role, project: project)
                row["autoConsult"] = team.automaticallyConsults(project)
                row["project"] = project
            }
            if full {
                row["enabled"] = role.enabled
                row["provider"] = role.isRemote ? "局域网团队" : (model.isDemo ? "离线演示" : role.provider.displayName)
                row["person"] = role.personID
            }
            return row
        }
        var roles = model.agents.filter { full || $0.enabled }.map { entry($0, project: nil) }
        for group in team.projects where boundProject == nil || group.name == boundProject {
            roles += team.directoryProfiles(for: group.name).filter { full || $0.enabled }.map { entry($0, project: group.name) }
        }
        output["roles"] = roles
        if let scope, let s = model.sessions.first(where: { $0.codexScope == scope && ($0.pluginHost ?? .codex) == host }) {
            output["session"] = s.codexKey
            output["project"] = s.project
        }
        // 只有应用页面使用这些目录字段。知识正文、授权片段、原始提示与适配器参数留在客户端。
        if full {
            output["consoleVersion"] = 5
            output["managed"] = model.managedByCodex
            output["knowledge"] = model.documents.prefix(100).map { ["title": $0.title.shortened(128), "detail": $0.project] }
            output["grants"] = model.grants.prefix(100).map {
                ["title": $0.recipient, "detail": $0.project + " · " + ($0.active ? $0.disclosure : "已撤销")]
            }
            output["audit"] = model.records.prefix(100).map {
                ["title": $0.recipient, "detail": $0.project + " · " + $0.stage.rawValue + " · " + $0.outcome,
                 "date": $0.createdAt.formatted(date: .abbreviated, time: .shortened)]
            }
        }
        return output
    }

    private func open(_ r: CodexRequest) throws -> Output {
        guard let page = Page(rawValue: r.page ?? ""), model.panel == nil, !model.searchVisible else {
            throw BroError.message("请先关闭布洛中的弹窗，再打开目标页面。")
        }
        if r.session != nil {
            guard let s = try bound(r) else { throw denied }
            model.openSession(s.id)
            if page == .chat { model.inspect() }
        }
        model.page = page
        revealWorkspaceWindow()
        return ["message": "已在布洛打开" + page.title]
    }

    private func common(_ s: ChatSession) -> Output {
        ["workspace": workspace, "session": s.codexKey ?? "", "project": s.project, "title": s.title]
    }

    private func blocked(_ user: ChatMessage, in s: ChatSession) -> Bool {
        let revoked = inactive
        return model.records.contains {
            $0.sessionID == s.id && $0.turnID == user.turnID && !$0.dependentGrants.isDisjoint(with: revoked)
        }
    }

    private func hasReply(_ user: ChatMessage, in s: ChatSession) -> Bool {
        (model.histories[s.id] ?? []).contains {
            $0.turnID == user.turnID && !$0.interrupted && !$0.isStreaming && $0.auditID != nil
        }
    }

    private func turnContent(_ user: ChatMessage, in s: ChatSession, trim: Bool) -> Output {
        var data: Output = ["turn": user.turnID, "mode": user.mode.rawValue, "question": user.text]
        if let project = user.broProject { data["project"] = project }
        let messages = (model.histories[s.id] ?? []).filter { $0.turnID == user.turnID && !$0.isStreaming && !$0.interrupted }
        let records = model.records.filter { $0.sessionID == s.id && $0.turnID == user.turnID }
        if blocked(user, in: s) {
            data["replies"] = [Output]()
            data["withheld"] = true
            return data
        }
        var replies = [Output]()
        for m in messages {
            if m.authorID == Self.hostID {
                data["conclusion"] = trim ? m.text.shortened(1400) : m.text
            } else if let id = m.auditID, let log = records.first(where: { $0.id == id }) {
                let limit = trim ? 1400 : 12000
                replies.append(["id": log.agentID, "label": log.recipient, "text": m.text.shortened(limit),
                                "question": log.question, "audience": (log.audience ?? .host).rawValue,
                                "stage": log.stage.rawValue, "sources": log.sources.count, "teamSource": log.teamSource ?? "",
                                "grants": log.grantIDs.count, "truncated": m.text.count > limit])
            }
        }
        data["replies"] = replies
        if user.mode == .direct, let target = user.codexQuestions?.first?.id, target.hasPrefix("lan."), replies.isEmpty {
            let active = model.codexJobs.contains(s.id) && model.histories[s.id]?.last?.turnID == user.turnID
            let contact = records.first?.recipient ?? model.agent(target, project: s.project)?.label ?? "项目同事"
            data["recipient"] = contact
            data["pending"] = active
            if active {
                let review = model.statuses[s.id]?.hasPrefix("等待 ") == true && model.statuses[s.id]?.hasSuffix("确认答复") == true
                data["delivery"] = review ? "review" : "pending"
                data["message"] = review ? "对方已收到，等待本人确认答复" : "布洛已受理，正在等待答复"
            } else {
                data["delivery"] = "ended"
                data["message"] = records.first?.events.last ?? "本轮已中断，未收到答复。"
            }
            return data
        }
        let answered = Set(replies.compactMap { $0["id"] as? String })
        data["missing"] = (user.codexQuestions ?? []).filter { !answered.contains($0.id) }.map {
            model.agent($0.id, project: user.broProject ?? s.project)?.label ?? $0.id
        }
        return data
    }

    private func result(_ user: ChatMessage, in s: ChatSession) throws -> Output {
        try authorize(s.pluginHost ?? .codex)
        guard !blocked(user, in: s), hasReply(user, in: s) else {
            if let remote = model.records.first(where: {
                $0.sessionID == s.id && $0.turnID == user.turnID && $0.agentID.hasPrefix("lan.")
            }), let message = remote.events.last {
                throw BroError.message(message)
            }
            throw BroError.message("未取得可返回的答复。请在布洛查看本次协作与读取记录。")
        }
        return common(s).merging(turnContent(user, in: s, trim: false)) { _, value in value }
    }

    private func context(_ user: ChatMessage, in s: ChatSession, roles: [AgentProfile]) -> TurnContext {
        var original = s
        original.mode = user.mode
        original.project = user.broProject ?? s.project
        return TurnContext(session: original, id: user.turnID, question: user.text, host: model.primary,
                           choices: roles, targets: roles, prior: [], priorGrants: [])
    }

    private func start(_ r: CodexRequest) async throws -> Output {
        guard let request = r.requestId, !request.trimmed.isEmpty, request.count <= 80,
              let mode = ChatMode(rawValue: r.mode ?? ""), mode != .solo,
              let queries = r.questions, (1...3).contains(queries.count),
              Set(queries.map(\.id)).count == queries.count,
              queries.allSatisfy({ !$0.question.trimmed.isEmpty && $0.question.count <= 2000 }),
              mode != .direct || queries.count == 1,
              mode != .discuss || (queries.count >= 2 && Set(queries.map(\.question)).count == 1) else {
            throw BroError.message("项目、人数或子问题不符合要求。直接对话点名一位，多方讨论需要两到三位回答同一问题。")
        }
        let existing = try bound(r)
        let project = try questionProject(r, queries: queries, mode: mode)
        let live = model.bro.enabled
        let roles = try queries.map { q -> AgentProfile in
            guard let role = model.agent(q.id, project: project), role.enabled, !(existing?.excludedIDs.contains(role.id) ?? false),
                  !(existing?.excludedIDs.contains(q.id) ?? false) else {
                throw BroError.message("对方当前无法接收本次提问，请重新查看联系人及项目。")
            }
            if live {
                guard role.isRemote, role.id == q.id else { throw BroError.message("请从最新目录选择要咨询的人。") }
                guard mode != .auto || model.bro.canAuto(role, project: project) else {
                    throw BroError.message("请明确点名，或在对应项目中开启自动咨询。")
                }
            } else if role.isRemote {
                guard model.team.project(project) != nil else {
                    throw BroError.message("该成员只能接收所属团队项目的咨询。")
                }
                guard mode != .auto || model.team.automaticallyConsults(project) else {
                    throw BroError.message("团队自动咨询尚未开启。请先点名该同事，或在布洛团队页开启本项目的自动咨询。")
                }
                guard mode != .auto || model.team.canConsultAutomatically(role, project: project) else { throw BroError.message("请明确点名要联系的同事。") }
            }
            return role
        }
        let title = r.host.displayName + " · " + queries[0].question.singleLine.shortened(22)
        var s = existing ?? ChatSession(title: title, project: project, codexKey: UUID().uuidString, codexScope: r.scope,
                                        pluginHost: r.host)
        let background = r.background == true && mode == .direct && roles.first?.isRemote == true
        guard live || s.project == project else {
            throw BroError.message("项目与当前会话不符或上一轮仍在进行。")
        }
        if let prior = model.histories[s.id]?.first(where: { $0.codexRequestID == request }) {
            guard prior.codexQuestions == queries && prior.mode == mode && (prior.broProject ?? s.project) == project else {
                throw BroError.message("该请求编号已使用，请为新问题换一个编号。")
            }
            if background {
                return common(s).merging(turnContent(prior, in: s, trim: false)) { _, value in value }
            }
            return try result(prior, in: s)
        }
        guard model.tasks[s.id] == nil else {
            throw BroError.message("上一轮仍在进行，请先查看本次协作。")
        }
        s.updatedAt = Date()
        let text = (mode == .auto && queries.count > 1)
            ? zip(roles, queries).map { "\($0.role) · \($1.question)" }.joined(separator: "\n")
            : queries[0].question
        let user = ChatMessage(sessionID: s.id, turnID: UUID().uuidString, text: text, kind: .user, mode: mode,
                               codexRequestID: request, codexQuestions: queries, broProject: live ? project : nil)
        let ctx = context(user, in: s, roles: roles)
        try model.store.transaction {
            try model.store.put(s, in: .sessions, id: s.id)
            try model.store.put(user, in: .messages, id: user.id, sessionID: s.id)
        }
        model.replaceSession(s)
        model.histories[s.id, default: []].append(user)
        try await execute(ctx, background: background) { [model] in
            var replies = [TurnReply]()
            for (role, q) in zip(roles, queries) {
                try Task.checkCancellation()
                do {
                    let earlier = mode == .discuss ? replies.filter { $0.audience == .participants } : []
                    let stage: RunStage = mode == .direct ? .direct : (mode == .discuss ? .discuss : .consult)
                    let reply = try await model.ask(ctx, role: role, question: q.question, stage: stage, replies: earlier)
                    replies.append(reply)
                } catch {
                    try Task.checkCancellation()
                    model.appendNotice("\(role.label) 未完成答复。\(error.localizedDescription)", to: ctx)
                }
            }
            if mode == .discuss { _ = try await model.respondToDiscussion(ctx, initial: replies) }
        }
        if background {
            return common(s).merging(turnContent(user, in: s, trim: false)) { _, value in value }
        }
        return try result(user, in: s)
    }

    private func relay(_ r: CodexRequest, _ user: ChatMessage, in s: ChatSession) async throws -> Output {
        let logs = model.records.filter { $0.sessionID == s.id && $0.turnID == user.turnID }
        guard let links = r.links, (1...2).contains(links.count),
              !logs.contains(where: { $0.stage == .relay }) else {
            throw BroError.message("本轮只能核对一次，最多转述给两位角色。")
        }
        let initial = (user.codexQuestions ?? []).compactMap { q -> TurnReply? in
            guard let log = logs.first(where: { $0.agentID == q.id && $0.stage == .consult && $0.audience == .selected }),
                  let item = model.histories[s.id]?.first(where: { $0.auditID == log.id && !$0.isStreaming && !$0.interrupted }),
                  let role = model.agent(q.id, project: user.broProject ?? s.project), role.enabled, item.authorRevision == role.revision,
                  !s.excludedIDs.contains(q.id) else { return nil }
            return TurnReply(role: role, text: item.text, logID: log.id, audience: .selected)
        }
        func number(_ id: String) -> Int { (initial.firstIndex { $0.role.id == id } ?? -1) + 1 }
        let plan = RelayPlan(links: links.map { .init(from: number($0.from), to: number($0.to), quote: $0.quote) })
        let raw = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        let pairs = RelayPlan.selections(raw, among: initial)
        guard pairs.count == links.count else { throw BroError.message("仅可转述本轮已允许共享的连续原文，每段不超过 240 字。") }
        let ctx = context(user, in: s, roles: initial.map(\.role))
        try await execute(ctx) { [model] in
            for (target, excerpt) in pairs {
                guard let q = user.codexQuestions?.first(where: { $0.id == target.role.id }) else { continue }
                _ = try await model.ask(ctx, role: target.role, question: q.question, stage: .relay, replies: [target, excerpt])
            }
        }
        return try result(user, in: s)
    }

    private func execute(_ ctx: TurnContext, background: Bool = false, _ work: @escaping @MainActor () async throws -> Void) async throws {
        let sid = ctx.session.id
        model.codexJobs.insert(sid)
        model.runGrants[sid] = []
        var failure: Error?
        let task = Task { @MainActor [model] in
            defer {
                model.statuses[sid] = nil
                model.tasks[sid] = nil
                model.runGrants[sid] = nil
                model.codexJobs.remove(sid)
                if background, model.pluginAllowed(ctx.session.pluginHost ?? .codex) {
                    let answered = model.histories[sid]?.contains { $0.turnID == ctx.id && $0.auditID != nil && !$0.interrupted } == true
                    model.announce(answered ? "布洛收到新的同事答复，可在原会话查看" : "本轮咨询未收到答复，请查看会话记录")
                }
            }
            do {
                try Task.checkCancellation()
                try await work()
                try Task.checkCancellation()
            } catch {
                failure = error
                model.appendNotice(Task.isCancelled ? "本轮已停止" : error.localizedDescription, to: ctx)
            }
        }
        model.tasks[sid] = task
        // 后台任务由工作区持有，工具返回或关闭卡片不会中止请求。撤销授权仍会取消。
        if background { return }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if failure != nil || Task.isCancelled { throw BroError.message("本轮已停止或未能完成。请在布洛查看记录。") }
    }
}
