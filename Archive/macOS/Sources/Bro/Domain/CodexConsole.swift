import AppKit
import BroStorage
import BroACP

/// 私有组件的本机管理通道。普通模型工具没有这些参数，也不会获得授权标识。
struct BroControl: Codable {
    var op: String
    var context: String?
    var fields: [String: String] = [:]

    func text(_ field: String, max: Int = 128, optional: Bool = false) throws -> String {
        let value = (fields[field] ?? "").trimmed
        guard (optional || !value.isEmpty), value.count <= max, !value.contains("\0") else {
            throw BroError.message("请检查必填项和字数限制。")
        }
        return value
    }
    func flag(_ key: String = "enabled") throws -> Bool {
        guard let v = fields[key], let value = Bool(v) else { throw BroError.message("请选择开关状态。") }
        return value
    }
    var id: String { fields["id"] ?? "" }
}

extension CodexService {
    var consoleContext: String {
        if model.bro.enabled { return model.codexControlID + ".8." + model.bro.myID }
        return model.codexControlID + "." + (model.team.settings?.teamID ?? "none")
    }
    var staleConsole: BroError { .message("状态已变化，请刷新布洛页面后重试。") }

    func manage(_ input: BroControl, expected: String?) throws -> Output {
        guard input.fields.count <= 18, input.fields.allSatisfy({ $0.key.count <= 40 && $0.value.utf8.count <= 48_000 }) else {
            throw BroError.message("请缩短输入内容。")
        }
        let workspace = model.isDemo ? "demo" : "personal"
        if input.op == "connect" {
            guard expected == nil || workspace == expected else { throw staleConsole }
            if !model.managedByCodex { try requestAccess() }
            return ["pending": model.codexManagementRequested, "managed": model.managedByCodex]
        }
        if input.op == "state" {
            guard model.managedByCodex else {
                return ["managed": false, "pending": model.codexManagementRequested, "workspace": workspace,
                        "consoleVersion": model.usesBro ? 8 : 5, "roles": [Output]()]
            }
            return consoleState()
        }
        guard model.managedByCodex, expected == "personal", input.context == consoleContext else { throw staleConsole }
        if model.bro.enabled, input.op == "update", input.fields == ["kind": "editing"] {
            model.updates.noteEditing()
            return ["received":true]
        }
        if input.op == "detail" { return try detail(input) }
        if input.op == "disconnect" {
            try model.rememberCodex(false)
            return ["managed": false, "workspace": "personal", "consoleVersion": model.usesBro ? 8 : 5, "roles": [Output]()]
        }
        guard model.panel == nil else { throw BroError.message("请先完成布洛客户端中正在编辑的内容。") }
        if model.bro.enabled {
            if try handleSetup(input) { return consoleState() }
            switch input.op {
            case "project", "saveNote", "deleteNote", "index": try editLocal(input)
            case "revokeShare", "revokeRule", "revokeLocal", "reply", "reject": try editSharing(input)
            case "update": try model.updates.manage(input.fields)
            default: try model.bro.manage(input.op, input.fields)
            }
            return consoleState()
        }
        switch input.op {
        case "project", "saveNote", "deleteNote", "agent", "index":
            try editLocal(input)
        case "share", "revokeShare", "revokeRule", "revokeLocal", "reply", "reject":
            try editSharing(input)
        default: try changeTeam(input)
        }
        return consoleState()
    }

    private func requestAccess() throws {
        guard !model.codexManagementRequested else { revealWorkspaceWindow(); return }
        guard model.tasks.isEmpty, model.panel == nil, model.codexConnectionIssue == nil else {
            throw BroError.message("请先完成布洛中的编辑或运行中的任务。")
        }
        model.codexManagementRequested = true
        let wasDemo = model.isDemo
        let token = model.codexControlID
        revealWorkspaceWindow()
        // 不阻塞插件的请求，也不从远端指令静默打开个人工作区。
        DispatchQueue.main.async { [weak model] in
            guard let model else { return }
            defer { model.codexManagementRequested = false }
            guard token == model.codexControlID else { return }
            let alert = NSAlert()
            alert.messageText = "允许 Codex 里的布洛管理你的工作区？"
            alert.informativeText = (wasDemo ? "将从演示切换到我的工作区。" : "") +
                "同一系统用户下的本机程序可管理布洛的联系人、项目、知识、共享和记录。对话里的 AI 只收到目录及其咨询结果。首次连接后，项目问题默认由你的布洛直接回答，可能产生模型用量。个人资料默认不共享，可随时调整。"
            alert.addButton(withTitle: "允许并记住")
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            guard alert.runModal() == .alertFirstButtonReturn, token == model.codexControlID,
                  model.tasks.isEmpty, model.panel == nil else { return }
            if model.isDemo { model.switchWorkspace() }
            guard !model.isDemo else { return }
            if model.perform({ try model.rememberCodex(true) }) { model.announce("已连接，可以回到 Codex 使用布洛。") }
        }
    }

    private func changeTeam(_ input: BroControl) throws {
        let team = model.team
        let id = input.id
        let admin = team.hostReady
        team.clearIssue()
        func initialPolicy() throws -> ProjectPolicy {
            guard let work = ProjectPolicy.Work(rawValue: input.fields["work"] ?? "automatic") else { throw staleConsole }
            return ProjectPolicy(work: work)
        }
        func chosenName() throws -> String { try input.text("broName", max: 24, optional: true) }
        func scope() throws -> String {
            let name = input.fields["project"] ?? team.defaultProject
            guard let group = team.project(name), input.fields["revision"].map({ $0 == group.revision }) ?? true
            else { throw staleConsole }
            return name
        }
        switch input.op {
        case "create":
            guard team.local == nil, !team.busy,
                  let visibility = GroupVisibility(rawValue: input.fields["visibility"] ?? "invitation") else { throw staleConsole }
            team.create(name: try input.text("name", max: 24), project: try input.text("project", max: 48),
                        displayName: try input.text("display", max: 24), policy: try initialPolicy(),
                        broName: try chosenName(), visibility: visibility)
        case "projectMembers":
            let name = try input.text("project", max: 48)
            let version = try input.text("revision", max: 40, optional: true)
            let raw = try input.text("members", max: 600, optional: true)
            let ids = raw.isEmpty ? [] : raw.components(separatedBy: ",")
            guard admin, try input.flag("confirmed"), input.fields["revision"] != nil,
                  input.fields["members"] != nil, Set(ids).count == ids.count,
                  ids.allSatisfy({ UUID(uuidString: $0) != nil }) else { throw staleConsole }
            try team.setMembers(Set(ids), in: name, revision: version.isEmpty ? nil : version)
        case "stopProject":
            guard admin, try input.flag("confirmed") else { throw staleConsole }
            try team.setMembers([], in: input.text("project", max: 48),
                                revision: input.text("revision", max: 40), ending: true)
        case "leaveProject":
            guard try input.flag("confirmed") else { throw staleConsole }
            try team.leaveProject(scope(), revision: input.text("revision", max: 40))
        case "visibility":
            guard id == team.settings?.teamID, team.settings?.isHost == true,
                  let visibility = GroupVisibility(rawValue: try input.text("visibility")) else { throw staleConsole }
            try team.setVisibility(visibility)
        case "broName":
            guard id == team.settings?.memberID else { throw staleConsole }
            try team.setBroName(try chosenName())
        case "applyNearby":
            guard team.local == nil, !team.busy else { throw staleConsole }
            team.applyNearby(id: id, displayName: try input.text("display", max: 24),
                             policy: try initialPolicy(), broName: try chosenName())
        case "confirmNearby":
            guard team.local == nil, team.busy, team.applyingTo?.selectionID == id else { throw staleConsole }
            team.confirmApplication(code: try input.text("code", max: 6))
        case "discover":
            guard team.local == nil else { throw staleConsole }
            if try input.flag() { team.browse() } else { team.stopBrowsing() }
        case "join":
            guard team.local == nil, !team.busy else { throw staleConsole }
            let service = team.nearby.first { $0.id == id || $0.name == id }
            guard id.isEmpty || service != nil else { throw staleConsole }
            let name = try input.text("display", max: 24)
            // 邀请从本机剪贴板直接进入客户端，不经模型、组件参数或聊天输入框。
            guard let invite = NSPasteboard.general.string(forType: .string), invite.trimmed.hasPrefix("BRO4-") else {
                throw BroError.message("请先复制管理员发来的完整布洛邀请，再点申请。")
            }
            team.join(invite: invite, displayName: name, service: service,
                      address: try input.text("address", max: 280, optional: true), policy: try initialPolicy(),
                      broName: try chosenName())
        case "cancelJoin":
            guard team.settings == nil, team.busy else { throw staleConsole }
            team.resetNetwork()
            team.status = ""
        case "copyInvite":
            guard admin, let currentInvite = team.invitationForClipboard() else { throw staleConsole }
            let board = NSPasteboard.general
            let item = NSPasteboardItem()
            item.setString(currentInvite, forType: .string)
            item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
            item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
            board.clearContents()
            guard board.writeObjects([item]) else { throw BroError.message("无法写入剪贴板。") }
        case "cancelInvite":
            guard admin else { throw staleConsole }
            team.cancelInvite()
        case "decide":
            guard admin, let request = team.pending.first(where: { $0.id == id }) else { throw staleConsole }
            let approve = try input.flag()
            if approve, input.fields["code"] != request.code { throw BroError.message("核对号码不一致，请联系申请人。") }
            let choice = input.fields["groupID"]
            if approve, let choice {
                guard request.canChooseProject, choice.isEmpty || team.projects.contains(where: { $0.id == choice }) else {
                    throw staleConsole
                }
            }
            team.decide(id, approve: approve, projectID: choice)
        case "remove":
            guard admin, team.members.contains(where: { !$0.isHost && $0.id == id }),
                  try input.flag("confirmed") else { throw staleConsole }
            team.remove(id)
        case "leave":
            guard let identity = team.settings, identity.teamID == id,
                  input.fields["confirmation"] == identity.name, team.waiting.isEmpty, team.desk.pendingCount == 0 else {
                throw BroError.message("请结束待处理咨询并输入完整团队名称。")
            }
            team.leave()
        case "network":
            guard team.local != nil else { throw staleConsole }
            if try input.flag() { team.start() } else { team.stop() }
        case "pause":
            guard team.local != nil else { throw staleConsole }
            team.setPaused(try input.flag())
        case "auto":
            guard team.local != nil else { throw staleConsole }
            team.setAutoConsult(try input.flag(), project: try scope())
        case "policy":
            guard let work = ProjectPolicy.Work(rawValue: try input.text("work")),
                  let other = ProjectPolicy.Boundary(rawValue: try input.text("other")),
                  let files = ProjectPolicy.Boundary(rawValue: try input.text("files")),
                  let personal = ProjectPolicy.Boundary(rawValue: try input.text("personal")) else { throw staleConsole }
            try team.setPolicy(.init(work: work, other: other, files: files, personal: personal,
                                     purpose: try input.text("purpose", max: 600, optional: true)), project: try scope())
        case "publish":
            guard team.local != nil, let role = model.agents.first(where: { $0.isMine && $0.id == id }),
                  String(role.revision) == input.fields["version"] else { throw staleConsole }
            team.publish(id, enabled: try input.flag(), projectScope: true, project: try scope())
        default: throw BroError.message("当前版本不支持这项管理操作。")
        }
        if !team.issue.isEmpty { throw BroError.message(team.issue) }
    }
}


extension CodexService {
    func handleSetup(_ input: BroControl) throws -> Bool {
        let desk = model.team.desk
        if let step = desk.setups[input.id], ["personal", "reply", "reject"].contains(input.op) {
            guard desk.inbox.contains(where: { $0.id == input.id && $0.expiresAt > Date() }),
                  !model.bro.paused else { throw staleConsole }
            var value: String?
            if input.op == "personal" {
                guard let field = BroField(rawValue: step.kind), input.fields["kind"] == step.kind,
                      step.original == model.bro.settings.grants[step.kind],
                      step.binding == model.bro.network.bindingID(step.requester),
                      Set((input.fields["members"] ?? "").split(separator: ",").map(String.init)) ==
                        model.bro.recipients(field).union([step.requester]),
                      input.fields["audience"] == "selected",
                      field.live || model.bro.recipients(field).isEmpty || input.fields["value"] == step.original?.value
                else { throw staleConsole }
                try model.bro.manage("personal", input.fields)
                return true
            } else if input.op == "reply" {
                guard ["folder", "confirm"].contains(step.kind), input.fields["kind"] == step.kind else { throw staleConsole }
                value = step.kind == "folder" ? try input.text("body", max: 12000) : try input.text("answer", max: 2000)
            }
            desk.resolveSetup(input.id, value: value)
            return true
        }
        if input.op == "personal", !input.id.isEmpty { throw staleConsole }
        return false
    }

    func createLocalProject(_ input: BroControl) throws {
        let value = try input.text("project", max: 48)
        guard TeamCheck.line(value, max: 48) else { throw BroError.message("请输入单行项目名。") }
        if !model.projects.contains(value) {
            try model.store.put(ProjectRecord(name: value), in: .projects, id: value)
            model.projects.append(value)
        }
    }

    private func editLocal(_ input: BroControl) throws {
        let fields = input.fields
        let id = input.id
        switch input.op {
        case "project":
            try createLocalProject(input)
        case "index":
            try model.store.rebuildIndex()
            try model.synchronizeDocuments()
        case "saveNote", "deleteNote":
            var doc: KnowledgeDocument
            if !id.isEmpty {
                guard let stored = try model.store.document(id: id),
                      TeamSharedAnswer.version(of: stored) == fields["version"] else { throw staleConsole }
                doc = stored
            } else {
                let project = try input.text("project", max: 48, optional: model.bro.enabled)
                guard model.projects.contains(project) || (model.bro.enabled && project.isEmpty) else { throw staleConsole }
                doc = KnowledgeDocument(title: "", body: "", project: project)
            }
            if input.op == "deleteNote" {
                guard !id.isEmpty, try input.flag("confirmed") else { throw staleConsole }
                try model.store.deleteDocument(doc)
            } else {
                doc.title = try input.text("title", max: 128)
                guard TeamCheck.line(doc.title, max: 128) else { throw BroError.message("请输入一行标题。") }
                doc.body = try input.text("body", max: 12000)
                try model.store.saveDocument(doc)
            }
            try model.synchronizeDocuments()
        case "agent":
            guard model.tasks.isEmpty else { throw BroError.message("请等运行中的会话结束后再编辑。") }
            let roleName = try input.text("title", max: 48)
            let summary = try input.text("summary", max: 240, optional: true)
            guard TeamCheck.line(roleName, max: 48), summary.isEmpty || TeamCheck.line(summary, max: 240),
                  let provider = ACPProvider(rawValue: try input.text("provider")) else {
                throw BroError.message("请使用单行角色名称、简介和支持的模型。")
            }
            var agent: AgentProfile
            if id.isEmpty { agent = AgentProfile.create(for: FirstRun.owner, provider: provider) }
            else {
                guard let value = model.agents.first(where: { $0.id == id && $0.isMine }),
                      String(value.revision) == fields["version"] else { throw staleConsole }
                agent = value
            }
            agent.role = roleName
            agent.summary = summary
            if agent.provider != provider {
                agent.provider = provider
                agent.configuration = provider.configuration
            }
            if fields["soul"] != nil { agent.soul = try input.text("soul", max: 5000, optional: true) }
            if fields["skills"] != nil { agent.skills = try input.text("skills", max: 600, optional: true).keywords }
            agent.enabled = try input.flag()
            let primary = try input.flag("primary")
            guard agent.enabled || (!primary && agent.id != model.primary.id) else {
                throw BroError.message("请先将其他启用中的角色设为主助手。")
            }
            model.saveAgent(agent, asPrimary: primary)
            guard let updated = model.agents.first(where: { $0.id == agent.id }),
                  updated.role == agent.role, updated.summary == agent.summary, updated.provider == agent.provider,
                  updated.soul == agent.soul, updated.skills == agent.skills, updated.enabled == agent.enabled,
                  !primary || model.primary.id == agent.id else {
                throw BroError.message("角色保存失败，请在客户端核对。")
            }
        default: throw staleConsole
        }
    }

    private func editSharing(_ input: BroControl) throws {
        let team = model.team
        let desk = team.desk
        let key = input.id
        switch input.op {
        case "share":
            let peer = input.fields["member"] ?? ""
            guard !peer.isEmpty else { throw BroError.message("请明确选择共享范围。") }
            let previous = input.fields["previous"] ?? ""
            try desk.share(documentID: key, version: try input.text("version"), recipient: peer == "all" ? nil : peer,
                           excerpt: try input.text("excerpt", max: 12000), replacing: previous.isEmpty ? nil : previous)
        case "revokeShare":
            guard desk.shares.contains(where: { $0.id == key && $0.active }) else { throw staleConsole }
            desk.revokeShare(key)
        case "revokeRule":
            guard desk.rules.contains(where: { $0.id == key && $0.revokedAt == nil }) else { throw staleConsole }
            desk.revoke(key)
        case "revokeLocal":
            guard model.grants.contains(where: { $0.id == key && $0.active }) else { throw staleConsole }
            model.revoke(ids: [key])
            guard !model.grants.contains(where: { $0.id == key && $0.active }) else { throw staleConsole }
        case "reply", "reject":
            guard let item = desk.inbox.first(where: { $0.id == key }), item.canReview,
                  item.teamID == (model.bro.enabled ? model.bro.project(named: item.project)?.authority : team.settings?.teamID) else {
                throw BroError.message("咨询已结束。请刷新读取记录。")
            }
            if input.op == "reject" { desk.reject(key) }
            else { try desk.approve(key, text: input.text("answer", max: 2000)) }
        default: throw staleConsole
        }
        if let issue = desk.issue { throw BroError.message(issue) }
    }
}
