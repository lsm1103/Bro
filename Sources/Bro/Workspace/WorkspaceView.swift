import SwiftUI

struct WorkspaceView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var editing: DeskEdit?
    @State private var focusTicket = 0

    var body: some View {
        HStack(spacing: 0) {
            if model.sidebarVisible {
                DeskSidebar(bro: model.bro, desk: model.team.desk, editing: $editing)
                    .frame(width: 236)
                Rectangle().fill(DeskPalette.divider).frame(width: 1)
            }
            ZStack(alignment: .topLeading) {
                if model.page == .chat {
                    chat
                } else {
                    ManagementView(bro: model.bro, editing: $editing)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if !model.sidebarVisible {
                    DeskIconButton(name: "sidebar.left", hint: "显示侧栏") {
                        model.sidebarVisible = true
                    }
                    .padding(.leading, 84)
                    .padding(.top, 12)
                }
            }
            .background(DeskPalette.paper)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 860, minHeight: 600)
        .sheet(item: $editing) { request in
            DeskEditSheet(request: request)
                .environmentObject(model)
        }
        .sheet(isPresented: $model.searchVisible) {
            DeskSearchSheet().environmentObject(model)
        }
        .onChange(of: model.session.id) { _, _ in focusTicket += 1 }
        .onChange(of: model.page) { _, page in
            if page == .chat { focusTicket += 1 }
        }
        .onChange(of: model.searchVisible) { _, visible in
            if !visible { focusTicket += 1 }
        }
        .onChange(of: editing?.id) { _, id in
            if id == nil { focusTicket += 1 }
        }
        .onChange(of: model.inspectorVisible) { _, isOpen in
            if !isOpen { focusTicket += 1 }
        }
    }

    private var chat: some View {
        GeometryReader { area in
            let panel = InspectorLayout(available: area.size.width, sidebar: model.sidebarVisible)
            ZStack(alignment: .trailing) {
                VStack(spacing: 0) {
                    DeskSessionHeader(editing: $editing, focusTicket: $focusTicket)
                    if model.messages.isEmpty && !model.isRunning {
                        DeskWelcome(focusTicket: $focusTicket, editing: $editing)
                    } else {
                        DeskTranscript().id(model.session.id)
                    }
                    DeskComposer(focusTicket: $focusTicket).id(model.session.id)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .disabled(model.inspectorVisible && panel.floating)
                .padding(.trailing, model.inspectorVisible && !panel.floating ? panel.width : 0)
                if model.inspectorVisible {
                    if panel.floating {
                        Color.black.opacity(0.08).contentShape(Rectangle()).onTapGesture {
                            model.inspectorVisible = false
                        }
                    }
                    SessionInspector()
                        .frame(width: panel.width)
                        .background(DeskPalette.paper)
                        .overlay(alignment: .leading) { Rectangle().fill(DeskPalette.divider).frame(width: 1) }
                        .shadow(color: .black.opacity(panel.floating ? 0.09 : 0), radius: 12, x: -5)
                        .onExitCommand { model.inspectorVisible = false }
                }
            }
        }
    }
}

private extension WorkspaceModel {
    var visibleParticipants: [AgentProfile] {
        guard bro.enabled else { return participants }
        var seen = Set<String>()
        return participants.filter {
            ($0.isRemote || $0.id == primary.id) && seen.insert($0.id).inserted
        }
    }
}

private struct DeskSessionHeader: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Binding var editing: DeskEdit?
    @Binding var focusTicket: Int
    @State private var showPeople = false

    var body: some View {
        HStack(spacing: 6) {
            Text(model.session.displayTitle)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DeskPalette.ink)
                .lineLimit(1)
                .help(model.session.displayTitle)
                .onTapGesture(count: 2) { if !model.isPlaceholder(model.session) { editing = .rename(model.session) } }

            Menu {
                DeskSessionActions(session: model.session, editing: $editing)
            } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 28)
                    .foregroundStyle(DeskPalette.soft)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(DeskButtonStyle())
            .fixedSize()
            .opacity(model.isPlaceholder(model.session) ? 0 : 1)
            .disabled(model.isPlaceholder(model.session))
            .accessibilityHidden(model.isPlaceholder(model.session))
            .help("会话选项")
            .accessibilityLabel("会话选项")

            Spacer(minLength: 10)

            HStack(spacing: 2) {
                Button { showPeople = true } label: {
                    HStack(spacing: 8) {
                        DeskFaces(people: model.visibleParticipants)
                        Text("\(model.visibleParticipants.count) 位参与者")
                            .font(.system(size: 12))
                        Image(systemName: "chevron.down").font(.system(size: 10))
                    }
                    .foregroundStyle(DeskPalette.soft)
                    .padding(.horizontal, 7).frame(height: 32)
                }
                .buttonStyle(DeskButtonStyle())
                .help("查看参与者")
                DeskIconButton(name: "person.badge.plus", hint: "添加参与者") {
                    showPeople = true
                }
            }
            .fixedSize()
            .popover(isPresented: $showPeople, arrowEdge: .bottom) {
                DeskParticipants(showParticipants: true, isPresented: $showPeople)
                    .environmentObject(model)
            }
            .onChange(of: showPeople) { _, isOpen in
                if !isOpen { focusTicket += 1 }
            }
            Rectangle().fill(DeskPalette.divider).frame(width: 1, height: 17)
            Button { model.toggleInspector() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 14))
                    Text("布洛").font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(model.inspectorVisible ? DeskPalette.ink : DeskPalette.soft)
                .padding(.horizontal, 9).frame(height: 30)
            }
            .buttonStyle(DeskButtonStyle(selected: model.inspectorVisible))
            .fixedSize()
            .help("查看本次协作  ⌥⌘I")
            .accessibilityLabel(model.inspectorVisible ? "关闭布洛协作分栏" : "打开布洛协作分栏")
        }
        .padding(.leading, model.sidebarVisible ? 22 : 128)
        .padding(.trailing, 17)
        .frame(height: 54)
    }
}

struct DeskParticipants: View {
    @EnvironmentObject private var model: WorkspaceModel
    var showParticipants: Bool
    @Binding var isPresented: Bool
    @State private var query = ""

    private var directory: [AgentProfile] {
        guard model.bro.enabled else { return model.availableAgents }
        return [model.primary] + model.bro.roles(in: model.session.project)
    }

    private var roster: [AgentProfile] {
        let known = Set(model.visibleParticipants.map(\.id))
        let all = showParticipants
            ? model.visibleParticipants + directory.filter { !known.contains($0.id) }
            : directory
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return all.filter { search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(showParticipants ? "会话参与者" : "本轮问谁")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("完成") { isPresented = false }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
            }
            Text("选一位直接提问，选多位一起讨论。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if directory.count > 6 {
                TextField("搜索联系人或项目成员", text: $query)
                    .textFieldStyle(.roundedBorder)
            }
            Divider()
            if roster.isEmpty {
                Text("暂无匹配的联系人或项目成员").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 55)
            } else {
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(roster) { profile in
                            member(profile)
                        }
                    }
                }
                .frame(height: min(CGFloat(roster.count) * 51, 302))
            }
            Divider()
            HStack {
                if let project = model.bro.project(named: model.session.project) {
                    Button("查看项目成员") {
                        isPresented = false
                        model.openMembers(for: project.name)
                    }.buttonStyle(.link)
                } else {
                    Button("查看联系人") {
                        isPresented = false
                        model.page = .team
                    }.buttonStyle(.link)
                }
                Spacer()
                Text(model.targets.isEmpty ? model.mode.title : "本轮已选 \(model.targets.count) 位")
                    .foregroundStyle(.secondary)
            }.font(.system(size: 12))
        }
        .padding(16)
        .frame(width: 335)
    }

    private func member(_ profile: AgentProfile) -> some View {
        let selected = model.targets.contains { $0.id == profile.id }
        let present = model.visibleParticipants.contains { $0.id == profile.id }
        let primary = profile.id == model.primary.id
        return HStack(spacing: 2) {
            Button {
                model.toggleTarget(profile.id)
            } label: {
                HStack(spacing: 9) {
                    DeskAvatar(agent: profile, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.isMine ? "我的布洛" : profile.name).fontWeight(.medium).lineLimit(1)
                        Text(profile.isMine && model.bro.ready ? model.bro.broName : profile.role).font(.system(size: 12))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 3)
                    if !profile.enabled {
                        Text(profile.isRemote ? "已离线" : "已停用").font(.caption).foregroundStyle(.secondary)
                    } else if selected {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                    } else if showParticipants && present {
                        Text(primary ? "主持" : "已参与").font(.caption).foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "plus.circle").foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 49)
            }
            .buttonStyle(DeskButtonStyle(selected: selected))
            .disabled(!profile.enabled)
            .help(selected ? "取消选择 \(profile.label)" : "选择 \(profile.label)")
            if showParticipants && present && !primary {
                DeskIconButton(name: "minus.circle", hint: "移出会话", size: 14, side: 24) {
                    model.removeParticipant(profile.id)
                }
            }
        }
    }
}

private struct DeskWelcome: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Binding var focusTicket: Int
    @Binding var editing: DeskEdit?

    private var title: String {
        guard model.targets.count == 1, let person = model.targets.first else { return "这次想一起解决什么？" }
        return "想问\(person.isMine ? "我的布洛" : person.name)什么？"
    }

    private var examples: [String] {
        if model.isDemo && model.session.project == "练习系统" {
            return ["和产品、后端一起确认交卷超时方案", "请测试补一组弱网交卷验收用例", "找设计确认答题卡的收起时机"]
        }
        if model.targets.count == 1 && model.targets.first?.isMine == false && model.session.project.isEmpty {
            return ["你擅长解决哪些问题？", "你那边现在几点了？", "你的电脑适合运行本地模型吗？"]
        }
        return ["帮我梳理这个需求的实现步骤和风险", "请一起评审这个方案还能怎么改进", "帮我整理一份可执行的验收清单"]
    }

    var body: some View {
        VStack(spacing: 17) {
            Text(title).lineLimit(2).multilineTextAlignment(.center)
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(DeskPalette.ink)
            DeskProjectMenu(editing: $editing)
            if model.bro.enabled && !model.bro.ready {
                Button { model.page = .team } label: {
                    Label("设置我的布洛，发现附近的人", systemImage: "person.badge.plus")
                }.buttonStyle(.link).font(.system(size: 13))
            }
            VStack(alignment: .leading, spacing: 3) {
                ForEach(examples, id: \.self) { prompt in
                    Button {
                        model.draft = model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? prompt : model.draft + "\n" + prompt
                        focusTicket += 1
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.system(size: 13))
                            Text(prompt).font(.system(size: 13))
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(DeskPalette.soft)
                        .padding(.horizontal, 11)
                        .frame(minHeight: 34)
                    }
                    .buttonStyle(DeskButtonStyle())
                }
            }
            .frame(maxWidth: 352)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct DeskProjectMenu: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Binding var editing: DeskEdit?

    var body: some View {
        Menu {
            if !model.isDemo {
                Button {
                    model.setProject("")
                } label: {
                    if model.session.project.isEmpty { Label("不指定项目", systemImage: "checkmark") }
                    else { Text("不指定项目") }
                }
                Divider()
            }
            ForEach(model.projects, id: \.self) { project in
                Button {
                    model.setProject(project)
                } label: {
                    if model.session.project == project {
                        Label(project, systemImage: "checkmark")
                    } else {
                        Text(project)
                    }
                }
            }
            Divider()
            Button("新建项目…") { editing = .project(current: true) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: model.session.project.isEmpty ? "bubble.left.and.bubble.right" : "folder")
                Text(model.session.project.isEmpty ? "不指定项目" : model.session.project).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 10))
            }
            .font(.system(size: 12))
            .foregroundStyle(DeskPalette.soft)
            .padding(.horizontal, 7)
            .frame(height: 25)
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(DeskButtonStyle())
        .frame(maxWidth: 290)
        .help("选择工作项目")
    }
}
