import SwiftUI
import BroStorage
import BroACP

struct ManagementView: View {
    @EnvironmentObject var model: WorkspaceModel
    @State private var teamArea: TeamArea = .members
    @State private var showingLocal = false
    private var teamTab: Bool {
        !model.isDemo && (model.page == .grants || model.page == .audit) &&
        (model.team.settings != nil || (model.page == .audit ? !model.team.desk.inbox.isEmpty : !model.team.desk.rules.isEmpty))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                DeskIconButton(name: "arrow.left", hint: "回到会话") { model.page = .chat }
                Text("布洛").font(.system(size: 15, weight: .semibold))
                Spacer()
                if model.page == .team {
                    if model.isDemo {
                        Label("离线演示", systemImage: "play.rectangle")
                            .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                    } else {
                        TeamNetworkStatus(team: model.team)
                    }
                } else if model.page == .audit || (teamTab && !showingLocal) {
                    Label("仅你可见", systemImage: "lock").font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                } else {
                    Button(action: add) {
                        Label(actionTitle, systemImage: "plus")
                            .font(.system(size: 12.5, weight: .medium))
                            .padding(.vertical, 7).padding(.horizontal, 12)
                            .foregroundStyle(DeskPalette.onButton)
                            .background(DeskPalette.button, in: RoundedRectangle(cornerRadius: 9))
                    }.buttonStyle(.plain)
                }
            }
            .padding(.leading, model.sidebarVisible ? 20 : 128)
            .padding(.trailing, 24).frame(height: 54)
            HStack(spacing: 4) {
                ForEach(Page.allCases.filter { $0 != .chat }, id: \.self) { page in
                    let selected = page == model.page
                    Button { model.page = page } label: {
                        Label(page.title, systemImage: page.icon)
                            .font(.system(size: 13, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? DeskPalette.ink : DeskPalette.soft)
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 10).frame(height: 32)
                    }
                    .buttonStyle(DeskButtonStyle(selected: selected))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 25)
            .padding(.bottom, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(DeskPalette.divider).frame(height: 1) }
            if teamTab {
                Picker("范围", selection: $showingLocal) {
                    Text(model.page == .audit ? "别人问我" : "团队共享").tag(false)
                    Text(model.page == .audit ? "我发起的" : "本机角色授权").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    .frame(maxWidth: 760, alignment: .leading).padding(.horizontal, 28).padding(.top, 18)
                    .frame(maxWidth: .infinity)
            }
            Group {
                switch model.page {
                case .agents: AgentsView()
                case .team:
                    if model.isDemo {
                        LocalMembersView()
                    } else {
                        TeamView(team: model.team, desk: model.team.desk, area: $teamArea)
                    }
                case .knowledge: KnowledgeView()
                case .grants, .audit:
                    if teamTab && !showingLocal {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 20) {
                                if let issue = model.team.desk.issue { TeamNotice(issue) }
                                if model.page == .grants { TeamSharingView(team: model.team, desk: model.team.desk) }
                                else { TeamInboxView(team: model.team, desk: model.team.desk) }
                            }
                            .frame(maxWidth: 760, alignment: .leading)
                            .padding(.horizontal, 28).padding(.top, 21).padding(.bottom, 32)
                            .frame(maxWidth: .infinity)
                        }.id(model.page)
                    } else if model.page == .grants { GrantsView() }
                    else { AuditView() }
                case .chat: EmptyView()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: model.page) { old, page in
            showingLocal = false
            if old == .team && page != .team { teamArea = .members }
        }
        .onChange(of: model.isDemo) { _, _ in teamArea = .members }
    }

    private var actionTitle: String {
        switch model.page {
        case .agents: "新建 Agent"
        case .knowledge: "新建文档"
        case .grants: "新建本机授权"
        default: ""
        }
    }

    private func add() {
        switch model.page {
        case .agents: model.panel = .agent(.create(for: FirstRun.owner, provider: model.primary.provider))
        case .knowledge: model.panel = .note(KnowledgeDocument(title: "", body: "", project: model.session.project))
        case .grants:
            model.refreshNotes()
            if model.errorMessage == nil { model.panel = .grant }
        default: break
        }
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
        case .person: PersonEditor()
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
                        if model.isDemo || model.team.settings != nil || model.team.busy { confirm = true }
                        else { model.switchWorkspace() }
                    }
                    .disabled(!model.tasks.isEmpty)
                }
                Text(model.isDemo
                     ? "当前使用示例人物和预设回复。对话不会调用外部模型，数据与真实工作区分开保存。"
                     : "本机保存会话和知识。局域网团队按授权交换问题与答复。使用模型时，适配器可能把内容发给服务商并产生用量。")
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
                     : "本机插件可查看目录并发起咨询。Codex 左栏还可以管理团队、知识、共享和记录。关闭插件连接保留团队配对。仅安装可信的本机程序。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 10) {
                line("我的 Agent", icon: "cpu", value: model.primary.role) { model.panel = nil; model.page = .agents }
                Divider()
                line("归档会话", icon: "archivebox", value: "\(model.allSessions.filter(\.archived).count) 条") { model.panel = .archived }
                Divider()
                line("打开数据目录", icon: "folder", value: "SQLite 与 Markdown") { NSWorkspace.shared.open(model.store.directory) }
            }
            VStack(alignment: .leading, spacing: 7) {
                Text("上下文与共享").font(.headline)
                Text("主 Agent 可参考本会话最近六轮问答。同事只收到本轮发给他的问题。可在「局域网团队」单独开启本项目的自动咨询。")
                Text("自主咨询时，主 Agent 可在本轮定向摘引观点。多人讨论时，本轮的公开发言互见。使用了单独授权资料的答复只回给你和主 Agent。")
                Text("适配器是本机运行的第三方程序。客户端会拒绝经 ACP 提交的文件、终端与工具申请，无法代替系统沙盒。只选择你信任的程序。")
            }
            .font(.callout).lineSpacing(3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("布洛  ·  团队内测版 \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.7.0")")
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
                 ? "不会导入示例或扫描历史对话。已启用的团队连接将恢复，使用真实模型时可能产生用量。"
                 : "将断开团队连接，进行中的咨询会中断。若这台 Mac 正在托管团队，其他成员也会断开。返回个人工作区后自动恢复已启用的连接。")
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
                            Text(item.project).foregroundStyle(.secondary)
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
