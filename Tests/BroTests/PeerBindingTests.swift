import XCTest
import BroStorage
@testable import Bro

extension PeerNetworkTests {
    func testHiddenRejectAndWithdrawBindings() async throws {
        let a = try await make("甲"), b = try await make("乙")
        try b.update(name:"乙",broName:"乙的布洛",visible:false)
        // 即使发起人保留了旧的附近缓存，已隐藏的用户也不能收到新的配对请求。
        a.simulateNearby([try XCTUnwrap(b.card)])
        try a.requestBinding(b.me.id)
        try await until("隐藏后的申请未被拒绝") { !a.issue.isEmpty }
        XCTAssertTrue(b.requests.isEmpty && b.contacts.isEmpty)
        try b.update(name:"乙",broName:"乙的布洛",visible:true)
        try a.requestBinding(b.me.id)
        try await until("没有收到配对") { !a.requests.isEmpty && !b.requests.isEmpty }
        let request = try XCTUnwrap(a.requests.first)
        try a.confirmBinding(request.id,code:request.code)
        try b.rejectBinding(try XCTUnwrap(b.requests.first?.id))
        try await until("拒绝后未清除旧核对码") { a.requests.isEmpty && b.requests.isEmpty }
        XCTAssertTrue(a.contacts.isEmpty && b.contacts.isEmpty)
        XCTAssertThrowsError(try a.confirmBinding(request.id,code:request.code))
        try await bind(a,b)
        try b.update(name:"新名字",broName:"小书",visible:false)
        try await until("联系人没有更新显示名") { a.contacts.first?.name == "新名字" }
        XCTAssertEqual(a.contacts.first?.broName,"小书")
        XCTAssertTrue(a.isOnline(b.me.id))
    }

    func testPeerProofRequiresCurrentConnectionAndCorrectRecipient() async throws {
        let a = try await make("甲"), b = try await make("乙")
        let target = try XCTUnwrap(b.card), source = try XCTUnwrap(a.card)
        let nonce = TeamCheck.newSecret()
        let sender = try XCTUnwrap(a.identity)
        let transcript = PeerProof.transcript(nonce,target:target.person.id,pin:target.pin,sender:a.me,port:source.port,pairing:true)
        let signature = try sender.proof(for:transcript)
        let proof = PeerProof(person:a.me,port:source.port,key:sender.publicKey,signature:signature,pairing:true)
        XCTAssertEqual(proof.pin,source.pin)
        XCTAssertTrue(proof.verifies(nonce,target:target))
        XCTAssertFalse(proof.verifies(TeamCheck.newSecret(),target:target))
        XCTAssertFalse(proof.verifies(nonce,target:source))
        let changed = PeerProof(person:a.me,port:source.port,key:sender.publicKey,signature:signature,pairing:false)
        XCTAssertFalse(changed.verifies(nonce,target:target))
        var card = target
        card.person.id = UUID().uuidString
        XCTAssertFalse(proof.verifies(nonce,target:card))
    }

    func testProjectAndPersonalConversationsContinueWhenCreatorSleepsMidAnswer() async throws {
        let owner = try await make("甲"), b = try await make("乙"), c = try await make("丙")
        try await bind(owner,b)
        try await bind(owner,c)
        try await bind(b,c)
        let project = try owner.createProject("读书日")
        try await add(b,to:project,by:owner)
        try await add(c,to:project,by:owner)
        let projectB = try b.createProject("读书安排")
        try await add(c,to:projectB,by:b)
        try await until("等待项目同步") { c.isOnline(b.me.id,projectID:project.id) }
        var received = "", cancelled = ""
        b.onInquiry = { q,_ in received = q.id }
        b.onCancel = { cancelled = $0 }
        let job = Task { @MainActor in try await self.ask(c,b,project) }
        try await until("未送达") { !received.isEmpty }
        XCTAssertFalse(owner.hasPendingWork)
        owner.stop()
        try await until("创建者尚未离线") { !c.isOnline(owner.me.id) && !b.isOnline(owner.me.id) }
        XCTAssertEqual(cancelled,"")
        b.respond(received,.init(status:.answered,text:"继续答复"))
        let answer = try await job.value
        XCTAssertEqual(answer,"继续答复")
        XCTAssertTrue(c.isOnline(b.me.id,projectID:project.id))
        XCTAssertTrue(c.isOnline(b.me.id))
        b.onInquiry = { [weak b] q,_ in
            b?.respond(q.id,.init(status:.answered,text:q.teamID.isEmpty ? "直接联系" : q.project))
        }
        let personal = try await ask(c,b)
        let second = try await ask(c,b,projectB)
        XCTAssertEqual(personal,"直接联系")
        XCTAssertEqual(second,projectB.name)
        let first = try await ask(c,b,project)
        XCTAssertEqual(first,project.name)
    }

    func testConsultationCancellationPropagatesAndStopsWaiting() async throws {
        let a = try await make("甲"), b = try await make("乙")
        try await bind(a,b)
        var incoming = "", cancelled = ""
        b.onInquiry = { q,_ in incoming = q.id }
        b.onCancel = { cancelled = $0 }
        let job = Task { @MainActor in try await self.ask(a,b) }
        try await until("没有收到正在进行的提问") { !incoming.isEmpty }
        job.cancel()
        do { let _ = try await job.value; XCTFail("取消后仍然收到了答复") }
        catch { XCTAssertTrue(error is CancellationError) }
        try await until("取消操作没有送达") { cancelled == incoming }
        XCTAssertFalse(a.hasPendingWork || b.hasPendingWork)
    }
}
