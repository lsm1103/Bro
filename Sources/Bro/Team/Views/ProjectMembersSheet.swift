import SwiftUI

struct BroProjectsView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @Binding var editing: DeskEdit?
    @State private var search = ""

    private var incoming: [PeerInvitation] { bro.network.invitations.filter(\.incoming) }

    var body: some View {
        if let name = model.memberProject, model.projects.contains(name) {
            BroProjectDetail(bro: bro, name: name, editing: $editing).id(name)
        } else {
            BroPageBody {
                if model.isDemo { BroDemoNotice() }
                else { BroNetworkBanner(bro: bro) }
                if !incoming.isEmpty { invitations }
                if model.projects.count > 5 || !search.isEmpty {
                    DeskLibrarySearch(placeholder: "搜索项目或成员", text: $search)
                }
                let names = model.projects.filter(matches)
                if names.isEmpty {
                    if search.trimmed.isEmpty {
                        ContentUnavailableView {
                            Label("还没有项目", systemImage: "folder")
                        } description: {
                            Text("创建后可以邀请联系人。你也可以直接和联系人对话。")
                        } actions: {
                            Button("新建项目") { editing = .project(current: false) }
                        }.frame(minHeight: 222)
                    } else {
                        ContentUnavailableView("没有匹配的项目", systemImage: "magnifyingglass")
                    }
                } else {
                    let joined = Set(bro.projects.filter { !$0.mine }.map(\.name))
                    group("我创建的", names.filter { !joined.contains($0) })
                    group("我加入的", names.filter { joined.contains($0) })
                }
            }
        }
    }

    private var invitations: some View {
        VStack(alignment: .leading, spacing: 8) {
            BroSectionTitle("待确认邀请 · \(incoming.count)") {}
            Text("加入后，项目成员可以看到你的名字和布洛名，也可以直接问项目问题。个人资料和本机会话不会自动共享。")
                .teamCaption()
            ForEach(incoming) { item in
                HStack(spacing: 12) {
                    BroAvatar(name: item.person.name)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.project).fontWeight(.medium).lineLimit(2).help(item.project)
                        Text("\(item.person.name) 邀请你加入").teamCaption()
                    }
                    Spacer(minLength: 0)
                    Button("拒绝", role: .destructive) {
                        _ = model.perform { try bro.manage("decline", ["id": item.id]) }
                    }
                    Button("接受邀请") {
                        if model.perform({ try bro.manage("accept", ["id": item.id]) }) {
                            model.announce("已接受，和创建者连接后会出现在「我加入的」")
                        }
                    }.buttonStyle(TeamActionStyle())
                }.padding(.vertical, 4)
            }
        }.padding(16).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
    }

    private func matches(_ name: String) -> Bool {
        let term = search.trimmed
        return term.isEmpty || name.localizedStandardContains(term) ||
            bro.project(named: name)?.members.contains { $0.name.localizedStandardContains(term) } == true
    }

    @ViewBuilder private func group(_ title: String, _ names: [String]) -> some View {
        if !names.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                BroSectionTitle("\(title) · \(names.count)") {}
                ForEach(names, id: \.self) { name in
                    let project = bro.project(named: name)
                    let count = model.allSessions.filter { $0.project == name && !model.isPlaceholder($0) }.count
                    Button { model.memberProject = name } label: {
                        HStack(spacing: 13) {
                            Image(systemName: project == nil ? "folder" : "folder.badge.person.crop")
                                .font(.system(size: 19)).frame(width: 28).foregroundStyle(DeskPalette.soft)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: name).font(.system(size: 14, weight: .semibold))
                                    .lineLimit(1).help(name)
                                Text("\(scope(name, project)) · \(count) 条会话")
                                    .font(.system(size: 12)).foregroundStyle(DeskPalette.soft).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            if let project {
                                let pending = bro.network.invitations.filter { !$0.incoming && $0.projectID == project.id }
                                if !pending.isEmpty { TeamPill("\(pending.count) 人待确认") }
                                let others = project.members.filter { $0.id != bro.myID }
                                HStack(spacing: -5) {
                                    ForEach(others.prefix(3)) { member in
                                        BroAvatar(name: member.name, size: 26)
                                            .overlay(Circle().stroke(DeskPalette.paper, lineWidth: 1.5))
                                            .help(member.name)
                                    }
                                }
                            }
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(DeskPalette.dim)
                        }.padding(.horizontal, 7).padding(.vertical, 12)
                    }.buttonStyle(DeskButtonStyle()).teamDivider()
                }
            }
        }
    }

    private func scope(_ name: String, _ project: BroProject?) -> String {
        guard let project else { return bro.protects(name) ? "待同步" : "仅本机" }
        let owner = project.members.first { $0.id == project.ownerID }?.name
        if !project.mine, let owner { return "\(owner) 创建 · \(project.members.count) 人" }
        return "\(project.members.count) 位成员"
    }
}

private struct BroProjectDetail: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    let name: String
    @Binding var editing: DeskEdit?
    @State private var inviting = false
    @State private var removal: Removal?

    private struct Removal: Identifiable {
        let id = UUID()
        let project: BroProject
        var person: PeerPerson?
        var operation: String {
            if person != nil { return "removeMember" }
            return project.mine ? "stopProject" : "leaveProject"
        }
        var verb: String {
            if person != nil { return "移出项目" }
            return project.mine ? "停止项目协作" : "退出项目"
        }
        var subtitle: String {
            if let person {
                return "本机会立即停止与\(person.name)在「\(project.name)」中的问答。其他成员收到变更后生效，离线期间可能仍使用旧名单。其他项目和联系人关系保留。"
            }
            return (project.mine ? "「\(project.name)」的待处理邀请会撤回，其他成员收到通知后停止协作。只想临时离线时，关闭本机连接即可。" :
                    "你将退出「\(project.name)」，其他成员可以继续协作。") + "本机项目、会话和知识保留。"
        }
    }

    var body: some View {
        BroPageBody {
            Button { model.memberProject = nil } label: {
                Label("全部项目", systemImage: "chevron.left")
            }.buttonStyle(.plain).foregroundStyle(DeskPalette.soft)
            HStack(spacing: 10) {
                Text(verbatim: name).teamPageTitle().lineLimit(2).textSelection(.enabled)
                Spacer(minLength: 0)
                Button("新建会话") { model.newSession(project: name) }
                if !model.isDemo, bro.ready, bro.project(named: name)?.mine ?? !bro.protects(name) {
                    Button { inviting = true } label: { Label("邀请成员", systemImage: "person.badge.plus") }
                        .buttonStyle(TeamActionStyle())
                }
            }
            if !model.isDemo { BroNetworkBanner(bro: bro) }
            if let project = bro.project(named: name) {
                shared(project)
            } else {
                local
            }
        }
        .sheet(isPresented: $inviting) {
            ProjectInvitationSheet(bro: bro, name: name).environmentObject(model)
        }
        .alert(item: $removal) { action in
            Alert(title: Text("\(action.verb)？"), message: Text(action.subtitle),
                  primaryButton: .destructive(Text(action.verb)) {
                      _ = model.perform {
                          try bro.manage(action.operation, ["project": action.project.name,
                              "revision": action.project.revision, "id": action.person?.id ?? ""])
                      }
                  }, secondaryButton: .cancel(Text("取消")))
        }
    }

    @ViewBuilder private var local: some View {
        if model.isDemo { BroDemoNotice() }
        if bro.protects(name) {
            Text("原有的项目、成员和权限已保留。连接并同步完成后可以管理成员。").teamCaption()
            ForEach(model.team.participants(in: name)) { person in
                Label(person.name, systemImage: "person.crop.circle").foregroundStyle(DeskPalette.soft)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("仅本机").fontWeight(.semibold)
                Text("已有会话和知识保存在你的 Mac 上。发出邀请后，对方需要先确认。加入项目也只可使用你明确共享的资料。")
                    .teamCaption()
                if !model.isDemo, !bro.ready || bro.contacts.isEmpty {
                    Button(bro.ready ? "先绑定联系人" : "设置我的布洛") { model.page = bro.ready ? .team : .agents }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
            Button("删除本机项目…", role: .destructive) { editing = .deleteProject(name) }
        }
    }

    @ViewBuilder private func shared(_ project: BroProject) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            BroSectionTitle("项目成员 · \(project.members.count)") {
                Button("共享授权") { model.page = .grants }
            }
            Text("双方在线就能直接问项目问题，无需互加联系人。创建者离线时，其他成员仍可互问。").teamCaption()
            ForEach(project.members) { person in
                let me = person.id == bro.myID
                let online = me ? bro.network.running : bro.online(person.id, project: name)
                BroIdentityRow(person, online: online, detail: memberLabel(person, project), mine: me) {
                    if !me {
                        Button("问项目") { model.startChat(with: person.id, project: name) }
                            .accessibilityLabel("问\(person.name)项目问题")
                            .disabled(!online).help(online ? "直接向对方提问" : "暂时连不上对方的布洛，请检查对方是否在线和局域网连接")
                        if project.mine {
                            Menu {
                                Button("移出项目…", role: .destructive) { removal = Removal(project: project, person: person) }
                            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                                .menuIndicator(.hidden).menuStyle(.button).buttonStyle(DeskButtonStyle()).fixedSize()
                                .accessibilityLabel("管理成员\(person.name)")
                        }
                    }
                }
            }
        }
        let outgoing = bro.network.invitations.filter { !$0.incoming && $0.projectID == project.id }
        if !outgoing.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                BroSectionTitle("等待对方确认 · \(outgoing.count)") {}
                ForEach(outgoing) { invitation in
                    BroIdentityRow(invitation.person, detail: "已邀请，尚未加入") {
                        Button("撤回邀请", role: .destructive) {
                            _ = model.perform { try bro.manage("withdraw", ["id": invitation.id]) }
                        }
                    }
                }
            }
        }
        Toggle(isOn: Binding(get: { project.autoConsult }, set: { value in
            _ = model.perform {
                try bro.manage("auto", ["project": name, "revision": project.revision, "enabled": String(value)])
            }
        })) {
            VStack(alignment: .leading, spacing: 6) {
                Text("允许我的布洛自动咨询项目成员").fontWeight(.medium)
                Text("只发出需要对方回答的子问题。你可以在「读取记录」里核对内容。").teamCaption()
            }
        }.toggleStyle(.switch)
        Divider()
        Button(project.mine ? "停止项目协作…" : "退出项目…", role: .destructive) {
            removal = Removal(project: project)
        }
    }

    private func memberLabel(_ member: PeerPerson, _ project: BroProject) -> String {
        var parts = [member.broName]
        if member.id == project.ownerID { parts.append("创建者") }
        if member.id != bro.myID {
            parts.append(bro.contacts.contains { $0.id == member.id } ? "已绑定" : "项目成员")
        }
        return parts.joined(separator: " · ")
    }
}

struct ProjectInvitationSheet: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var bro: BroDirectory
    let name: String
    @State private var query = ""
    @State private var issue = ""
    @State private var expectedID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("邀请成员").teamPageTitle()
            Text("对方会收到「\(name)」的邀请。接受后才能看到成员、询问项目问题，并使用已授权给全体成员的知识。")
                .teamCaption()
            if !issue.isEmpty { TeamNotice(issue) { issue = "" } }
            if bro.contacts.isEmpty {
                ContentUnavailableView("还没有联系人", systemImage: "person.crop.circle.badge.plus")
            } else {
                DeskLibrarySearch(placeholder: "按姓名或布洛名搜索", text: $query)
                ScrollView {
                    let entries = bro.contacts.filter {
                        query.trimmed.isEmpty || $0.name.localizedStandardContains(query.trimmed) ||
                            $0.broName.localizedStandardContains(query.trimmed)
                    }
                    if entries.isEmpty { Text("没有匹配的联系人").teamCaption() }
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { person in
                            let project = bro.project(named: name)
                            BroIdentityRow(person, online: bro.online(person.id), detail: person.broName) {
                                if project?.members.contains(where: { $0.id == person.id }) == true {
                                    TeamPill("已加入", active: true)
                                } else if bro.network.invitations.contains(where: {
                                    !$0.incoming && $0.projectID == project?.id && $0.person.id == person.id
                                }) {
                                    TeamPill("待确认")
                                } else if bro.network.bindingID(person.id) == nil {
                                    TeamPill("等待对方升级")
                                } else {
                                    Button("发送邀请") { invite(person, project: project) }
                                        .accessibilityLabel("邀请\(person.name)加入\(name)")
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                Button("去绑定联系人") { dismiss(); model.page = .team }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22).frame(width: 480, height: 440)
        .onAppear { expectedID = bro.project(named: name)?.id }
    }

    private func invite(_ person: PeerPerson, project: BroProject?) {
        guard project?.id == expectedID, model.projects.contains(name) else {
            issue = "项目已变动，请重新打开邀请。"
            return
        }
        do {
            try bro.manage("invite", ["project": name, "id": person.id, "revision": project?.revision ?? ""])
            expectedID = bro.project(named: name)?.id
        } catch { issue = error.localizedDescription }
    }
}
