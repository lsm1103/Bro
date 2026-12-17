import Foundation
import XCTest
import BroACP
import BroStorage
@testable import Bro

/// 通过真实管道运行三个短命进程，校验从会话选择到 ACP、权限拒绝、内容回传和存储的整条路径。
@MainActor
final class EndToEndTests: XCTestCase {
    func testSessionThroughACPToPersistentAudit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try WorkspaceModel(root: root, demo: false)
        model.addPerson("甲", role: "后端", description: "接口约束", provider: .claude)
        var host = model.primary
        var api = try XCTUnwrap(model.agents.last)
        let fixture = #"""
        import json,sys,os
        def recv():
            return json.loads(sys.stdin.readline())
        def emit(**msg):
            print(json.dumps(dict(jsonrpc="2.0", **msg), ensure_ascii=False),flush=True)
        assert recv()["method"]=="initialize"
        emit(id=1,result={"protocolVersion":1})
        new=recv()
        assert new["method"]=="session/new"
        assert not new["params"]["mcpServers"]
        assert os.path.samefile(os.getcwd(),new["params"]["cwd"])
        assert not os.listdir()
        emit(id=2,result={"sessionId":"S"})
        data=recv()
        assert data["method"]=="session/prompt"
        q=data["params"]["prompt"][0]["text"]
        if "你负责主持" in q:
            answer=json.dumps({"requests":[{"id":sys.argv[1],"question":"为什么可以重试？"}]},ensure_ascii=False)
        elif "结合各方实际答复" in q:
            assert "提交编号保持不变" in q and "内部排期" in q
            answer="结论：可以重试"
        else:
            assert "为什么可以重试？" in q
            assert "内部排期" not in q
            assert "只发这段摘要" in q and "原始保密单据" not in q
            emit(id=91,method="session/request_permission",params={"sessionId":"S","options":[{"kind":"reject_once","optionId":"no"}]})
            assert recv()["result"]["outcome"]=={"outcome":"selected","optionId":"no"}
            answer="提交编号保持不变"
        for text in [answer[:2],answer[2:]]:
            emit(method="session/update",params={"sessionId":"S","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":text}}})
        emit(id=3,result={"stopReason":"end_turn"})
        """#
        forPython(&host, fixture, api.id)
        forPython(&api, fixture, api.id)
        model.saveAgent(host, asPrimary: true)
        model.saveAgent(api, asPrimary: false)
        model.saveNote(KnowledgeDocument(title: "接口规范", body: "原始保密单据", project: model.session.project))
        let source = try XCTUnwrap(model.grantChoices(project: model.session.project).first)
        model.authorize(excerpts: [source], for: try XCTUnwrap(model.agent(api.id)), topics: ["重试"], summary: "只发这段摘要")
        model.draft = "内部排期将在周二确认，想知道能否重试？"
        model.send()
        let task = try XCTUnwrap(model.tasks[model.session.id])
        await task.value
        XCTAssertNil(model.errorMessage)
        let restored = try WorkspaceModel(root: root, demo: false)
        XCTAssertEqual(restored.messages.map(\.kind), [.user, .consultation, .answer])
        XCTAssertEqual(restored.messages.last?.text, "结论：可以重试")
        XCTAssertEqual(restored.records.map(\.stage), [.summarize, .consult, .plan])
        XCTAssertTrue(restored.records.allSatisfy { $0.outcome == "已完成" })
        let sent = try XCTUnwrap(restored.records.first { $0.stage == .consult })
        XCTAssertTrue(sent.sentText.contains("只发这段摘要"))
        XCTAssertFalse(sent.sentText.contains("原始保密单据"))
        XCTAssertFalse(sent.sentText.contains("内部排期"))
        XCTAssertEqual(sent.events.count, 1)
        XCTAssertEqual(sent.sources.map(\.text), ["只发这段摘要"])
    }

    private func forPython(_ role: inout AgentProfile, _ script: String, _ id: String) {
        role.configuration = ACPConfiguration(executable: "/usr/bin/python3", arguments: ["-u", "-c", script, id])
    }

    func testTwoWindowsOfWorkRemainIndependentWhenSwitchingSessions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let m = try WorkspaceModel(root: root, demo: false)
        var streams: [String: AsyncThrowingStream<ACPEvent, Error>.Continuation] = [:]
        m.transport = { prompt, _ in
            AsyncThrowingStream { output in streams[prompt.hasSuffix("甲") ? "甲" : "乙"] = output }
        }
        let first = m.session.id
        m.draft = "甲"
        m.send()
        m.newSession(project: "独立项目")
        let second = m.session.id
        m.draft = "乙"
        m.send()
        for _ in 0..<40 {
            if streams.count == 2 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        XCTAssertEqual(streams.count, 2)
        let a = try XCTUnwrap(m.tasks[first])
        let b = try XCTUnwrap(m.tasks[second])
        m.cancel()
        await b.value
        XCTAssertEqual(m.messages.last?.kind, .notice)
        XCTAssertFalse(a.isCancelled)
        streams["甲"]?.yield(.text("甲的结论"))
        streams["甲"]?.finish()
        await a.value
        XCTAssertEqual(m.session.id, second)
        XCTAssertFalse(m.messages.contains(where: { $0.text == "甲的结论" }))
        m.openSession(first)
        XCTAssertEqual(m.messages.last?.text, "甲的结论")
    }
}
