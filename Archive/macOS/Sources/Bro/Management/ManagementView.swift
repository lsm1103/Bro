import SwiftUI
import BroStorage
import BroACP

struct ManagementView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @Binding var editing: DeskEdit?
    @State private var memories = false
    @State private var knowledgeProject: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                switch model.page {
                case .agents:
                    MyBroView(bro: bro)
                case .team:
                    PeopleView(bro: bro)
                case .projects:
                    BroProjectsView(bro: bro, editing: $editing)
                case .knowledge:
                    KnowledgeView(project: $knowledgeProject)
                case .grants:
                    BroSharingView(bro: bro, desk: model.team.desk)
                case .audit:
                    if model.isDemo { AuditView() }
                    else { BroAuditView(desk: model.team.desk) }
                case .chat:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(model.page)
        }
        .sheet(isPresented:$memories) { CodexMemoryView(bro:bro,mode:.saved) }
        .onChange(of: model.page) { _, page in
            if page != .knowledge { knowledgeProject = nil }
        }
    }

    private var header: some View {
        HStack(spacing: 9) {
            DeskIconButton(name: "arrow.left", hint: "回到会话") { model.page = .chat }
            if model.sidebarVisible {
                Text(model.page.title).font(.system(size: 15, weight: .semibold))
            } else {
                Menu {
                    ForEach(Page.allCases.filter { $0 != .chat }, id: \.self) { page in
                        Button {
                            if page == .projects { model.memberProject = nil }
                            model.page = page
                        } label: { Label(page.title, systemImage: page.icon) }
                    }
                } label: { Text(model.page.title).font(.system(size: 15, weight: .semibold)) }
                    .menuStyle(.borderlessButton).fixedSize()
            }
            Spacer(minLength: 5)
            if model.isDemo {
                Label("离线演示", systemImage: "play.rectangle").font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
            } else if model.page == .team || model.page == .agents {
                BroNetworkStatus(bro: bro)
            } else if model.page == .audit || model.page == .grants {
                Label("仅你可见", systemImage: "lock").font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
            }
            if model.page == .knowledge {
                Button {
                    model.panel = .note(KnowledgeDocument(title: "", body: "", project: knowledgeProject ?? model.session.project))
                } label: { Label("新建文档", systemImage: "plus") }
                    .buttonStyle(TeamActionStyle())
            }
            if model.page == .projects {
                if !model.isDemo { Button("Codex 项目记忆") { memories = true } }
                Button { editing = .project(current: false) } label: {
                    Label("新建项目", systemImage: "plus")
                }.buttonStyle(TeamActionStyle())
            }
            DeskIconButton(name: "slider.horizontal.3", hint: "工作区设置") { model.showSettings() }
        }
        .padding(.leading, model.sidebarVisible ? 20 : 128)
        .padding(.trailing, 22).frame(height: 54)
        .teamDivider()
    }
}

private struct BroAuditView: View {
    @EnvironmentObject var model: WorkspaceModel
    @ObservedObject var desk: TeamAnswerDesk
    @State private var incoming = true

    var body: some View {
        VStack(spacing: 0) {
            Picker("读取范围", selection: $incoming) {
                Text(desk.pendingCount > 0 ? "别人问我 · \(desk.pendingCount) 待确认" : "别人问我").tag(true)
                Text("我发起的").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .frame(maxWidth: 760, alignment: .leading).padding(.horizontal, 28).padding(.top, 18)
            .frame(maxWidth: .infinity)
            if incoming {
                BroPageBody {
                    if let issue = desk.issue { TeamNotice(issue) }
                    TeamInboxView(team: model.team, desk: desk)
                }
            } else { AuditView() }
        }
        .onAppear { incoming = !desk.inbox.isEmpty || model.records.isEmpty }
    }
}

struct PanelContent: View {
    @EnvironmentObject var model: WorkspaceModel
    let panel: Panel
    var body: some View {
        switch panel {
        case .settings: PreferencesView()
        case .archived: ArchiveView()
        case .agent(let item): AgentEditor(agent: item)
        case .person: BroIdentityEditor(bro: model.bro)
        case .grant: GrantEditor()
        case .record(let id): ReadDetails(id: id)
        case .note(let document): NoteEditor(document: document)
        }
    }
}

private struct PreferencesView: View {
    @EnvironmentObject var model: WorkspaceModel
    @State private var confirm = false
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("工作区设置").font(.system(size: 17, weight: .semibold))
                Spacer()
                DeskIconButton(name: "xmark", hint: "关闭") { model.panel = nil }
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: model.isDemo ? "play.rectangle" : "laptopcomputer")
                    Text(model.isDemo ? "本机演示" : "我的工作区").font(.headline)
                    Spacer()
                    Button(model.isDemo ? "切换到我的工作区" : "进入离线演示") {
                        if model.isDemo || model.bro.network.running || model.team.settings != nil || model.team.busy { confirm = true }
                        else { model.switchWorkspace() }
                    }
                    .disabled(!model.tasks.isEmpty)
                }
                Text(model.isDemo
                     ? "当前使用示例人物和预设回复。对话不会调用外部模型，数据与真实工作区分开保存。"
                     : "会话和知识保存在本机。同事只能按授权提问并接收答复。使用模型时，适配器可能把内容发给服务商并产生用量。")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !model.tasks.isEmpty {
                    Text("请等待所有回复结束后再切换。").font(.caption).foregroundStyle(DeskPalette.warm)
                }
            }.padding(16).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Toggle("允许本机 Codex 连接", isOn: Binding(
                    get: { model.codexEnabled && model.codexConnectionIssue == nil },
                    set: { enabled in
                        if model.isDemo { model.allowCodex(enabled) }
                        else { _ = model.perform { try model.rememberCodex(enabled) } }
                    }
                )).disabled(model.codexConnectionIssue != nil)
                if !model.isDemo {
                    ForEach([ACPProvider.claude, .antigravity], id: \.rawValue) { host in
                        Toggle("允许本机 \(host.displayName) 连接", isOn: Binding(
                            get: { model.pluginAllowed(host) },
                            set: { enabled in _ = model.perform { try model.rememberPlugin(host, enabled: enabled) } }
                        )).disabled(model.codexConnectionIssue != nil)
                    }
                }
                Text(model.codexConnectionIssue ?? (model.isDemo
                     ? "演示插件只使用示例库。切换到个人工作区后需要单独允许连接。"
                     : "本机插件可查看目录并发起咨询。Codex 左栏还可以管理联系人、项目、共享和记录。关闭插件连接会保留原有绑定。仅安装可信的本机程序。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 10) {
                line("我的布洛", icon: "person.crop.circle", value: model.isDemo ? "离线演示" : model.bro.broName) { model.panel = nil; model.page = .agents }
                Divider()
                line("归档会话", icon: "archivebox", value: "\(model.allSessions.filter(\.archived).count) 条") { model.panel = .archived }
                Divider()
                line("打开数据目录", icon: "folder", value: "SQLite 与 Markdown") { NSWorkspace.shared.open(model.store.directory) }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("上下文与共享").font(.headline)
                Text("我的布洛可参考本会话最近六轮问答。你可以在项目详情里开启自动咨询，同事只收到本轮发给他的问题。")
                Text("自主咨询时，我的布洛可在本轮定向摘引观点。多人讨论时，本轮的公开发言互见。使用了单独授权资料的答复只回给你和我的布洛。")
                Text("适配器是本机运行的第三方程序。客户端会拒绝经 ACP 提交的文件、终端与工具申请，无法代替系统沙盒。只选择你信任的程序。")
            }
            .font(.callout).lineSpacing(3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("布洛  ·  内测版 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "开发版")")
                    .font(.caption).foregroundStyle(.tertiary)
                Spacer()
                Button("完成") { model.panel = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(26).frame(width: 552)
        .confirmationDialog(model.isDemo ? "切换到我的工作区？" : "进入离线演示？", isPresented: $confirm, titleVisibility: .visible) {
            Button("切换工作区") { model.switchWorkspace() }
            Button("取消", role: .cancel) {}
        } message: {
            Text(model.isDemo
                 ? "不会导入示例或扫描历史对话。已启用的联系人和项目连接将恢复，使用真实模型时可能产生用量。"
                 : "本机参与的咨询会中断。其他项目成员仍可互问。返回个人工作区后自动恢复已启用的连接。")
        }
    }

    private func line(_ title: String, icon: String, value: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 20)
                Text(title)
                Spacer()
                Text(value).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }.padding(5).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

private struct ArchiveView: View {
    @State private var deletion: ChatSession?
    @EnvironmentObject var model: WorkspaceModel
    var body: some View {
        let archived = model.allSessions.filter(\.archived)
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                DeskIconButton(name: "arrow.left", hint: "返回设置") { model.panel = .settings }
                Text("归档会话").font(.system(size: 17, weight: .semibold))
                Spacer()
                DeskIconButton(name: "xmark", hint: "关闭") { model.panel = nil }
            }
            if archived.isEmpty {
                ContentUnavailableView("还没有归档会话", systemImage: "archivebox")
            } else {
                ScrollView {
                    ForEach(archived) { item in
                        HStack {
                            Text(item.displayTitle).lineLimit(1)
                            Spacer()
                            Text(item.project.isEmpty ? "直接对话" : item.project).foregroundStyle(.secondary)
                            Button("恢复") { model.openSession(item.id) }
                            Button("删除…", role: .destructive) { deletion = item }
                        }.padding(7)
                    }
                }
            }
        }.padding(22).frame(width: 536, height: 372)
            .alert("删除归档会话？", isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
                   presenting: deletion) { item in
                Button("删除", role: .destructive) { model.deleteSession(item.id) }
                Button("取消", role: .cancel) {}
            } message: { item in
                Text("将删除「\(item.displayTitle)」及其消息并撤销来源授权，保留已保存的知识和读取记录。删除后无法恢复。")
            }
    }
}
