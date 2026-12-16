import SwiftUI

struct ProjectMembersSheet: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var team: TeamCoordinator
    let request: MemberEditorRequest
    @State private var selection: Set<String>
    @State private var warning: String?
    @State private var confirm = false

    init(team: TeamCoordinator, request: MemberEditorRequest) {
        self.team = team
        self.request = request
        _selection = State(initialValue: (request.original?.memberIDs ?? []).subtracting([team.settings?.memberID ?? ""]))
    }

    private var admin: Bool { team.settings?.isHost == true }
    private var stale: Bool {
        team.settings?.teamID != request.teamID || team.project(request.project) != request.original ||
        !model.projects.contains(request.project)
    }
    private var others: [TeamMember] {
        team.members.filter { member in
            member.id != team.settings?.memberID && (admin || request.original?.includes(member.id) == true)
        }
    }
    private var changed: Bool {
        selection != (request.original?.memberIDs ?? []).subtracting([team.settings?.memberID ?? ""])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "person.2").font(.system(size: 18))
                    .frame(width: 38, height: 38).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.project).font(.system(size: 17, weight: .semibold)).lineLimit(2)
                    Text("\(team.settings?.name ?? "") · 项目成员").teamCaption()
                }
                Spacer()
                DeskIconButton(name: "xmark", hint: "关闭") { dismiss() }
            }
            if admin {
                Text("勾选团队同事加入这个项目。成员可以互相提问，使用本项目已授权给全组的知识。历史会话和私人文件不会自动共享。")
                    .teamCaption().fixedSize(horizontal: false, vertical: true)
            } else if request.original == nil {
                Text("这是你的本机项目。只有团队管理员能在团队中创建协作项目并添加成员。").teamCaption()
            }
            if admin || request.original != nil {
                VStack(spacing: 0) {
                    HStack {
                        Image(systemName: "checkmark.square.fill").foregroundStyle(.secondary)
                        Text(team.settings?.displayName ?? "").lineLimit(1)
                        TeamPill("我")
                        Spacer()
                        Text(admin ? "管理员" : "已加入").teamCaption()
                    }.padding(12)
                    if !others.isEmpty {
                        Divider()
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(others) { member in
                                    HStack(spacing: 8) {
                                        if admin {
                                            Toggle(isOn: Binding(get: { selection.contains(member.id) }, set: { enabled in
                                                if enabled { selection.insert(member.id) } else { selection.remove(member.id) }
                                            })) {
                                                Text(verbatim: member.name).lineLimit(1)
                                            }.toggleStyle(.checkbox).disabled(!team.connected || stale)
                                        } else { Text(verbatim: member.name).lineLimit(1) }
                                        Text(verbatim: member.broName).lineLimit(1).teamCaption()
                                        Spacer()
                                        let online = member.online && team.connected
                                        TeamPill(online ? "在线" : "离线", active: online)
                                    }
                                    .padding(.horizontal, 12).frame(height: 40)
                                }
                            }
                        }.frame(height: min(202, CGFloat(others.count) * 40))
                    } else if admin {
                        Divider()
                        Text("团队暂时只有你。先邀请同事加入团队，再来这里勾选。")
                            .teamCaption().padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 10))
            }
            if stale {
                Text("项目成员已变化，请关闭后重新打开。").foregroundStyle(DeskPalette.warm)
            } else if let warning {
                Text(warning).foregroundStyle(DeskPalette.warm)
            } else if !team.connected {
                Text("团队连接已断开，恢复连接后再管理成员。").teamCaption()
            } else if admin && !others.isEmpty {
                Text("离线同事将在重连时同步。取消勾选只会移出本项目，其他项目不变。")
                    .teamCaption().fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if request.original != nil {
                    Button(admin ? "停止项目协作…" : "退出项目…", role: .destructive) { confirm = true }
                        .disabled(stale || !team.connected || (!admin && team.local?.projects == nil))
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if admin && others.isEmpty {
                    Button("前往团队") { dismiss(); model.page = .team }
                } else if admin {
                    Button("保存成员") { save(ending: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(stale || !team.hostReady || !changed)
                }
            }
        }
        .padding(24).frame(width: 480)
        .alert(admin ? "停止「\(request.project)」的项目协作？" : "退出「\(request.project)」？", isPresented: $confirm) {
            Button(admin ? "停止项目协作" : "确认退出", role: .destructive) { save(ending: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(admin ? "所有成员将停止在这个项目中互相咨询，相关项目授权将失效。每个人的本机会话、团队身份和其他项目保留。" :
                     "你在本项目中的协作和共享将停止。本机会话、团队身份和其他项目保留。")
        }
    }

    private func save(ending: Bool) {
        guard !stale else { return }
        do {
            if admin {
                try team.setMembers(ending ? [] : selection, in: request.project,
                                    revision: request.original?.revision, ending: ending)
                model.announce(ending ? "已停止这个项目的协作" : "已更新「\(request.project)」的项目成员")
            } else if let prior = request.original, ending {
                try team.leaveProject(request.project, revision: prior.revision)
                model.announce("已向团队主机申请退出这个项目")
            } else { return }
            dismiss()
        } catch { warning = error.localizedDescription }
    }
}

struct TeamProjectPicker: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var team: TeamCoordinator
    var allowLocal = false

    var body: some View {
        Menu {
            ForEach(team.projects) { group in
                Button {
                    model.memberProject = group.name
                } label: {
                    if group.name == model.managedProject { Label(group.name, systemImage: "checkmark") }
                    else { Text(verbatim: group.name) }
                }
            }
            if allowLocal && team.settings?.isHost == true {
                let local = model.projects.filter { team.project($0) == nil }
                if !local.isEmpty {
                    Section("从本机项目添加成员") {
                        ForEach(local, id: \.self) { name in
                            Button { model.openMembers(for: name) } label: { Label(name, systemImage: "person.badge.plus") }
                        }
                    }
                }
            }
        } label: {
            Label(model.managedProject.isEmpty ? "选择项目" : model.managedProject, systemImage: "folder")
                .lineLimit(1)
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 210)
        .accessibilityLabel("选择协作项目")
    }
}
