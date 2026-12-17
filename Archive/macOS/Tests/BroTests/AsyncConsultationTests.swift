import XCTest
@testable import Bro

extension TeamIntegrationTests {
    func testDirectReceiptReviewAndReadOnlyRefresh() async throws {
        let (a, b) = try await pair()
        a.allowCodex(true)
        try b.team.setPolicy(.init(work: .manual))
        let service = CodexService(model: a)
        let role = try XCTUnwrap(a.team.directoryProfiles.first(where: \.isContact))
        let scope = String(repeating: "a", count: 64)
        let question = CodexRequest(action: "ask", workspace: "personal", scope: scope,
                                    project: project, mode: "direct", questions: [.init(id: role.id, question: "几号交稿？")],
                                    requestId: "background-1", background: true)
        let receipt = try await service.run(question)
        XCTAssertEqual(receipt["pending"] as? Bool, true)
        let session = try XCTUnwrap(receipt["session"] as? String)
        let turn = try XCTUnwrap(receipt["turn"] as? String)
        let poll = CodexRequest(action: "thread", workspace: "personal", scope: scope, session: session, turn: turn)
        try await wait("未收到对方确认状态") { a.statuses.values.contains { $0.contains("确认答复") } }
        let again = try await service.run(question)
        XCTAssertEqual(again["turn"] as? String, turn)
        XCTAssertEqual(again["delivery"] as? String, "review")
        XCTAssertEqual(b.team.desk.inbox.count, 1)
        var wrong = poll
        wrong.scope = String(repeating: "b", count: 64)
        do { _ = try await service.run(wrong); XCTFail("其他会话不得获取答复") } catch {}
        let item = try XCTUnwrap(b.team.desk.inbox.first)
        try b.team.desk.approve(item.id, text: "周三交稿")
        try await wait("没有完成后台请求") { a.codexJobs.isEmpty }
        let result = try await service.run(poll)
        XCTAssertEqual((result["replies"] as? [Output])?.first?["text"] as? String, "周三交稿")
        XCTAssertEqual(b.team.desk.inbox.count, 1)
        var next = question
        next.requestId = "background-2"
        let receipt2 = try await service.run(next)
        let nextTurn = try XCTUnwrap(receipt2["turn"] as? String)
        XCTAssertNotEqual(nextTurn, turn)
        try await wait("下一轮未收到提问") { b.team.desk.pendingCount == 1 }
        let prior = try await service.run(poll)
        XCTAssertEqual((prior["replies"] as? [Output])?.first?["text"] as? String, "周三交稿")
        b.team.desk.reject(try XCTUnwrap(b.team.desk.inbox.first).id)
        try await wait("拒绝后没有结束") { a.codexJobs.isEmpty }
        var poll2 = poll
        poll2.turn = nextTurn
        let refused = try await service.run(poll2)
        XCTAssertEqual(refused["delivery"] as? String, "ended")
        XCTAssertEqual(refused["pending"] as? Bool, false)
        XCTAssertTrue((refused["message"] as? String)?.contains("拒绝") == true)
        XCTAssertEqual(b.team.desk.inbox.count, 2)
        a.allowCodex(false)
        do { _ = try await service.run(poll); XCTFail("撤销权限后不能再读取") } catch {}
    }
}
