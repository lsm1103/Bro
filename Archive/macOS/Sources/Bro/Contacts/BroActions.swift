import Foundation

extension BroDirectory {
    /// 用户点击的操作由两端共用，不向会话模型提供修改联系人、授权或更新设置的工具。
    func manage(_ op: String, _ fields: [String:String] = [:]) throws {
        guard enabled, let model else { throw BroError.message("请先进入个人工作区。") }
        let input = BroControl(op: op, fields: fields)
        let stale = BroError.message("状态已变化，请刷新后再试。")
        let project = fields["project"] ?? ""
        let id = input.id
        if op == "profile" {
            let display = try input.text("name", max: 24)
            let alias = try input.text("broName", max: 24)
            let listed = try input.flag("visible")
            guard TeamCheck.line(display, max: 24), TeamCheck.line(alias, max: 24) else {
                throw BroError.message("姓名和布洛名请分别填写 1 至 24 个字。")
            }
            if ready {
                try network.update(name: display, broName: alias, visible: listed)
            } else {
                guard error.isEmpty else { throw BroError.message(error) }
                try configure(name: display, alias: alias, visible: listed)
            }
            return
        }
        guard ready else { throw BroError.message("请先在「我的布洛」保存你的名字。") }
        switch op {
        case "network":
            let running = try input.flag()
            if running {
                try edit { $0.running = true }
                try connect()
            } else {
                try edit { $0.running = false }
                cancelPending()
                network.stop()
                model.team.resetNetwork()
            }
        case "pause":
            let value = try input.flag()
            try edit { $0.paused = value }
            if value { cancelPending() }
        case "makeCode": try network.makeCode()
        case "useCode": try network.useCode(input.text("code", max: 12))
        case "cancelCode": network.cancelCode()
        case "approveCode": try network.approveCode(id)
        case "bind":
            try network.requestBinding(id)
        case "confirm":
            try network.confirmBinding(id, code: input.text("code", max: 6))
        case "refuse": try network.rejectBinding(id)
        case "unbind": try network.unbind(id)
        case "personal":
            guard let field = BroField(rawValue: fields["kind"] ?? ""),
                  let scope = fields["audience"], ["none", "all", "selected"].contains(scope) else { throw stale }
            var grant = BroPersonalGrant()
            grant.audience = scope
            if !field.live {
                grant.value = try input.text("value", max: field == .knowledge ? 4000 : 1000, optional: scope == "none")
                guard grant.value.utf8.count <= 24_000 else { throw BroError.message("这段资料过长，请缩短后再保存。") }
            }
            if scope == "selected" {
                for selected in (fields["members"] ?? "").split(separator: ",").map(String.init) {
                    guard let key = network.bindingID(selected) else {
                        throw BroError.message("请让对方升级布洛并完成绑定，再设置个人权限。")
                    }
                    grant.recipients[selected] = key
                }
                guard !grant.recipients.isEmpty else { throw BroError.message("请选择至少一位已绑定的联系人。") }
            }
            try edit { $0.grants[field.rawValue] = grant }
            // 同一个联系人同时问了几次，或本人从共享授权页保存，也继续原来的咨询。
            let desk = model.team.desk
            for (key, step) in desk.setups where step.kind == field.rawValue {
                if allows(field, to: step.requester), network.bindingID(step.requester) == step.binding {
                    desk.resolveSetup(key, value: "saved")
                } else {
                    desk.updateSetup(key, grant: grant)
                }
            }
        case "invite":
            guard model.projects.contains(project), !project.isEmpty, network.bindingID(id) != nil else {
                throw BroError.message("请先选择本机项目和已绑定的联系人。旧版联系人需上线升级一次。")
            }
            let projectID: String
            if let p = self.project(named: project) {
                guard p.mine else { throw BroError.message("只有创建者可以邀请成员。") }
                if let revision = fields["revision"], revision != p.revision { throw stale }
                projectID = p.id
            } else {
                guard !protects(project), (fields["revision"] ?? "").isEmpty else { throw stale }
                projectID = try network.createProject(project).id
                guard self.project(named: project)?.id == projectID else { throw stale }
            }
            try network.invite(id, to: projectID)
        case "accept", "decline": try network.decideInvitation(id, accept: op == "accept")
        case "withdraw": try network.cancelInvitation(id)
        case "removeMember", "leaveProject", "stopProject":
            guard let p = self.project(named: project), p.revision == fields["revision"] else { throw stale }
            switch op {
            case "removeMember": try network.removeMember(id, from: p.id)
            case "leaveProject": try network.leaveProject(p.id)
            default: try network.stopProject(p.id)
            }
            model.team.desk.revalidate()
        case "auto", "policy":
            guard let p = self.project(named: project) else { throw stale }
            if let revision = fields["revision"], revision != p.revision { throw stale }
            if op == "auto" {
                let flag = try input.flag()
                try edit { $0.links[p.id]?.autoConsult = flag }
            } else {
                guard let work = ProjectPolicy.Work(rawValue: fields["work"] ?? ""),
                      let other = ProjectPolicy.Boundary(rawValue: fields["other"] ?? p.policy.other.rawValue),
                      let files = ProjectPolicy.Boundary(rawValue: fields["files"] ?? p.policy.files.rawValue),
                      let personal = ProjectPolicy.Boundary(rawValue: fields["personal"] ?? p.policy.personal.rawValue)
                else { throw stale }
                let description = try input.text("purpose", max: 600, optional: true)
                let value = ProjectPolicy(work: work, other: other, files: files, personal: personal, purpose: description)
                try edit { $0.links[p.id]?.policy = value }
                model.team.desk.revalidate()
            }
        case "share":
            guard let peer = fields["member"], !peer.isEmpty,
                  let doc = model.documents.first(where: { $0.id == id }), doc.project == project,
                  let p = self.project(named: project) else { throw stale }
            if let revision = fields["revision"], revision != p.revision { throw stale }
            let previous = fields["previous"] ?? ""
            try model.team.desk.share(documentID: id, version: input.text("version"),
                recipient: peer == "all" ? nil : peer, excerpt: input.text("excerpt", max: 12000),
                replacing: previous.isEmpty ? nil : previous)
        default: throw BroError.message("暂不支持该操作，请升级插件后重试。")
        }
        objectWillChange.send()
        model.objectWillChange.send()
    }
}
