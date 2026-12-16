import XCTest
@testable import Bro

extension PeerNetworkTests {
    func testProjectKeyDistributionOnlyAfterJoiningAndNeverReplaceExistingPin() async throws {
        let owner = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        let alternate = try await make("另一个设备",id:c.me.id)
        try await bind(owner,b)
        try await bind(owner,c)
        let project = try owner.createProject("花店")
        try await add(c,to:project,by:owner)
        let scope = owner.me.id + "." + c.me.id
        try owner.invite(b.me.id,to:project.id)
        try await until("待确认邀请没有送达") { b.invitations.count == 1 }
        XCTAssertNil(b.ledger?.relayPins?[scope])
        XCTAssertNil(b.relayKey(c.me.id,via:owner.me.id))
        try b.decideInvitation(try XCTUnwrap(b.invitations.first?.id),accept:true)
        try await until("通过邀请后未收到项目成员公钥") { b.isOnline(c.me.id,projectID:project.id) }
        let saved = try XCTUnwrap(b.ledger?.relayPins?[scope])
        XCTAssertEqual(saved,c.card?.pin)
        let wrong = try XCTUnwrap(alternate.cipher?.publicKey)
        XCTAssertTrue(wrong.valid(for:c.me.id))
        XCTAssertNotEqual(wrong.pin,saved)
        let link = try XCTUnwrap(owner.direct[b.me.id])
        let snapshot = try XCTUnwrap(owner.projects.first)
        let altered = PeerDirectory(receipt:UUID().uuidString,person:owner.me,bindingID:owner.bindingID(b.me.id),
                                    projects:[snapshot],online:snapshot.memberIDs,offers:[],decisions:[:],departures:[],
                                    keys:[owner.me.id:try XCTUnwrap(owner.cipher?.publicKey), c.me.id:wrong])
        XCTAssertTrue(link.send(.directory(altered)))
        try await until("未拦截更换设备证书的请求") { !b.issue.isEmpty }
        XCTAssertEqual(b.ledger?.relayPins?[scope],saved)
        XCTAssertTrue(b.isOnline(owner.me.id,projectID:project.id))
        XCTAssertFalse(b.isOnline(c.me.id,projectID:project.id))
        await blocked(b,c,project)
        owner.sendDirectory(to:link)
        try await until("合法公钥恢复后成员离线") { b.isOnline(c.me.id,projectID:project.id) }
        try b.leaveProject(project.id)
        try await until("退出项目后仍有转发公钥") { b.relayKey(c.me.id,via:owner.me.id) == nil }
        await blocked(b,c,project)
    }

    func testProjectRelayRejectsPlaintextAndSyntheticReplies() async throws {
        let owner = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        try await bind(owner,b)
        try await bind(owner,c)
        let project = try owner.createProject("画展")
        try await add(b,to:project,by:owner)
        try await add(c,to:project,by:owner)
        try await until("项目成员没有上线") { b.isOnline(c.me.id,projectID:project.id) && c.isOnline(b.me.id,projectID:project.id) }
        let snapshot = try XCTUnwrap(owner.projects.first)
        let link = try XCTUnwrap(owner.direct[c.me.id])
        var received = [String]()
        c.onInquiry = { q,_ in received.append(q.id) }
        let fake = PeerQuestion(id:UUID().uuidString,from:b.me.id,to:c.me.id,projectID:project.id,
                                fromMembership:try XCTUnwrap(snapshot.memberships[b.me.id]),
                                toMembership:try XCTUnwrap(snapshot.memberships[c.me.id]),
                                text:"冒名发送明文",automatic:false)
        XCTAssertTrue(link.send(.ask(fake)))
        let identifier = UUID().uuidString
        let request = Task { @MainActor in try await self.ask(b,c,project,id:identifier) }
        try await until("加密请求未送达") { received.contains(identifier) }
        XCTAssertEqual(received,[identifier])
        let relay = try XCTUnwrap(owner.direct[b.me.id])
        XCTAssertTrue(relay.send(.reply(identifier,.init(status:.answered,text:"伪造的代答"))))
        do { let _ = try await request.value; XCTFail("不应接受转发方明文代答") } catch { }
        c.respond(identifier,.init(status:.answered,text:"真实但已失效的答复"))
        try await until("转发方未清理请求") { !owner.hasPendingWork }
        XCTAssertTrue(b.incoming.isEmpty && b.outgoing.isEmpty)
    }

    func testRelayCipherBindsProjectParticipantsMembershipAndDirection() async throws {
        let a = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        let tx = try XCTUnwrap(b.cipher), rx = try XCTUnwrap(c.cipher), relay = try XCTUnwrap(a.cipher)
        let project = UUID().uuidString, sender = UUID().uuidString, recipient = UUID().uuidString
        let request = UUID().uuidString
        func path(_ id: String = request, projectID: String = project, from: String = sender,
                  to: String = recipient, automatic: Bool = false) -> PeerRoute {
            let q = PeerQuestion(id:id,from:b.me.id,to:c.me.id,projectID:projectID,fromMembership:from,
                                 toMembership:to,text:"",automatic:automatic)
            return PeerRoute(q,upstream:b.me.id,downstream:a.me.id)
        }
        XCTAssertTrue(tx.publicKey.valid(for:b.me.id))
        XCTAssertFalse(tx.publicKey.valid(for:c.me.id))
        let tampered = PeerEnvelopeKey(signing:tx.publicKey.signing,agreement:rx.publicKey.agreement,signature:tx.publicKey.signature)
        XCTAssertFalse(tampered.valid(for:b.me.id))
        let text = Data("试运行是哪一天？".utf8)
        let packet = try tx.seal(text, route:path(), key:rx.publicKey, reply:false)
        XCTAssertFalse(packet.contains(text))
        XCTAssertEqual(try rx.open(packet,route:path(),key:tx.publicKey,reply:false),text)
        XCTAssertThrowsError(try relay.open(packet,route:path(),key:tx.publicKey,reply:false))
        XCTAssertThrowsError(try relay.open(packet,route:path(),key:rx.publicKey,reply:false))
        XCTAssertThrowsError(try rx.open(packet,route:path(),key:tx.publicKey,reply:true))
        XCTAssertThrowsError(try rx.open(packet,route:path(automatic:true),key:tx.publicKey,reply:false))
        XCTAssertThrowsError(try rx.open(packet,route:path(projectID:UUID().uuidString),key:tx.publicKey,reply:false))
        XCTAssertThrowsError(try rx.open(packet,route:path(UUID().uuidString),key:tx.publicKey,reply:false))
        XCTAssertThrowsError(try rx.open(packet,route:path(from:recipient,to:sender),key:tx.publicKey,reply:false))
        var corrupt = packet
        corrupt[0] ^= 1
        XCTAssertThrowsError(try rx.open(corrupt,route:path(),key:tx.publicKey,reply:false))
        c.stop()
        try c.start()
        let fresh = try XCTUnwrap(c.cipher)
        XCTAssertEqual(fresh.publicKey.pin,rx.publicKey.pin)
        XCTAssertNotEqual(fresh.publicKey.agreement,rx.publicKey.agreement)
        XCTAssertThrowsError(try fresh.open(packet,route:path(),key:tx.publicKey,reply:false))
    }

    func testOldThreePeopleAndRejoiningOfflineMember() async throws {
        let a = try await make("原创建者"), b = try await make("首个成员"), c = try await make("稍后升级的成员")
        let group = UUID().uuidString
        let old = PeerProject(id:group,name:"饮料试销",ownerID:a.me.id,members:[a.me,b.me,c.me],
                              revision:UUID().uuidString,memberships:[a.me.id:a.me.id,b.me.id:b.me.id,c.me.id:c.me.id])
        let host = try XCTUnwrap(a.card)
        c.stop()
        try a.importProject(old)
        try b.importProject(old)
        try a.importContact(try XCTUnwrap(b.card))
        try b.importContact(host)
        try await until("第一位成员未完成迁移") { b.isOnline(a.me.id,projectID:group) }
        XCTAssertEqual(b.projects,[old])
        XCTAssertFalse(b.isOnline(c.me.id,projectID:group))
        XCTAssertNil(b.relayKey(c.me.id,via:a.me.id))
        await blocked(b,c,old)
        try c.start()
        try await until("第三人未上线") { c.running }
        try c.importProject(old)
        try c.importContact(host)
        try a.importContact(try XCTUnwrap(c.card))
        try await until("旧项目的未绑定成员无法在升级后交流") {
            b.isOnline(c.me.id,projectID:group) && c.isOnline(b.me.id,projectID:group)
        }
        XCTAssertEqual(a.projects,[old])
        XCTAssertEqual(b.contacts,[a.me])
        XCTAssertEqual(c.contacts,[a.me])
        await blocked(b,c)
        c.onInquiry = { [weak c] q, automatic in
            XCTAssertTrue(automatic)
            XCTAssertEqual(q.teamID,group)
            XCTAssertEqual(q.question,"什么时候开放？")
            c?.respond(q.id,.init(status:.answered,text:"周三",source:"排期表"))
        }
        let result = try await b.request(id:UUID().uuidString,memberID:c.me.id,projectID:group,
                                         question:"什么时候开放？",automatic:true)
        XCTAssertEqual(result,TeamResponse(status:.answered,text:"周三",source:"排期表"))
        let before = try XCTUnwrap(b.relayKey(c.me.id,via:a.me.id))
        c.stop()
        try await until("成员下线时未撤销公钥") { b.relayKey(c.me.id,via:a.me.id) == nil }
        await blocked(b,c,old)
        try c.start()
        try await until("成员重新连接后公钥未更新") { b.isOnline(c.me.id,projectID:group) }
        let after = try XCTUnwrap(b.relayKey(c.me.id,via:a.me.id))
        XCTAssertEqual(before.pin,after.pin)
        XCTAssertNotEqual(before.agreement,after.agreement)
        XCTAssertEqual(a.projects,[old])
        let second = try await b.request(id:UUID().uuidString,memberID:c.me.id,projectID:group,
                                         question:"什么时候开放？",automatic:true)
        XCTAssertEqual(second,result)
    }
}
