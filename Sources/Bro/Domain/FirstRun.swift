import Foundation
import BroACP
import BroStorage

/// 演示与本机工作区各有独立数据库和知识目录。演示记录只在第一次创建时写入。
enum FirstRun {
    static let settingsID = "workspace.v1"
    static let owner = Person(id: "myself", name: "我的 Agent", isMine: true)

    static func prepare(_ store: LocalStore, demo: Bool, initialProvider: ACPProvider? = nil) throws -> Preferences {
        if let prefs = try store.get(Preferences.self, from: .settings, id: settingsID) { return prefs }
        if demo { return try examples(store) }
        let preferred = initialProvider ?? ACPProvider.allCases.first { ACPClient.resolvedExecutable(for: $0.configuration) != nil } ?? .codex
        let primary = AgentProfile.create(for: owner, provider: preferred, role: "工作助手", summary: "理解当前任务，必要时咨询其他角色，整理结论和分歧。")
        let session = ChatSession(project: "我的项目", participantIDs: [primary.id])
        let prefs = Preferences(primaryID: primary.id, currentID: session.id)
        try store.transaction {
            try store.put(owner, in: .members, id: owner.id)
            try store.put(primary, in: .agents, id: primary.id)
            try store.put(ProjectRecord(name: session.project), in: .projects, id: session.project)
            try store.put(session, in: .sessions, id: session.id)
            try store.put(prefs, in: .settings, id: settingsID)
        }
        return prefs
    }

    private static func examples(_ store: LocalStore) throws -> Preferences {
        let names = [owner, Person(id: "lin", name: "林澈"), Person(id: "su", name: "苏禾"),
                     Person(id: "zhou", name: "周宁"), Person(id: "ye", name: "叶初")]
        func profile(_ id: String, _ i: Int, _ role: String, _ summary: String, _ provider: ACPProvider) -> AgentProfile {
            var value = AgentProfile.create(for: names[i], provider: provider, role: role, summary: summary)
            value.id = id
            value.soul = "站在\(role)的角度回答。先说明结论，再指出需要验证的条件。"
            return value
        }
        let agents = [
            profile("mine", 0, "客户端研发", "客户端实现、状态恢复和弱网处理", .codex),
            profile("product", 2, "产品经理", "产品规则、异常流程和交互文案", .claude),
            profile("api", 1, "后端研发", "提交接口、幂等处理和结果查询", .antigravity),
            profile("test", 3, "测试", "弱网测试、回归用例和验收条件", .codex),
            profile("design", 4, "交互设计", "状态反馈、页面交互和设计规范", .claude),
            profile("arch", 0, "架构评审", "依赖关系、模块边界和方案评审", .antigravity)
        ]
        let projects = ["练习系统", "课堂工具"]
        let samples: [(String, String, Int, Int, String, [(String, String, String)], String)] = [
            ("plan", "弱网交卷重试方案", 0, 0, "帮我和产品、后端确认一下，交卷超时能不能自动重试？结合之前的弱网方案，给我一个客户端结论。", [
                ("product", "第一次超时需要打断学生吗？", "第一次超时先静默重试，不用打断学生。再次失败时保留答案，给出手动重试入口。"),
                ("api", "同一份答卷超时后可以沿用原提交编号吗？", "同一份答卷可以用原 submitId 重试。如果接口返回“已提交”，再查一次结果。")
            ], "建议静默重试一次，沿用原提交编号。\n\n•  若返回“已提交”，直接查询结果，不再发起新的交卷。\n•  仍未拿到结果时保留草稿，提示学生手动重试。"),
            ("draft", "超时后草稿能清吗", 0, 18, "请求超时后什么时候才能清掉草稿？", [], "确认取到交卷结果后再清理草稿。收到“已提交”时先查询结果。"),
            ("idempotency", "交卷请求的幂等处理", 0, 65, "超时重发时需要新编号吗？", [], "同一次交卷只创建一个提交编号。发生超时或断线时，重发请求沿用这个编号。"),
            ("timing", "答题卡切页时机", 0, 1440, "点下一题时，答题卡应该在哪个时机收起？", [
                ("design", "切页时答题卡什么时候收起？", "题目切换成功后收起答题卡。加载失败时保留当前选择。")
            ], "等新题加载完成，再更新选中项并收起答题卡。"),
            ("report", "课堂报告指标口径", 1, 2880, "一个学生多次进课堂，出勤人数会重复统计吗？", [], "同一堂课中，同一名学生只计一次出勤。"),
            ("room", "进教室前的设备检查", 1, 4320, "课前有哪些设备状态需要验证？", [], "覆盖摄像头缺失、麦克风未授权、扬声器静音，以及中途拔出设备。")
        ]
        var sessions: [ChatSession] = [], messages: [ChatMessage] = []
        for (id, title, p, minutes, question, replies, result) in samples {
            let now = Date().addingTimeInterval(-Double(minutes * 60))
            let session = ChatSession(id: id, title: title, project: projects[p], updatedAt: now,
                                      participantIDs: ["mine"] + replies.map { $0.0 })
            sessions.append(session)
            messages.append(.init(sessionID: id, turnID: id, text: question, kind: .user, createdAt: now, mode: .auto))
            for (who, q, text) in replies {
                messages.append(.init(sessionID: id, turnID: id, text: text, authorID: who, kind: .consultation, createdAt: now,
                                      mode: .auto, question: q, authorRevision: 1, authorLabel: agents.first { $0.id == who }?.label))
            }
            messages.append(.init(id: id + "-answer", sessionID: id, turnID: id, text: result, authorID: "mine",
                                  kind: .answer, createdAt: now, mode: .auto, auditID: id == "plan" ? "example-log" : nil,
                                  question: question, authorRevision: 1, authorLabel: agents[0].label))
        }
        let notes = [
            KnowledgeDocument(title: "草稿的保存范围", body: "切换题目时保留当前作答。退出练习后，同一份练习可在本机继续。", project: projects[0], source: "产品约定 · 练习页 2.4 版"),
            KnowledgeDocument(title: "出勤人数去重规则", body: samples[4].6, project: projects[1], source: samples[4].1, sourceSessionID: "report", sourceMessageID: "report-answer")
        ]
        if try store.documents().isEmpty {
            for doc in notes { try store.saveDocument(doc) }
        }
        let prefs = Preferences(primaryID: "mine", currentID: "plan")
        let selections = [samples[2], samples[1]].map {
            SourceExcerpt(id: $0.0 + "-answer", kind: .message, title: $0.1, text: $0.6,
                          sessionID: $0.0, origin: "我的 Agent · 客户端研发", project: projects[0], messageIDs: [$0.0 + "-answer"])
        }
        let grants = selections.map { Grant(project: projects[0], recipientID: "mine", recipientRevision: 1,
                                            recipient: agents[0].label, source: $0, topics: ["交卷", "重试", "草稿"]) }
        let read = ReadRecord(id: "example-log", sessionID: "plan", sessionTitle: samples[0].1, project: projects[0], turnID: "plan",
                              agentID: "mine", recipient: agents[0].label, engine: "离线演示", stage: .summarize,
                              question: samples[0].4, sentText: "离线示例，没有调用外部程序。", sources: selections,
                              grantIDs: grants.map(\.id), answer: samples[0].6, outcome: "演示完成", finishedAt: Date())
        try store.transaction {
            for p in projects { try store.put(ProjectRecord(name: p), in: .projects, id: p) }
            for x in names { try store.put(x, in: .members, id: x.id) }
            for x in agents { try store.put(x, in: .agents, id: x.id) }
            for x in sessions { try store.put(x, in: .sessions, id: x.id) }
            for x in messages { try store.put(x, in: .messages, id: x.id, sessionID: x.sessionID) }
            for x in grants { try store.put(x, in: .grants, id: x.id) }
            try store.put(read, in: .audits, id: read.id, sessionID: read.sessionID)
            try store.put(prefs, in: .settings, id: settingsID)
        }
        return prefs
    }
}
