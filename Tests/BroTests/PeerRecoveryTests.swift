import XCTest
import BroStorage
@testable import Bro

extension PeerNetworkTests {
    func testReusedConsentCannotRestoreOldGrantForOfflineObserver() async throws {
        let owner = try await make("甲"), b = try await make("乙"), observer = try await make("丙")
        try await bind(owner,b)
        try await bind(owner,observer)
        let project = try owner.createProject("巡展")
        try await add(b,to:project,by:owner)
        try await add(observer,to:project,by:owner)
        let original = try XCTUnwrap(observer.projects.first?.memberships[b.me.id])
        observer.stop()
        try await until("旁观成员没有离线") { !owner.isOnline(observer.me.id) }
        try owner.removeMember(b.me.id,from:project.id)
        try await until("对方没有退出项目") { b.projects.isEmpty }
        try owner.invite(b.me.id,to:project.id)
        try await until("重新加入邀请未送达") { b.invitations.count == 1 }
        let invite = try XCTUnwrap(b.invitations.first)
        // 模拟旧客户端错误地把原成员编号用作新邀请的确认值。
        try b.commit { $0.decisions[invite.id] = original }
        try await until("未能重新加入") { b.isOnline(owner.me.id,projectID:project.id) }
        let newToken = try XCTUnwrap(owner.projects.first?.memberships[b.me.id])
        XCTAssertNotEqual(original,newToken)
        XCTAssertEqual(b.projects.first?.memberships[b.me.id],newToken)
        try observer.start()
        try await until("一直离线的第三人未取得新授权轮次") { observer.isOnline(b.me.id,projectID:project.id) }
        XCTAssertEqual(observer.projects.first?.memberships[b.me.id],newToken)
    }

    func testOfflineInviteRejectionCancellationAndRejoin() async throws {
        let a = try await make("甲"), b = try await make("乙")
        try await bind(a,b)
        let project = try a.createProject("新书")
        b.stop()
        try await until("未检测到离线") { !a.isOnline(b.me.id) }
        try a.invite(b.me.id, to:project.id)
        let cancelled = try XCTUnwrap(a.invitations.first)
        try a.cancelInvitation(cancelled.id)
        XCTAssertTrue(a.invitations.isEmpty)
        try a.invite(b.me.id, to:project.id)
        XCTAssertEqual(a.projects.first?.members.count,1)
        try b.start()
        try await until("离线邀请未在上线后送达") { b.invitations.count == 1 }
        let decline = try XCTUnwrap(b.invitations.first)
        XCTAssertNotEqual(decline.id,cancelled.id)
        try b.decideInvitation(decline.id, accept:false)
        try await until("拒绝后未收到撤回") { a.invitations.isEmpty }
        XCTAssertTrue(b.projects.isEmpty)
        try await add(b, to:project, by:a)
        let first = try XCTUnwrap(b.projects.first?.memberships[b.me.id])
        b.stop()
        try await until("离线状态未生效") { !a.isOnline(b.me.id) }
        try a.removeMember(b.me.id, from: project.id)
        try a.invite(b.me.id, to:project.id)
        try b.start()
        try await until("被移除的离线成员未看到新邀请") { b.projects.isEmpty && b.invitations.count == 1 }
        let offer = try XCTUnwrap(b.invitations.first)
        try b.decideInvitation(offer.id,accept:true)
        try await until("成员确认后未重新加入") { b.projects.count == 1 }
        XCTAssertNotEqual(first,b.projects.first?.memberships[b.me.id])
        XCTAssertTrue(a.isOnline(b.me.id))
    }

    func testOldMembersRestoredWithTheirIdentityButNoImplicitNewGrants() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("布洛旧成员-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at:path) }
        let a = try await make("甲", at:path), b = try await make("乙")
        let aCard = try XCTUnwrap(a.card), bCard = try XCTUnwrap(b.card)
        let oldID = UUID().uuidString
        let other = PeerPerson(id:UUID().uuidString,name:"未升级",broName:"未升级的布洛")
        let old = PeerProject(id:oldID,name:"旧项目",ownerID:a.me.id,members:[a.me,b.me,other],revision:oldID,
                              memberships:[a.me.id:a.me.id,b.me.id:b.me.id,other.id:other.id])
        try a.importProject(old)
        try b.importProject(old)
        try a.importContact(bCard)
        try b.importContact(aCard)
        try await until("旧配对未连通") { b.isOnline(a.me.id, projectID:oldID) && a.isOnline(b.me.id, projectID:oldID) }
        XCTAssertEqual(a.projects,[old])
        XCTAssertEqual(a.contacts,[b.me])
        XCTAssertFalse(b.isOnline(other.id, projectID:oldID))
        XCTAssertFalse(b.isOnline(other.id))
        let key = try XCTUnwrap(a.bindingID(b.me.id))
        XCTAssertEqual(key, b.bindingID(a.me.id))
        a.stop()
        try await until("对端未检测到重启") { !b.isOnline(a.me.id) }
        let restored = try await make("不覆盖原名",at:path)
        try await until("重启后没有继续原有配对") { b.isOnline(a.me.id) && restored.isOnline(b.me.id) }
        XCTAssertEqual(restored.me,a.me)
        XCTAssertEqual(restored.card?.pin,aCard.pin)
        XCTAssertEqual(restored.projects,[old])
        XCTAssertEqual(restored.bindingID(b.me.id), key)
        try restored.stopProject(oldID)
        try await until("旧项目停止后成员仍可见") { b.projects.isEmpty }
        try restored.unbind(b.me.id)
        try await until("旧联系人未解除") { b.contacts.isEmpty }
        try restored.importContact(bCard)
        try b.importContact(aCard)
        try restored.importProject(old)
        try b.importProject(old)
        XCTAssertTrue(restored.contacts.isEmpty && b.contacts.isEmpty)
        XCTAssertTrue(restored.projects.isEmpty && b.projects.isEmpty)
    }

    func testCancelPendingAnswerWhenMemberRemovedAndDoNotDeliverLateReply() async throws {
        let a = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        try await bind(a,b)
        try await bind(a,c)
        let project = try a.createProject("赠书")
        try await add(b,to:project,by:a)
        try await add(c,to:project,by:a)
        try await until("成员不在线") { b.isOnline(c.me.id,projectID:project.id) }
        var seen = "", cancelled = "", review = false
        c.onInquiry = { [weak c] q, _ in seen = q.id; c?.review(q.id) }
        c.onCancel = { cancelled = $0 }
        let request = UUID().uuidString
        let job = Task { @MainActor in
            try await b.request(id:request,memberID:c.me.id,projectID:project.id,
                                question:"借阅流程？",review:{ review = true })
        }
        try await until("未收到审核通知") { review && seen == request }
        try a.removeMember(b.me.id,from:project.id)
        try await until("撤销后未取消答复") { cancelled == request }
        c.respond(request,.init(status:.answered,text:"过期答复"))
        do { let _ = try await job.value; XCTFail("收到过期答复") } catch { }
        XCTAssertFalse(b.hasPendingWork || a.hasPendingWork || c.hasPendingWork)
        XCTAssertTrue(b.isOnline(a.me.id))
    }

    func testForgedRouteReplayUnsolicitedMembershipAndStaleCredentials() async throws {
        let a = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        try await bind(a,b)
        try await bind(a,c)
        let project = try a.createProject("校勘")
        try await add(b,to:project,by:a)
        try await add(c,to:project,by:a)
        try await until("项目未同步") { b.isOnline(c.me.id,projectID:project.id) }
        let old = try XCTUnwrap(a.projects.first)
        var count = 0
        c.onInquiry = { [weak c] q, _ in
            count += 1
            c?.respond(q.id,.init(status:.answered,text:"只答一次"))
        }
        let id = UUID().uuidString
        let result = try await ask(b,c,project,id:id)
        XCTAssertEqual(result,"只答一次")
        await blocked(b,c,project,id:id)
        let link = try XCTUnwrap(b.direct[a.me.id])
        let forged = PeerQuestion(id:UUID().uuidString,from:a.me.id,to:c.me.id,projectID:old.id,
                                  fromMembership:try XCTUnwrap(old.memberships[a.me.id]),
                                  toMembership:try XCTUnwrap(old.memberships[c.me.id]),
                                  text:"冒用创建者身份",automatic:false)
        XCTAssertTrue(link.send(.ask(forged)))
        let stale = PeerQuestion(id:UUID().uuidString,from:b.me.id,to:c.me.id,projectID:old.id,
                                 fromMembership:UUID().uuidString,toMembership:forged.toMembership,
                                 text:"失效成员轮次",automatic:false)
        XCTAssertTrue(link.send(.ask(stale)))
        let hidden = try b.createProject("不可直接拉人")
        var invalid = hidden
        invalid.members.append(a.me)
        invalid.memberships[a.me.id] = UUID().uuidString
        let directory = PeerDirectory(receipt:UUID().uuidString,person:b.me,bindingID:b.bindingID(a.me.id),
                                      projects:[invalid],online:[],offers:[],decisions:[:],departures:[],
                                      keys:[b.me.id:try XCTUnwrap(b.cipher?.publicKey)])
        XCTAssertTrue(link.send(.directory(directory)))
        let real = try await ask(b,c,project)
        XCTAssertEqual(real,"只答一次")
        XCTAssertEqual(count,2)
        XCTAssertEqual(a.projects.map(\.id),[project.id])
        XCTAssertTrue(c.contacts == [a.me])
    }
}
