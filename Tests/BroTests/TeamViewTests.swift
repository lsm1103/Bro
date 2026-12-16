import AppKit
import SwiftUI
import XCTest
import BroStorage
import Network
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
        let listing = try XCTUnwrap(LANListing(teamID: UUID().uuidString, name: "产品研发组", project: "练习系统",
                                               pin: String(repeating: "b", count: 64)))
        model.team.nearby = [try XCTUnwrap(LANService(.service(name: listing.name, type: LANService.kind, domain: "local.", interface: nil),
                                                      metadata: listing.fields))]
        try await render(WorkspaceView(), model, "团队入口", width: 1130, height: 774)
        model.setupHost = nil
        model.team.nearby = []
        let team = model.team
        try await render(ScrollView { TeamStartView(team: team, action: .create).padding(24) }, model, "创建团队", width: 648, height: 556)
        try await render(ScrollView { TeamStartView(team: team, action: .join).padding(24) }, model, "加入团队", dark: true)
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
        team.status = "团队服务运行中"
        team.pending = [TeamJoinRequest(id: UUID().uuidString, name: "叶初", code: "519271")]
        try await render(WorkspaceView(), model, "申请核对", width: 860, height: 600)
        team.pending = []
        team.invite = "虚构的邀请"
        team.inviteExpiry = Date().addingTimeInterval(580)
        try await render(WorkspaceView(), model, "团队成员", width: 1130, height: 970, dark: true)
        let request = MemberEditorRequest(project: owner.project, teamID: owner.teamID, original: team.project(owner.project))
        try await render(ProjectMembersSheet(team: team, request: request).frame(width: 480, height: 360), model, "项目成员", width: 480, height: 360)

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
        try await render(TeamView(team: team, desk: desk, area: .constant(.sharing)), model, "我的共享")
        try await render(ProjectShareSheet(team: team, desk: desk, identity: owner), model, "团队授权", width: 540, height: 462)
        try await render(ProjectPolicySheet(team: team).frame(width: 540, height: 500), model, "工作范围", width: 540, height: 500)
        try desk.add(rule)
        let question = TeamInquiry(id: UUID().uuidString, teamID: owner.teamID, project: owner.project,
                                   requesterID: peer.id, requesterName: peer.name, roleID: role.id,
                                   question: "R17 交卷超时后，最多可以自动重试几次？")
        var received: TeamResponse?
        desk.receive(question) { received = $0 }
        for _ in 0..<80 where desk.pendingCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(desk.pendingCount, 1)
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
}
