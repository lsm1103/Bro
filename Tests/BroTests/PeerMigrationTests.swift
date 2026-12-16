import XCTest
import BroStorage
@testable import Bro

extension PeerNetworkTests {
    func testLegacyOfflineRemovalBeforeMemberUpgradeNeverRestoresAccess() async throws {
        let host = try await make("原主机"), member = try await make("延后升级")
        func old(_ name: String) -> PeerProject {
            PeerProject(id:UUID().uuidString,name:name,ownerID:host.me.id,members:[host.me,member.me],
                        revision:UUID().uuidString,memberships:[host.me.id:host.me.id,member.me.id:member.me.id])
        }
        let revoked = old("已移出"), closed = old("已停用"), live = old("共同项目")
        member.stop()
        for original in [revoked,closed,live] { try host.importProject(original) }
        XCTAssertTrue(host.ledger?.reserved(member.me.id) == true)
        try host.removeMember(member.me.id,from:revoked.id)
        try host.stopProject(closed.id)
        // 0.7 主机保留的旧名册仍然包含这三项，重复迁移应以 0.8 中生效的最新决定为准。
        for original in [revoked,closed,live] {
            try host.importProject(original)
            try member.importProject(original)
        }
        var transientAccess = false
        member.onChange = { [weak member,weak host] in
            guard let member, let host else { return }
            if member.isOnline(host.me.id,projectID:revoked.id) || member.isOnline(host.me.id,projectID:closed.id) {
                transientAccess = true
            }
        }
        try member.start()
        try await until("原成员未启动") { member.running }
        try member.importContact(try XCTUnwrap(host.card))
        await blocked(member,host,revoked)
        try host.importContact(try XCTUnwrap(member.card))
        try await until("延后升级的成员没有取得最新项目清单") {
            member.projects == [live] && member.isOnline(host.me.id,projectID:live.id)
        }
        for original in [revoked,closed] {
            try member.importProject(original)
            try host.importProject(original)
            await blocked(member,host,original)
            await blocked(host,member,original)
        }
        XCTAssertFalse(transientAccess)
        XCTAssertEqual(member.projects,[live])
        XCTAssertEqual(host.projects.count,2)
        XCTAssertEqual(host.projects.first { $0.id == revoked.id }?.memberIDs,[host.me.id])
        member.onChange = nil
        try await add(member,to:revoked,by:host)
        let joined = try XCTUnwrap(member.projects.first { $0.id == revoked.id })
        XCTAssertNotEqual(joined.memberships[member.me.id],revoked.memberships[member.me.id])
        XCTAssertEqual(member.projects.first { $0.id == live.id },live)
    }

    func testOneVisiblePersonIsEnoughAndNoAsksBeforeBothConfirm() async throws {
        let a = try await make("安安"), b = try await make("一一")
        try a.update(name:"安安",broName:"安安的布洛",visible:false)
        a.simulateNearby([try XCTUnwrap(b.card)])
        try a.requestBinding(b.me.id)
        try await until("隐身申请没有送达") { !a.requests.isEmpty && !b.requests.isEmpty }
        let local = try XCTUnwrap(a.requests.first)
        try a.confirmBinding(local.id,code:local.code)
        await blocked(a,b)
        await blocked(b,a)
        let p = try a.createProject("申请前不可见")
        XCTAssertThrowsError(try a.invite(b.me.id,to:p.id))
        var reached = false
        b.onInquiry = { _,_ in reached = true }
        let channel = try XCTUnwrap(a.sessions.values.first(where:{ $0.pairing }))
        let premature = PeerQuestion(id:UUID().uuidString,from:a.me.id,to:b.me.id,projectID:nil,
                                     fromMembership:"",toMembership:"",text:"未经同意的提问",automatic:false)
        XCTAssertTrue(channel.send(.ask(premature)))
        try await until("单方面的提问应中断本次配对") { a.requests.isEmpty && b.requests.isEmpty }
        XCTAssertFalse(reached)
        XCTAssertTrue(a.contacts.isEmpty && b.contacts.isEmpty && b.projects.isEmpty)
        try await bind(a,b)
        try b.update(name:"一一",broName:"一一的布洛",visible:false)
        b.stop()
        try await until("没有检测到断开") { !a.isOnline(b.me.id) }
        a.simulateNearby([])
        try b.start()
        try await until("双方隐藏后仍应能按已核验的地址重连") { a.isOnline(b.me.id) && b.isOnline(a.me.id) }
        XCTAssertTrue(b.projects.isEmpty)
    }

    func testMigrateOfflineMemberCannotBeClaimedByNearbyImpostorAndRejoinRequiresConsent() async throws {
        let a = try await make("原主机"), b = try await make("原成员")
        let other = try await make("原成员",id:b.me.id)
        let oldID = UUID().uuidString
        let old = PeerProject(id:oldID,name:"历史项目",ownerID:a.me.id,members:[a.me,b.me],revision:oldID,
                              memberships:[a.me.id:a.me.id,b.me.id:b.me.id])
        try a.importProject(old)
        try b.importProject(old)
        XCTAssertNotEqual(other.card?.pin,b.card?.pin)
        a.simulateNearby([try XCTUnwrap(other.card)])
        XCTAssertTrue(a.nearby.isEmpty)
        XCTAssertThrowsError(try a.requestBinding(other.me.id))
        other.simulateNearby([try XCTUnwrap(a.card)])
        try other.requestBinding(a.me.id)
        try await until("仍在等待原证书时不应允许同编号的附近申请") { !other.issue.isEmpty }
        XCTAssertTrue(a.requests.isEmpty && a.contacts.isEmpty)
        XCTAssertFalse(a.isOnline(other.me.id,projectID:oldID))
        let aCard = try XCTUnwrap(a.card), bCard = try XCTUnwrap(b.card)
        try b.importContact(aCard)
        XCTAssertFalse(b.isOnline(a.me.id,projectID:oldID))
        await blocked(b,a,old)
        try a.importContact(bCard)
        try await until("旧项目的原配对没有恢复") { a.isOnline(b.me.id,projectID:oldID) && b.isOnline(a.me.id,projectID:oldID) }
        XCTAssertThrowsError(try a.importContact(try XCTUnwrap(other.card)))
        try b.leaveProject(oldID)
        try await until("退出旧项目未同步") { a.projects.first?.members.count == 1 }
        try a.importProject(old)
        try b.importProject(old)
        XCTAssertEqual(a.projects.first?.members.count,1)
        XCTAssertTrue(b.projects.isEmpty)
        try await add(b,to:old,by:a)
        let restored = try XCTUnwrap(b.projects.first)
        XCTAssertEqual(restored.id,old.id)
        XCTAssertNotEqual(restored.memberships[b.me.id],old.memberships[b.me.id])
        XCTAssertEqual(restored.memberships[a.me.id],old.memberships[a.me.id])
        XCTAssertEqual(a.bindingID(b.me.id),b.bindingID(a.me.id))
    }

    func testSimultaneousPairAndRestartBothMachines() async throws {
        let a = try await make("书店"), b = try await make("图书馆")
        a.simulateNearby([try XCTUnwrap(b.card)])
        b.simulateNearby([try XCTUnwrap(a.card)])
        try a.requestBinding(b.me.id)
        try b.requestBinding(a.me.id)
        try await until("双方申请时只保留同一条连接") {
            a.requests.count == 1 && b.requests.count == 1 &&
            a.requests.first?.code == b.requests.first?.code &&
            a.sessions.count == 1 && b.sessions.count == 1
        }
        let left = try XCTUnwrap(a.requests.first), right = try XCTUnwrap(b.requests.first)
        try b.confirmBinding(right.id,code:right.code)
        try a.confirmBinding(left.id,code:left.code)
        try await until("绑定后无直连") { a.isOnline(b.me.id) && b.isOnline(a.me.id) }
        let x = try a.createProject("海报")
        try await add(b,to:x,by:a)
        try a.update(name:a.me.name,broName:a.me.broName,visible:false)
        try b.update(name:b.me.name,broName:b.me.broName,visible:false)
        a.simulateNearby([])
        b.simulateNearby([])
        let token = try XCTUnwrap(a.bindingID(b.me.id))
        for _ in 0..<3 {
            a.stop()
            b.stop()
            try a.start()
            try b.start()
            try await until("双方重启后未恢复唯一连接") {
                a.isOnline(b.me.id,projectID:x.id) && b.isOnline(a.me.id,projectID:x.id) &&
                a.sessions.count == 1 && b.sessions.count == 1
            }
            XCTAssertEqual(a.bindingID(b.me.id),token)
            XCTAssertEqual(b.bindingID(a.me.id),token)
            XCTAssertFalse(a.visible || b.visible)
            XCTAssertTrue(a.nearby.isEmpty && b.nearby.isEmpty)
        }
    }
}
