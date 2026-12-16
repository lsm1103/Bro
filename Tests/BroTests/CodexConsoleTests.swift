import Foundation
import XCTest
import BroStorage
import BroACP
@testable import Bro

extension TeamIntegrationTests {
    func testAdminConsoleAliasVisibilityAndStaleActions() async throws {
        let host = try client()
        try host.rememberCodex(true)
        let api = CodexService(model: host)
        let pre = api.consoleContext
        _ = try api.manage(.init(op: "create", context: pre,
                                 fields: ["display":"甲","name":"画册组","project":"画册","visibility":"hidden","broName":"阿布"]),
                           expected: "personal")
        try await wait("项目未连接") { host.team.connected }
        let identity = try XCTUnwrap(host.team.settings)
        XCTAssertEqual(host.team.visibility, .hidden)
        XCTAssertEqual(host.team.broName, "阿布")
        let change = ["id":identity.teamID,"visibility":"listed"]
        XCTAssertThrowsError(try api.manage(.init(op:"visibility", context:pre, fields:change), expected:"personal"))
        _ = try api.manage(.init(op:"visibility", context:api.consoleContext, fields:change), expected:"personal")
        XCTAssertEqual(host.team.visibility, .listed)
        let renamed = try api.manage(.init(op:"broName",context:api.consoleContext,
                                           fields:["id":identity.memberID, "broName":"新名字"]),expected:"personal")
        XCTAssertEqual((renamed["team"] as? Output)?["broName"] as? String,"新名字")
        let status = try await api.run(.init(action:"status",workspace:"personal"))
        let info = try XCTUnwrap(status["team"] as? Output)
        XCTAssertEqual((info["members"] as? [Output])?.first?["broName"] as? String,"新名字")
        XCTAssertNil(info["visibility"])
        XCTAssertNil(info["nearbyProjects"])
        XCTAssertNil(info["pending"])
        XCTAssertNil(info["joinCode"])
    }

    func testPrivateConsoleConsentEditsRestartAndRevocation() async throws {
        let model = try client()
        let api = CodexService(model: model)
        let off = try api.manage(.init(op:"state"), expected: nil)
        XCTAssertEqual(off["managed"] as? Bool, false)
        XCTAssertNil(off["context"])
        XCTAssertNil(off["team"])
        model.allowCodex(true)
        XCTAssertFalse(model.managedByCodex)
        XCTAssertThrowsError(try api.manage(.init(op:"project", context:api.consoleContext, fields:["project":"不允许"]), expected:"personal"))
        try model.rememberCodex(true)
        let token = api.consoleContext
        let localProject = "仅本机"
        _ = try api.manage(.init(op:"project",context:token, fields:["project":localProject]), expected:"personal")
        let note = ["project":localProject,"title":"临时原稿","body":"私有正文"]
        let state = try api.manage(.init(op:"saveNote",context:token, fields:note), expected:"personal")
        let metadata = try XCTUnwrap((state["knowledge"] as? [Output])?.first)
        XCTAssertNil(metadata["body"])
        let doc = try XCTUnwrap(model.documents.first)
        let detail = BroControl(op:"detail",context:token, fields:["id":doc.id,"kind":"note"])
        XCTAssertEqual(try api.manage(detail, expected:"personal")["body"] as? String, "私有正文")
        XCTAssertThrowsError(try api.manage(detail, expected:"demo"))
        var changes = ["id":doc.id,"title":doc.title,"body":"新正文","version":TeamSharedAnswer.version(of:doc)]
        _ = try api.manage(.init(op:"saveNote",context:token,fields:changes), expected:"personal")
        XCTAssertEqual(model.documents.first?.body,"新正文")
        changes["body"] = "不允许覆盖"
        XCTAssertThrowsError(try api.manage(.init(op:"saveNote",context:token,fields:changes), expected:"personal"))
        let profile = ["title":"产品负责人","summary":"协调借阅体验","provider":"codex","primary":"true",
                       "enabled":"true","skills":"产品","soul":"仅在本机的工作原则"]
        _ = try api.manage(.init(op:"agent",context:token,fields:profile), expected:"personal")
        XCTAssertEqual(model.primary.role, "产品负责人")
        let status = try await api.run(.init(action:"status",workspace:"personal"))
        let body = String(decoding:try JSONSerialization.data(withJSONObject:status), as:UTF8.self)
        for secret in ["私有正文","临时原稿","仅在本机的工作原则",token] { XCTAssertFalse(body.contains(secret)) }
        let reopened = try client(at:model.root)
        XCTAssertTrue(reopened.managedByCodex)
        XCTAssertEqual(reopened.documents.first?.body,"新正文")
        let second = CodexService(model:reopened)
        XCTAssertThrowsError(try second.manage(detail, expected:"personal"))
        _ = try second.manage(.init(op:"disconnect",context:second.consoleContext), expected:"personal")
        XCTAssertFalse(reopened.codexEnabled)
        let third = try client(at:model.root)
        XCTAssertFalse(third.managedByCodex)
        XCTAssertEqual(third.primary.role,"产品负责人")
    }

    func testConsoleAndTeamShareOneStateAndAuditLog() async throws {
        let (a,b) = try await pair()
        try b.rememberCodex(true)
        let api = CodexService(model:b)
        let code = api.consoleContext
        @MainActor @discardableResult func manage(_ op:String, _ fields:[String:String]) throws -> Output {
            try api.manage(.init(op:op,context:code,fields:fields),expected:"personal")
        }
        let saved = try manage("saveNote",["title":"等候时间","body":"业务最多等八秒。内部记录。","project":project])
        let doc = try XCTUnwrap((saved["knowledge"] as? [Output])?.first)
        let id = try XCTUnwrap(doc["id"] as? String)
        let version = try XCTUnwrap(doc["version"] as? String)
        let fields = ["id":id,"version":version,"excerpt":"业务最多等八秒。"]
        XCTAssertThrowsError(try manage("share",fields))
        try manage("share",fields.merging(["member":"all"]) { a, _ in a })
        let share = try XCTUnwrap(b.team.desk.shares.first)
        XCTAssertNil(share.memberID)
        let policy = ["work":"automatic","other":"deny","files":"ask","personal":"deny","purpose":"试点流程"]
        try manage("policy",policy)
        XCTAssertEqual(b.team.policy.files, .ask)
        XCTAssertThrowsError(try manage("policy",policy.merging(["personal":"automatic"]) { _,v in v }))
        b.transport = { prompt, _ in
            XCTAssertFalse(prompt.contains("内部记录"))
            let value = prompt.contains("业务最多等八秒")
                ? #"{"scope":"project","use":[],"answer":"最长八秒。"}"#
                : #"{"scope":"project","use":[1],"answer":""}"#
            return AsyncThrowingStream { $0.yield(.text(value)); $0.finish() }
        }
        try askPerson(a,b,"多久结束？")
        try await wait("插件创建的共享未被使用") { !a.isRunning }
        XCTAssertEqual(a.messages.last?.text,"最长八秒。")
        let logID = try XCTUnwrap(a.records.first?.id)
        let incoming = try manage("detail",["kind":"in","id":logID])
        XCTAssertEqual(incoming["material"] as? String, share.excerpt)
        XCTAssertEqual(incoming["person"] as? String, "甲")
        XCTAssertEqual(incoming["scope"] as? String, "本项目工作")
        XCTAssertEqual(incoming["answer"] as? String, "最长八秒。")
        XCTAssertEqual(incoming["catalog"] as? [String], ["等候时间"])
        let directory = try await api.run(.init(action:"status",workspace:"personal"))
        let publicText = String(decoding:try JSONSerialization.data(withJSONObject:directory),as:UTF8.self)
        for item in ["等候时间","八秒","内部记录","多久结束",code,share.id,"privateKey","BRO4-"] {
            XCTAssertFalse(publicText.contains(item))
        }
        var edit = fields
        edit["previous"] = share.id
        edit["member"] = a.team.settings?.memberID
        var bad = edit
        bad["excerpt"] = "不属于原文"
        XCTAssertThrowsError(try manage("share",bad))
        XCTAssertEqual(b.team.desk.shares.filter(\.active).map(\.id), [share.id])
        try manage("share",edit)
        XCTAssertThrowsError(try manage("share",edit))
        let narrowed = try XCTUnwrap(b.team.desk.shares.first(where:\.active))
        XCTAssertNotEqual(narrowed.id,share.id)
        XCTAssertEqual(narrowed.memberID,a.team.settings?.memberID)
        XCTAssertEqual(b.team.desk.shares.filter(\.active).count,1)
        try manage("revokeShare",["id":narrowed.id])
        XCTAssertFalse(b.team.desk.shares.contains(where:\.active))
        let entry = try manage("detail",["kind":"in","id":logID])
        XCTAssertEqual(entry["answer"] as? String,"最长八秒。")
        try manage("pause",["enabled":"true"])
        XCTAssertTrue(b.team.paused)
        b.team.leave()
        XCTAssertThrowsError(try manage("detail",["kind":"note","id":id]))
    }

    /// 可选的页面联调使用独立的回环团队。服务器由测试脚本持有，工作区从不复用实际数据库。
    func testIsolatedConsoleForBrowser() async throws {
        guard let folder = ProcessInfo.processInfo.environment["BRO_CONSOLE_PREVIEW"],
              folder.hasPrefix("/tmp/bro-test-"), !folder.contains("..") else { return }
        let path = URL(fileURLWithPath:folder, isDirectory:true)
        let flag = path.appendingPathComponent("preview")
        guard FileManager.default.fileExists(atPath:flag.path) else { return }
        let a = try client(), b = try client(), c = try client()
        if ProcessInfo.processInfo.environment["BRO_PREVIEW_NEARBY"] == "1" {
            try b.rememberCodex(true)
            let bridge = try CodexBridge(model:b, directory:path)
            defer { withExtendedLifetime(bridge) {} }
            a.team.loopbackOnly = false
            let suffix = UUID().uuidString.prefix(6)
            a.team.create(name:"虚构联调组-\(suffix)", project:"绘本借阅", displayName:"虚构管理员", broName:"小鹿", visibility:.listed)
            try await wait("未能启动虚构项目") { a.team.connected }
            defer { a.team.resetNetwork() }
            for _ in 0..<600 {
                guard FileManager.default.fileExists(atPath:flag.path) else { break }
                if let request = a.team.pending.first(where: { $0.code == b.team.joinCode && $0.name == "虚构乙" }),
                   b.team.applicantConfirmed && b.team.applyingTo?.teamID == a.team.settings?.teamID {
                    a.team.decide(request.id, approve:true)
                    try a.team.setVisibility(.hidden)
                }
                try await Task.sleep(for:.milliseconds(500))
            }
            return
        }
        a.team.create(name:"小熊绘本组", project:project, displayName:"苏禾")
        try await wait("无法启动虚构主机") { a.team.connected }
        try await join(a,b,name:"林澈")
        try await join(a,c,name:"叶初")
        try a.rememberCodex(true)
        b.team.publish(b.primary.id,enabled:true,projectScope:true)
        _ = try publishDocument(a)
        a.saveNote(.init(title:"页面体验检查",body:"归还按钮放在书名旁边。",project:project))
        a.transport = { prompt, _ in
            let value = prompt.contains("可借十七天")
                ? #"{"scope":"project","use":[],"answer":"借出的绘本请在十七天内归还。"}"#
                : #"{"scope":"project","use":[1],"answer":""}"#
            return AsyncThrowingStream { $0.yield(.text(value)); $0.finish() }
        }
        try askPerson(b,a,"借出去的书什么时候需要送回来？")
        try await wait("示例咨询未完成") { !b.isRunning }
        let bridge = try CodexBridge(model:a, directory:path)
        defer { withExtendedLifetime(bridge) {} }
        for _ in 0..<2400 {
            if !FileManager.default.fileExists(atPath:flag.path) { break }
            try await Task.sleep(for:.milliseconds(500))
        }
    }
}

extension TeamIntegrationTests {
    func testUpgradeKeepsExistingIdentityRolesAndRulesIndependentFromNewPolicy() async throws {
        let (host,peer) = try await pair()
        let id = try XCTUnwrap(host.team.settings)
        let pin = try XCTUnwrap(host.team.local?.pin)
        let members = try XCTUnwrap(host.team.local?.accounts)
        let port = try XCTUnwrap(host.team.local?.port)
        host.team.setAutoConsult(true)
        host.team.publish(host.primary.id,enabled:true)
        try await wait("主机角色未同步") { !peer.team.profiles.isEmpty }
        let rule = TeamAnswerRule(teamID:id.teamID, project:project,
            requesterID:try XCTUnwrap(peer.team.settings?.memberID),requesterName:"乙",
            role:host.primary,level:.published,topics:["旧代号"],source:nil,summary:"",
            answer:"旧版固定答复",expiresAt:Date().addingTimeInterval(300),quota:4)
        try host.team.desk.add(rule)
        peer.team.stop()
        host.team.stop()
        // 写回旧版不含新增字段的记录，模拟已被同事加入的 0.4 主机。
        XCTAssertTrue(host.team.change { $0.projectPolicy=nil; $0.projectRoles=nil })
        let after = try client(at:host.root)
        XCTAssertEqual(after.team.settings,id)
        XCTAssertTrue(after.team.local?.accounts == members)
        XCTAssertTrue(after.team.local?.pin == pin)
        XCTAssertEqual(after.team.local?.port,port)
        XCTAssertTrue(after.team.autoConsult)
        XCTAssertEqual(after.team.policy.work,.manual)
        XCTAssertFalse(after.managedByCodex)
        XCTAssertEqual(after.team.desk.rules.first?.id,rule.id)
        XCTAssertEqual(after.team.desk.rules.first?.used,0)
        XCTAssertFalse(after.team.usesProjectPolicy(after.primary.id))
        try after.rememberCodex(true)
        XCTAssertEqual(after.team.policy.work,.automatic)
        XCTAssertFalse(after.team.usesProjectPolicy(after.primary.id))
        XCTAssertEqual(after.team.published,[after.primary.id])
        after.team.start()
        try await wait("升级主机未恢复") { after.team.connected }
        peer.team.start()
        try await wait("升级后未复用成员身份") { peer.team.connected && peer.team.directoryProfiles.count == 2 }
        peer.team.ask(memberID:id.memberID,roleID:after.primary.id)
        peer.draft="旧代号"
        peer.send()
        try await wait("旧版授权未保留") { !peer.isRunning }
        XCTAssertEqual(peer.messages.last?.text,"旧版固定答复")
        XCTAssertEqual(after.team.desk.rules.first?.used,1)
        XCTAssertTrue(after.team.desk.shares.isEmpty)
        try after.team.setPolicy(.init(work:.review, personal:.ask))
        try after.rememberCodex(false)
        try after.rememberCodex(true)
        XCTAssertEqual(after.team.policy.work,.review)
        XCTAssertEqual(after.team.policy.personal,.ask)
    }

    func testNewlyPublishedRoleUsesPersonalProjectPolicy() async throws {
        let (a,b) = try await pair()
        b.team.publish(b.primary.id,enabled:false)
        try b.team.setPolicy(.init(work:.manual))
        b.team.publish(b.primary.id,enabled:true,projectScope:true)
        try await wait("角色设置未同步") {
            a.team.profiles.count == 1 && !a.team.canConsultAutomatically(a.team.profiles[0])
        }
        let role = try XCTUnwrap(a.team.profiles.first)
        try a.rememberCodex(true)
        a.team.setAutoConsult(true)
        let api = CodexService(model:a)
        await denied(api,query(role,"不可自动发送",mode:"auto"))
        XCTAssertTrue(b.team.desk.inbox.isEmpty)
        try b.team.setPolicy(ProjectPolicy())
        try await wait("未恢复自动回答") { a.team.canConsultAutomatically(role) }
        b.transport = { _, _ in AsyncThrowingStream { $0.yield(.text(#"{"scope":"project","use":[],"answer":"这是一条建议。"}"#));$0.finish() } }
        _ = try await api.run(query(role,"关于试点的建议",mode:"auto"))
        XCTAssertEqual(b.team.desk.inbox.first?.answer,"这是一条建议。")
        XCTAssertTrue(b.team.desk.rules.isEmpty)
    }
}
