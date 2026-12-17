import XCTest
import BroACP
import BroStorage
@testable import Bro

@MainActor
final class WorkspaceTests: XCTestCase {
    private func instance(demo: Bool = false) throws -> WorkspaceModel {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BroTest-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return try WorkspaceModel(root: url, demo: demo)
    }

    private func respond(_ output: String) -> AsyncThrowingStream<ACPEvent, Error> {
        AsyncThrowingStream { events in
            events.yield(.text(output))
            events.finish()
        }
    }

    private func send(_ q: String, in m: WorkspaceModel) async throws {
        m.draft = q
        XCTAssertTrue(m.canSend)
        m.send()
        let task = try XCTUnwrap(m.tasks[m.session.id])
        await task.value
        XCTAssertTrue(m.tasks.isEmpty)
        XCTAssertNil(m.errorMessage)
    }

    func testOneSessionAllModesAndReturnToHost() async throws {
        let m = try instance()
        let host = m.primary
        let sid = m.session.id
        m.addPerson("甲", role: "后端", description: "接口", provider: .claude)
        m.addPerson("乙", role: "产品", description: "规则", provider: .antigravity)
        let first = m.agents[1]
        let second = m.agents[2]
        var outgoing: [String] = []
        let responses = ["一对一答复", #"{"answer":"主持人的追问结论"}"#, "后端判断", "产品判断", "无补充", "最终结论", "仅自己"]
        m.transport = { prompt, _ in
            outgoing.append(prompt)
            return self.respond(responses[min(outgoing.count - 1, responses.count - 1)])
        }
        m.toggleTarget(first.id)
        XCTAssertEqual(m.mode, .direct)
        try await send("问接口", in: m)
        XCTAssertEqual(m.messages.last?.authorID, first.id)
        XCTAssertEqual(m.mode, .auto)
        XCTAssertTrue(m.targets.isEmpty)
        try await send("那失败两次呢？", in: m)
        XCTAssertEqual(m.messages.last?.authorID, host.id)
        XCTAssertTrue(outgoing[1].contains("一对一答复"))
        m.toggleTarget(first.id)
        m.toggleTarget(second.id)
        XCTAssertEqual(m.mode, .discuss)
        try await send("一起讨论", in: m)
        XCTAssertEqual(m.mode, .auto)
        XCTAssertEqual(m.messages.filter { $0.kind == .consultation }.map(\.text), ["后端判断","产品判断"])
        XCTAssertEqual(m.messages.last?.text, "最终结论")
        XCTAssertFalse(outgoing[2].contains("一对一答复"))
        XCTAssertTrue(outgoing[3].contains("后端判断"))
        XCTAssertFalse(outgoing[3].contains("一对一答复"))
        XCTAssertTrue(outgoing[4].contains("后端判断"))
        XCTAssertTrue(outgoing[4].contains("产品判断"))
        XCTAssertFalse(outgoing[4].contains("主持人的追问结论"))
        XCTAssertTrue(outgoing[5].contains("后端判断"))
        XCTAssertTrue(outgoing[5].contains("产品判断"))
        m.mode = .solo
        try await send("不要咨询", in: m)
        XCTAssertEqual(m.mode, .solo)
        XCTAssertEqual(outgoing.count, 7)
        XCTAssertEqual(m.session.id, sid)
        XCTAssertEqual(m.session.participantIDs, [host.id, first.id, second.id])
        let restored = try WorkspaceModel(root: m.root, demo: false)
        XCTAssertEqual(restored.messages, m.messages)
        XCTAssertEqual(restored.records.count, 7)
        XCTAssertEqual(restored.session.id, sid)
    }

    func testDiscussionKeepsGrantedReplyWithHostAndRecordsWhatOthersSaw() async throws {
        let m = try instance()
        m.addPerson("甲", role: "产品", description: "产品", provider: .claude)
        m.addPerson("乙", role: "后端", description: "接口", provider: .antigravity)
        m.addPerson("丙", role: "测试", description: "验证", provider: .codex)
        let product = m.agents[1], api = m.agents[2], tester = m.agents[3]
        m.saveNote(KnowledgeDocument(title: "测试规则", body: "授权原文甲", project: m.session.project))
        m.authorize(excerpts: m.grantChoices(project: m.session.project), for: product, topics: ["交卷"], summary: "")
        [product, api, tester].forEach { m.toggleTarget($0.id) }
        let answers = ["受限结论甲", "公开结论乙", "公开结论丙", "受限补充甲", "乙回应丙", "最终方案"]
        var index = 0
        m.transport = { _, _ in
            defer { index += 1 }
            return self.respond(answers[min(index, answers.count - 1)])
        }
        try await send("交卷时怎么处理？", in: m)
        XCTAssertEqual(m.turnRecords.map(\.stage), [.discuss, .discuss, .discuss, .respond, .respond, .summarize])
        let peers = m.turnRecords.filter { [api.id, tester.id].contains($0.agentID) }
        XCTAssertEqual(peers.count, 3)
        for log in peers {
            XCTAssertFalse(log.sentText.contains("受限结论甲"))
            XCTAssertFalse(log.sentText.contains("受限补充甲"))
            XCTAssertFalse(log.sentText.contains("授权原文甲"))
            XCTAssertTrue(log.grantIDs.isEmpty)
        }
        let third = try XCTUnwrap(m.turnRecords.first { $0.agentID == tester.id })
        XCTAssertEqual(third.sources.map(\.text), ["公开结论乙"])
        let second = try XCTUnwrap(peers.first { $0.stage == .respond })
        XCTAssertTrue(second.sentText.contains("公开结论丙"))
        XCTAssertEqual(m.turnRecords.first?.audience, .host)
        let host = try XCTUnwrap(m.turnRecords.last)
        XCTAssertTrue(host.sentText.contains("受限结论甲"))
        XCTAssertTrue(host.sentText.contains("乙回应丙"))
        XCTAssertFalse(host.sentText.contains("授权原文甲"))
    }

    func testHostCanForwardOnlySelectedPublicExcerptToRequestedPeer() async throws {
        let m = try instance()
        m.addPerson("甲", role: "产品", description: "", provider: .claude)
        m.addPerson("乙", role: "后端", description: "", provider: .antigravity)
        m.addPerson("丙", role: "测试", description: "", provider: .codex)
        let roles = Array(m.agents.dropFirst())
        let plan = Plan(requests: roles.map { ConsultationRequest(id: $0.id, question: "\($0.role)怎么判断交卷？") })
        m.saveNote(KnowledgeDocument(title: "敏感资料", body: "丙的私有资料", project: m.session.project))
        m.authorize(excerpts: m.grantChoices(project: m.session.project), for: roles[2], topics: ["交卷"], summary: "")
        let json = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        let links = #"{"links":[{"from":3,"to":1,"quote":"私有答复"},{"from":2,"to":3,"quote":"保留编号"},{"from":1,"to":1,"quote":"产品判断"},{"from":1,"to":2,"quote":"伪造文字"},{"from":2,"to":1,"quote":"保留编号"},{"from":2,"to":1,"quote":"内部补充"}]}"#
        let replies = [json, "产品判断", "保留编号。内部补充。", "私有答复", links, "产品已核对", "汇总完毕"]
        var next = 0
        m.transport = { _, _ in
            defer { next += 1 }
            return self.respond(replies[min(next, replies.count - 1)])
        }
        try await send("内部日期周六，请确认交卷流程。", in: m)
        let logs = m.turnRecords
        XCTAssertEqual(logs.map(\.stage), [.plan, .consult, .consult, .consult, .coordinate, .relay, .summarize])
        let decision = try XCTUnwrap(logs.first { $0.stage == .coordinate })
        XCTAssertFalse(decision.sentText.contains("私有答复"))
        XCTAssertFalse(decision.sentText.contains("丙的私有资料"))
        let relayed = try XCTUnwrap(logs.first { $0.stage == .relay })
        XCTAssertEqual(relayed.agentID, roles[0].id)
        XCTAssertEqual(relayed.sources.map(\.text), ["产品判断", "保留编号"])
        XCTAssertEqual(relayed.relayedExcerpt?.text, "保留编号")
        XCTAssertEqual(relayed.relayedExcerpt?.id, logs.first { $0.agentID == roles[1].id }?.id)
        for text in ["内部日期周六", "伪造文字", "内部补充", "私有答复", "丙的私有资料"] {
            XCTAssertFalse(relayed.sentText.contains(text))
        }
        XCTAssertTrue(logs.last?.sentText.contains("产品已核对") == true)
        XCTAssertFalse(m.messages.contains { $0.text == links || $0.text == json })
        XCTAssertEqual(m.messages.last?.text, "汇总完毕")
        XCTAssertEqual(m.mode, .auto)
        XCTAssertTrue(m.targets.isEmpty)
    }

    func testInspectorDoesNotChangeDraftTargetsOrCrossSessionBoundaries() async throws {
        let m = try instance(demo: true)
        let initial = m.session.id
        let previous = try XCTUnwrap(m.messages.first { $0.kind == .consultation })
        m.draft = "写到一半的追问"
        m.toggleTarget("api")
        m.inspect(previous)
        XCTAssertTrue(m.inspectorVisible)
        XCTAssertEqual(m.turnRecords.map(\.id), ["example-log"])
        m.openWorkspace()
        XCTAssertEqual(m.page, .agents)
        m.page = .knowledge
        m.page = .chat
        m.openWorkspace()
        XCTAssertEqual(m.page, .knowledge)
        m.page = .chat
        XCTAssertEqual(m.draft, "写到一半的追问")
        XCTAssertEqual(m.targets.map(\.id), ["api"])
        m.newSession()
        XCTAssertNil(m.inspectedMessageID)
        XCTAssertTrue(m.turnRecords.isEmpty)
        m.inspect(previous)
        XCTAssertTrue(m.turnMessages.isEmpty)
        XCTAssertNil(m.inspectedTurn)
        m.openSession(initial)
        XCTAssertEqual(m.draft, "写到一半的追问")
        XCTAssertEqual(m.targets.map(\.id), ["api"])
        m.switchWorkspace()
        XCTAssertFalse(m.inspectorVisible)
        XCTAssertTrue(m.turnRecords.isEmpty)
        XCTAssertTrue(m.draft.isEmpty)
    }

    func testPlannerLimitsQuestionsAndNeverForwardsUnrelatedThread() async throws {
        let m = try instance()
        m.addPerson("林", role: "接口", description: "幂等", provider: .antigravity)
        let id = m.agents[1].id
        var prompts: [String] = []
        let plan = Plan(requests: [
            ConsultationRequest(id: "未知人员", question: "不应发送"),
            ConsultationRequest(id: id, question: "重试编号？"),
            ConsultationRequest(id: id, question: "重复请求")
        ])
        let json = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        m.transport = { text, _ in
            prompts.append(text)
            return self.respond(prompts.count == 1 ? json : "已回答")
        }
        try await send("内部排期为周三。请核对编号", in: m)
        XCTAssertEqual(prompts.count, 3)
        let recipient = try XCTUnwrap(prompts.dropFirst().first)
        XCTAssertTrue(recipient.contains("重试编号？"))
        XCTAssertFalse(recipient.contains("周三"))
        XCTAssertFalse(recipient.contains("重复请求"))
        XCTAssertEqual(m.records.first(where: { $0.agentID == id })?.question, "重试编号？")
        XCTAssertEqual(m.records.filter { $0.agentID == id }.count, 1)
    }

    func testGrantUsesOnlySelectedSummaryAndChecksTopicProjectAndRecipient() async throws {
        let m = try instance()
        m.transport = { _, _ in self.respond("绝密原文") }
        try await send("来源问题", in: m)
        let old = m.session
        let source = try XCTUnwrap(m.grantChoices(project: old.project).last)
        m.newSession()
        m.addPerson("林", role: "后端", description: "", provider: .claude)
        let other = m.agents[1]
        m.authorize(excerpts: [source], for: other, topics: ["交卷"], summary: "允许给出的摘要")
        let grant = try XCTUnwrap(m.grants.first)
        func matches(_ q: String, _ agent: AgentProfile, _ s: ChatSession) throws -> [Grant] {
            try m.matchingGrants(agent, session: s, question: q, subquestion: q)
        }
        XCTAssertTrue(try matches("无关", other, m.session).isEmpty)
        XCTAssertTrue(try matches("交卷", m.primary, m.session).isEmpty)
        XCTAssertTrue(try matches("交卷", other, .init(project: "另一个项目")).isEmpty)
        XCTAssertTrue(try m.matchingGrants(other, session: m.session, question: "无关", subquestion: "交卷").isEmpty)
        XCTAssertEqual(try matches("交卷", other, m.session).map(\.id), [grant.id])
        m.toggleTarget(other.id)
        m.transport = { text, _ in
            XCTAssertTrue(text.contains("允许给出的摘要"))
            XCTAssertFalse(text.contains("绝密原文"))
            return self.respond("授权情况下的答复")
        }
        try await send("交卷有何约定？", in: m)
        XCTAssertEqual(m.records.first?.sources.first?.text, "允许给出的摘要")
        m.revoke(ids: [grant.id])
        XCTAssertTrue(try matches("交卷", other, m.session).isEmpty)
        m.transport = { text, _ in
            XCTAssertFalse(text.contains("授权情况下的答复"))
            XCTAssertFalse(text.contains("允许给出的摘要"))
            return self.respond("不再使用")
        }
        try await send("交卷？", in: m)
        let restored = try WorkspaceModel(root: m.root, demo: false)
        XCTAssertNotNil(restored.grants.first?.revokedAt)
        XCTAssertTrue(restored.records.contains { $0.grantIDs.contains(grant.id) })
    }

    func testRoleAndDocumentChangesDoNotInheritGrants() async throws {
        let m = try instance()
        let project = m.session.project
        let document = KnowledgeDocument(title: "流程", body: "初始内容", project: project)
        m.saveNote(document)
        let excerpt = try XCTUnwrap(m.grantChoices(project: project).first)
        m.authorize(excerpts: [excerpt], for: m.primary, topics: ["流程"], summary: "")
        var updated = m.primary
        updated.role = "新角色"
        m.saveAgent(updated, asPrimary: true)
        XCTAssertFalse(try XCTUnwrap(m.grants.first).active)
        m.authorize(excerpts: [excerpt], for: m.primary, topics: ["流程"], summary: "")
        XCTAssertTrue(try XCTUnwrap(m.grants.last).active)
        var changed = try XCTUnwrap(m.documents.first)
        changed.body = "另一版本"
        try m.store.saveDocument(changed)
        let match = try m.matchingGrants(m.primary, session: m.session, question: "流程", subquestion: "流程")
        XCTAssertTrue(match.isEmpty)
        XCTAssertFalse(try XCTUnwrap(m.grants.last).active)
    }

    func testPlanningUsesNoNewlyGrantedTextAndAnswerCanReadIt() async throws {
        let m = try instance()
        m.addPerson("乙", role: "产品", description: "规则", provider: .claude)
        let document = KnowledgeDocument(title: "项目约定", body: "这段文字只供主持人作答", project: m.session.project)
        m.saveNote(document)
        m.authorize(excerpts: m.grantChoices(project: m.session.project), for: m.primary, topics: ["确认"], summary: "")
        var prompts: [String] = []
        m.transport = { prompt, _ in
            prompts.append(prompt)
            return self.respond(prompts.count == 1 ? #"{"answer":"暂定答复"}"# : "查过约定的答复")
        }
        try await send("请确认一下", in: m)
        XCTAssertEqual(prompts.count, 2)
        XCTAssertFalse(try XCTUnwrap(prompts.first).contains(document.body))
        XCTAssertTrue(try XCTUnwrap(prompts.last).contains(document.body))
        XCTAssertEqual(m.records.map(\.stage), [.solo, .plan])
        XCTAssertEqual(m.records.last?.sources.count, 0)
        XCTAssertEqual(m.messages.map(\.text), ["请确认一下", "查过约定的答复"])
    }

    func testMalformedPlanNeverSendsToAnUnknownRecipient() async throws {
        let m = try instance()
        m.addPerson("乙", role: "产品", description: "规则", provider: .claude)
        var calls = 0
        m.transport = { _, _ in
            calls += 1
            return self.respond(#"{"requests":[{"id":"another-team","question":"未启用的对象"}]}"#)
        }
        try await send("请帮我确定对象", in: m)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(m.messages.last?.kind, .notice)
        XCTAssertEqual(m.records.first?.agentID, m.primary.id)
    }

    func testDemoIsSeparatedAndNeverCallsAdapter() async throws {
        let m = try instance(demo: true)
        m.transport = { _, _ in XCTFail("离线演示不应启动真实进程"); return self.respond("禁止") }
        let sid = m.session.id
        try await send("请测试补一组弱网交卷验收用例", in: m)
        XCTAssertTrue(m.messages.last?.text.contains("三种结果") == true)
        XCTAssertEqual(m.records.first?.stage, .summarize)
        m.switchWorkspace()
        XCTAssertFalse(m.isDemo)
        XCTAssertTrue(m.documents.isEmpty && m.records.isEmpty && m.grants.isEmpty && m.messages.isEmpty)
        XCTAssertEqual(m.agents.count, 1)
        m.draft = "仅工作区可见"
        m.switchWorkspace()
        XCTAssertEqual(sid, m.session.id)
        XCTAssertTrue(m.draft.isEmpty)
        m.switchWorkspace()
        XCTAssertEqual(m.draft, "仅工作区可见")
    }

    func testStopAndRevokeInflight() async throws {
        let m = try instance()
        m.saveNote(KnowledgeDocument(title: "范围", body: "指定材料", project: m.session.project))
        m.authorize(excerpts: m.grantChoices(project: m.session.project), for: m.primary, topics: ["范围"], summary: "")
        let grant = try XCTUnwrap(m.grants.first)
        m.transport = { _, _ in AsyncThrowingStream { continuation in continuation.yield(.text("部分回复")) } }
        m.draft = "范围"
        m.send()
        let task = try XCTUnwrap(m.tasks[m.session.id])
        for _ in 0..<60 {
            if m.messages.last?.isStreaming == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(m.messages.last?.isStreaming, true)
        m.revoke(ids: [grant.id])
        if !task.isCancelled { task.cancel(); XCTFail("撤销应立即停止请求") }
        await task.value
        XCTAssertEqual(m.records.first?.outcome, "已停止")
        XCTAssertTrue(m.messages.contains(where: \.interrupted))
        XCTAssertFalse(m.messages.contains(where: \.isStreaming))
        XCTAssertFalse(m.isRunning)
    }

    func testRevokeAlsoStopsAndExcludesAnswersBasedOnPastGrantedReplies() async throws {
        let m = try instance()
        m.saveNote(KnowledgeDocument(title: "测试", body: "当时的依据", project: m.session.project))
        m.authorize(excerpts: m.grantChoices(project: m.session.project), for: m.primary, topics: ["交卷"], summary: "")
        let id = try XCTUnwrap(m.grants.first?.id)
        m.transport = { _, _ in self.respond("第一轮受限答复") }
        try await send("交卷了吗", in: m)
        m.transport = { prompt, _ in
            XCTAssertTrue(prompt.contains("第一轮受限答复"))
            return self.respond("第二轮的衍生判断")
        }
        try await send("那还有别的吗", in: m)
        XCTAssertEqual(m.turnRecords.first?.grantIDs, [])
        XCTAssertEqual(m.turnRecords.first?.inheritedGrantIDs, [id])
        m.transport = { _, _ in AsyncThrowingStream { continuation in continuation.yield(.text("正在处理")) } }
        m.draft = "还有呢"
        m.send()
        let task = try XCTUnwrap(m.tasks[m.session.id])
        for _ in 0..<60 {
            if m.messages.last?.isStreaming == true { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        m.revoke(ids: [id])
        XCTAssertTrue(task.isCancelled)
        task.cancel()
        await task.value
        let restored = try WorkspaceModel(root: m.root, demo: false)
        restored.transport = { prompt, _ in
            XCTAssertFalse(prompt.contains("第一轮受限答复"))
            XCTAssertFalse(prompt.contains("第二轮的衍生判断"))
            return self.respond("新的回答")
        }
        try await send("重新分析", in: restored)
        XCTAssertEqual(restored.turnRecords.first?.sources, [])
    }

    func testArchiveRecoverAndSearch() async throws {
        let m = try instance()
        m.transport = { _, _ in self.respond("幂等编号") }
        try await send("测试", in: m)
        let id = m.session.id
        m.newSession(project: "协作")
        m.draft = "待办"
        XCTAssertEqual(m.search("幂等编号").first?.id, id)
        m.archiveSession(id)
        XCTAssertTrue(m.search("幂等编号").isEmpty)
        let restored = try WorkspaceModel(root: m.root, demo: false)
        XCTAssertEqual(restored.draft, "待办")
        restored.openSession(id)
        XCTAssertEqual(restored.messages.last?.text, "幂等编号")
        XCTAssertEqual(restored.sessions.count, 2)
    }

    func testNavigationOnlyAllowsViewingPages() async throws {
        for page in Page.allCases {
            XCTAssertEqual(NavigationLinkTarget.page(from: try XCTUnwrap(URL(string: "bro://" + page.rawValue))), page)
            XCTAssertEqual(NavigationLinkTarget.page(from: try XCTUnwrap(URL(string: "tongzhuo://" + page.rawValue))), page)
        }
        for url in ["bro://grants?approve=1","bro://grant/all","bro://team/add","bro://user@team","https://agents","bro://chat#ask"] {
            XCTAssertNil(NavigationLinkTarget.page(from: try XCTUnwrap(URL(string: url))))
        }
    }
}
