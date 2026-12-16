import XCTest
@testable import Bro

extension PeerNetworkTests {
    func testPeerCodeHidden() async throws {
        let host = try await make("甲"), guest = try await make("乙")
        try host.update(name: "甲", broName: "甲的布洛", visible: false)
        try guest.update(name: "乙", broName: "乙的布洛", visible: false)
        try host.makeCode()
        let code = try XCTUnwrap(host.codeInvitation?.digits)
        XCTAssertEqual(code.count, 8)
        try guest.useCode(code.prefix(4) + " " + code.suffix(4))
        try await until("双方收到申请", seconds: 8) { !host.requests.isEmpty && !guest.requests.isEmpty }
        let a = try XCTUnwrap(host.requests.first), b = try XCTUnwrap(guest.requests.first)
        XCTAssertTrue(a.viaCode && b.viaCode && a.code.isEmpty && b.code.isEmpty)
        XCTAssertTrue(a.incoming && !a.confirmed && b.confirmed && !b.incoming)
        XCTAssertNil(host.codeInvitation)
        XCTAssertNil(host.bindingID(guest.me.id))
        XCTAssertNil(guest.bindingID(host.me.id))
        XCTAssertThrowsError(try host.confirmBinding(a.id, code: ""))
        XCTAssertThrowsError(try guest.approveCode(b.id))
        try host.approveCode(a.id)
        try await until("邀请人同意后双方连接") { host.isOnline(guest.me.id) && guest.isOnline(host.me.id) }
        XCTAssertEqual(host.bindingID(guest.me.id), guest.bindingID(host.me.id))
        XCTAssertTrue(host.projects.isEmpty && guest.projects.isEmpty)
    }

    func testPeerCodeRejected() async throws {
        let host = try await make("甲"), guest = try await make("乙")
        try host.makeCode()
        try guest.useCode(XCTUnwrap(host.codeInvitation?.digits))
        try await until("收到申请") { !host.requests.isEmpty && !guest.requests.isEmpty }
        try host.rejectBinding(XCTUnwrap(host.requests.first?.id))
        try await until("申请清除") { host.requests.isEmpty && guest.requests.isEmpty }
        XCTAssertNil(host.bindingID(guest.me.id))
        XCTAssertNil(guest.bindingID(host.me.id))
        XCTAssertNil(host.codeInvitation)
    }

    func testPeerCodeCancelWhileChecking() async throws {
        let host = try await make("甲"), guest = try await make("乙")
        try host.makeCode()
        try guest.useCode(XCTUnwrap(host.codeInvitation?.digits))
        try await until("开始验证申请") { host.codeInvitation?.verifying == true }
        host.cancelCode()
        try await until("撤销后申请自动结束", seconds: 15) { guest.codeSearch == nil }
        XCTAssertTrue(host.requests.isEmpty && guest.requests.isEmpty)
        XCTAssertNil(host.bindingID(guest.me.id))
        XCTAssertNil(guest.bindingID(host.me.id))
        XCTAssertFalse(guest.issue.isEmpty)
    }

    func testPeerCodeInvalid() async throws {
        let host = try await make("甲"), guest = try await make("乙")
        XCTAssertThrowsError(try guest.useCode("123456"))
        XCTAssertThrowsError(try guest.useCode("1234567x"))
        try host.makeCode()
        host.expireCodes(Date().addingTimeInterval(601))
        XCTAssertNil(host.codeInvitation)
        try await Task.sleep(for: .milliseconds(50))
        try host.makeCode()
        host.codeInvitation?.remaining = 1
        try guest.useCode(host.codeInvitation?.digits == "00000000" ? "00000001" : "00000000")
        try await until("失败次数到达上限，应作废") { host.codeInvitation == nil }
        guest.cancelCode()
        XCTAssertNil(guest.codeSearch)
        XCTAssertTrue(host.requests.isEmpty && guest.requests.isEmpty)
    }
}
