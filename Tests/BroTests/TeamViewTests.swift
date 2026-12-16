import AppKit
import SwiftUI
import XCTest
import BroStorage
@testable import Bro

/// 用独立的临时工作区与内存目录验证真实原生视图，无广播、网络请求或模型调用。
final class TeamViewTests: XCTestCase {
    @MainActor
    func testEntryAndOfflineTeamViews() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BroTeamUI-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try WorkspaceModel(root: folder, demo: true)
        model.page = .team
        try await render(WorkspaceView(), model, "演示入口", width: 860, height: 600)
        model.switchWorkspace()
        XCTAssertFalse(model.isDemo)
        model.page = .team
        model.setupHost = .codex
        try await render(WorkspaceView(), model, "联系人入口", width: 1130, height: 774)
        model.setupHost = nil
        let team = model.team
        try await render(ScrollView { BroIdentityEditor(bro: model.bro, onboarding: true).padding(24) },
                         model, "首次使用", width: 648, height: 556)
        try await render(BroIdentityEditor(bro: model.bro).frame(height: 320), model, "编辑名片", width: 470, height: 320, dark: true)
        model.page = .agents
        try await render(WorkspaceView(), model, "我的布洛", width: 860, height: 600)
        model.page = .projects
        try await render(WorkspaceView(), model, "个人项目", width: 860, height: 600)
        try await render(PersonalFieldEditor(bro: model.bro, field: .job).frame(height: 425), model, "个人权限", width: 505, height: 425)
        try await render(ScrollView { PersonalAccessView(bro: model.bro).padding(24) }, model, "个人权限列表", width: 620, height: 598)
        try await render(AgentEditor(agent: model.primary), model, "更改模型", width: 570, height: 478)
        XCTAssertFalse(team.browsing)
        XCTAssertNil(team.host)
        XCTAssertNil(team.channel)
        XCTAssertTrue(team.desk.inbox.isEmpty)
    }

    @MainActor
    func testDirectoryApprovalAndSharingAtMinimumWindowSize() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BroTeamUI-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try WorkspaceModel(root: folder, demo: false)
        let team = model.team
        defer { team.resetNetwork() }
        let owner = TeamIdentity(teamID: UUID().uuidString, name: "产品研发组", project: "练习系统",
                                 memberID: UUID().uuidString, displayName: "林澈", isHost: true)
        model.newSession(project: owner.project)
        model.page = .team
        let role = model.primary
        let peer = TeamMember(id: UUID().uuidString, name: "苏禾", online: true, isHost: false, paused: false,
                              roles: [.contact, TeamRole(id: "product", role: "产品经理", summary: "练习项目与弱网交卷流程")])
        team.local = TeamLocalState(identity: owner, address: "127.0.0.1", port: 0, pin: "",
                                    publications: [role.id: role.revision], projectPolicy: .init(), broName: "小布", visibility: .listed)
        team.members = [
            TeamMember(id: owner.memberID, name: owner.displayName, online: true, isHost: true,
                       paused: false, roles: team.publishedDirectory),
            peer
        ]
        team.connected = true
        model.page = .team
        try await render(WorkspaceView(), model, "旧版联系人", width: 860, height: 600)
        model.page = .projects
        model.memberProject = owner.project
        try await render(WorkspaceView(), model, "本机项目", width: 860, height: 600, dark: true)

        let desk = team.desk
        desk.onReview = nil
        model.transport = { _, _ in AsyncThrowingStream { $0.yield(.text("最多两次，沿用原编号。")); $0.finish() } }
        model.saveNote(KnowledgeDocument(title: "交卷约定", body: "R17 超时后最多重试两次，编号不变。", project: owner.project))
        let source = try XCTUnwrap(desk.choices(project: owner.project).first)
        let rule = TeamAnswerRule(teamID: owner.teamID, project: owner.project, requesterID: peer.id,
                                  requesterName: peer.name, role: role, level: .review, topics: ["R17"],
                                  source: source, summary: "", answer: "", expiresAt: Date().addingTimeInterval(600), quota: 8)
        let doc = try XCTUnwrap(model.documents.first)
        try desk.share(documentID: doc.id, version: TeamSharedAnswer.version(of: doc),
                       recipient: nil, excerpt: "最多重试两次，编号不变。")
        XCTAssertEqual(desk.shares.filter(\.active).count, 1)
        model.page = .grants
        try await render(WorkspaceView(), model, "旧版共享授权", width: 860, height: 600)
        try desk.add(rule)
        let question = TeamInquiry(id: UUID().uuidString, teamID: owner.teamID, project: owner.project,
                                   requesterID: peer.id, requesterName: peer.name, roleID: role.id,
                                   question: "R17 交卷超时后，最多可以自动重试几次？")
        var received: TeamResponse?
        desk.receive(question) { received = $0 }
        for _ in 0..<80 where desk.pendingCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(desk.pendingCount, 1)
        model.page = .audit
        try await render(WorkspaceView(), model, "待确认", width: 860, height: 600, dark: true)
        try await render(TeamConsultationSheet(desk: desk, id: question.id), model, "确认答复", width: 566, height: 512)
        XCTAssertNil(received)
        desk.reject(question.id)
        XCTAssertEqual(received?.status, .denied)
        XCTAssertNil(team.host)
        XCTAssertNil(team.channel)
        team.ask(memberID: peer.id, roleID: "product")
        XCTAssertEqual(model.page, .chat)
        XCTAssertEqual(model.mode, .direct)
        XCTAssertTrue(model.messages.isEmpty)
    }

    /// 用户身份和项目只写临时目录，关闭连接后装入虚构的成员和邀请。
    @MainActor
    func testPeopleProjectsAndPermissions() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("BroViews-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = try WorkspaceModel(root: folder, demo: false, usesBro: true, loopbackPeers: true)
        let bro = model.bro
        let network = bro.network
        defer { bro.shutdown() }
        bro.settings.running = false
        try bro.manage("profile", ["name": "林澈", "broName": "清风", "visible": "false"])
        XCTAssertTrue(bro.ready)
        XCTAssertFalse(network.running)
        XCTAssertFalse(bro.visible)
        XCTAssertTrue(BroField.allCases.allSatisfy { bro.audience($0) == "none" })
        let contact = PeerPerson(id: UUID().uuidString, name: "苏禾", broName: "小禾")
        let member = PeerPerson(id: UUID().uuidString, name: "叶初", broName: "青叶")
        let extra = PeerPerson(id: UUID().uuidString, name: "夏尧", broName: "知夏")
        try network.importContact(PeerCard(person: contact, pin: String(repeating: "a", count: 64), address: "127.0.0.1", port: 10001))
        try network.importContact(PeerCard(person: extra, pin: String(repeating: "b", count: 64), address: "127.0.0.1", port: 10002))
        let people = [network.me, contact, member]
        for owner in [network.me, contact] {
            let name = owner.id == bro.myID ? "练习系统" : "题库升级"
            let keys = Dictionary(uniqueKeysWithValues: people.map { ($0.id, UUID().uuidString) })
            try network.importProject(PeerProject(id: UUID().uuidString, name: name, ownerID: owner.id,
                members: people, revision: UUID().uuidString, memberships: keys))
        }
        let group = try XCTUnwrap(bro.project(named: "练习系统"))
        XCTAssertTrue(group.mine)
        XCTAssertEqual(group.members.count, 3)
        XCTAssertTrue(group.includes(member.id))
        XCTAssertFalse(bro.contacts.contains { $0.id == member.id })
        XCTAssertEqual(bro.projects.filter { !$0.mine }.count, 1)
        try bro.manage("personal", ["kind": "job", "value": "客户端工程师", "audience": "selected", "members": contact.id])
        XCTAssertTrue(bro.allows(.job, to: contact.id))
        XCTAssertFalse(bro.allows(.job, to: member.id))
        model.page = .agents
        try await render(WorkspaceView(), model, "个人设置", width: 1130, height: 774)
        try await render(PersonalFieldEditor(bro: bro, field: .job).frame(height: 490), model, "指定联系人", width: 505, height: 490)
        model.page = .team
        try await render(WorkspaceView(), model, "联系人目录", width: 860, height: 600)
        network.requests = [PeerBinding(id: UUID().uuidString, person: member, code: "519271", incoming: true, confirmed: false)]
        try await render(WorkspaceView(), model, "申请核对", width: 860, height: 600, dark: true)
        network.requests = []
        try network.commit {
            $0.invitations.append(PeerInvitation(id: UUID().uuidString, projectID: UUID().uuidString, project: "阅读计划",
                                                person: contact, incoming: true))
        }
        model.page = .projects
        try await render(WorkspaceView(), model, "项目与邀请", width: 860, height: 600)
        model.openMembers(for: group.name)
        XCTAssertEqual(model.page, .projects)
        XCTAssertEqual(model.memberProject, group.name)
        try await render(WorkspaceView(), model, "项目成员", width: 1130, height: 824, dark: true)
        try await render(ProjectInvitationSheet(bro: bro, name: group.name), model, "邀请成员", width: 480, height: 440)
        try bro.manage("invite", ["project": group.name, "revision": group.revision, "id": extra.id])
        XCTAssertEqual(network.invitations.filter { !$0.incoming }.count, 1)
        XCTAssertFalse(try XCTUnwrap(bro.project(named: group.name)).includes(extra.id))
        try await render(WorkspaceView(), model, "等待项目确认", width: 860, height: 600)
        model.saveNote(KnowledgeDocument(title: "交卷约定", body: "最多重试两次，编号不变。", project: group.name))
        let doc = try XCTUnwrap(model.documents.first { $0.project == group.name })
        try bro.manage("share", ["project": group.name, "revision": group.revision,
                                "id": doc.id, "version": TeamSharedAnswer.version(of: doc),
                                "member": "all", "excerpt": doc.body])
        let desk = model.team.desk
        let entry = try XCTUnwrap(desk.shares.first(where: \.active))
        XCTAssertEqual(entry.teamID, group.authority)
        XCTAssertNil(entry.memberID)
        model.page = .grants
        try await render(WorkspaceView(), model, "项目共享", width: 860, height: 600)
        try await render(ProjectShareSheet(bro: bro, desk: desk, project: group, previous: entry),
                         model, "共享原文", width: 540, height: 462)
        try await render(ProjectPolicySheet(bro: bro, project: group).frame(height: 500), model, "工作范围", width: 530, height: 500)
        model.page = .knowledge
        try await render(WorkspaceView(), model, "本机知识库", width: 860, height: 600)
        model.newSession(project: "")
        XCTAssertTrue(model.session.project.isEmpty)
        XCTAssertTrue(model.messages.isEmpty)
        try await render(WorkspaceView(), model, "直接对话", width: 860, height: 600)
        let session = model.session
        let first = ChatMessage(sessionID: session.id, turnID: "direct", text: "你擅长哪些工作？",
                                kind: .user, mode: .direct, broProject: "")
        let second = ChatMessage(sessionID: session.id, turnID: "project", text: "交卷重试时要不要换编号？",
                                 kind: .user, mode: .direct, broProject: group.name)
        model.histories[session.id] = [first, second]
        try await render(WorkspaceView(), model, "逐轮项目", width: 860, height: 600)
        model.inspect(second)
        XCTAssertEqual(model.turnMessages.first?.broProject, group.name)
        try await render(WorkspaceView(), model, "逐轮项目分栏", width: 1130, height: 774)
        XCTAssertFalse(network.running)
    }

}

extension TeamIntegrationTests {
    func testBro81OnlyCreatorAppearsOfflineInNativeProjectAndPlugin() async throws {
        _ = NSApplication.shared
        let owner = try await version8("小齐"), b = try await version8("小林"), c = try await version8("小苏")
        let name = "图书借阅"
        try await connect8(owner,b)
        try await connect8(owner,c)
        try await invite8(owner,b,name:name)
        try await invite8(owner,c,name:name)
        try await wait("两位普通成员未能直连") { c.bro.online(b.bro.myID,project:name) && b.bro.online(c.bro.myID,project:name) }
        let setting = c.bro.settings.links
        try owner.bro.manage("network",["enabled":"false"])
        try await wait("创建者未离线") { !c.bro.online(owner.bro.myID) && !b.bro.online(owner.bro.myID) }
        c.openMembers(for:name)
        XCTAssertEqual(c.memberProject,name)
        XCTAssertEqual(c.bro.settings.links,setting)
        XCTAssertFalse(c.bro.online(b.bro.myID))
        XCTAssertTrue(c.bro.online(b.bro.myID,project:name))
        let rows = try XCTUnwrap(CodexService(model:c).broManagement()["projects"] as? [Output])
        let members = try XCTUnwrap(rows.first { $0["name"] as? String == name }?["members"] as? [Output])
        let online = members.filter { $0["online"] as? Bool == true }.compactMap { $0["name"] as? String }
        XCTAssertEqual(Set(online),["小林","小苏"])
        try await render(WorkspaceView(), c, "创建者离线", width: 1130, height: 760)
        try await render(WorkspaceView(), c, "创建者离线小窗口", width: 860, height: 600, dark: true)
    }
}

@MainActor
private func render<V: View>(_ view: V, _ model: WorkspaceModel, _ title: String,
                             width: CGFloat = 623, height: CGFloat = 500, dark: Bool = false) async throws {
    let host = NSHostingView(rootView: view.background(DeskPalette.paper).environmentObject(model).environment(\.locale, Locale(identifier: "zh_Hans_CN")))
    let rect = NSRect(x: 0, y: 0, width: width, height: height)
    let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    host.frame = rect
    window.contentView = host
    try await Task.sleep(for: .milliseconds(85))
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(host.bounds.width, width, accuracy: 1, title)
    XCTAssertEqual(host.bounds.height, height, accuracy: 1, title)
    if let path = ProcessInfo.processInfo.environment["BRO_TEAM_PREVIEW_DIRECTORY"] {
        let folder = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 5_000)
        try data.write(to: folder.appendingPathComponent(title + ".png"))
    }
}
