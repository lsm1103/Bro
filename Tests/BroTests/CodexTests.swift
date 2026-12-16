import XCTest
import BroACP
import BroStorage
@testable import Bro

@MainActor
final class CodexTests: XCTestCase {
    private typealias Output = CodexService.Output
    private let scope = String(repeating: "a", count: 64)
    private let otherScope = String(repeating: "b", count: 64)
    private let project = "练习系统"

    private func make(_ demo: Bool = true) throws -> WorkspaceModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try WorkspaceModel(root: root, demo: demo)
    }

    private func request(_ mode: ChatMode, _ id: String, _ ids: [String]) -> CodexRequest {
        CodexRequest(action: "ask", workspace: "demo", scope: scope, project: project, mode: mode.rawValue,
                     questions: ids.map { .init(id: $0, question: "交卷超时后能重试吗？") }, requestId: id)
    }

    private func reject(_ api: CodexService, _ request: CodexRequest, line: UInt = #line) async {
        do {
            _ = try await api.run(request)
            XCTFail("本次请求应被拒绝。", line: line)
        } catch { XCTAssertTrue(error is BroError, line: line) }
    }

    private func finish(_ value: Output, _ text: String) throws -> CodexRequest {
        CodexRequest(action: "finish", workspace: "demo", scope: scope,
                     session: try XCTUnwrap(value["session"] as? String),
                     turn: try XCTUnwrap(value["turn"] as? String), conclusion: text)
    }

    func testIndependentPluginConsentAndFreshProvider() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try WorkspaceModel(root: root, demo: false, initialProvider: .antigravity)
        XCTAssertEqual(model.primary.provider, .antigravity)
        let api = CodexService(model: model)
        try model.rememberCodex(true)
        for host in [ACPProvider.claude, .antigravity] {
            let status = CodexRequest(action: "status", workspace: "personal", pluginHost: host)
            await reject(api, status)
            try model.rememberPlugin(host, enabled: true)
            _ = try await api.run(status)
            await reject(api, .init(action: "control", workspace: "personal",
                                    control: .init(op: "state"), pluginHost: host))
            await reject(api, .init(action: "workspace", workspace: "personal", pluginHost: host))
            try model.rememberPlugin(host, enabled: false)
            await reject(api, status)
            XCTAssertTrue(model.managedByCodex)
        }
        try model.rememberPlugin(.claude, enabled: true)
        try model.rememberCodex(false)
        let restored = try WorkspaceModel(root: root, demo: false, initialProvider: .claude)
        XCTAssertTrue(restored.pluginAllowed(.claude))
        XCTAssertFalse(restored.pluginAllowed(.antigravity))
        XCTAssertFalse(restored.managedByCodex)
        XCTAssertEqual(restored.primary.provider, .antigravity)
    }

    func testThreeModesReuseOneTimelineAndRestore() async throws {
        let model = try make()
        let api = CodexService(model: model)
        let activeBefore = model.session.id
        model.draft = "本机未发送的草稿"
        let one = request(.direct, "one", ["api"])
        let first = try await api.run(one)
        let seen = try await api.run(one)
        XCTAssertEqual(first["turn"] as? String, seen["turn"] as? String)
        XCTAssertEqual(model.records.filter { $0.agentID == "api" }.count, 1)
        try await reject(api, finish(first, "重复记录"))
        var two = request(.auto, "two", ["product","api"])
        two.questions?[0].question = "交卷失败两次后页面怎样提示？"
        two.questions?[1].question = "重试时如何防止重复提交？"
        let second = try await api.run(two)
        XCTAssertEqual(first["session"] as? String, second["session"] as? String)
        let summary = try finish(second, "保留答案和原提交编号。")
        _ = try await api.run(summary)
        _ = try await api.run(summary)
        try await reject(api, finish(second, "替换结论"))
        let third = try await api.run(request(.discuss, "three", ["product","api"]))
        try await reject(api, finish(second, "迟到的旧结论"))
        _ = try await api.run(finish(third, "仅在查到结果后清理。"))
        XCTAssertEqual(first["session"] as? String, third["session"] as? String)
        XCTAssertEqual(model.session.id, activeBefore)
        XCTAssertEqual(model.draft, "本机未发送的草稿")
        XCTAssertEqual(model.sessions.filter { $0.codexKey != nil }.count, 1)
        let s = try XCTUnwrap(model.sessions.first { $0.codexScope == scope })
        XCTAssertEqual(s.mode, .auto)
        XCTAssertTrue(s.targetIDs.isEmpty)
        let messages = try XCTUnwrap(model.histories[s.id])
        XCTAssertEqual(messages.filter { $0.kind == .user }.map(\.mode), [.direct,.auto,.discuss])
        XCTAssertEqual(messages.filter { $0.authorID == CodexService.hostID }.count, 2)
        let logs = model.records.filter { $0.sessionID == s.id }.sorted { $0.createdAt < $1.createdAt }
        XCTAssertEqual(logs.map(\.stage), [.direct,.consult,.consult,.discuss,.discuss,.respond])
        XCTAssertEqual(logs.map(\.sources.count), [0,0,0,0,1,2])
        XCTAssertFalse(logs[1].sentText.contains("防止重复提交"))
        XCTAssertFalse(logs[2].sentText.contains("页面怎样提示"))
        XCTAssertFalse(logs.contains { $0.sentText.contains("本机未发送的草稿") })
        let reloaded = try WorkspaceModel(root: model.root, demo: true)
        let page = try await CodexService(model: reloaded).run(.init(action: "thread", scope: scope))
        XCTAssertEqual(page["totalTurns"] as? Int, 3)
        let turns = try XCTUnwrap(page["turns"] as? [Output])
        XCTAssertEqual(turns.last?["conclusion"] as? String, "仅在查到结果后清理。")
        XCTAssertEqual(reloaded.records.count, model.records.count)
    }

    func testNoSelectionOrHistoryFallbackAndArchivedThread() async throws {
        let m = try make(), api = CodexService(model: m)
        let answer = try await api.run(request(.direct, "isolated", ["api"]))
        let key = try XCTUnwrap(answer["session"] as? String)
        let session = try XCTUnwrap(m.sessions.first { $0.codexKey == key })
        m.openSession(session.id)
        let another = try await api.run(.init(action: "thread", scope: otherScope))
        XCTAssertNil(another["session"])
        let none = try await api.run(.init(action: "thread"))
        XCTAssertNil(none["session"])
        await reject(api, .init(action: "session", scope: otherScope, session: key))
        await reject(api, .init(action: "session", session: key))
        await reject(api, .init(action: "session", scope: scope, session: session.id))
        await reject(api, .init(action: "session", scope: scope, session: "plan"))
        await reject(api, .init(action: "session", scope: "错误", session: key))
        m.archiveSession(session.id)
        await reject(api, .init(action: "session", scope: scope, session: key))
    }

    func testMalformedRequestsFailBeforeInvokingRoles() async throws {
        let m = try make(), api = CodexService(model: m)
        let baseline = m.records.count
        for (mode,ids) in [(ChatMode.solo, ["api"]),(.discuss, ["product"]),(.auto, ["api","api"]),
                            (.direct,["product","api"]),(.direct,["ghost"]),(.auto,["api","test","design","arch"])] {
            await reject(api, request(mode, "bad", ids))
        }
        var bad = request(.discuss, "bad", ["api","product"])
        bad.questions?[0].question = "不同题目"
        await reject(api,bad)
        bad = request(.direct, "bad", ["api"])
        bad.workspace = "personal"
        await reject(api,bad)
        bad.workspace = "demo"
        bad.project = "不存在的项目"
        await reject(api,bad)
        XCTAssertEqual(m.records.count, baseline)
        XCTAssertFalse(m.sessions.contains { $0.codexKey != nil })
        m.allowCodex(false)
        await reject(api,.init(action: "status"))
        await reject(api,request(.direct,"off",["api"]))
    }

    func testDelegationCanOnlyRelayVerbatimOnce() async throws {
        let m = try make(), api = CodexService(model: m)
        let output = try await api.run(request(.auto, "first", ["product","api"]))
        let session = try XCTUnwrap(output["session"] as? String)
        let turn = try XCTUnwrap(output["turn"] as? String)
        let initial = try XCTUnwrap((output["replies"] as? [Output])?.first?["text"] as? String)
        var follow = CodexRequest(action:"relay",workspace:"demo",scope:scope,session:session,turn:turn,
                                  links:[.init(from:"product",to:"api",quote:"我编的新指令")])
        await reject(api,follow)
        follow.links?[0].quote = String(initial.prefix(12))
        _ = try await api.run(follow)
        await reject(api,follow)
        let relay = try XCTUnwrap(m.records.first { $0.stage == .relay })
        XCTAssertEqual(relay.relayedExcerpt?.text,String(initial.prefix(12)))
        XCTAssertEqual(relay.sources.count,2)
        XCTAssertFalse(relay.sentText.contains(initial))
    }

    func testRealWorkspaceIsOptInAndRevocationHidesResult() async throws {
        let m = try make(false)
        let api = CodexService(model: m)
        await reject(api, .init(action:"status"))
        await reject(api, .init(action:"workspace"))
        m.allowCodex(true)
        m.addPerson("甲",role:"产品",description:"产品规则",provider:.claude)
        m.addPerson("乙",role:"后端",description:"提交接口",provider:.codex)
        let product = m.agents[1], backend = m.agents[2]
        let project = m.session.project
        let note = KnowledgeDocument(title:"测试资料", body:"不应提供的完整原文",project:project)
        try m.store.saveDocument(note)
        m.refreshNotes()
        let excerpt = try XCTUnwrap(m.grantChoices(project:project).first)
        m.authorize(excerpts:[excerpt],for:product,topics:["重试"],summary:"已选摘要")
        let grant = try XCTUnwrap(m.grants.first)
        let status = try await api.run(.init(action:"status"))
        let workspace = try await api.run(.init(action:"workspace"))
        XCTAssertNil(status["knowledge"])
        for item in [workspace,status] {
            let raw = String(decoding: try JSONSerialization.data(withJSONObject:item), as: UTF8.self)
            XCTAssertFalse(raw.contains("不应提供的完整原文"))
            XCTAssertFalse(raw.contains("已选摘要"))
            XCTAssertFalse(raw.contains("configuration"))
            XCTAssertFalse(raw.contains("sentText"))
        }
        m.transport = { text, _ in
            AsyncThrowingStream { stream in
                stream.yield(.text(text.contains("已选摘要") ? "只给主持人的答复" : "公开意见"))
                stream.finish()
            }
        }
        var r = request(.discuss, "personal", [product.id,backend.id])
        r.workspace = "personal"
        r.project = project
        let response = try await api.run(r)
        let key = try XCTUnwrap(response["session"] as? String)
        let answer = try XCTUnwrap(m.records.first { $0.agentID == product.id && $0.stage == .discuss })
        XCTAssertEqual(answer.audience,.host)
        XCTAssertTrue(answer.sentText.contains("已选摘要"))
        XCTAssertFalse(answer.sentText.contains(note.body))
        let target = try XCTUnwrap(m.records.first { $0.agentID == backend.id })
        XCTAssertFalse(target.sentText.contains("只给主持人的答复"))
        let query = CodexRequest(action:"session",workspace:"personal",scope:scope,session:key)
        m.revoke(ids:[grant.id])
        let view = try await api.run(query)
        let turn = try XCTUnwrap((view["turns"] as? [Output])?.first)
        XCTAssertEqual(turn["withheld"] as? Bool,true)
        XCTAssertTrue((turn["replies"] as? [Output])?.isEmpty == true)
        await reject(api,r)
        m.allowCodex(false)
        await reject(api,query)
        let second = try WorkspaceModel(root:m.root,demo:false)
        XCTAssertFalse(second.codexEnabled)
        XCTAssertTrue(second.grants.allSatisfy { !$0.active })
    }

    func testClosingConnectionCancelsPendingCalls() async throws {
        let m = try make(false), api = CodexService(model: m)
        m.allowCodex(true)
        var request = request(.direct,"stop",[m.primary.id])
        request.workspace = "personal"
        request.project = m.session.project
        let started = expectation(description:"接收到测试请求")
        m.transport = { _,_ in
            AsyncThrowingStream { stream in
                let pending = Task {
                    started.fulfill()
                    try? await Task.sleep(for:.seconds(2))
                    stream.yield(.text("迟到的内容"))
                    stream.finish()
                }
                stream.onTermination = { _ in pending.cancel() }
            }
        }
        let running = Task { try await api.run(request) }
        await fulfillment(of:[started],timeout:1)
        m.allowCodex(false)
        do { _ = try await running.value; XCTFail("关闭连接后不应收到答复。") } catch {}
        XCTAssertEqual(m.records.first?.outcome, "已停止")
        XCTAssertTrue(m.tasks.isEmpty)
        XCTAssertTrue(m.codexJobs.isEmpty)
    }
}
