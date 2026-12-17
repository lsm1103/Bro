import Foundation
import XCTest
@testable import Bro
import BroACP

extension TeamIntegrationTests {
    /// 两个插件进程使用不同的临时用户目录，经各自的布洛服务和回环 TLS 交换虚构问题。
    func testTwoCodexPluginsAskPersonAndAuditWithoutPublishedRoles() async throws {
        let sender = try client(), owner = try client()
        sender.team.create(name: "绘本验收组", project: project, displayName: "提问人")
        try await wait("测试团队未启动") { sender.team.connected }
        try await join(sender, owner, name: "回答人")
        let reviewer = try client()
        try await join(sender, reviewer, name: "评审人")
        try await wait("未收到两位同事的项目入口") { sender.team.directoryProfiles.filter(\.isContact).count == 2 }
        XCTAssertTrue(owner.team.published.isEmpty)
        try sender.rememberCodex(true)
        try sender.rememberPlugin(.claude, enabled: true)
        try sender.rememberPlugin(.antigravity, enabled: true)
        try owner.rememberCodex(true)
        reviewer.transport = { prompt, config in
            XCTAssertEqual(config.restrictedTeamTurn, true)
            XCTAssertFalse(prompt.contains("十七天"))
            XCTAssertFalse(prompt.contains("归还按钮附近"))
            return AsyncThrowingStream {
                $0.yield(.text(#"{"scope":"project","use":[],"answer":"也可以提供日历提醒。"}"#))
                $0.finish()
            }
        }
        owner.transport = { prompt, config in
            XCTAssertEqual(config.restrictedTeamTurn, true)
            XCTAssertFalse(prompt.contains("仅限个人的备注"))
            let reply: String
            if prompt.contains("借期为十七天") {
                reply = #"{"scope":"project","use":[],"answer":"请在十七天内还书。"}"#
            } else if prompt.contains("绘本借期") {
                reply = #"{"scope":"project","use":[1],"answer":""}"#
            } else {
                reply = #"{"scope":"project","use":[],"answer":"可以在归还按钮附近标注日期。"}"#
            }
            return AsyncThrowingStream { $0.yield(.text(reply)); $0.finish() }
        }
        // 采用短路径，确保临时套接字名在 macOS 的长度限制以内。
        let root = URL(fileURLWithPath: "/tmp").appendingPathComponent("bro-" + UUID().uuidString.prefix(12))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let bridges = try [sender, owner].enumerated().map { i, model in
            try CodexBridge(model: model, directory: root.appendingPathComponent("\(i)/Library/Application Support/Bro/Bridge"))
        }
        defer { withExtendedLifetime(bridges) {} }
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CodexPlugin/paired_console.py")
        let code = try await Task.detached {
            let runner = Process()
            runner.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            runner.arguments = ["-I", "-B", script.path, root.path]
            try runner.run()
            runner.waitUntilExit()
            return runner.terminationStatus
        }.value
        XCTAssertEqual(code, 0)
        XCTAssertEqual(owner.team.desk.inbox.count, 7)
        XCTAssertEqual(reviewer.team.desk.inbox.count, 1)
        XCTAssertEqual(sender.records.count, 8)
        XCTAssertTrue(owner.team.desk.shares.allSatisfy { !$0.active })
        XCTAssertTrue(owner.team.desk.rules.isEmpty)
        XCTAssertTrue(owner.team.published.isEmpty)
    }
}
