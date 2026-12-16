import XCTest
import BroStorage
@testable import Bro

extension PeerNetworkTests {
    /// 用本机局域网地址和三个独立端口通信。三个身份全程隐藏，只连接本测试创建的设备。
    func testBro81HiddenMembersAskDirectlyOnLANInterface() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BRO_TEST_BONJOUR"] == "1" && LANAddress.localAddress() != "127.0.0.1",
                          "需要启用本地网络验证，且本机存在局域网地址。")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("布洛三端-" + UUID().uuidString)
        let a = PeerNetwork(), b = PeerNetwork(), c = PeerNetwork()
        defer {
            for peer in [a,b,c] { peer.stop() }
            try? FileManager.default.removeItem(at:root)
        }
        for (index, peer) in [a,b,c].enumerated() {
            let name = "本机测试\(index)"
            try peer.configure(store:LocalStore(directory:root.appendingPathComponent(name)),name:name,
                               broName:"布洛\(index)",visible:false,loopbackOnly:false)
            try peer.start()
        }
        try await until("局域网端口未就绪",seconds:12) { [a,b,c].allSatisfy { $0.card != nil } }
        let owner = try XCTUnwrap(a.card)
        for member in [b,c] {
            try member.importContact(owner)
            try a.importContact(try XCTUnwrap(member.card))
            try await until("本机地址无法通过设备核验",seconds:12) { a.isOnline(member.me.id) && member.isOnline(a.me.id) }
        }
        let p = try a.createProject("本机验收")
        try await add(b,to:p,by:a)
        try await add(c,to:p,by:a)
        try await until("两个隐藏成员尚未直连",seconds:12) {
            b.isOnline(c.me.id,projectID:p.id) && c.isOnline(b.me.id,projectID:p.id)
        }
        a.stop()
        try await until("创建者未断开") { !b.isOnline(a.me.id) && !c.isOnline(a.me.id) }
        XCTAssertEqual(b.direct[c.me.id]?.remote?.pin,c.card?.pin)
        XCTAssertEqual(c.direct[b.me.id]?.remote?.pin,b.card?.pin)
        XCTAssertTrue(b.direct[a.me.id] == nil && c.direct[a.me.id] == nil)
        XCTAssertNil(b.bindingID(c.me.id))
        c.onInquiry = { [weak c] q, _ in c?.respond(q.id,.init(status:.answered,text:"第三位已离线")) }
        let answer = try await ask(b,c,p)
        XCTAssertEqual(answer,"第三位已离线")
        await blocked(b,c)
    }

    /// 只尝试连接本次测试新建的第二个身份。其他附近服务不参与配对。
    func testBro8BonjourFindsVisiblePeerAndBindsWithHiddenCaller() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BRO_TEST_BONJOUR"] == "1",
                          "需要允许测试在本机网络短暂发布虚构的测试身份。")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("布洛发现-" + UUID().uuidString)
        let a = PeerNetwork(), b = PeerNetwork()
        defer {
            a.stop()
            b.stop()
            try? FileManager.default.removeItem(at: root)
        }
        for (peer, name, visible) in [(a, "测试甲", false), (b, "测试乙", true)] {
            let alias = name + "-" + UUID().uuidString.prefix(6)
            try peer.configure(store: LocalStore(directory: root.appendingPathComponent(name)), name: String(alias),
                               broName: name + "的布洛", visible: visible, loopbackOnly: false)
            try peer.start()
        }
        let caller = a.me.id, recipient = b.me.id
        try await until("没有发现本次发布的测试身份", seconds: 18) {
            a.nearby.contains { $0.id == recipient } && a.endpoints[recipient]?.pin == b.card?.pin
        }
        XCTAssertFalse(b.nearby.contains { $0.id == caller })
        try a.requestBinding(recipient)
        try await until("双方没有收到核对码", seconds: 12) {
            a.requests.contains { $0.person.id == recipient } && b.requests.contains { $0.person.id == caller }
        }
        let left = try XCTUnwrap(a.requests.first { $0.person.id == recipient && !$0.incoming })
        let right = try XCTUnwrap(b.requests.first { $0.person.id == caller && $0.incoming })
        XCTAssertEqual(left.code, right.code)
        try a.confirmBinding(left.id, code: left.code)
        try b.confirmBinding(right.id, code: left.code)
        try await until("附近发现后绑定未生效") { a.isOnline(recipient) && b.isOnline(caller) }
        try b.update(name: b.me.name, broName: b.me.broName, visible: false)
        try await until("隐藏后仍然公开", seconds: 12) { a.endpoints[recipient] == nil }
        XCTAssertTrue(a.isOnline(recipient))
        XCTAssertTrue(b.isOnline(caller))
    }
}
