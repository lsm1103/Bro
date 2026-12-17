import XCTest
import BroStorage
import BroACP
@testable import Bro

extension TeamIntegrationTests {
    /// 应用和插件共用同一个模型。测试只接入回环网络和固定答复，禁止读取个人工作区。
    func version8(_ name: String, at root: URL? = nil) async throws -> WorkspaceModel {
        let path = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("布洛测试-" + UUID().uuidString)
        let m = try WorkspaceModel(root: path, demo: false, usesBro: true, loopbackPeers: true)
        m.transport = { _, _ in
            XCTFail("未设置虚构答复")
            return AsyncThrowingStream { $0.finish() }
        }
        addTeardownBlock {
            await MainActor.run { m.bro.shutdown(); m.team.resetNetwork() }
            if root == nil { try? FileManager.default.removeItem(at: path) }
        }
        if root == nil {
            try m.rememberCodex(true)
            try m.bro.manage("profile", ["name": name, "broName": name + "的布洛", "visible":"true"])
        }
        XCTAssertTrue(m.bro.ready, m.bro.issue)
        try await wait("新联系人服务未启动") { m.bro.network.card != nil }
        return m
    }

    func connect8(_ a: WorkspaceModel, _ b: WorkspaceModel) async throws {
        let left = a.bro.network, right = b.bro.network
        left.simulateNearby([try XCTUnwrap(right.card)])
        try a.bro.manage("bind", ["id": b.bro.myID])
        try await wait("未收到绑定请求") { !left.requests.isEmpty && !right.requests.isEmpty }
        let first = try XCTUnwrap(left.requests.first), second = try XCTUnwrap(right.requests.first)
        XCTAssertEqual(first.code, second.code)
        try a.bro.manage("confirm", ["id":first.id, "code":first.code])
        try b.bro.manage("confirm", ["id":second.id, "code":second.code])
        try await wait("绑定后未联通") { a.bro.online(b.bro.myID) && b.bro.online(a.bro.myID) }
    }

    func invite8(_ a: WorkspaceModel, _ b: WorkspaceModel, name: String) async throws {
        if !a.projects.contains(name) { a.newSession(project: name) }
        try a.bro.manage("invite", ["id": b.bro.myID, "project":name])
        let id = try XCTUnwrap(a.bro.project(named: name)?.id)
        try await wait("邀请未到达") { b.bro.network.invitations.contains { $0.incoming && $0.projectID == id } }
        XCTAssertNil(b.bro.projects.first { $0.id == id })
        let invite = try XCTUnwrap(b.bro.network.invitations.first { $0.projectID == id })
        try b.bro.manage("accept", ["id":invite.id])
        try await wait("双方项目未同步") {
            a.bro.project(named:name)?.includes(b.bro.myID) == true && b.bro.projects.contains { $0.id == id }
        }
    }

    func testBro8UpgradePreservesOriginalProjectsPeopleSessionAndPermissions() async throws {
        let (a,b) = try await pair()
        let second = "第二个项目"
        let peer = try XCTUnwrap(b.team.settings?.memberID)
        let owner = try XCTUnwrap(a.team.settings?.memberID)
        a.newSession(project:second)
        try a.team.setMembers([peer], in:second, revision:nil)
        try await wait("旧项目未到达") { b.team.project(second)?.includes(peer) == true }
        let grant = try publishDocument(a,to:b)
        let reverse = try publishDocument(b,to:a)
        a.team.setAutoConsult(true, project:project)
        try a.team.setPolicy(.init(work:.manual), project:second)
        try a.rememberCodex(true)
        try b.rememberCodex(true)
        let row = ChatMessage(sessionID: a.session.id, turnID: UUID().uuidString, text:"这条消息要保留", kind:.user, mode:.auto)
        try a.upsert(row)
        let original = a.team.projects
        b.team.resetNetwork()
        a.team.resetNetwork()
        let host = try await version8("甲",at:a.root)
        XCTAssertEqual(host.bro.myID,owner)
        XCTAssertEqual(host.bro.contacts.map(\.id),[peer])
        XCTAssertEqual(Set(host.bro.projects.map(\.id)),Set(original.map(\.id)))
        XCTAssertTrue(host.bro.projects.allSatisfy { $0.includes(peer) && $0.includes(owner) })
        XCTAssertEqual(host.bro.project(named:project)?.autoConsult,true)
        XCTAssertEqual(host.bro.project(named:second)?.policy.work,.manual)
        XCTAssertEqual(host.histories[row.sessionID]?.first?.id,row.id)
        XCTAssertTrue(host.team.desk.shares.contains { $0.id == grant.id && $0.active && $0.memberID == peer })
        XCTAssertTrue(host.managedByCodex)
        XCTAssertFalse(host.bro.online(peer))
        try await wait("旧版迁移窗口未开启") { host.team.connected }
        let other = try await version8("乙",at:b.root)
        try await wait("旧版互认未完成", seconds:12) { host.bro.settings.migrationDone && other.bro.settings.migrationDone }
        XCTAssertEqual(other.bro.myID,peer)
        XCTAssertEqual(Set(other.bro.projects.map(\.id)),Set(original.map(\.id)))
        XCTAssertTrue(other.team.desk.shares.contains { $0.id == reverse.id && $0.active && $0.memberID == owner })
        XCTAssertTrue(host.bro.online(peer,project:project))
        XCTAssertTrue(other.bro.online(owner,project:second))
        XCTAssertTrue(BroField.allCases.allSatisfy { !host.bro.allows($0,to:peer) })
        XCTAssertEqual(host.bro.projects.count,2)
        let managed = CodexService(model:host).consoleState()
        let shared = try XCTUnwrap(managed["grants"] as? [Output])
        XCTAssertEqual(shared.first { $0["id"] as? String == grant.id }?["active"] as? Bool,true)
        try await wait("迁移后未停用旧连接") { !host.team.connected && !other.team.connected }
        XCTAssertTrue(host.bro.online(peer))
        host.bro.shutdown()
        other.bro.shutdown()
        let again = try await version8("甲",at:a.root)
        XCTAssertFalse(again.team.connected)
        XCTAssertTrue(again.bro.settings.migrationDone)
        XCTAssertEqual(again.bro.projects.count,2)
        XCTAssertEqual(again.bro.contacts.map(\.id),[peer])
        XCTAssertEqual(again.histories[row.sessionID]?.first?.text,row.text)
        XCTAssertTrue(again.team.desk.shares.contains { $0.id == grant.id && $0.active })
    }

    func testBro8ProjectFolderResumesWithinOriginalScope() async throws {
        let a = try await version8("甲"), b = try await version8("乙")
        try await connect8(a,b)
        try await invite8(a,b,name:project)
        let pid = try XCTUnwrap(a.bro.project(named:project)?.id)
        let console = CodexService(model:b)
        b.transport = { prompt,_ in
            let output = prompt.contains("一次性片段") ?
                #"{"scope":"project","use":[],"action":"answer","answer":"周五上线"}"# :
                #"{"scope":"project","use":[],"action":"partial","answer":"缺少资料"}"#
            return AsyncThrowingStream { $0.yield(.text(output)); $0.finish() }
        }
        let job = Task { @MainActor in
            try await a.bro.network.request(id:UUID().uuidString, memberID:b.bro.myID, projectID:pid, question:"需求什么时候上线？")
        }
        try await wait("项目等待选择文件夹") { b.team.desk.setups.values.first?.kind == "folder" }
        let key = try XCTUnwrap(b.team.desk.setups.keys.first)
        _ = try console.manage(.init(op:"reply",context:console.consoleContext,
            fields:["id":key,"kind":"folder","body":"一次性片段"]),expected:"personal")
        let result = try await job.value
        XCTAssertEqual(result.text,"周五上线")
        XCTAssertTrue(b.team.desk.shares.isEmpty)
        XCTAssertFalse(String(describing:b.team.desk.inbox).contains("一次性片段"))
    }

    func testBro8FolderAnswersOriginalInquiryWithoutProject() async throws {
        let a = try await version8("甲"), b = try await version8("乙")
        try await connect8(a,b)
        let console = CodexService(model:b)
        b.transport = { prompt,config in
            XCTAssertNil(config.workingDirectory)
            XCTAssertEqual(config.restrictedTeamTurn,true)
            let output = prompt.contains("一次性片段") ?
                #"{"scope":"project","use":[],"action":"answer","answer":"周五上线"}"# :
                #"{"scope":"folder","fields":[],"project":0}"#
            return AsyncThrowingStream { $0.yield(.text(output)); $0.finish() }
        }
        let job = Task { @MainActor in
            try await a.bro.network.request(id:UUID().uuidString, memberID:b.bro.myID, projectID:nil, question:"需求什么时候上线？")
        }
        try await wait("等待选择文件夹") { b.team.desk.setups.values.first?.kind == "folder" }
        let key = try XCTUnwrap(b.team.desk.setups.keys.first)
        _ = try console.manage(.init(op:"reply",context:console.consoleContext,
            fields:["id":key,"kind":"folder","body":"一次性片段"]),expected:"personal")
        let result = try await job.value
        XCTAssertEqual(result.text,"周五上线")
        XCTAssertTrue(b.bro.projects.isEmpty)
        XCTAssertTrue(b.team.desk.setups.isEmpty)
        XCTAssertFalse(String(describing:b.team.desk.inbox).contains("一次性片段"))
    }

    func testBro8ContactsArePrivateByDefaultAndSelectedFieldsExpireWithBinding() async throws {
        let a = try await version8("甲"), b = try await version8("乙"), c = try await version8("丙")
        try await connect8(a,b)
        try await connect8(c,b)
        let api = CodexService(model:a)
        let person = try XCTUnwrap(a.bro.roles(in:"").first)
        var q = query(person, "你的工作是什么？")
        q.project = nil
        let console = CodexService(model:b)
        b.transport = { _,_ in
            AsyncThrowingStream { $0.yield(.text(#"{"scope":"personal","fields":["job"],"project":0}"#)); $0.finish() }
        }
        let first = Task { @MainActor [q] in try await api.run(q) }
        try await wait("等待补充职责") { !b.team.desk.setups.isEmpty }
        let firstID = try XCTUnwrap(b.team.desk.setups.keys.first)
        _ = try console.manage(.init(op:"reject", context:console.consoleContext, fields:["id":firstID]), expected:"personal")
        let initial = try await first.value
        XCTAssertTrue(try XCTUnwrap((initial["replies"] as? [Output])?.first?["text"] as? String).contains("暂时没有"))
        XCTAssertTrue(b.team.desk.inbox.first?.sourceText.isEmpty == true)
        let secret = "专门设计雨伞"
        q.requestId = UUID().uuidString
        let second = Task { @MainActor [q] in try await api.run(q) }
        try await wait("等待本次授权") { !b.team.desk.setups.isEmpty }
        let secondID = try XCTUnwrap(b.team.desk.setups.keys.first)
        let grant = ["id":secondID,"kind":"job","value":secret,"audience":"selected","members":a.bro.myID]
        _ = try console.manage(.init(op:"personal",context:console.consoleContext,fields:grant),expected:"personal")
        let resumed = try await second.value
        XCTAssertTrue(String(describing:resumed).contains(secret))
        XCTAssertThrowsError(try console.manage(.init(op:"personal",context:console.consoleContext,fields:grant),expected:"personal"))
        XCTAssertFalse(b.bro.allows(.job,to:c.bro.myID))
        XCTAssertTrue(b.bro.allows(.job,to:a.bro.myID))
        b.transport = { prompt, config in
            XCTAssertFalse(prompt.contains(secret))
            XCTAssertEqual(config.restrictedTeamTurn,true)
            return AsyncThrowingStream { $0.yield(.text(#"{"scope":"personal","fields":["job"],"project":0}"#)); $0.finish() }
        }
        q.requestId = UUID().uuidString
        let result = try await api.run(q)
        let text = try XCTUnwrap((result["replies"] as? [Output])?.first?["text"] as? String)
        XCTAssertTrue(text.contains(secret))
        XCTAssertFalse(text.contains("macOS"))
        XCTAssertEqual(b.team.desk.inbox.count,3)
        let status = try await CodexService(model:b).run(.init(action:"status"))
        XCTAssertFalse(String(describing:status).contains(secret))
        XCTAssertNil(status["team"])
        let state = CodexService(model:b).consoleState()
        XCTAssertEqual(state["consoleVersion"] as? Int,8)
        XCTAssertNil(state["team"])
        XCTAssertTrue(String(describing:state).contains(secret))
        try b.bro.manage("unbind", ["id":a.bro.myID])
        try await wait("解除绑定后仍能访问私人资料") { !a.bro.online(b.bro.myID) && !b.bro.online(a.bro.myID) }
        try await connect8(a,b)
        XCTAssertFalse(b.bro.allows(.job,to:a.bro.myID))
        XCTAssertTrue(b.bro.recipients(.job).isEmpty)
        XCTAssertEqual(a.sessions.filter { $0.codexKey != nil }.count,1)
    }

    func testBro8UnboundMembersAndMultiProjectCodexTurnScope() async throws {
        let a = try await version8("甲"), b = try await version8("乙"), c = try await version8("丙")
        try await connect8(a,b)
        try await connect8(a,c)
        for name in [project,"印刷项目"] {
            try await invite8(a,b,name:name)
            try await invite8(a,c,name:name)
        }
        try await wait("未绑定成员未上线") { b.bro.online(c.bro.myID,project:self.project) && c.bro.online(b.bro.myID,project:"印刷项目") }
        let target = try XCTUnwrap(b.bro.roles(in:project).first { $0.name == "丙" })
        XCTAssertNil(b.bro.role(target.id,in:""))
        XCTAssertEqual(b.bro.roles(in:"").count,1)
        let api = CodexService(model:b)
        let status = try await api.run(.init(action:"status",workspace:"personal"))
        XCTAssertEqual((status["roles"] as? [Output])?.count,2)
        var q = query(target,"试点需要哪些资料？")
        var unknown = q
        unknown.project = nil
        await denied(api,unknown)
        unknown.project = ""
        await denied(api,unknown)
        await denied(api,query(target,"现在可以自主提问吗？",mode:"auto"))
        XCTAssertTrue(c.team.desk.inbox.isEmpty)
        c.transport = { prompt,config in
            XCTAssertEqual(config.restrictedTeamTurn,true)
            XCTAssertFalse(prompt.contains("绝不共享的私人信息"))
            return AsyncThrowingStream { $0.yield(.text(#"{"scope":"project","use":[],"answer":"按清单核对。"}"#)); $0.finish() }
        }
        try c.bro.manage("personal", ["kind":"identity","value":"绝不共享的私人信息","audience":"all"])
        let one = try await api.run(q)
        let replay = try await api.run(q)
        XCTAssertEqual(one["turn"] as? String,replay["turn"] as? String)
        q.project = "印刷项目"
        await denied(api,q)
        q.requestId = UUID().uuidString
        q.questions = [.init(id:target.id,question:"印刷项目要打几份？")]
        let two = try await api.run(q)
        XCTAssertEqual(one["session"] as? String,two["session"] as? String)
        XCTAssertEqual(two["project"] as? String,"印刷项目")
        XCTAssertEqual(b.sessions.filter { $0.codexKey != nil }.count,1)
        XCTAssertEqual(c.team.desk.inbox.count,2)
        XCTAssertEqual(Set(c.team.desk.inbox.map(\.project)),[project,"印刷项目"])
        XCTAssertFalse(b.grantChoices(project:project).contains { $0.text.contains("印刷项目") })
        XCTAssertFalse(b.grantChoices(project:"印刷项目").contains { $0.text.contains("试点需要") })
        let current = try XCTUnwrap(a.bro.project(named:project))
        try a.bro.manage("removeMember",["id":b.bro.myID,"project":project,"revision":current.revision])
        try await wait("移除后仍然可以提问") { b.bro.project(named:self.project) == nil }
        await denied(api,query(target,"原项目是否还可访问？"))
        XCTAssertTrue(b.bro.online(c.bro.myID,project:"印刷项目"))
    }
}

extension TeamIntegrationTests {
    func testBroOverviewOnlySharesAllowedCategoryNames() async throws {
        let a = try await version8("甲"), b = try await version8("乙"), c = try await version8("丙")
        try await connect8(a,b)
        try await connect8(c,b)
        func ask(_ sender: WorkspaceModel, _ text: String = "你能回答哪些信息？") async throws -> String {
            var q = query(try XCTUnwrap(sender.bro.roles(in:"").first), text)
            q.project = nil
            let result = try await CodexService(model:sender).run(q)
            return try XCTUnwrap((result["replies"] as? [Output])?.first?["text"] as? String)
        }
        let empty = try await ask(a)
        XCTAssertTrue(empty.contains("没有向你开放"))
        try b.bro.manage("personal", ["kind":"job","value":"模拟正文","audience":"selected","members":a.bro.myID])
        let mine = try await ask(a), other = try await ask(c)
        XCTAssertEqual(mine,"你可以问我：职位和职责。")
        XCTAssertFalse(other.contains("职位"))
        b.transport = { _,_ in
            AsyncThrowingStream { $0.yield(.text(#"{"scope":"overview","fields":[],"project":0}"#)); $0.finish() }
        }
        let semantic = try await ask(a,"有哪些类别是对我开放的呢？")
        XCTAssertEqual(semantic,mine)
        XCTAssertThrowsError(try BroIntent.decode(#"{"scope":"overview","fields":["job"],"project":0}"#, candidates:0))
    }
}
