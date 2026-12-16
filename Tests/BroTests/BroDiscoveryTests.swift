import XCTest
import BroStorage
@testable import Bro

extension PeerNetworkTests {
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
