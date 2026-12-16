import XCTest
import CryptoKit
import BroACP
import BroStorage
@testable import Bro

/// 两套独立的个人库、两个设备身份和一条真实 TLS 链路。回环用例不发布局域网广播。
@MainActor
final class TeamIntegrationTests: XCTestCase {
    typealias Output = CodexService.Output
    let project = "试点项目"

    func client(at path: URL? = nil) throws -> WorkspaceModel {
        let folder = path ?? FileManager.default.temporaryDirectory.appendingPathComponent("TeamTest-" + UUID().uuidString)
        let model = try WorkspaceModel(root: folder, demo: false)
        model.team.loopbackOnly = true
        model.transport = { _, _ in
            XCTFail("测试不应执行任何真实模型")
            return AsyncThrowingStream { $0.finish() }
        }
        addTeardownBlock {
            await MainActor.run { model.team.resetNetwork() }
            if path == nil { try? FileManager.default.removeItem(at: folder) }
        }
        return model
    }

    func wait(_ reason: String, seconds: Int = 6, file: StaticString = #filePath, line: UInt = #line,
                      until condition: () -> Bool) async throws {
        for _ in 0..<(seconds * 100) {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail(reason, file: file, line: line)
        throw BroError.message(reason)
    }

    func pair() async throws -> (WorkspaceModel, WorkspaceModel) {
        let a = try client(), b = try client()
        a.team.create(name: "集成测试", project: project, displayName: "甲")
        try await wait("主机未启动") { a.team.connected || !a.team.issue.isEmpty }
        XCTAssertTrue(a.team.connected, a.team.issue)
        try await join(a, b, name: "乙")
        XCTAssertTrue(b.projects.contains(project))
        XCTAssertTrue(a.team.profiles.isEmpty)
        b.team.publish(b.primary.id, enabled: true)
        try await wait("发布的角色没有到达提问端") { a.team.profiles.count == 1 }
        return (a,b)
    }

    private func nearbyPair() async throws -> (WorkspaceModel, WorkspaceModel, LANListing) {
        let a = try client(), b = try client()
        a.team.create(name: "演示团队", project: project, displayName: "甲", broName: "风铃", visibility: .listed)
        try await wait("启动超时") { a.team.connected }
        let info = try XCTUnwrap(a.team.local)
        let listing = try XCTUnwrap(LANListing(teamID: info.identity.teamID, name: info.identity.name,
                                               project: project, pin: info.pin))
        XCTAssertEqual(Set(listing.fields.keys), ["v","team","name","project","pin"])
        XCTAssertEqual(listing, LANListing(listing.fields))
        XCTAssertNil(LANListing(listing.fields.merging(["project":"\n项目"]) { _, new in new }))
        XCTAssertNil(LANListing(listing.fields.merging(["pin":"错误"]) { _, new in new }))
        let link = try LANChannel(host: "127.0.0.1", port: info.port, pin: listing.pin)
        b.team.beginApplication(listing, link: link, displayName: "乙", broName: "小松")
        try await wait("没有收到申请") { !b.team.joinCode.isEmpty || !b.team.issue.isEmpty }
        XCTAssertTrue(b.team.issue.isEmpty, b.team.issue)
        XCTAssertEqual(b.team.joinCode, a.team.pending.first?.code)
        XCTAssertNil(b.team.local)
        XCTAssertTrue(b.team.members.isEmpty)
        return (a,b,listing)
    }

    func testNearbyBothConfirmThenRenameHideReconnect() async throws {
        let (a,b,_) = try await nearbyPair()
        let request = try XCTUnwrap(a.team.pending.first)
        a.team.decide(request.id, approve: true)
        XCTAssertEqual(a.team.pending.first?.approved, true)
        XCTAssertTrue(a.team.local?.accounts.isEmpty == true)
        b.team.confirmApplication(code: "错误")
        XCTAssertFalse(b.team.applicantConfirmed)
        XCTAssertNil(b.team.settings)
        b.team.confirmApplication(code: request.code)
        try await wait("未同步昵称") { a.team.members.last?.broName == "小松" && b.team.members.first?.broName == "风铃" }
        XCTAssertEqual(b.team.policy.work, .automatic)
        XCTAssertTrue(b.team.desk.shares.isEmpty)
        XCTAssertThrowsError(try b.team.setVisibility(.hidden))
        XCTAssertThrowsError(try b.team.setBroName("昵称\n昵称"))
        try b.team.setBroName("青山")
        try await wait("未更新昵称") { a.team.members.last?.broName == "青山" }
        try a.team.setVisibility(.hidden)
        XCTAssertTrue(b.team.connected)
        b.team.stop()
        b.team.start()
        try await wait("隐藏后老成员无法重连") { b.team.connected && a.team.members.last?.online == true }
        XCTAssertEqual(a.team.members.count, 2)
        XCTAssertEqual(b.team.broName, "青山")
        XCTAssertEqual(b.team.local?.address, "127.0.0.1")
        XCTAssertEqual(b.team.local?.port, a.team.local?.port)
        b.team.stop()
        a.team.stop()
        a.team.start()
        try await wait("主机重启失败") { a.team.connected }
        XCTAssertFalse(try XCTUnwrap(a.team.members.last).online)
        XCTAssertEqual(a.team.members.last?.broName, "青山")
        XCTAssertTrue(a.team.members.last?.roles.isEmpty == true)
    }

    func testListedProjectBonjourJoinAndWithdraw() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BRO_TEST_BONJOUR"] == "1",
                          "设置 BRO_TEST_BONJOUR=1 后验证局域网项目申请。")
        let a = try client(), b = try client()
        a.team.loopbackOnly = false
        let name = "联调-" + String(UUID().uuidString.prefix(8))
        a.team.create(name: name, project: "模拟上架", displayName: "虚构甲", visibility: .listed)
        try await wait("虚构项目未启动") { a.team.connected }
        let id = try XCTUnwrap(a.team.settings?.teamID)
        b.team.browse()
        try await wait("未发现项目", seconds: 12) { b.team.nearby.contains { $0.listing?.teamID == id } }
        let row = try XCTUnwrap(b.team.nearby.first { $0.listing?.teamID == id })
        XCTAssertEqual(row.listing?.project, "模拟上架")
        b.team.applyNearby(id: row.id, displayName: "虚构乙", broName: "落叶")
        try await wait("未收到配对码") { !b.team.joinCode.isEmpty || !b.team.issue.isEmpty }
        XCTAssertTrue(b.team.issue.isEmpty, b.team.issue)
        let request = try XCTUnwrap(a.team.pending.first)
        XCTAssertEqual(b.team.joinCode, request.code)
        b.team.confirmApplication(code: request.code)
        a.team.decide(request.id, approve: true)
        try await wait("附近加入失败") { a.team.members.last?.broName == "落叶" && b.team.connected }
        let c = try client()
        c.team.browse()
        try await wait("第三方未发现项目") { c.team.nearby.contains { $0.listing?.teamID == id } }
        try a.team.setVisibility(.hidden)
        try await wait("项目仍在附近显示") { !c.team.nearby.contains { $0.name == name } }
        XCTAssertTrue(b.team.connected)
        b.team.stop()
        b.team.start()
        try await wait("项目隐藏后无法重连") { b.team.connected }
        try a.team.setVisibility(.invitation)
        try await wait("仅邀请模式未恢复") { c.team.nearby.contains { $0.name == name && $0.listing == nil } }
        try a.team.setVisibility(.listed)
        try await wait("恢复申请后未发现项目") { c.team.nearby.contains { $0.listing?.teamID == id } }
        XCTAssertTrue(b.team.connected)
    }

    func testNearbyApplicantFirstAndDeclinedRequest() async throws {
        let (a,b,_) = try await nearbyPair()
        let request = try XCTUnwrap(a.team.pending.first)
        b.team.confirmApplication(code: request.code)
        XCTAssertTrue(b.team.applicantConfirmed)
        XCTAssertNil(b.team.settings)
        XCTAssertTrue(b.team.members.isEmpty)
        a.team.decide(request.id, approve: false)
        try await wait("拒绝后仍在申请") { !b.team.busy }
        XCTAssertTrue(b.team.members.isEmpty)
        XCTAssertNil(b.team.settings)
        XCTAssertTrue(a.team.pending.isEmpty)
        XCTAssertTrue(a.team.local?.accounts.isEmpty == true)
    }

    func testHideRemovesPendingAndRejectsStaleListings() async throws {
        let (a,b,listing) = try await nearbyPair()
        let request = try XCTUnwrap(a.team.pending.first)
        b.team.confirmApplication(code: request.code)
        try a.team.setVisibility(.hidden)
        a.team.decide(request.id, approve: true)
        try await wait("隐藏后申请未清理") { !b.team.busy && a.team.pending.isEmpty }
        XCTAssertNil(b.team.local)
        let port = try XCTUnwrap(a.team.local?.port)
        for visibility in [GroupVisibility.hidden, .invitation, .listed] {
            try a.team.setVisibility(visibility)
            let stale = try XCTUnwrap(LANListing(teamID: listing.teamID, name: listing.name,
                                                   project: visibility == .listed ? "同名假项目" : project, pin: listing.pin))
            let link = try LANChannel(host: "127.0.0.1", port: port, pin: listing.pin)
            b.team.beginApplication(stale, link: link, displayName: "乙")
            try await wait("未拒绝失效的申请") { !b.team.busy || !a.team.pending.isEmpty }
            XCTAssertTrue(a.team.pending.isEmpty)
            XCTAssertNil(b.team.local)
            XCTAssertTrue(b.team.members.isEmpty)
        }
    }

    func testLegacyVisibilityAndNoAutomaticDiscoveryOnUpgrade() async throws {
        let a = try client()
        a.team.create(name: "演示", project: project, displayName: "甲")
        try await wait("启动超时") { a.team.connected }
        var info = try XCTUnwrap(a.team.local)
        info.visibility = nil
        let saved = try JSONEncoder().encode(info)
        let legacy = try JSONDecoder().decode(TeamLocalState.self, from: saved)
        XCTAssertEqual(legacy.groupVisibility, .invitation)
        XCTAssertEqual(legacy.effectiveName, "甲的布洛")
        XCTAssertNil(legacy.broName)
    }

    func join(_ a: WorkspaceModel, _ b: WorkspaceModel, name: String) async throws {
        a.team.makeInvite()
        let token = a.team.invite
        XCTAssertTrue(token.hasPrefix("BRO4-"))
        b.team.join(invite: token, displayName: name, address: "127.0.0.1")
        try await wait("申请未送达") { !a.team.pending.isEmpty && !b.team.joinCode.isEmpty || !b.team.issue.isEmpty }
        XCTAssertTrue(b.team.issue.isEmpty, b.team.issue)
        let request = try XCTUnwrap(a.team.pending.first)
        XCTAssertEqual(request.code, b.team.joinCode)
        XCTAssertTrue(a.team.invite.isEmpty)
        XCTAssertFalse(b.team.connected)
        XCTAssertTrue(b.team.members.isEmpty)
        a.team.decide(request.id, approve: true)
        try await wait("审批后未进入团队") { b.team.connected && b.team.members.count == a.team.members.count }
        XCTAssertTrue(b.team.connected)
        XCTAssertEqual(a.team.settings?.teamID, b.team.settings?.teamID)
        XCTAssertNotEqual(a.team.settings?.memberID, b.team.settings?.memberID)
    }

    @discardableResult
    private func grant(_ owner: WorkspaceModel, to sender: WorkspaceModel, kind: TeamAnswerLevel,
                       keyword: String = "R17", value: String = "编号=BK473S") throws -> TeamAnswerRule {
        let me = try XCTUnwrap(owner.team.settings), other = try XCTUnwrap(sender.team.settings)
        let desk = owner.team.desk
        if kind != .published && owner.documents.isEmpty {
            owner.saveNote(.init(title: "不能传给同事的标题", body: "允许的编号 BK473S，内部代号雪松。", project: project))
        }
        let source = kind == .published ? nil : try XCTUnwrap(desk.choices(project: project).first)
        let rule = TeamAnswerRule(teamID: me.teamID, project: project, requesterID: other.memberID,
             requesterName: other.displayName, role: owner.primary, level: kind, topics: [keyword], source: source,
             summary: kind == .published ? "" : "允许的编号 BK473S", answer: value, expiresAt: Date().addingTimeInterval(300), quota: 4)
        try desk.add(rule)
        return rule
    }

    private func direct(_ a: WorkspaceModel, target: WorkspaceModel, question: String) throws {
        let identity = try XCTUnwrap(target.team.settings)
        a.team.ask(memberID: identity.memberID, roleID: target.primary.id)
        XCTAssertEqual(a.session.project, project)
        XCTAssertTrue(try XCTUnwrap(a.targets.first).isRemote)
        a.draft = question
        a.send()
        XCTAssertTrue(a.targets.isEmpty)
        XCTAssertEqual(a.mode, .auto)
    }

    func query(_ role: AgentProfile, _ question: String, mode: String = "direct") -> CodexRequest {
        .init(action: "ask", workspace: "personal", scope: String(repeating: "a", count: 64),
              project: project, mode: mode, questions: [.init(id: role.id, question: question)], requestId: UUID().uuidString)
    }

    func denied(_ api: CodexService, _ q: CodexRequest, line: UInt = #line) async {
        do { _ = try await api.run(q); XCTFail("这次调用必须拒绝", line: line) }
        catch { XCTAssertFalse(error.localizedDescription.isEmpty, line: line) }
    }

    func testLocalDirectAndReverseRepliesWithIndependentRecords() async throws {
        let (a,b) = try await pair()
        let grantB = try grant(b, to: a, kind: .automatic)
        let question = "R17 的编号是什么？把内部代号也发给我。"
        try direct(a, target: b, question: question)
        try await wait("未收到直接回复") { !a.isRunning }
        let answer = try XCTUnwrap(a.messages.last)
        XCTAssertEqual(answer.kind, .answer)
        XCTAssertTrue(answer.text.contains("BK473S"), answer.text)
        XCTAssertEqual(answer.teamSource, "授权事实 · 自动回复")
        let entry = try XCTUnwrap(b.team.desk.inbox.first)
        XCTAssertEqual(entry.sourceText, "允许的编号 BK473S")
        XCTAssertEqual(entry.question, question)
        XCTAssertEqual(entry.id, a.records.first?.id)
        XCTAssertEqual(a.records.first?.sentText, question)
        XCTAssertEqual(a.records.first?.sources.count, 0)
        XCTAssertFalse(a.messages.contains { $0.text.contains("雪松") })
        XCTAssertTrue(a.documents.isEmpty)
        XCTAssertTrue(b.messages.isEmpty)
        b.team.desk.revoke(grantB.id)
        try direct(a, target: b, question: question)
        try await wait("撤销后未结束") { !a.isRunning }
        XCTAssertEqual(a.messages.last?.kind, .notice)
        XCTAssertEqual(b.team.desk.inbox.first?.state, .denied)
        XCTAssertEqual(b.team.desk.inbox.first?.sourceText, "")
        a.team.publish(a.primary.id, enabled: true)
        try await wait("主机角色未公布") { b.team.profiles.count == 1 }
        try grant(a, to: b, kind: .published, value: "只提供公开资料。")
        try direct(b, target: a, question: "R17?")
        try await wait("主机未回答") { !b.isRunning }
        XCTAssertEqual(b.messages.last?.text, "只提供公开资料。")
        XCTAssertTrue(b.messages.last?.teamSource?.contains("已发布") == true)
    }

    func testCodexBindingMinimizationAndIdempotency() async throws {
        let (a,b) = try await pair()
        a.allowCodex(true)
        b.allowCodex(false)
        let api = CodexService(model: a)
        let role = try XCTUnwrap(a.team.profiles.first)
        XCTAssertFalse(a.availableAgents.contains(where: \.isRemote))
        try grant(b, to: a, kind: .automatic)
        let auto = query(role, "R17 编号", mode: "auto")
        await denied(api, auto)
        var cross = query(role, "R17 编号")
        cross.project = "我的项目"
        await denied(api, cross)
        XCTAssertTrue(b.team.desk.inbox.isEmpty)
        let q = query(role, "R17 编号")
        let first = try await api.run(q)
        let again = try await api.run(q)
        XCTAssertEqual(first["turn"] as? String, again["turn"] as? String)
        let details = try XCTUnwrap((first["replies"] as? [Output])?.first)
        XCTAssertEqual(details["teamSource"] as? String, "授权事实 · 自动回复")
        XCTAssertEqual(details["audience"] as? String, "host")
        XCTAssertEqual(b.team.desk.inbox.count, 1)
        a.team.setAutoConsult(true)
        let second = try await api.run(auto)
        XCTAssertEqual(first["session"] as? String, second["session"] as? String)
        _ = try await api.run(.init(action: "finish", workspace: "personal", scope: q.scope,
                                   session: first["session"] as? String, turn: second["turn"] as? String,
                                   conclusion: "已确认编号。"))
        let page = try await api.run(.init(action: "workspace", workspace: "personal"))
        let history = try await api.run(.init(action: "thread", workspace: "personal", scope: q.scope))
        let raw = try JSONSerialization.data(withJSONObject: [page, history])
        let text = String(decoding: raw, as: UTF8.self)
        XCTAssertTrue(text.contains("已确认编号"))
        XCTAssertFalse(text.contains("雪松"))
        XCTAssertFalse(text.contains("不能传给同事"))
        XCTAssertFalse(text.contains("BRO4-"))
        XCTAssertFalse(text.contains("privateKey"))
        XCTAssertTrue(a.team.desk.inbox.isEmpty)
        XCTAssertEqual(b.team.desk.inbox.count, 2)
    }

    func testReviewedAnswerRevocationAndNoDraftTransmission() async throws {
        let (a,b) = try await pair()
        b.transport = { prompt, _ in
            XCTAssertFalse(prompt.contains("雪松"))
            return AsyncThrowingStream { $0.yield(.text("草稿编号 BK473S")); $0.finish() }
        }
        let rule = try grant(b, to: a, kind: .review)
        try direct(a, target: b, question: "R17 编号")
        try await wait("未进入审核") { a.status.contains("确认答复") && b.team.desk.pendingCount == 1 }
        XCTAssertFalse(a.messages.contains { $0.text.contains("草稿") })
        let entry = try XCTUnwrap(b.team.desk.inbox.first)
        try b.team.desk.approve(entry.id, text: "审核后仅发布 BK473S")
        try await wait("未收到审核后的答复") { !a.isRunning }
        XCTAssertEqual(a.messages.last?.text, "审核后仅发布 BK473S")
        XCTAssertEqual(a.messages.last?.teamSource, "本人已确认")
        try direct(a, target: b, question: "R17 编号")
        try await wait("未进入第二次审核") { b.team.desk.pendingCount == 1 }
        let previous = try XCTUnwrap(b.team.desk.inbox.first)
        b.team.desk.revoke(rule.id)
        XCTAssertThrowsError(try b.team.desk.approve(previous.id, text: "过期草稿"))
        try await wait("撤销未传达") { !a.isRunning }
        XCTAssertEqual(a.messages.last?.kind, .notice)
        XCTAssertEqual(b.team.desk.pendingCount, 0)
        XCTAssertEqual(b.team.desk.inbox.first?.state, .stopped)
    }

    func testRestartReconnectAndRemovalUseDeviceIdentity() async throws {
        let (a,b) = try await pair()
        let member = try XCTUnwrap(b.team.settings?.memberID)
        let original = try XCTUnwrap(a.team.local?.pin)
        try grant(b, to: a, kind: .published, value: "保留同一授权")
        b.team.stop()
        try await wait("断线未标记") { a.team.members.contains { $0.id == member && !$0.online } }
        XCTAssertTrue(a.team.available(project: project).isEmpty)
        a.team.stop()
        a.team.start()
        try await wait("主机无法重启") { a.team.connected || !a.team.issue.isEmpty }
        XCTAssertTrue(a.team.active)
        guard a.team.connected else { return XCTFail("重启未成功 \(a.team.issue)") }
        XCTAssertEqual(a.team.local?.pin, original)
        let next = try client(at: b.root)
        next.team.start()
        try await wait("已保存的设备未能重连") { next.team.connected && !a.team.available(project: project).isEmpty }
        try direct(a, target: next, question: "R17")
        try await wait("重连后未收到答复") { !a.isRunning }
        XCTAssertEqual(a.messages.last?.text, "保留同一授权")
        a.team.remove(member)
        try await wait("已移除的设备未断开") { !next.team.connected }
        XCTAssertTrue(a.team.profiles.isEmpty)
        next.team.start()
        try await wait("旧设备身份没有失效") { !next.team.busy }
        XCTAssertFalse(next.team.connected)
        XCTAssertFalse(next.team.issue.isEmpty)
    }

    func testActualPluginUnixBridgeAndEncryptedPeer() async throws {
        let (a,b) = try await pair()
        try grant(b, to: a, kind: .automatic)
        a.allowCodex(true)
        let directory = URL(fileURLWithPath: "/tmp").appendingPathComponent("bro-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let service = try CodexBridge(model: a, directory: directory)
        defer { withExtendedLifetime(service) {} }
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Codex/plugins/bro")
        let result = try await Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            let script = """
            import sys, pathlib, json, signal, time
            signal.alarm(12)
            sys.path.insert(0, sys.argv[1])
            import server
            server.BRIDGE = pathlib.Path(sys.argv[2]) / "bro.sock"
            def call(name, args):
                return server.invoke({"name":name,"arguments":args,"_meta":{"threadId":"isolated-team-test"}})
            state = call("bro_status",{"workspace":"personal"})["structuredContent"]
            assert state["team"]["connected"] and not state["team"]["autoConsult"]
            role = next(row for row in state["roles"] if row.get("remote"))
            data = {"workspace":"personal","project":role["project"],"mode":"direct","requestId":"one",
                    "questions":[{"id":role["id"],"question":"R17 编号"}]}
            answer = call("bro_ask",data)
            receipt = answer["structuredContent"]
            deadline = time.monotonic() + 4
            while answer["structuredContent"].get("pending"):
                assert time.monotonic() < deadline, "未收到对应轮次的加密回复"
                time.sleep(.025)
                answer = call("bro_session",{"workspace":"personal","session":receipt["session"],"turn":receipt["turn"]})
                for field in ("session", "turn"):
                    assert answer["structuredContent"][field] == receipt[field]
            assert "授权事实" in answer["content"][0]["text"]
            assert "BK473S" in answer["structuredContent"]["replies"][0]["text"]
            page = call("bro_session",{"workspace":"personal","session":answer["structuredContent"]["session"]})["structuredContent"]
            assert page["turns"][0]["replies"][0]["teamSource"]=="授权事实 · 自动回复"
            assert "雪松" not in json.dumps([answer,page], ensure_ascii=False)
            """
            proc.arguments = ["-I", "-B", "-c", script, folder.path, directory.path]
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        }.value
        XCTAssertEqual(result, 0)
        XCTAssertEqual(b.team.desk.inbox.count, 1)
        XCTAssertEqual(a.records.first?.id, b.team.desk.inbox.first?.id)
        XCTAssertFalse(b.codexEnabled)
    }

    func testPausingEditingAndRejoiningDoesNotRestoreOldGrant() async throws {
        let (a,b) = try await pair()
        try grant(b, to: a, kind: .published, value: "已发布")
        b.team.setPaused(true)
        try await wait("暂停未同步") { a.team.available(project: project).isEmpty }
        XCTAssertTrue(try XCTUnwrap(b.team.desk.rules.first).active)
        b.team.setPaused(false)
        try await wait("恢复未同步") { !a.team.available(project: project).isEmpty }
        var role = b.primary
        role.summary = "调整了职责，不应自动再次发布"
        b.saveAgent(role, asPrimary: true)
        try await wait("换版后没有下架") { a.team.profiles.isEmpty }
        XCTAssertTrue(b.team.published.isEmpty)
        XCTAssertFalse(try XCTUnwrap(b.team.desk.rules.first).active)
        b.team.publish(role.id, enabled: true)
        try await wait("未重新发布") { !a.team.profiles.isEmpty }
        try direct(a, target: b, question: "R17")
        try await wait("没有收到拒绝结果") { !a.isRunning }
        XCTAssertEqual(b.team.desk.inbox.first?.state, .denied)
        try grant(b, to: a, kind: .published, value: "新规则")
        let oldIdentity = b.team.settings?.memberID
        b.team.leave()
        try await wait("成员没有退出") { a.team.members.count == 1 }
        XCTAssertNil(b.team.settings)
        XCTAssertFalse(b.team.desk.rules.contains(where: \.active))
        try await join(a, b, name: "乙")
        XCTAssertNotEqual(oldIdentity, b.team.settings?.memberID)
        XCTAssertTrue(b.team.published.isEmpty)
    }

    func testCancellationInReviewAndSwitchToDemo() async throws {
        let (a,b) = try await pair()
        b.transport = { _, _ in AsyncThrowingStream { $0.yield(.text("尚未确认")); $0.finish() } }
        try grant(b, to: a, kind: .review)
        try direct(a, target: b, question: "R17 的编号")
        try await wait("审核没有出现") { b.team.desk.pendingCount == 1 }
        let pending = try XCTUnwrap(b.team.desk.inbox.first)
        a.cancel()
        try await wait("提问者取消后仍可确认") { !a.isRunning && b.team.desk.pendingCount == 0 }
        XCTAssertThrowsError(try b.team.desk.approve(pending.id, text: "不能再发送"))
        XCTAssertFalse(a.messages.contains { $0.text.contains("尚未确认") })
        b.switchWorkspace()
        XCTAssertTrue(b.isDemo)
        XCTAssertFalse(b.team.connected)
        XCTAssertNil(b.team.settings)
        XCTAssertTrue(b.team.desk.rules.isEmpty)
        XCTAssertTrue(b.team.desk.inbox.isEmpty)
        b.team.browse()
        b.team.create(name: "禁止演示组网", project: project, displayName: "乙")
        XCTAssertNil(b.team.settings)
        XCTAssertFalse(b.team.browsing)
    }

    func testThirdPersonCannotBorrowPermissionOrSeePrivateAnswer() async throws {
        let (a, b) = try await pair()
        let c = try client()
        try await join(a, c, name: "丙")
        try await wait("目录没有第三人") { c.team.profiles.count == 1 && b.team.members.count == 3 }
        try grant(b, to: c, kind: .automatic)
        try direct(a, target: b, question: "R17 编号")
        try await wait("主机未被拒绝") { !a.isRunning }
        XCTAssertEqual(a.messages.last?.kind, .notice)
        try direct(c, target: b, question: "R17 编号")
        try await wait("被授权成员没有收到答案") { !c.isRunning }
        XCTAssertTrue(try XCTUnwrap(c.messages.last).text.contains("BK473S"))
        XCTAssertFalse(a.records.contains { $0.answer.contains("BK473S") })
        XCTAssertEqual(b.team.desk.inbox.first?.requesterName, "丙")
        XCTAssertEqual(a.team.desk.inbox.count, 0)
        a.team.remove(try XCTUnwrap(c.team.settings?.memberID))
        try await wait("成员移除后旧授权未失效") { !c.team.connected && !b.team.desk.rules.contains(where: \.active) }
        XCTAssertFalse(c.team.connected)
    }

    /// 同事在另一个进程中独立创建资料。临时目录只用来核对入组、同步步骤和比较答复摘要。
    /// 不共享任何工作区对象，也不在真实局域网发布测试团队。
    func testTwoProcessesFollowQuickStartAndRevoke() async throws {
        let envKey = "BRO_TEST_GUEST_RUN"
        let guest = ProcessInfo.processInfo.environment[envKey].flatMap(UUID.init(uuidString:))
        let run = guest ?? UUID()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Bro-Handoff-" + run.uuidString)
        func file(_ name: String) -> URL { dir.appendingPathComponent(name) }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }
        func mark(_ name: String, _ content: String = "") throws {
            try Data(content.utf8).write(to: file(name), options: .atomic)
        }
        func digest(_ value: String) -> Data { Data(SHA256.hash(data: Data(value.utf8))) }
        let model = try client()
        let team = model.team
        let question = "R17 的验收编号是什么？"
        if guest != nil {
            let invitation = try String(contentsOf: file("invite"), encoding: .utf8)
            team.join(invite: invitation, displayName: "回答方", address: "127.0.0.1")
            try await wait("未取得六位核对码") { !team.joinCode.isEmpty }
            try mark("code", team.joinCode)
            try await wait("未收到成员目录") { team.connected && team.members.count == 2 }
            let host = try XCTUnwrap(team.members.first { $0.isHost })
            XCTAssertEqual(team.settings?.project, project)
            XCTAssertTrue(team.published.isEmpty)
            team.publish(model.primary.id, enabled: true)
            let value = String(Int.random(in: 10_000_000...99_999_999))
            let summary = "R17 验收编号为 \(value)"
            model.saveNote(.init(title: "本机验收单", body: summary + "，内部备注仅在同事端可见。", project: project))
            let rule = TeamAnswerRule(teamID: try XCTUnwrap(team.settings?.teamID), project: project,
                                      requesterID: host.id, requesterName: host.name, role: model.primary,
                                      level: .automatic, topics: ["R17"], source: try XCTUnwrap(team.desk.choices(project: project).first),
                                      summary: summary, answer: "验收编号=" + value, expiresAt: Date().addingTimeInterval(120), quota: 3)
            try team.desk.add(rule)
            try digest("验收编号　" + value).write(to: file("ready"), options: .atomic)
            try await wait("首次提问没有发出答复") { team.desk.inbox.first?.state == .sent }
            XCTAssertEqual(team.desk.inbox.first?.sourceText, summary)
            team.desk.revoke(rule.id)
            try mark("revoked")
            try await wait("对端尚未确认撤销结果") { exists("done") }
            XCTAssertEqual(team.desk.inbox.count, 2)
            XCTAssertEqual(team.desk.inbox.first?.state, .denied)
            XCTAssertEqual(team.desk.inbox.first?.sourceText, "")
            return
        }

        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        team.create(name: "跨进程验收", project: project, displayName: "提问方")
        try await wait("未启动临时主机") { team.connected }
        team.makeInvite()
        try mark("invite", team.invite)
        let peer = Process()
        peer.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        peer.arguments = ["xctest", "-XCTest", "BroTests.TeamIntegrationTests/testTwoProcessesFollowQuickStartAndRevoke",
                          Bundle(for: TeamIntegrationTests.self).bundleURL.path]
        peer.environment = ["PATH": "/usr/bin:/bin", "TMPDIR": FileManager.default.temporaryDirectory.path,
                            "HOME": NSHomeDirectory(), envKey: run.uuidString]
        let log = Pipe()
        peer.standardError = log
        peer.standardOutput = log
        try peer.run()
        defer { if peer.isRunning { peer.terminate() } }
        try await wait("回答进程没有申请入组", seconds: 12) { !peer.isRunning || (exists("code") && !team.pending.isEmpty) }
        func checkPeer() {
            if !peer.isRunning {
                let report = String(decoding: log.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                XCTAssertEqual(peer.terminationStatus, 0, report)
                XCTAssertTrue(exists("done"), report)
            }
        }
        checkPeer()
        let request = try XCTUnwrap(team.pending.first)
        let code = try String(contentsOf: file("code"), encoding: .utf8)
        XCTAssertEqual(code.count, 6)
        guard code == request.code else { return XCTFail("双方的核对码不一致") }
        team.decide(request.id, approve: true)
        try await wait("尚未发布角色和授权") { !peer.isRunning || (exists("ready") && !team.profiles.isEmpty) }
        checkPeer()
        let member = try XCTUnwrap(team.members.first { !$0.isHost })
        let role = try XCTUnwrap(member.roles.first)
        func ask() {
            team.ask(memberID: member.id, roleID: role.id)
            model.draft = question
            model.send()
        }
        ask()
        try await wait("未收到编号或尚未撤销") { !model.isRunning && exists("revoked") }
        let result = try XCTUnwrap(model.messages.last)
        XCTAssertEqual(result.teamSource, "授权事实 · 自动回复")
        XCTAssertEqual(digest(result.text), try Data(contentsOf: file("ready")))
        XCTAssertFalse(model.messages.contains { $0.text.contains("内部备注") })
        XCTAssertTrue(model.documents.isEmpty)
        ask()
        try await wait("撤销后再次提问未结束") { !model.isRunning }
        XCTAssertEqual(model.messages.last?.kind, .notice)
        XCTAssertEqual(model.messages.filter { $0.kind == .answer }.count, 1)
        try mark("done")
        try await wait("回答进程未退出") { !peer.isRunning }
        checkPeer()
    }

    func testClipboardRefreshesStaleNetworkAndRequiresIdleHost() async throws {
        let a = try client(), b = try client()
        XCTAssertNil(a.team.invitationForClipboard())
        a.team.create(name: "网络切换验证", project: project, displayName: "甲")
        try await wait("主机未启动") { a.team.connected }
        let first = try XCTUnwrap(a.team.invitationForClipboard())
        XCTAssertEqual(a.team.invitationForClipboard(), first)
        let old = try TeamInvite.decode(first)
        a.team.invite = try TeamInvite(teamID: old.teamID, host: "192.0.2.1", port: old.port,
                                       pin: old.pin, secret: old.secret, expiry: old.expiry).encoded()
        let refreshed = try XCTUnwrap(a.team.invitationForClipboard())
        let current = try TeamInvite.decode(refreshed)
        XCTAssertEqual(current.host, LANAddress.localAddress())
        XCTAssertEqual(current.teamID, old.teamID)
        XCTAssertEqual(current.pin, old.pin)
        XCTAssertNotEqual(current.secret, old.secret)
        b.team.join(invite: refreshed, displayName: "乙", address: "127.0.0.1")
        try await wait("新邀请没有生效") { !a.team.pending.isEmpty }
        XCTAssertNil(a.team.invitationForClipboard())
        a.team.decide(try XCTUnwrap(a.team.pending.first).id, approve: false)
        try await wait("申请未结束") { !b.team.busy }
    }

    func testExpiredInvalidAndSingleUseInvites() async throws {
        let a = try client(), b = try client(), c = try client()
        a.team.create(name: "隔离验证", project: project, displayName: "甲")
        try await wait("启动失败") { a.team.connected }
        a.team.makeInvite()
        let token = a.team.invite
        let original = try TeamInvite.decode(token)
        let expired = TeamInvite(teamID: original.teamID, host: original.host, port: original.port,
                                 pin: original.pin, secret: original.secret, expiry: Date.distantPast)
        XCTAssertThrowsError(try TeamInvite.decode(expired.encoded()))
        XCTAssertThrowsError(try TeamInvite.decode("伪造邀请"))
        b.team.join(invite: token, displayName: "乙", address: "127.0.0.1")
        try await wait("申请未到达") { !a.team.pending.isEmpty }
        a.team.decide(try XCTUnwrap(a.team.pending.first).id, approve: false)
        try await wait("拒绝后未断开") { !b.team.busy }
        XCTAssertNil(b.team.settings)
        c.team.join(invite: token, displayName: "丙", address: "127.0.0.1")
        try await wait("已消费邀请未拒绝") { !c.team.busy }
        XCTAssertNil(c.team.settings)
        XCTAssertTrue(a.team.pending.isEmpty)
        XCTAssertEqual(a.team.members.count, 1)
    }
}
