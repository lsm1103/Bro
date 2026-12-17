import Foundation
import XCTest
@testable import Bro

/// 用独立 Node 进程验证现有 Mac 0.8 协议。未配置 Node 时明确跳过。
private final class StandaloneProbe: @unchecked Sendable {
    let process = Process()
    let input = Pipe()
    let output = Pipe()

    init(node: URL, script: URL, directory: URL) throws {
        process.executableURL = node
        process.arguments = [script.path, directory.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.standardError
        try process.run()
    }

    func read() async throws -> Data {
        try await Task.detached { [self] in
            let data = output.fileHandleForReading.availableData
            guard !data.isEmpty else { throw BroError.message("独立插件测试进程已退出。") }
            return data
        }.value
    }

    func call(_ fields: [String: String]) async throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: fields)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
        return try await read()
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
}

extension PeerNetworkTests {
    func testStandaloneCodeBothDirections() async throws {
        guard let node = ProcessInfo.processInfo.environment["BRO_STANDALONE_NODE"],
              FileManager.default.isExecutableFile(atPath: node) else {
            throw XCTSkip("八位邀请码互通测试需要独立插件 Node 环境。")
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for macInvites in [true, false] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let probe = try StandaloneProbe(node: URL(fileURLWithPath: node),
                script: root.appendingPathComponent("Standalone/test/probe.js"), directory: directory)
            addTeardownBlock {
                probe.stop()
                try? FileManager.default.removeItem(at: directory)
            }
            let card = try JSONDecoder().decode(PeerCard.self, from: await probe.read())
            let mac = try await make("甲")
            try mac.update(name: "甲", broName: "甲的布洛", visible: false)
            if macInvites {
                try mac.makeCode()
                _ = try await probe.call(["action":"useCode", "code":try XCTUnwrap(mac.codeInvitation?.digits)])
            } else {
                let result = try JSONSerialization.jsonObject(with: await probe.call(["action":"makeCode"])) as? [String:Any]
                let state = try XCTUnwrap(result?["shortInvite"] as? [String:Any])
                try mac.useCode(XCTUnwrap(state["digits"] as? String))
            }
            try await until("跨平台邀请码未到达", seconds: 10) { !mac.requests.isEmpty }
            let request = try XCTUnwrap(mac.requests.first)
            XCTAssertTrue(request.viaCode && request.code.isEmpty)
            XCTAssertEqual(request.confirmed, !macInvites)
            XCTAssertNil(mac.bindingID(card.person.id))
            if macInvites { try mac.approveCode(request.id) }
            else { _ = try await probe.call(["action":"approveCode"]) }
            try await until("邀请人同意后未连接") { mac.isOnline(card.person.id) }
            XCTAssertTrue(mac.projects.isEmpty)
            mac.stop()
            probe.stop()
        }
    }

    func testStandalonePluginInteroperatesWithMac081AndEncryptedDirect() async throws {
        guard let node = ProcessInfo.processInfo.environment["BRO_STANDALONE_NODE"],
              FileManager.default.isExecutableFile(atPath: node) else {
            throw XCTSkip("跨语言测试需指定独立插件 Node 环境。")
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("布洛独立互通-" + UUID().uuidString)
        let probe = try StandaloneProbe(node: URL(fileURLWithPath: node),
            script: root.appendingPathComponent("Standalone/test/probe.js"), directory: directory)
        addTeardownBlock {
            probe.stop()
            try? FileManager.default.removeItem(at: directory)
        }
        let card = try JSONDecoder().decode(PeerCard.self, from: await probe.read())
        let owner = try await make("Mac 创建者")
        owner.simulateNearby([card])
        try owner.requestBinding(card.person.id)
        try await until("Mac 未收到独立插件的核对码") { !owner.requests.isEmpty }
        let request = try XCTUnwrap(owner.requests.first)
        let state = try JSONSerialization.jsonObject(with: await probe.call(["action":"state"])) as? [String: Any]
        let requests = try XCTUnwrap(state?["requests"] as? [[String: Any]])
        XCTAssertEqual(requests.first?["code"] as? String, request.code)
        try owner.confirmBinding(request.id, code: request.code)
        _ = try await probe.call(["action":"confirm", "code":request.code])
        try await until("Mac 与独立插件没有完成同步") { owner.isOnline(card.person.id) }
        let project = try owner.createProject("跨系统项目")
        try owner.invite(card.person.id, to: project.id)
        for _ in 0..<100 {
            let state = try JSONSerialization.jsonObject(with: await probe.call(["action":"state"])) as? [String: Any]
            if (state?["invitations"] as? [[String: Any]])?.isEmpty == false { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        _ = try await probe.call(["action":"accept"])
        try await until("项目邀请没有跨语言同步") { owner.isOnline(card.person.id, projectID: project.id) }
        owner.onInquiry = { [weak owner] inquiry, _ in
            owner?.respond(inquiry.id, .init(status:.answered, text:"Mac 已收到插件的问题。"))
        }
        let direct = try await owner.request(id:UUID().uuidString, memberID:card.person.id, projectID:project.id, question:"插件是否收到项目问题？")
        XCTAssertEqual(direct.text,"独立插件已收到项目问题。")
        let reverse = try JSONDecoder().decode(TeamResponse.self, from: await probe.call([
            "action":"ask", "member":owner.me.id, "project":project.id, "question":"Mac 能否收到？"]))
        XCTAssertEqual(reverse.text,"Mac 已收到插件的问题。")
        _ = try await probe.call(["action":"invite","member":owner.me.id])
        try await until("未收到独立插件创建的项目") { owner.invitations.contains { $0.incoming } }
        let invitation = try XCTUnwrap(owner.invitations.first { $0.incoming })
        try owner.decideInvitation(invitation.id, accept:true)
        try await until("Mac 无法核验独立插件签名的名单") {
            owner.isOnline(card.person.id, projectID:invitation.projectID)
        }
        let cross = try await owner.request(id:UUID().uuidString, memberID:card.person.id,
            projectID:invitation.projectID, question:"独立插件创建的项目可用吗？")
        XCTAssertEqual(cross.text,"独立插件已收到项目问题。")
        let other = try await make("Mac 另一位成员")
        try await bind(owner,other)
        try await add(other,to:project,by:owner)
        try await until("另一位 Mac 成员没有收到独立插件的加密公钥") { other.isOnline(card.person.id,projectID:project.id) }
        owner.stop()
        try await until("创建者未离线") { !other.isOnline(owner.me.id) }
        let encrypted = try await other.request(id:UUID().uuidString, memberID:card.person.id,projectID:project.id,question:"未绑定成员之间能否加密问答？")
        XCTAssertEqual(encrypted.text,"独立插件已收到项目问题。")
        other.onInquiry = { [weak other] inquiry, _ in
            other?.respond(inquiry.id,.init(status:.answered,text:"加密答复已送达。"))
        }
        let encryptedBack = try JSONDecoder().decode(TeamResponse.self,from:await probe.call([
            "action":"ask","member":other.me.id,"project":project.id,"question":"反向加密能否收到？"]))
        XCTAssertEqual(encryptedBack.text,"加密答复已送达。")
    }
}
