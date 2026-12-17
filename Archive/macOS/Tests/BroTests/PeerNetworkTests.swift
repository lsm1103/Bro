import XCTest
import BroStorage
@testable import Bro

/// 均使用新建的临时工作区和独立证书。回环模式不会公布本人资料或访问局域网同事。
@MainActor
final class PeerNetworkTests: XCTestCase {
    func until(_ reason: String, seconds: Int = 5, file: StaticString = #filePath, line: UInt = #line,
               _ predicate: () -> Bool) async throws {
        for _ in 0..<(seconds * 100) {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail(reason, file: file, line: line)
        throw BroError.message(reason)
    }

    func make(_ name: String, at path: URL? = nil, id: String? = nil) async throws -> PeerNetwork {
        let root = path ?? FileManager.default.temporaryDirectory.appendingPathComponent("布洛联系人测试-" + UUID().uuidString)
        let peer = PeerNetwork()
        try peer.configure(store: LocalStore(directory: root), id: id, name: name,
                           broName: name + "的布洛", visible: true, loopbackOnly: true)
        try peer.start()
        addTeardownBlock {
            await MainActor.run { peer.stop() }
            if path == nil { try? FileManager.default.removeItem(at: root) }
        }
        try await until("联系人服务未启动") { peer.card != nil }
        return peer
    }

    func bind(_ a: PeerNetwork, _ b: PeerNetwork) async throws {
        a.simulateNearby([try XCTUnwrap(b.card)])
        try a.requestBinding(b.me.id)
        try await until("双方均应看到核对码") { !a.requests.isEmpty && !b.requests.isEmpty }
        let left = try XCTUnwrap(a.requests.first), right = try XCTUnwrap(b.requests.first)
        XCTAssertFalse(left.incoming)
        XCTAssertTrue(right.incoming)
        XCTAssertEqual(left.code, right.code)
        XCTAssertEqual(left.code.count, 6)
        XCTAssertThrowsError(try a.confirmBinding(left.id, code: "错误"))
        try a.confirmBinding(left.id, code: left.code)
        XCTAssertNil(a.bindingID(b.me.id))
        XCTAssertNil(b.bindingID(a.me.id))
        try b.confirmBinding(right.id, code: right.code)
        try await until("双方确认后应可直连") { a.isOnline(b.me.id) && b.isOnline(a.me.id) }
        XCTAssertEqual(a.bindingID(b.me.id), b.bindingID(a.me.id))
        XCTAssertTrue(a.requests.isEmpty && b.requests.isEmpty)
    }

    func add(_ b: PeerNetwork, to project: PeerProject, by a: PeerNetwork) async throws {
        try a.invite(b.me.id, to: project.id)
        try await until("受邀人未收到邀请") { b.invitations.contains { $0.projectID == project.id && $0.incoming } }
        XCTAssertFalse(b.projects.contains { $0.id == project.id })
        let row = try XCTUnwrap(b.invitations.first { $0.projectID == project.id && $0.incoming })
        try b.decideInvitation(row.id, accept: true)
        try await until("同意后双方未同步成员") {
            b.isOnline(a.me.id, projectID: project.id) && a.isOnline(b.me.id, projectID: project.id)
        }
        XCTAssertEqual(a.projects.first { $0.id == project.id }, b.projects.first { $0.id == project.id })
    }

    func ask(_ sender: PeerNetwork, _ target: PeerNetwork, _ project: PeerProject? = nil,
             id: String = UUID().uuidString) async throws -> String {
        try await sender.request(id: id, memberID: target.me.id, projectID: project?.id,
                                 question: "哪天试运行？").text
    }

    func blocked(_ sender: PeerNetwork, _ target: PeerNetwork, _ project: PeerProject? = nil,
                 id: String = UUID().uuidString, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let _ = try await ask(sender, target, project, id: id)
            XCTFail("越权问题获得了答复", file: file, line: line)
        } catch { }
    }

    func testConfirmBothSidesBeforePersonalQuestionsAndRevoke() async throws {
        let a = try await make("小琳"), b = try await make("小青")
        await blocked(a,b)
        try await bind(a,b)
        var total = 0
        b.onInquiry = { [weak b] inquiry, automatic in
            total += 1
            XCTAssertEqual(inquiry.requesterName, "小琳")
            XCTAssertTrue(inquiry.project.isEmpty && inquiry.teamID.isEmpty)
            XCTAssertFalse(automatic)
            b?.respond(inquiry.id, .init(status: .answered, text: "个人信息尚未公开。"))
        }
        let value = try await ask(a,b)
        XCTAssertEqual(value,"个人信息尚未公开。")
        let initial = try XCTUnwrap(a.bindingID(b.me.id))
        try b.unbind(a.me.id)
        try await until("解除绑定后应双方撤销私人提问权限") { a.contacts.isEmpty && b.contacts.isEmpty }
        await blocked(a,b)
        try await bind(a,b)
        XCTAssertNotEqual(initial, a.bindingID(b.me.id))
        XCTAssertEqual(total,1)
    }

    func testMutualInvitationsSameNameAndProjectOnlyPeers() async throws {
        let owner = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        try await bind(owner,b)
        try await bind(owner,c)
        let x = try owner.createProject("版式"), y = try b.createProject("版式")
        try await add(b, to:x, by:owner)
        try await add(owner, to:y, by:b)
        XCTAssertNotEqual(x.id,y.id)
        XCTAssertTrue(c.projects.isEmpty)
        try await add(c, to:x, by:owner)
        try await until("未收到项目内联系人在线状态") { b.isOnline(c.me.id, projectID:x.id) && c.isOnline(b.me.id, projectID:x.id) }
        XCTAssertEqual(c.projects.map(\.id),[x.id])
        XCTAssertEqual(c.contacts,[owner.me])
        XCTAssertFalse(c.isOnline(b.me.id))
        c.onInquiry = { [weak c] question, _ in
            XCTAssertEqual(question.teamID, x.id)
            XCTAssertEqual(question.requesterName, "乙")
            c?.respond(question.id,.init(status:.answered,text:"周三"))
        }
        let result = try await ask(b,c,x)
        XCTAssertEqual(result,"周三")
        await blocked(b,c)
        await blocked(b,c,y)
        XCTAssertThrowsError(try b.invite(c.me.id, to:x.id))
        try owner.unbind(b.me.id)
        try await until("解除联系人后仍应保留共同项目") {
            !b.isOnline(owner.me.id) && b.isOnline(owner.me.id,projectID:x.id) &&
            b.isOnline(owner.me.id,projectID:y.id)
        }
        let again = try await ask(b,c,x)
        XCTAssertEqual(again,"周三")
        try c.leaveProject(x.id)
        try await until("退出项目未同步") { !b.isOnline(c.me.id,projectID:x.id) && !owner.isOnline(c.me.id,projectID:x.id) }
        XCTAssertTrue(c.projects.isEmpty && c.isOnline(owner.me.id))
        await blocked(b,c,x)
        try owner.stopProject(x.id)
        try await until("项目没有停止") { b.projects.map(\.id) == [y.id] }
        await blocked(b,owner)
    }
}
