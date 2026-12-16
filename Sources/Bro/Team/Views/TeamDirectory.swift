import AppKit
import SwiftUI

struct TeamDirectory: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var team: TeamCoordinator
    let identity: TeamIdentity
    @Binding var area: TeamArea
    @State private var confirmation: Decision?
    @State private var editingName = false
    @State private var customName = ""
    @State private var assignments: [String: String] = [:]

    private enum Decision: Identifiable {
        case admit(TeamJoinRequest, String), remove(TeamMember), leave, stop, auto
        var id: String {
            switch self {
            case .admit(let request, _): "add." + request.id
            case .remove(let member): "remove." + member.id
            case .stop: "stop"
            case .leave: "leave"
            case .auto: "auto"
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: identity.name).teamPageTitle().lineLimit(1).help(identity.name)
                    Text("\(identity.displayName)（\(identity.isHost ? "管理员" : "成员")）· \(team.projects.count) 个协作项目")
                        .font(.system(size: 12.5)).foregroundStyle(DeskPalette.soft).lineLimit(2)
                }
                Spacer(minLength: 0)
                if !team.connected {
                    Button(identity.isHost ? "启动团队服务" : "重新连接") { team.start() }
                        .buttonStyle(TeamActionStyle()).disabled(team.busy)
                } else if identity.isHost && team.invite.isEmpty && team.pending.isEmpty {
                    Button { team.makeInvite() } label: { Label("邀请同事", systemImage: "person.badge.plus") }
                        .buttonStyle(TeamActionStyle()).disabled(team.busy)
                }
                actions
            }
            if identity.isHost && team.connected {
                if !team.pending.isEmpty { requests }
                if !team.invite.isEmpty { TeamInviteView(team: team) }
                HStack(spacing: 8) {
                    Image(systemName: "server.rack")
                    Text("本机托管")
                    if !team.endpoint.isEmpty {
                        Text(verbatim: team.endpoint).textSelection(.enabled).lineLimit(1).help(team.endpoint)
                    }
                    Spacer(minLength: 0)
                    Text("退出布洛或合盖会断开").fixedSize()
                }
                .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                if team.endpoint.hasPrefix("127.0.0.1:") {
                    TeamNotice("未找到可用的局域网 IPv4 地址。请同事在加入页选择发现的团队，或手动填写本机的局域网地址。")
                }
            } else if !team.connected {
                Text(identity.isHost ? "服务启动后，同事可用一次性邀请申请加入。" : "请确认管理员的 Mac 正在运行布洛，并与这台 Mac 连接同一局域网。")
                    .teamCaption()
            }
            preferences
            roster
            if team.connected && !model.managedProject.isEmpty {
                Toggle(isOn: Binding(get: { team.automaticallyConsults(model.managedProject) }, set: { enabled in
                    if enabled { confirmation = .auto } else { team.setAutoConsult(false, project: model.managedProject) }
                })) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("允许「\(model.managedProject)」自动咨询项目成员").font(.system(size: 13.5, weight: .medium))
                        Text(team.automaticallyConsults(model.managedProject)
                             ? "当前 AI 可以将拆出的子问题发给同事。可在「读取记录」核对外发内容。"
                             : "当前只在你点名时联系同事。点名后仍由你在原会话发送问题。")
                            .teamCaption()
                    }
                }
                .toggleStyle(.switch).controlSize(.small)
                .padding(.top, 3)
            }
        }.alert(item: $confirmation, content: dialog)
    }

    private var actions: some View {
        Menu {
            if team.connected || team.busy || team.local?.resume == true {
                Button(identity.isHost ? "停止团队服务" : "断开连接") { confirmation = .stop }
            }
            Button(identity.isHost ? "解散团队…" : "退出团队…", role: .destructive) { confirmation = .leave }
        } label: {
            Image(systemName: "ellipsis").frame(width: 30, height: 29).contentShape(Rectangle())
        }
        .menuIndicator(.hidden).menuStyle(.button).buttonStyle(DeskButtonStyle()).fixedSize()
        .accessibilityLabel("团队选项").help("团队选项")
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("我的布洛", systemImage: "person.crop.circle")
                if editingName {
                    TextField("选填，最多 24 字", text: $customName).textFieldStyle(.roundedBorder)
                    Button("取消") { editingName = false }
                    Button("保存") {
                        do { try team.setBroName(customName.trimmed); editingName = false }
                        catch { team.issue = error.localizedDescription }
                    }
                } else {
                    Text(verbatim: team.broName).foregroundStyle(DeskPalette.soft)
                    Spacer()
                    Button("改名") { customName = team.local?.broName ?? ""; editingName = true }
                }
            }
            if identity.isHost {
                Picker("附近可见", selection: Binding(get: { team.visibility }, set: { value in
                    do { try team.setVisibility(value) }
                    catch { team.issue = error.localizedDescription }
                })) {
                    ForEach(GroupVisibility.allCases, id: \.self) { Text($0.title).tag($0) }
                }.fixedSize()
                Text(team.visibility.detail).teamCaption()
            }
        }.padding(14).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
    }

    private var requests: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("申请加入", systemImage: "person.badge.clock")
                .font(.system(size: 14, weight: .semibold))
            Text("请通过可信渠道和同事核对姓名与六位号码，一致后再通过。").teamCaption()
            ForEach(team.pending, id: \.id) { request in
                let original = team.projects.first { $0.id == identity.teamID }?.id ?? ""
                let selected = request.canChooseProject ? assignments[request.id] ?? (team.projects.count == 1 ? original : "") : original
                HStack(spacing: 14) {
                    Text(verbatim: request.name).fontWeight(.medium).lineLimit(1).help(request.name)
                    Text(verbatim: request.code).font(.system(size: 16, weight: .medium, design: .monospaced)).tracking(2)
                    Spacer(minLength: 0)
                    Button("拒绝") { team.decide(request.id, approve: false) }
                    if request.approved { Text("等待对方确认").teamCaption() }
                    else { Button("核对并通过") { confirmation = .admit(request, selected) }.buttonStyle(TeamActionStyle()) }
                }
                if request.canChooseProject {
                    Picker("通过后", selection: Binding(get: { selected }, set: { assignments[request.id] = $0 })) {
                        Text("仅加入团队").tag("")
                        ForEach(team.projects) { group in Text(group.name).tag(group.id) }
                    }.frame(maxWidth: 320, alignment: .leading)
                } else if !original.isEmpty {
                    Text("申请加入「\(identity.project)」").teamCaption()
                }
            }
        }
        .padding(14).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
    }

    private var roster: some View {
        let group = team.project(model.managedProject)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                TeamProjectPicker(team: team, allowLocal: true)
                if let group {
                    Text("\(group.memberIDs.count) 位成员").teamCaption()
                    Spacer()
                    Button(identity.isHost ? "管理项目成员" : "查看项目成员") { model.openMembers(for: group.name) }
                    Button("我的共享") { area = .sharing }
                } else {
                    Text(identity.isHost ? "选择一个本机项目，勾选同事开始协作。" : "等待管理员添加你到项目。").teamCaption()
                    Spacer()
                }
            }.padding(.bottom, 18)
            HStack {
                Text(team.members.isEmpty ? "团队成员" : "团队成员 · \(team.members.count)")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("仅同一项目的成员可互相提问").teamCaption()
            }.padding(.bottom, 12).teamDivider()
            ForEach(team.members, id: \.id) { member in
                let participant = team.participants(in: model.managedProject).first { $0.id == member.id }
                memberRow(participant ?? member, joined: participant != nil).padding(.vertical, 15).teamDivider()
            }
            if team.members.isEmpty {
                Text("连接后可查看成员与已发布的角色。").teamCaption()
                    .padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading).teamDivider()
            }
        }
    }

    private func memberRow(_ member: TeamMember, joined: Bool) -> some View {
        let mine = member.id == identity.memberID
        let online = member.online && team.connected
        let disabled = !online || member.paused
        return HStack(alignment: .top, spacing: 11) {
            Text(String(member.name.prefix(1))).font(.system(size: 15, weight: .medium))
                .foregroundStyle(mine ? DeskPalette.onButton : DeskPalette.blue.1)
                .frame(width: 32, height: 32)
                .background(mine ? DeskPalette.button : DeskPalette.blue.0, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Text(verbatim: member.name).font(.system(size: 14, weight: .semibold))
                        .lineLimit(1).help(member.name)
                    if mine { TeamPill("我") }
                    if member.isHost { TeamPill("管理员") }
                    TeamPill(!online ? "离线" : member.paused ? "暂停接收" : "在线", active: !disabled)
                    Spacer(minLength: 0)
                    if identity.isHost && !mine && team.connected {
                        Button("从团队移除") { confirmation = .remove(member) }
                            .buttonStyle(.plain).foregroundStyle(DeskPalette.dim)
                            .accessibilityLabel("移除\(member.name)")
                    }
                }.frame(minHeight: 24)
                if !joined {
                    Text("未加入当前项目").teamCaption()
                } else if member.roles.isEmpty {
                    Text(online ? "对方暂无提问入口，请确认两边都已更新布洛。" : "\(member.broName) · 对方上线后可提问。")
                        .teamCaption()
                }
                ForEach(joined ? member.roles : [], id: \.id) { role in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: role.isContact ? member.broName + " · 项目问答" : role.role).font(.system(size: 13, weight: .medium))
                                .lineLimit(1).help(role.role)
                            if !role.summary.isEmpty {
                                Text(verbatim: role.summary).font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                                    .lineLimit(2).help(role.summary)
                            }
                        }
                        Spacer(minLength: 0)
                        if !mine {
                            Button { team.ask(memberID: member.id, roleID: role.id, project: model.managedProject) } label: {
                                Label("点名提问", systemImage: "at")
                            }
                            .disabled(disabled)
                            .help(disabled ? "对方暂时无法接收咨询" : "回到「\(model.managedProject)」会话，选中该角色，不会立即发送")
                            .accessibilityLabel("向\(member.name)的\(role.role)提问")
                        }
                    }
                }
            }
        }
    }

    private func dialog(_ choice: Decision) -> Alert {
        let cancel = Alert.Button.cancel(Text("取消"))
        switch choice {
        case .admit(let request, let projectID):
            let project = team.projects.first { $0.id == projectID }
            let scope = project.map { "通过后加入「\($0.name)」，可提问并使用该项目已共享给全组的知识。" }
                ?? "通过后仅加入团队，之后可在项目里勾选这位同事。"
            return Alert(
                title: Text("确认「\(request.name)」的号码是 \(request.code)？"),
                message: Text(scope),
                primaryButton: .default(Text("已核对，通过")) { team.decide(request.id, approve: true, projectID: projectID) },
                secondaryButton: cancel)
        case .remove(let member):
            return Alert(
                title: Text("从整个团队移除「\(member.name)」？"),
                message: Text("该成员将退出全部协作项目，原配对和相关授权会撤销。只想移出一个项目时，请使用「管理项目成员」。"),
                primaryButton: .destructive(Text("移除")) { team.remove(member.id) }, secondaryButton: cancel)
        case .stop:
            let title = identity.isHost ? "停止团队服务" : "断开连接"
            return Alert(title: Text("\(title)？"),
                         message: Text(identity.isHost ? "团队成员会断开连接，进行中的咨询会中断。稍后可重新启动。" : "进行中的咨询会中断。稍后可重新连接。"),
                         primaryButton: .default(Text(title)) { team.stop() }, secondaryButton: cancel)
        case .leave:
            let title = identity.isHost ? "解散团队" : "退出团队"
            return Alert(title: Text("\(title)「\(identity.name)」？"),
                         message: Text(identity.isHost
                            ? "原成员将无法再连接此团队。个人资料和本机收到的咨询记录会保留。"
                            : "这台 Mac 将忘记团队连接，再次加入需要新邀请。个人资料和本机记录会保留。"),
                         primaryButton: .destructive(Text(title)) { team.leave() }, secondaryButton: cancel)
        case .auto:
            return Alert(
                title: Text("允许「\(model.managedProject)」自动咨询团队？"),
                message: Text("仅向同事发送 AI 拆出的子问题。子问题可能包含项目细节。请在「读取记录」核对实际发出的内容。"),
                primaryButton: .default(Text("允许自动咨询")) { team.setAutoConsult(true, project: model.managedProject) },
                secondaryButton: cancel)
        }
    }
}

private struct TeamInviteView: View {
    @ObservedObject var team: TeamCoordinator
    @State private var copied = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { clock in
            let active = (team.inviteExpiry ?? .distantPast) > clock.date
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Text("一次性邀请").font(.system(size: 14, weight: .semibold))
                        if active, let expiry = team.inviteExpiry {
                            Text(expiry, style: .timer).monospacedDigit()
                            Text("后过期")
                        } else { Text("已过期").foregroundStyle(DeskPalette.warm) }
                    }
                    Text("请私下交给要邀请的同事。收到申请后，双方还需核对号码。").teamCaption()
                }
                Spacer(minLength: 0)
                Button("作废") { team.cancelInvite() }.buttonStyle(.plain)
                if active {
                    Button(copied ? "已复制邀请" : "复制邀请") { copy() }.buttonStyle(TeamActionStyle())
                } else {
                    Button("重新生成") { team.makeInvite() }.buttonStyle(TeamActionStyle())
                }
            }
            .padding(14).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 11))
        }
        .onChange(of: team.invite) { _, _ in copied = false }
    }

    private func copy() {
        guard let currentInvite = team.invitationForClipboard() else { return }
        let board = NSPasteboard.general
        let item = NSPasteboardItem()
        item.setString(currentInvite, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        item.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        board.clearContents()
        copied = board.writeObjects([item])
    }
}
