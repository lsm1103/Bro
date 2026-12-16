import SwiftUI

/// 只浏览同网内主动展示的布洛项目，用户点「申请加入」才建立连接。
struct TeamStartView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var team: TeamCoordinator
    @State private var action: Action?
    @State private var name = ""
    @State private var project = ""
    @State private var displayName = ""
    @State private var broName = ""
    @State private var visibility: GroupVisibility = .listed
    @State private var applying: LANService?
    @State private var work: ProjectPolicy.Work = .automatic
    @State private var invite = ""
    @State private var serviceID = ""
    @State private var manual = false
    @State private var address = ""

    enum Action { case create, join, nearby }

    init(team: TeamCoordinator, action: Action? = nil) {
        self.team = team
        self._action = State(initialValue: action)
    }

    var body: some View {
        content.onAppear {
            if let selected = model.memberProject, action == nil && !team.busy {
                project = selected
                model.memberProject = nil
                action = .create
                team.stopBrowsing()
            }
        }.onDisappear { if team.browsing { team.stopBrowsing() } }
    }

    @ViewBuilder private var content: some View {
        if !team.joinCode.isEmpty || team.busy {
            waiting
        } else if let action {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    DeskIconButton(name: "chevron.left", hint: "返回团队") {
                        team.stopBrowsing()
                        team.clearIssue()
                        invite = ""
                        serviceID = ""
                        applying = nil
                        self.action = nil
                    }
                    Text(action == .create ? "创建项目组" : action == .nearby ? "申请加入项目组" : "用邀请加入").teamPageTitle()
                }
                if action == .create { createFields }
                else if action == .nearby, let info = applying?.listing {
                    Label("\(info.project) · \(info.name)", systemImage: "network")
                    Text("提交后请与管理员核对六位号码。双方确认后才能查看成员。").teamCaption()
                    if !team.nearby.contains(where: { $0.id == applying?.id }) {
                        TeamNotice("这个项目已不在附近，请返回重新选择。")
                    }
                } else { joinFields }
                HStack {
                    Text("我的姓名").frame(width: 76, alignment: .leading)
                    TextField("在团队中显示的姓名", text: $displayName).accessibilityLabel("我的姓名")
                }
                HStack {
                    Text("布洛名字").frame(width: 76, alignment: .leading)
                    TextField(displayName.trimmed.isEmpty ? "选填，例如 小布" : "默认用「\(displayName.trimmed)的布洛」", text: $broName)
                        .accessibilityLabel("布洛名字")
                }
                Picker("同事问本项目工作时", selection: $work) {
                    ForEach(ProjectPolicy.Work.allCases) { Text($0.title).tag($0) }
                }.fixedSize()
                Text("其他项目、未共享文件和私人问题默认不答。AI 只使用本次问题和你共享的知识，调用模型可能产生用量。")
                    .teamCaption()
                if action == .join { serviceList }
                HStack(spacing: 12) {
                    if let warning { Text(warning).teamCaption() }
                    Spacer(minLength: 0)
                    Button(action == .create ? "创建并启动" : "申请加入") { submit(action) }
                        .buttonStyle(TeamActionStyle())
                        .disabled(!canSubmit)
                }
            }
            .font(.system(size: 13)).textFieldStyle(.roundedBorder).controlSize(.large)
            .frame(maxWidth: 600, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("附近的项目组").teamPageTitle()
                    Spacer()
                    Button(team.browsing ? "停止查找" : "重新查找") {
                        if team.browsing { team.stopBrowsing() } else { team.browse() }
                    }.controlSize(.small)
                }
                Text("选一个项目组，给你的布洛起个名字。入组后可在原来的对话里直接问同事。")
                    .teamCaption()
                if team.nearby.isEmpty {
                    Text(team.browsing ? "正在查找同一局域网内的项目组… 没找到时也可以用邀请加入。" : "已停止查找。")
                        .teamCaption().padding(.vertical, 8)
                }
                ForEach(team.nearby) { service in
                    if let item = service.listing {
                        choice(item.project, item.name + " · 申请加入", icon: "person.2") {
                            applying = service
                            action = .nearby
                        }
                    } else {
                        choice(service.name, "需要一次性邀请", icon: "lock") {
                            serviceID = service.id
                            action = .join
                        }
                    }
                }
            }
            .onAppear { if !team.browsing && team.nearby.isEmpty { team.browse() } }
            VStack(spacing: 4) {
                choice("用邀请加入", "适用于隐藏项目组，或本地网络不支持自动发现。", icon: "envelope") {
                    action = .join
                }
                choice("创建项目组", "这台 Mac 负责接收申请、管理成员和转发咨询。", icon: "server.rack") {
                    team.stopBrowsing()
                    project = model.memberProject ?? model.session.project
                    action = .create
                }
            }
            .padding(6)
            .overlay { RoundedRectangle(cornerRadius: 13).stroke(DeskPalette.divider, lineWidth: 1) }
            Text("加入需要双方确认，不会自动共享本机资料。启动布洛会恢复上次启用的连接，随时可在团队选项里停止。")
                .teamCaption()
        }
    }

    private func choice(_ title: String, _ subtitle: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: 18)).foregroundStyle(DeskPalette.soft)
                    .frame(width: 36, height: 36)
                    .background(DeskPalette.bubble, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(DeskPalette.ink)
                    Text(subtitle).teamCaption()
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
            }
            .padding(13).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(DeskButtonStyle())
    }

    private var createFields: some View {
        Group {
            Text("请使用可信的局域网。协作时请让这台 Mac 保持运行。")
                .teamCaption()
            HStack {
                Text("团队名称").frame(width: 76, alignment: .leading)
                TextField("如「产品研发组」", text: $name).accessibilityLabel("团队名称")
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("工作项目").frame(width: 76, alignment: .leading)
                    TextField("输入新项目名称或选择已有项目", text: $project).accessibilityLabel("工作项目")
                    if !model.projects.isEmpty {
                        Menu("已有项目") {
                            ForEach(model.projects, id: \.self) { item in
                                Button { project = item } label: { Text(verbatim: item) }
                            }
                        }.fixedSize()
                    }
                }
                Text("这是首个协作项目。其他项目可单独勾选成员，历史对话不会自动共享。")
                    .teamCaption().padding(.leading, 84)
            }
            Picker("附近可见", selection: $visibility) {
                ForEach(GroupVisibility.allCases, id: \.self) { Text($0.title).tag($0) }
            }.fixedSize()
            Text(visibility.detail).teamCaption()
        }
    }

    private var joinFields: some View {
        Group {
            Text("向管理员索取一次性邀请。发现只会列出公开的布洛团队，不会查找其他设备上的插件。")
                .teamCaption()
            HStack {
                Text("团队邀请").frame(width: 76, alignment: .leading)
                SecureField("完整粘贴来自管理员的邀请", text: $invite)
                    .accessibilityLabel("团队邀请")
            }
        }
    }

    private var selected: LANService? { team.nearby.first { $0.id == serviceID } }

    private var serviceList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("局域网内的团队").fontWeight(.medium)
                if team.browsing { ProgressView().controlSize(.mini).accessibilityLabel("正在查找团队") }
                Spacer()
                Button(team.browsing ? "停止查找" : "重新查找") {
                    if team.browsing { serviceID = ""; team.stopBrowsing() }
                    else { team.browse() }
                }
                .controlSize(.small)
            }
            if team.nearby.isEmpty {
                Text("没找到也可以用邀请中的地址连接。请检查两台 Mac 是否在同一网络，并允许布洛访问本地网络。").teamCaption()
            } else {
                ForEach(team.nearby, id: \.id) { service in
                    Button {
                        manual = false
                        serviceID = serviceID == service.id ? "" : service.id
                    } label: {
                        HStack {
                            Image(systemName: "network").frame(width: 22)
                            Text(verbatim: service.name).lineLimit(1)
                            Spacer()
                            Image(systemName: serviceID == service.id ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(serviceID == service.id ? DeskPalette.success : DeskPalette.dim)
                        }.frame(height: 33).padding(.horizontal, 9)
                    }
                    .buttonStyle(DeskButtonStyle(selected: serviceID == service.id))
                    .accessibilityAddTraits(serviceID == service.id ? .isSelected : [])
                }
            }
            Toggle("手动指定主机地址", isOn: $manual)
                .controlSize(.small).onChange(of: manual) { _, state in if state { serviceID = "" } }
            if manual {
                TextField("输入管理员提供的局域网 IP，端口沿用邀请中的设置", text: $address)
                    .accessibilityLabel("主机地址")
            } else {
                Text(selected == nil ? "使用邀请中的地址连接。" : "已选择发现的团队。连接时仍会核对邀请。").teamCaption()
            }
        }
        .padding(14).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 11))
        .onChange(of: team.nearby.map(\.id)) { _, ids in
            if !ids.contains(serviceID) { serviceID = "" }
        }
        .onDisappear {
            if team.browsing { team.stopBrowsing() }
        }
    }

    private var waiting: some View {
        VStack(spacing: 15) {
            if !team.joinCode.isEmpty {
                Image(systemName: "person.badge.clock").font(.system(size: 28)).foregroundStyle(DeskPalette.soft)
                Text(team.status).teamPageTitle()
                if let group = team.applyingTo { Text(verbatim: "\(group.project) · \(group.name)").teamCaption() }
                Text("请在两分钟内与管理员核对下方号码。").teamCaption()
                Text(verbatim: team.joinCode).font(.system(size: 30, weight: .medium, design: .monospaced))
                    .tracking(5).textSelection(.enabled).accessibilityLabel("核对码 \(team.joinCode)")
                if team.applyingTo != nil && !team.applicantConfirmed {
                    Button("号码一致，确认加入") { team.confirmApplication(code: team.joinCode) }
                        .buttonStyle(TeamActionStyle())
                }
                Button("取消申请") { team.stop() }
            } else {
                ProgressView().controlSize(.small)
                Text(team.status.isEmpty ? "正在连接团队…" : team.status).teamCaption()
                Button("取消") { team.stop() }
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 50)
    }

    private var warning: String? {
        if action == .create && name.trimmed.utf8.count > 63 {
            return "团队名称超过局域网广播限制，请缩短至 63 字节内。"
        }
        let entries = action == .create ? [("团队名称", name, 24), ("工作项目", project, 48)] : []
        for (title, value, limit) in entries + [("我的姓名", displayName, 24), ("布洛名字", broName, 24)] {
            if !value.trimmed.isEmpty && !TeamCheck.line(value.trimmed, max: limit) {
                return "\(title)须为一行，最多 \(limit) 字。"
            }
        }
        return nil
    }

    private var canSubmit: Bool {
        guard !team.busy, !displayName.trimmed.isEmpty, warning == nil else { return false }
        if action == .create { return !name.trimmed.isEmpty && !project.trimmed.isEmpty }
        if action == .nearby { return team.nearby.contains(where: { $0.id == applying?.id && $0.listing != nil }) }
        return !invite.trimmed.isEmpty && (!manual || !address.trimmed.isEmpty)
    }

    private func submit(_ action: Action) {
        guard canSubmit else { return }
        team.clearIssue()
        switch action {
        case .create:
            team.create(name: name.trimmed, project: project.trimmed, displayName: displayName.trimmed,
                        policy: .init(work: work), broName: broName.trimmed, visibility: visibility)
        case .nearby:
            if let applying {
                team.applyNearby(id: applying.id, displayName: displayName.trimmed, policy: .init(work: work), broName: broName.trimmed)
            }
        case .join:
            team.join(invite: invite.trimmed, displayName: displayName.trimmed,
                      service: manual ? nil : selected, address: manual ? address.trimmed : "",
                      policy: .init(work: work), broName: broName.trimmed)
        }
    }
}
