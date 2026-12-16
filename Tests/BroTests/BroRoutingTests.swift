import XCTest
import BroACP
@testable import Bro

extension TeamIntegrationTests {
    func testBro8MutualProjectOwnersAndContactRouting() async throws {
        let a = try await version8("测试甲"), b = try await version8("测试乙")
        try await connect8(a,b)
        let second = "新书印刷"
        try await invite8(a,b,name:project)
        try await invite8(b,a,name:second)
        let index = try XCTUnwrap(b.bro.projects.firstIndex { $0.name == second }) + 1
        XCTAssertTrue(a.bro.project(named:project)?.mine == true)
        XCTAssertTrue(b.bro.project(named:second)?.mine == true)
        let api = CodexService(model:a)
        let target = try XCTUnwrap(a.bro.roles(in:"").first)
        let personal = "只分享给联系人的介绍"
        try b.bro.manage("personal", ["kind":"identity","audience":"all","value":personal])
        b.transport = { prompt,config in
            XCTAssertEqual(config.restrictedTeamTurn, true)
            XCTAssertNil(config.workingDirectory)
            XCTAssertFalse(prompt.contains(personal))
            let output: String
            if prompt.contains("只判断问题在问什么") {
                output = prompt.contains("进度如何") ? #"{"scope":"clarify","fields":[],"project":0}"#
                    : #"{"scope":"project","fields":[],"project":\#(index)}"#
            } else {
                XCTAssertTrue(prompt.contains(second))
                output = #"{"scope":"project","use":[],"answer":"首批按计划印三本。"}"#
            }
            return AsyncThrowingStream { $0.yield(.text(output)); $0.finish() }
        }
        var q = query(target,"进度如何？")
        q.project = nil
        let ambiguous = try await api.run(q)
        let hint = try XCTUnwrap((ambiguous["replies"] as? [Output])?.first?["text"] as? String)
        XCTAssertTrue(hint.contains(second) && hint.contains(project))
        XCTAssertEqual(b.team.desk.inbox.count,1)
        q = query(target,"新书印刷的首批印多少？")
        q.project = nil
        let result = try await api.run(q)
        let reply = try XCTUnwrap((result["replies"] as? [Output])?.first?["text"] as? String)
        XCTAssertEqual(reply,"首批按计划印三本。")
        let record = try XCTUnwrap(b.team.desk.inbox.first { $0.project == second })
        XCTAssertTrue(record.sentText.contains("只判断问题在问什么"))
        XCTAssertTrue(record.finishedAt != nil)
        XCTAssertEqual(b.team.desk.inbox.count,2)
        try b.bro.manage("unbind", ["id":a.bro.myID])
        try await wait("解除联系人后，共同项目应保留") {
            !a.bro.online(b.bro.myID) && a.bro.online(b.bro.myID,project:second) &&
            a.bro.online(b.bro.myID,project:self.project)
        }
        XCTAssertTrue(b.bro.roles(in:"").isEmpty)
        var separate = query(target,"新书印刷的首批印多少？")
        separate.project = second
        let follow = try await api.run(separate)
        XCTAssertEqual((follow["replies"] as? [Output])?.first?["text"] as? String,reply)
        XCTAssertEqual(b.team.desk.inbox.count,3)
        XCTAssertFalse(b.bro.allows(.identity,to:a.bro.myID))
    }

    func testBro8ContactPermissionCheckedAgainAtDeliveryAndFullLengthNote() async throws {
        let a = try await version8("甲"), b = try await version8("乙")
        try await connect8(a,b)
        let api = CodexService(model:a)
        let target = try XCTUnwrap(a.bro.roles(in:"").first)
        var q = query(target,"分享那条个人知识")
        q.project = nil
        let note = String(repeating:"书",count:4000)
        let grant = ["kind":"knowledge","audience":"selected","members":a.bro.myID,"value":note]
        try b.bro.manage("personal",grant)
        let output = #"{"scope":"personal","fields":["knowledge"],"project":0}"#
        var suspended: AsyncThrowingStream<ACPEvent,Error>.Continuation?
        b.transport = { prompt,_ in
            XCTAssertFalse(prompt.contains(note))
            return AsyncThrowingStream { suspended = $0 }
        }
        let job = Task { @MainActor [q] in try await api.run(q) }
        try await wait("等待虚构的分类结果") { suspended != nil }
        try b.bro.manage("personal",["kind":"knowledge","audience":"none"])
        suspended?.yield(.text(output))
        suspended?.finish()
        let result = try await job.value
        XCTAssertFalse(String(describing:result).contains(note))
        XCTAssertTrue(try XCTUnwrap(b.team.desk.inbox.first).sourceText.isEmpty)
        try b.bro.manage("personal",grant)
        b.transport = { _,_ in AsyncThrowingStream { $0.yield(.text(output)); $0.finish() } }
        q.requestId = UUID().uuidString
        let allowed = try await api.run(q)
        XCTAssertEqual((allowed["replies"] as? [Output])?.first?["text"] as? String,note)
    }
}
