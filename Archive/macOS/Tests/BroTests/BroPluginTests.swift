import Foundation
import XCTest
import BroACP
@testable import Bro

extension TeamIntegrationTests {
    func testBro8PrivatePluginManagementAndRealBridge() async throws {
        let a = try await version8("小齐"), b = try await version8("小林"), c = try await version8("小苏")
        try await connect8(a,b)
        try await connect8(a,c)
        let name = "图书借阅"
        try await invite8(a,b,name:name)
        try await invite8(a,c,name:name)
        try await wait("项目成员未同步") { b.bro.online(c.bro.myID,project:name) && c.bro.online(b.bro.myID,project:name) }
        for user in [a,b,c] {
            user.transport = { prompt, config in
                XCTAssertEqual(config.restrictedTeamTurn,true)
                XCTAssertNil(config.workingDirectory)
                XCTAssertFalse(prompt.contains("私人项目清单"))
                XCTAssertFalse(prompt.contains("负责版本校对"))
                let answer: String
                if prompt.contains("只判断问题在问什么") {
                    answer = #"{"scope":"personal","fields":["job"],"project":0}"#
                } else if prompt.contains("可借十七天") {
                    answer = #"{"scope":"project","use":[],"answer":"可借十七天。"}"#
                } else if prompt.contains("图书馆说明") {
                    answer = #"{"scope":"project","use":[1],"answer":""}"#
                } else {
                    answer = #"{"scope":"project","use":[],"answer":"先核对借阅记录。"}"#
                }
                return AsyncThrowingStream { $0.yield(.text(answer)); $0.finish() }
            }
        }
        let root = URL(fileURLWithPath:"/tmp").appendingPathComponent("bro-" + UUID().uuidString.prefix(12))
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:root) }
        let bridges = try [a,b,c].enumerated().map { index, user in
            try CodexBridge(model:user,directory:root.appendingPathComponent("\(index)/Library/Application Support/Bro/Bridge"))
        }
        defer { withExtendedLifetime(bridges) {} }
        let script = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CodexPlugin/person_projects.py")
        let code = try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
            process.arguments = ["-I","-B",script.path,root.path]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }.value
        XCTAssertEqual(code,0)
        XCTAssertEqual(b.team.desk.inbox.count,2)
        XCTAssertTrue(b.team.desk.inbox.contains { $0.sourceText == "可借十七天。" })
        XCTAssertEqual(b.sessions.filter { $0.codexKey != nil }.count,1)
        XCTAssertFalse(b.bro.allows(.job,to:a.bro.myID))
        XCTAssertTrue(b.bro.online(a.bro.myID,project:name))
    }
}
