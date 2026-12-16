import BroStorage
import XCTest
@testable import Bro

extension PeerNetworkTests {
    func testSilentCreatorDoesNotInterruptUnboundMembersDuringHeartbeatTimeout() async throws {
        let owner = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        try await bind(owner,b)
        try await bind(owner,c)
        let project = try owner.createProject("午间排练")
        try await add(b,to:project,by:owner)
        try await add(c,to:project,by:owner)
        try await until("两名普通成员未完成直连") {
            b.isOnline(c.me.id,projectID:project.id) && c.isOnline(b.me.id,projectID:project.id)
        }
        // 合盖可能没有正常断开通知。保留两条连接，让创建者停止响应，观察心跳超时的前后。
        owner.clock?.cancel()
        owner.listener?.onAccept = nil
        var heartbeat = 0
        for member in [b,c] {
            let incoming = try XCTUnwrap(owner.direct[member.me.id])
            incoming.channel.onFrame = { data in
                guard let packet = try? JSONDecoder().decode(PeerFrame.self,from:data) else {
                    return XCTFail("无法读取测试帧")
                }
                switch packet {
                case .ping: heartbeat += 1
                case .directory, .delivered, .pong: break
                default: XCTFail("问答内容或控制信号发给了创建者")
                }
            }
            let silent = try XCTUnwrap(member.direct[owner.me.id])
            silent.channel.onFrame = { _ in }
            silent.pingAt = .distantPast
        }
        try await until("未检测到两台设备的心跳") { heartbeat >= 2 }
        XCTAssertNil(b.bindingID(c.me.id))
        XCTAssertNil(c.bindingID(b.me.id))
        XCTAssertTrue(b.isOnline(owner.me.id))
        var question = ""
        c.onInquiry = { q, _ in question = q.id }
        c.onCancel = { _ in XCTFail("创建者超时不应中止成员的咨询") }
        let task = Task { @MainActor in try await self.ask(b,c,project) }
        defer { task.cancel() }
        try await until("无响应时未直达对方") { !question.isEmpty }
        let fullTimeout = ProcessInfo.processInfo.environment["BRO_TEST_REAL_TIMEOUT"] == "1"
        if !fullTimeout {
            for member in [b,c] { member.direct[owner.me.id]?.expiry = .distantPast }
        }
        try await until("未能检测到创建者离线",seconds:fullTimeout ? 45 : 4) {
            !b.isOnline(owner.me.id) && !c.isOnline(owner.me.id)
        }
        c.respond(question,.init(status:.answered,text:"周三排练"))
        let answer = try await task.value
        XCTAssertEqual(answer,"周三排练")
        b.onInquiry = { [weak b] q, _ in b?.respond(q.id,.init(status:.answered,text:q.project)) }
        let again = try await ask(c,b,project)
        XCTAssertEqual(again,project.name)
        XCTAssertTrue(b.projects[0].includes(owner.me.id))
        XCTAssertEqual(c.projects,b.projects)
        await blocked(c,b)
    }

    func testManyProjectsReconnectInBatchesAndStillWorkWithoutCreator() async throws {
        let owner = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        try await bind(owner,b)
        try await bind(owner,c)
        var projects = [PeerProject]()
        for index in 1...(PeerMesh.rosterBatch + 1) {
            let p = try owner.createProject("同名目录 \(index)")
            try await add(b,to:p,by:owner)
            projects.append(p)
        }
        b.stop()
        try await until("未离线") { !owner.isOnline(b.me.id) }
        for p in projects { try await add(c,to:p,by:owner) }
        owner.stop()
        try b.start()
        try await until("分批发来的项目里有未同步的名单",seconds:15) {
            projects.allSatisfy { b.isOnline(c.me.id,projectID:$0.id) && c.isOnline(b.me.id,projectID:$0.id) }
        }
        XCTAssertEqual(b.projects,c.projects)
        XCTAssertEqual(b.ledger?.rosters?.count,projects.count)
        XCTAssertEqual(c.contacts,[owner.me])
        c.onInquiry = { [weak c] q, _ in c?.respond(q.id,.init(status:.answered,text:q.project)) }
        let last = try XCTUnwrap(projects.last)
        let value = try await ask(b,c,last)
        XCTAssertEqual(value,last.name)
        await blocked(b,c)
    }

    func testUpgrade080UsesPreviouslyVerifiedFingerprintsWithNoOwnerOnline() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("上版数据-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at:root) }
        let left = root.appendingPathComponent("一"), right = root.appendingPathComponent("二")
        let owner = try await make("创建者"), b = try await make("乙",at:left), c = try await make("丙",at:right)
        try await bind(owner,b)
        try await bind(owner,c)
        let p = try owner.createProject("折页")
        try await add(b,to:p,by:owner)
        try await add(c,to:p,by:owner)
        try await until("初始同步未完成") { b.isOnline(c.me.id,projectID:p.id) && c.isOnline(b.me.id,projectID:p.id) }
        owner.stop()
        b.stop()
        c.stop()
        for (network,peer,url) in [(b,c,left),(c,b,right)] {
            var previous = try XCTUnwrap(network.ledger)
            XCTAssertEqual(previous.relayPins?[owner.me.id + "." + peer.me.id],peer.identity?.pin)
            previous.links[peer.me.id] = nil
            previous.rosters = nil
            previous.revocations = nil
            let archive = try JSONEncoder().encode(previous)
            let raw = try XCTUnwrap(JSONSerialization.jsonObject(with:archive) as? [String:Any])
            XCTAssertNil(raw["rosters"])
            XCTAssertNil(raw["revocations"])
            try LocalStore(directory:url).put(previous,in:.settings,id:PeerLedger.storageKey)
        }
        let restored = try await make("新名字",at:left), other = try await make("新名字",at:right)
        let stranger = try await make("丙",id:c.me.id)
        restored.simulateNearby([try XCTUnwrap(stranger.card)])
        XCTAssertNil(restored.ledger?.links[c.me.id])
        XCTAssertFalse(restored.isOnline(stranger.me.id,projectID:p.id))
        restored.simulateNearby([try XCTUnwrap(other.card)])
        try await until("旧版已核验的两个人没有恢复项目直连") {
            restored.isOnline(other.me.id,projectID:p.id) && other.isOnline(restored.me.id,projectID:p.id)
        }
        XCTAssertEqual(restored.me,b.me)
        XCTAssertEqual(restored.projects,b.projects)
        XCTAssertEqual(restored.contacts,[owner.me])
        XCTAssertEqual(other.contacts,[owner.me])
        XCTAssertNil(restored.bindingID(other.me.id))
        other.onInquiry = { [weak other] q, _ in other?.respond(q.id,.init(status:.answered,text:"未改权限")) }
        let answer = try await ask(restored,other,p)
        XCTAssertEqual(answer,"未改权限")
        await blocked(restored,other)
    }

    func testColdStartTwoHiddenProjectMembersWithoutCreatorOrPrivateBinding() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("双端恢复-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let left = root.appendingPathComponent("甲"), right = root.appendingPathComponent("乙")
        let owner = try await make("创建者"), b = try await make("小舟",at:left), c = try await make("小禾",at:right)
        try await bind(owner,b)
        try await bind(owner,c)
        let project = try owner.createProject("图书展")
        try await add(b,to:project,by:owner)
        try await add(c,to:project,by:owner)
        try await until("未建立项目连接") { b.isOnline(c.me.id,projectID:project.id) && c.isOnline(b.me.id,projectID:project.id) }
        for person in [b,c] { try person.update(name:person.me.name,broName:person.me.broName,visible:false) }
        let snapshot = try XCTUnwrap(b.projects.first)
        owner.stop()
        b.stop()
        c.stop()
        let first = try await make("不要覆盖名字",at:left)
        XCTAssertFalse(first.isOnline(c.me.id,projectID:project.id))
        await blocked(first,c,project)
        let second = try await make("不要覆盖名字",at:right)
        try await until("两位成员从各自本机工作区恢复后无法直接重连",seconds:10) {
            first.isOnline(second.me.id,projectID:project.id) && second.isOnline(first.me.id,projectID:project.id)
        }
        XCTAssertEqual(first.projects,[snapshot])
        XCTAssertEqual(second.projects,[snapshot])
        XCTAssertFalse(first.visible || second.visible || first.isOnline(owner.me.id))
        XCTAssertEqual(first.contacts,[owner.me])
        XCTAssertNil(first.bindingID(second.me.id))
        XCTAssertNil(second.bindingID(first.me.id))
        try second.update(name:"小禾",broName:"禾苗",visible:false)
        try await until("改名不应等待创建者重新上线") {
            first.projects.first?.members.first { $0.id == second.me.id }?.broName == "禾苗"
        }
        XCTAssertEqual(first.projects.first?.memberships,snapshot.memberships)
        for person in [first, second] {
            person.onInquiry = { [weak person] q, _ in
                XCTAssertEqual(q.teamID,project.id)
                person?.respond(q.id,.init(status:.answered,text:q.project))
            }
        }
        let answer = try await ask(first,second,project), reply = try await ask(second,first,project)
        XCTAssertEqual(answer,project.name)
        XCTAssertEqual(reply,project.name)
        await blocked(first,second)
        await blocked(second,first)
        second.stop()
        try await until("回答者断开后仍可问答") { !first.isOnline(second.me.id,projectID:project.id) }
        await blocked(first,second,project)
    }

    func testNewMemberCanIntroduceItselfToPreviouslyOfflineProjectMember() async throws {
        let owner = try await make("创建者"), b = try await make("旧成员"), c = try await make("新成员")
        try await bind(owner,b)
        try await bind(owner,c)
        let project = try owner.createProject("插画协作")
        try await add(b,to:project,by:owner)
        b.stop()
        try await until("尚未离线") { !owner.isOnline(b.me.id) }
        try await add(c,to:project,by:owner)
        XCTAssertNil(b.ledger?.links[c.me.id])
        XCTAssertFalse(b.projects[0].includes(c.me.id))
        let signed = try XCTUnwrap(c.ledger?.rosters?[project.id])
        owner.stop()
        try b.start()
        try await until("创建者已断开，新成员未能出示签名名单",seconds:12) {
            b.isOnline(c.me.id,projectID:project.id) && c.isOnline(b.me.id,projectID:project.id)
        }
        XCTAssertEqual(b.ledger?.rosters?[project.id],signed)
        XCTAssertNil(b.bindingID(c.me.id))
        XCTAssertNil(c.bindingID(b.me.id))
        b.onInquiry = { [weak b] q, _ in b?.respond(q.id,.init(status:.answered,text:"收到")) }
        let answer = try await ask(c,b,project)
        XCTAssertEqual(answer,"收到")
        await blocked(c,b)
    }

    func testMemberCanLeaveWhenOwnerOfflineAndOthersSyncExitBackToOwner() async throws {
        let a = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        let d = try await make("丁")
        try await bind(a,b)
        try await bind(a,c)
        try await bind(a,d)
        let project = try a.createProject("三人同行")
        try await add(b,to:project,by:a)
        try await add(c,to:project,by:a)
        try await add(d,to:project,by:a)
        try await until("成员尚未直连") {
            b.isOnline(c.me.id,projectID:project.id) && c.isOnline(d.me.id,projectID:project.id)
        }
        d.stop()
        XCTAssertThrowsError(try b.removeMember(c.me.id,from:project.id))
        XCTAssertThrowsError(try b.stopProject(project.id))
        XCTAssertThrowsError(try a.leaveProject(project.id))
        let old = try XCTUnwrap(a.ledger?.rosters?[project.id])
        a.stop()
        try await until("创建者未断开") { !b.isOnline(a.me.id) && !c.isOnline(a.me.id) }
        try b.leaveProject(project.id)
        XCTAssertTrue(b.projects.isEmpty)
        try await until("无需等待创建者，第三人应收到乙签名的退出消息") {
            c.projects.first?.includes(b.me.id) == false && !c.isOnline(b.me.id,projectID:project.id)
        }
        // 同一份签名名单再次同步时，即使投递记录已清空，也不能让对方误以为退出者仍在。
        var observer = try XCTUnwrap(c.ledger)
        for id in Array((observer.revocations ?? [:]).keys) { observer.revocations?[id]?.pending = [] }
        let batch = observer.mesh(for:d.me.id,known:[:])
        XCTAssertEqual(batch.rosters.map(\.body.project.id),[project.id])
        XCTAssertEqual(batch.notices.map(\.body.memberID),[b.me.id])
        XCTAssertTrue(observer.mesh(for:b.me.id,known:[:]).rosters.isEmpty)
        b.stop()
        // 创建者离线时还做过其他修改，名单版本更高也不能覆盖已知的本人退出。
        try a.update(name:"甲同学",broName:a.me.broName,visible:false)
        try a.start()
        try await until("创建者未从丙身上得知乙的退出") {
            a.projects.first?.includes(b.me.id) == false && a.isOnline(c.me.id,projectID:project.id)
        }
        try await until("所有人应达成一致") { c.projects == a.projects }
        var checked = try XCTUnwrap(c.ledger)
        XCTAssertFalse(checked.merge(old,from:a.me.id,sourcePin:try XCTUnwrap(a.card?.pin)))
        XCTAssertFalse(checked.projects[0].includes(b.me.id))
        try b.start()
        try await until("私人联系人应保留") { a.isOnline(b.me.id) && b.isOnline(a.me.id) }
        XCTAssertTrue(b.projects.isEmpty)
        await blocked(b,c,project)
        try await add(b,to:project,by:a)
        XCTAssertNotEqual(b.projects.first?.memberships[b.me.id],old.body.project.memberships[b.me.id])
    }

    func testRemovalAndProjectStopReachOfflineMembersThroughOtherMembers() async throws {
        let a = try await make("创建者"), b = try await make("乙"), c = try await make("丙"), d = try await make("丁")
        for person in [b,c,d] { try await bind(a,person) }
        let p = try a.createProject("图文"), other = try a.createProject("排版")
        for person in [b,c,d] {
            try await add(person,to:p,by:a)
            try await add(person,to:other,by:a)
        }
        try await until("所有成员尚未认识彼此") {
            b.isOnline(d.me.id,projectID:p.id) && c.isOnline(d.me.id,projectID:other.id) &&
            b.isOnline(d.me.id,projectID:other.id) && b.isOnline(c.me.id,projectID:p.id)
        }
        c.stop()
        b.stop()
        try await until("未离线") { !d.isOnline(c.me.id,projectID:p.id) && !a.isOnline(b.me.id) }
        try a.removeMember(c.me.id,from:p.id)
        try a.stopProject(other.id)
        try await until("丁没有收到创建者的修改") { d.projects.count == 1 && !d.projects[0].includes(c.me.id) }
        let sent = try XCTUnwrap(d.ledger?.mesh(for:c.me.id,known:[:]))
        XCTAssertTrue(sent.rosters.isEmpty && sent.scopes.isEmpty)
        XCTAssertEqual(Set(sent.notices.map(\.body.kind)),[.remove,.stop])
        a.stop()
        try b.start()
        try await until("乙未从丁同步名单和停止协作的更改",seconds:12) {
            b.projects == d.projects && b.isOnline(d.me.id,projectID:p.id)
        }
        d.stop()
        try c.start()
        try await until("两次离线后，丙仍应从乙获得自己的失效通知",seconds:12) { c.projects.isEmpty }
        XCTAssertEqual(c.contacts,[a.me])
        XCTAssertFalse(b.isOnline(c.me.id,projectID:p.id))
        await blocked(c,b,p)
        await blocked(b,c,other)
    }

    func testSignedUpdatesCannotBeForgedOrDiscloseOtherProjects() async throws {
        let a = try await make("创建者"), b = try await make("乙"), c = try await make("丙"), outsider = try await make("外部")
        for person in [b,c,outsider] { try await bind(a,person) }
        let p = try a.createProject("书签"), hidden = try a.createProject("其他内容")
        for person in [b,c] { try await add(person,to:p,by:a) }
        try await add(outsider,to:hidden,by:a)
        try await until("成员未上线") { c.isOnline(b.me.id,projectID:p.id) }
        let current = try XCTUnwrap(c.projects.first), pin = try XCTUnwrap(b.card?.pin)
        var state = try XCTUnwrap(c.ledger)
        XCTAssertTrue(state.mesh(for:outsider.me.id,known:[:]).rosters.isEmpty)
        XCTAssertNil(state.introduction(to:outsider.me.id,pin:try XCTUnwrap(outsider.card?.pin)))
        for kind in [PeerRevocation.Kind.remove,.leave,.stop] {
            let victim = kind == .stop ? a.me.id : c.me.id
            let statement = PeerRevocation(kind:kind,projectID:p.id,ownerID:a.me.id,memberID:victim,
                membership:try XCTUnwrap(current.memberships[victim]))
            state.acceptNotice(try PeerSigned(statement,by:XCTUnwrap(b.identity)),from:b.me.id)
            XCTAssertEqual(state.projects,[current])
        }
        let original = try XCTUnwrap(a.ledger?.rosters?[p.id])
        let fake = PeerRoster(project:current,generation:original.body.generation+99,cards:original.body.cards)
        XCTAssertFalse(state.merge(try PeerSigned(fake,by:XCTUnwrap(b.identity)),from:b.me.id,sourcePin:pin))
        XCTAssertFalse(state.merge(try XCTUnwrap(a.ledger?.rosters?[hidden.id]),from:a.me.id,sourcePin:try XCTUnwrap(a.card?.pin)))
        XCTAssertEqual(state.rosters?[p.id],original)
        XCTAssertEqual(state.projects,[current])
        XCTAssertNil(state.links[outsider.me.id])
    }
}
