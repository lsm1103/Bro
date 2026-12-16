import Foundation
import XCTest
import BroStorage
import BroACP
@testable import Bro

extension TeamIntegrationTests {
    func testPluginUsesSameProjectMembershipAcrossHosts() async throws {
        let (admin,peer) = try await pair()
        admin.newSession(project:"版式检查")
        admin.newSession(project:"私人文稿")
        try admin.rememberCodex(true)
        try peer.rememberCodex(true)
        try admin.rememberPlugin(.claude, enabled:true)
        try admin.rememberPlugin(.antigravity, enabled:true)
        peer.transport = { prompt, _ in
            XCTAssertTrue(prompt.contains("版式检查"))
            XCTAssertFalse(prompt.contains("私人文稿"))
            return AsyncThrowingStream { $0.yield(.text(#"{"scope":"project","use":[],"answer":"采用双栏。"}"#)); $0.finish() }
        }
        let root = URL(fileURLWithPath:"/tmp").appendingPathComponent("bro-" + UUID().uuidString.prefix(12))
        try FileManager.default.createDirectory(at:root, withIntermediateDirectories:false, attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:root) }
        let bridges = try [admin, peer].enumerated().map { index, user in
            try CodexBridge(model:user, directory:root.appendingPathComponent("\(index)/Library/Application Support/Bro/Bridge"))
        }
        defer { withExtendedLifetime(bridges) {} }
        let script = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("CodexPlugin/project_members.py")
        let code = try await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
            process.arguments = ["-I","-B",script.path,root.path]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }.value
        XCTAssertEqual(code,0)
        XCTAssertEqual(peer.team.desk.inbox.count,3)
        XCTAssertEqual(admin.sessions.count,3)
        XCTAssertTrue(admin.sessions.allSatisfy { $0.project == "版式检查" })
    }

    func testPrivateInviteCanAdmitToTeamOnlyOrExplicitSecondProject() async throws {
        let (host,owner) = try await pair()
        try host.rememberCodex(true)
        let api = CodexService(model: host)
        let second = "出版安排"
        host.newSession(project: second)
        let peer = try XCTUnwrap(owner.team.settings?.memberID)
        try host.team.setMembers([peer], in: second, revision: nil)
        let group = try XCTUnwrap(host.team.project(second))
        for (name,choice) in [("丙",""),("丁",group.id)] {
            let guest = try client()
            host.team.makeInvite()
            guest.team.join(invite:host.team.invite, displayName:name, address:"127.0.0.1")
            try await wait("没有收到邀请加入申请") { host.team.pending.count == 1 && !guest.team.joinCode.isEmpty }
            let request = try XCTUnwrap(host.team.pending.first)
            XCTAssertTrue(request.canChooseProject)
            var fields = ["id":request.id,"enabled":"true","code":guest.team.joinCode,"groupID":UUID().uuidString]
            XCTAssertThrowsError(try api.manage(.init(op:"decide",context:api.consoleContext,fields:fields), expected:"personal"))
            fields["groupID"] = choice
            _ = try api.manage(.init(op:"decide",context:api.consoleContext,fields:fields), expected:"personal")
            try await wait("新成员未收到自己的项目范围") { guest.team.connected && guest.team.local?.projects != nil }
            XCTAssertEqual(guest.team.projects.map(\.id), choice.isEmpty ? [] : [group.id])
            XCTAssertFalse(guest.projects.contains(project))
            XCTAssertEqual(guest.projects.contains(second), !choice.isEmpty)
            XCTAssertNil(guest.team.project(project))
            XCTAssertTrue(guest.team.directoryProfiles(for:project).isEmpty)
            XCTAssertFalse(guest.team.settings?.project == project)
            if choice.isEmpty {
                XCTAssertTrue(guest.team.directoryProfiles.isEmpty)
                XCTAssertTrue(guest.team.members.contains { $0.name == "乙" && $0.roles.isEmpty })
            }
        }
        XCTAssertEqual(host.team.members.count, 4)
        XCTAssertEqual(host.team.project(project)?.memberIDs.count, 2)
        XCTAssertEqual(host.team.project(second)?.memberIDs.count, 3)
    }

    func testMembersCanAskWhenTheyOnlyShareTheSecondProject() async throws {
        let (a,b) = try await pair()
        let c = try client()
        try await join(a,c,name:"丙")
        let second = "排版讨论"
        let peer = try XCTUnwrap(b.team.settings?.memberID)
        let other = try XCTUnwrap(c.team.settings?.memberID)
        a.newSession(project: second)
        try a.team.setMembers([peer, other], in: second, revision: nil)
        try a.team.setMembers([other], in: project, revision: a.team.project(project)?.revision)
        try await wait("两位成员未进入第二个项目") {
            b.team.project(self.project) == nil && c.team.directoryProfiles(for: second).contains { $0.name == "乙" && $0.isContact }
        }
        b.transport = { _, _ in
            AsyncThrowingStream { $0.yield(.text(#"{"scope":"project","use":[],"answer":"先排目录。"}"#)); $0.finish() }
        }
        func ask() async throws {
            c.team.ask(memberID: peer, roleID: TeamRole.contactID, project: second)
            c.draft = "这次从哪里开始排？"
            c.send()
            let task = try XCTUnwrap(c.tasks[c.session.id])
            await task.value
            XCTAssertEqual(c.records.first?.answer, "先排目录。")
            XCTAssertEqual(b.team.desk.inbox.first?.project, second)
        }
        try await ask()
        b.team.stop()
        try await wait("乙仍在线") { a.team.members.first { $0.id == peer }?.online == false }
        b.team.start()
        try await wait("第二个项目未恢复") {
            c.team.directoryProfiles(for: second).contains { $0.name == "乙" && $0.isContact && $0.enabled }
        }
        try await ask()
        XCTAssertEqual(b.team.desk.inbox.count, 2)
        XCTAssertNil(b.team.project(project))
        XCTAssertFalse(c.team.directoryProfiles(for: project).contains { $0.name == "乙" })
    }

    func testLegacyPairRetainsSelectedKnowledgeButRejoiningDoesNotRestorePersonalAccess() async throws {
        let (a,b) = try await pair()
        let c = try client()
        try await join(a,c,name:"丙")
        let peer = try XCTUnwrap(b.team.settings?.memberID)
        let other = try XCTUnwrap(c.team.settings?.memberID)
        try await wait("第三位成员未到达") { b.team.allows(other, in: self.project) }
        let grant = try publishDocument(b, to:c)
        let original = try XCTUnwrap(a.team.settings)
        b.team.setAutoConsult(true, project: project)
        c.team.stop()
        b.team.stop()
        a.team.stop()
        for model in [a,b] {
            var saved = try XCTUnwrap(model.team.local)
            saved.projects = nil
            saved.projectPreferences = nil
            try model.store.put(saved, in: .settings, id: TeamLocalState.key)
        }
        let host = try client(at:a.root)
        let owner = try client(at:b.root)
        XCTAssertEqual(host.team.settings?.teamID, original.teamID)
        XCTAssertEqual(host.team.project(project)?.memberIDs, [original.memberID,peer,other])
        host.team.start()
        try await wait("升级主机未恢复") { host.team.connected }
        owner.team.start()
        try await wait("原项目未同步") { owner.team.local?.projects?.first?.includes(other) == true }
        XCTAssertTrue(owner.team.automaticallyConsults(project))
        XCTAssertTrue(owner.team.published.contains(owner.primary.id))
        XCTAssertTrue(owner.team.desk.shares.contains { $0.id == grant.id && $0.active })
        owner.team.stop()
        try host.team.setMembers([peer], in: project, revision: host.team.project(project)?.revision)
        try host.team.setMembers([peer,other], in: project, revision: host.team.project(project)?.revision)
        owner.team.start()
        try await wait("离线期间发生的撤权未生效") {
            owner.team.connected && owner.team.desk.shares.contains { $0.id == grant.id && !$0.active }
        }
        XCTAssertTrue(owner.team.allows(other, in: project))
        XCTAssertTrue(owner.team.automaticallyConsults(project))
    }

    func testCodexConsoleRequiresConfirmedCurrentAdministratorAndUsesProjectScope() async throws {
        let (a,b) = try await pair()
        try a.rememberCodex(true)
        try b.rememberCodex(true)
        let host = CodexService(model:a), member = CodexService(model:b)
        let name = "文稿审阅"
        let peer = try XCTUnwrap(b.team.settings?.memberID)
        let me = try XCTUnwrap(a.team.settings?.memberID)
        a.newSession(project: name)
        var fields = ["project":name,"members":peer,"revision":""]
        func submit(_ api: CodexService, _ operation: String = "projectMembers") throws -> Output {
            try api.manage(.init(op: operation, context:api.consoleContext, fields:fields), expected:"personal")
        }
        XCTAssertThrowsError(try submit(host))
        fields["confirmed"] = "true"
        XCTAssertThrowsError(try submit(member))
        let results = try XCTUnwrap(try submit(host)["projects"] as? [Output])
        let row = try XCTUnwrap(results.first { $0["name"] as? String == name })
        XCTAssertEqual(row["memberIDs"] as? [String], [me,peer].sorted())
        let revision = try XCTUnwrap(row["revision"] as? String)
        XCTAssertThrowsError(try submit(host))
        try await wait("新项目没有同步") { b.team.project(name)?.revision == revision }
        fields = ["project":name,"revision":revision,"enabled":"true"]
        _ = try submit(host, "auto")
        XCTAssertTrue(a.team.automaticallyConsults(name))
        XCTAssertFalse(a.team.automaticallyConsults(project))
        fields["project"] = project
        XCTAssertThrowsError(try submit(host, "auto"))
        fields = ["project":name,"revision":revision,"confirmed":"true"]
        XCTAssertThrowsError(try submit(host))
        _ = try submit(member, "leaveProject")
        try await wait("退出后主机未更新") { a.team.project(name)?.memberIDs == [me] }
        fields["members"] = peer
        XCTAssertThrowsError(try submit(host))
        fields = ["project":name, "revision":try XCTUnwrap(a.team.project(name)?.revision)]
        XCTAssertThrowsError(try submit(host, "stopProject"))
        fields["confirmed"] = "true"
        XCTAssertThrowsError(try submit(member, "stopProject"))
        _ = try submit(host, "stopProject")
        XCTAssertNil(a.team.project(name))
        XCTAssertTrue(a.projects.contains(name))
        XCTAssertTrue(b.team.connected)
        XCTAssertTrue(a.team.allows(peer, in:project))
    }

    func testProjectMembershipIsScopedOnHostSenderAndReceiver() async throws {
        let (a,b) = try await pair()
        let c = try client()
        try await join(a,c,name:"丙")
        let second = "独立画册"
        let peer = try XCTUnwrap(b.team.settings?.memberID)
        let outsider = try XCTUnwrap(c.team.settings?.memberID)
        let host = try XCTUnwrap(a.team.settings?.memberID)
        a.newSession(project: second)
        XCTAssertTrue(a.sessions.isEmpty)
        XCTAssertNil(a.team.project(second))
        XCTAssertThrowsError(try a.team.setMembers([UUID().uuidString], in: second, revision: nil))
        XCTAssertThrowsError(try b.team.setMembers([host], in: second, revision: nil))
        try a.team.setMembers([peer], in: second, revision: nil)
        let row = try XCTUnwrap(a.team.project(second))
        XCTAssertEqual(row.memberIDs, [host, peer])
        XCTAssertEqual(a.team.project(project)?.memberIDs, [host, peer, outsider])
        XCTAssertThrowsError(try a.team.setMembers([outsider], in: second, revision: nil))
        try await wait("未同步新增项目") {
            b.team.project(second) == row && a.team.directoryProfiles(for: second).contains(where: \.isContact)
        }
        XCTAssertTrue(b.projects.contains(second))
        XCTAssertFalse(c.projects.contains(second))
        XCTAssertNil(c.team.project(second))
        XCTAssertTrue(c.team.directoryProfiles(for: second).isEmpty)
        XCTAssertFalse(c.team.desk.mayAnswer(try XCTUnwrap(c.team.settings).teamID, second, host, TeamRole.contactID))
        XCTAssertFalse(b.team.desk.mayAnswer(try XCTUnwrap(b.team.settings).teamID, second, outsider, TeamRole.contactID))
        XCTAssertFalse(a.deleteProject(second))
        XCTAssertTrue(a.projects.contains(second))
        a.errorMessage = nil
        let hostRole = try XCTUnwrap(a.team.directoryProfiles(for: second).first { $0.isContact })
        let originalRole = try XCTUnwrap(a.team.directoryProfiles(for: project).first { $0.isContact && $0.name == "乙" })
        XCTAssertNotEqual(hostRole.id, originalRole.id)
        XCTAssertFalse(a.team.directoryProfiles(for: second).contains { !$0.isContact })
        XCTAssertTrue(a.team.directoryProfiles(for: project).contains { !$0.isContact })
        a.team.setAutoConsult(true, project: project)
        XCTAssertFalse(a.team.automaticallyConsults(second))
        try b.team.setPolicy(.init(work: .manual), project: second)
        XCTAssertEqual(b.team.policy(for: project).work, .automatic)
        try b.team.setPolicy(.init(), project: second)
        b.saveNote(.init(title:"限画册", body:"蓝色版式", project:second))
        let doc = try XCTUnwrap(b.documents.first)
        let version = TeamSharedAnswer.version(of: doc)
        XCTAssertThrowsError(try b.team.desk.share(documentID: doc.id, version: version, recipient: outsider, excerpt: doc.body))
        _ = try b.team.desk.share(documentID: doc.id, version: version, recipient: nil, excerpt: doc.body)
        _ = try publishDocument(b)
        var prompts: [String] = []
        b.transport = { prompt, _ in
            prompts.append(prompt)
            XCTAssertFalse(prompt.contains("借阅说明"))
            XCTAssertFalse(prompt.contains("可借十七天"))
            let text = prompt.contains("蓝色版式") ? #"{"scope":"project","use":[],"answer":"蓝色"}"# :
                #"{"scope":"project","use":[1],"answer":""}"#
            return AsyncThrowingStream { $0.yield(.text(text)); $0.finish() }
        }
        a.team.ask(memberID: peer, roleID: TeamRole.contactID, project: second)
        XCTAssertEqual(a.targets.map(\.id), [hostRole.id])
        a.draft = "画册用什么颜色？"
        a.send()
        let active = try XCTUnwrap(a.tasks[a.session.id])
        a.newSession(project: project)
        await active.value
        XCTAssertEqual(prompts.count, 2)
        XCTAssertEqual(a.records.first?.answer, "蓝色")
        XCTAssertEqual(b.team.desk.inbox.first?.catalogTitles, ["限画册"])
        XCTAssertEqual(b.team.desk.inbox.first?.project, second)
        XCTAssertTrue(c.team.outbound(.ask(id: UUID().uuidString, project: second, memberID: peer, roleID: TeamRole.contactID,
                                          revision: 1, question: "不应到达")))
        a.allowCodex(true)
        c.allowCodex(true)
        let api = CodexService(model: a)
        let status = try await api.run(.init(action:"status", workspace:"personal"))
        let rows = try XCTUnwrap(status["roles"] as? [Output])
        XCTAssertTrue(rows.contains { $0["id"] as? String == hostRole.id && $0["project"] as? String == second })
        let other = try await CodexService(model:c).run(.init(action:"status", workspace:"personal"))
        XCTAssertFalse(String(describing: other).contains(second))
        var ask = query(hostRole, "这个项目的版式？")
        await denied(api, ask)
        ask.project = second
        _ = try await api.run(ask)
        XCTAssertEqual(b.team.desk.inbox.count, 2)
        XCTAssertEqual(a.records.first?.project, second)
        try a.team.setMembers([outsider], in: second, revision: row.revision)
        try await wait("项目权限没有更新") { b.team.project(second) == nil && c.team.project(second) != nil }
        XCTAssertTrue(b.projects.contains(second))
        XCTAssertTrue(b.team.desk.shares.contains { $0.project == second && !$0.active })
        XCTAssertTrue(b.team.desk.shares.contains { $0.project == self.project && $0.active })
        XCTAssertEqual(b.team.members.count, 3)
        XCTAssertTrue(b.team.connected)
        XCTAssertTrue(a.team.directoryProfiles(for: project).contains { $0.id == originalRole.id })
        XCTAssertNil(a.agent(hostRole.id, project: second))
    }

    func testOfflineAssignmentReconnectionAndExitDoNotDisbandTeam() async throws {
        let (a,b) = try await pair()
        let second = "图标项目"
        let member = try XCTUnwrap(b.team.settings?.memberID)
        let teamID = try XCTUnwrap(a.team.settings?.teamID)
        b.team.stop()
        try await wait("成员没有下线") { a.team.members.first { $0.id == member }?.online == false }
        a.newSession(project: second)
        try a.team.setMembers([member], in: second, revision: nil)
        let saved = try XCTUnwrap(a.team.project(second))
        a.team.stop()
        let reopened = try client(at: a.root)
        XCTAssertEqual(reopened.team.project(second), saved)
        XCTAssertEqual(reopened.team.settings?.teamID, teamID)
        reopened.team.start()
        try await wait("主机未恢复") { reopened.team.connected }
        b.team.start()
        try await wait("没有同步离线时的加入") { b.team.project(second) == saved }
        XCTAssertEqual(b.team.settings?.memberID,member)
        XCTAssertTrue(b.team.connected)
        try b.team.leaveProject(second, revision:saved.revision)
        try await wait("无法退出项目") { b.team.project(second) == nil && reopened.team.project(second)?.memberIDs.count == 1 }
        XCTAssertTrue(b.team.connected)
        XCTAssertNotNil(b.team.project(project))
        let latest = try XCTUnwrap(reopened.team.project(second))
        try reopened.team.setMembers([], in:second, revision:latest.revision, ending:true)
        XCTAssertTrue(reopened.deleteProject(second))
        let first = try XCTUnwrap(reopened.team.project(project))
        try reopened.team.setMembers([], in:project, revision:first.revision)
        XCTAssertEqual(reopened.team.project(project)?.memberIDs, first.memberIDs.subtracting([member]))
        XCTAssertFalse(reopened.deleteProject(project))
        reopened.errorMessage = nil
        let onlyAdmin = try XCTUnwrap(reopened.team.project(project))
        try reopened.team.setMembers([], in:project, revision:onlyAdmin.revision, ending:true)
        try await wait("首项目仍在目录") { b.team.projects.isEmpty }
        XCTAssertTrue(reopened.deleteProject(project))
        XCTAssertTrue(reopened.team.connected)
        XCTAssertEqual(reopened.team.members.count,2)
        XCTAssertTrue(b.team.connected)
        XCTAssertTrue(b.team.directoryProfiles.isEmpty)
        reopened.team.stop()
        let after = try client(at: a.root)
        XCTAssertEqual(after.team.settings?.teamID, teamID)
        XCTAssertTrue(after.team.projects.isEmpty)
        XCTAssertFalse(after.projects.contains(project))
        XCTAssertFalse(after.projects.contains(second))
    }

    func testRevocationDuringReviewCancelsOnlyAffectedProject() async throws {
        let (a,b) = try await pair()
        let second = "校对任务"
        let peer = try XCTUnwrap(b.team.settings?.memberID)
        a.newSession(project: second)
        try a.team.setMembers([peer], in: second, revision: nil)
        try await wait("没有新项目的成员") { !a.team.directoryProfiles(for: second).isEmpty }
        try b.team.setPolicy(.init(work:.manual), project:second)
        a.team.ask(memberID:peer,roleID:TeamRole.contactID,project:second)
        a.draft = "待核实的问题"
        a.send()
        try await wait("未进入待回复") { b.team.desk.pendingCount == 1 }
        let incoming = try XCTUnwrap(b.team.desk.inbox.first)
        try a.team.setMembers([], in:second, revision:a.team.project(second)?.revision)
        try await wait("未停止已撤销的咨询") { !a.isRunning && b.team.desk.pendingCount == 0 }
        XCTAssertThrowsError(try b.team.desk.approve(incoming.id, text:"不得继续发送"))
        XCTAssertFalse(a.messages.contains { $0.text.contains("不得继续发送") })
        XCTAssertTrue(a.team.connected && b.team.connected)
        XCTAssertTrue(a.team.directoryProfiles.contains { $0.isContact })
    }
}
