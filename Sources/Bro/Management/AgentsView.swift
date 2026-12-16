import SwiftUI
import BroACP

struct AgentsView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var selection: String?
    @State private var disabling: AgentProfile?

    private var roles: [AgentProfile] {
        model.agents.filter(\.isMine)
    }

    private var selected: AgentProfile {
        roles.first { $0.id == selection } ?? model.primary
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text("你有 \(roles.count) 个角色。主 Agent 会接收问题，按需咨询其他角色并整理结论。")
                    .font(.system(size: 13)).foregroundStyle(DeskPalette.soft)
                roleTabs
                profile(selected)
                context(selected)
                LocalAgentHint()
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 34)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: roles.map(\.id)) { old, updated in
            if let added = updated.first(where: { !old.contains($0) }) { selection = added }
        }
        .alert("停用这个角色？", isPresented: Binding(
            get: { disabling != nil }, set: { if !$0 { disabling = nil } }
        ), presenting: disabling) { agent in
            Button("停用并撤销授权", role: .destructive) { changeState(agent) }
            Button("取消", role: .cancel) {}
        } message: { agent in
            Text("「\(agent.role)」将退出当前参与的会话。如已在团队发布，还会同时下架。相关授权将撤销，已发出的内容无法收回。")
        }
    }

    private var roleTabs: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(roles) { role in
                        let active = selected.id == role.id
                        Button { selection = role.id } label: {
                            HStack(spacing: 5) {
                                Text(role.role).lineLimit(1).frame(maxWidth: 220).help(role.role)
                                if !role.enabled {
                                    Image(systemName: "pause.circle").font(.system(size: 11))
                                }
                            }
                            .font(.system(size: 13, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? DeskPalette.ink : DeskPalette.soft)
                            .padding(.horizontal, 12).frame(height: 31)
                        }
                        .buttonStyle(DeskButtonStyle(selected: active))
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .id(role.id)
                    }
                }
            }
            .onChange(of: selected.id, initial: true) { _, id in scroll.scrollTo(id) }
        }
    }

    private func profile(_ role: AgentProfile) -> some View {
        let primary = role.id == model.primary.id
        return VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 11) {
                DeskAvatar(agent: role, size: 38)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(role.role).font(.system(size: 16, weight: .semibold)).lineLimit(1).help(role.role)
                        if primary { RoleBadge("主 Agent") }
                        if !role.enabled { RoleBadge("已停用") }
                    }
                    Text(availability(role))
                        .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                }
                Spacer(minLength: 8)
                if !primary {
                    Toggle("启用", isOn: Binding(
                        get: { role.enabled },
                        set: { _ in
                            if role.enabled && (model.team.ownRoles.contains(where: { $0.id == role.id }) ||
                                model.grants.contains(where: { $0.active && $0.recipientID == role.id })) {
                                disabling = role
                            } else {
                                changeState(role)
                            }
                        }
                    ))
                    .disabled(!model.tasks.isEmpty)
                    .toggleStyle(.switch).controlSize(.small)
                    .help(model.tasks.isEmpty ? "启用或停用这个角色" : "请等所有回复结束后再修改")
                }
                Button("编辑") { model.panel = .agent(role) }
            }
            .foregroundStyle(DeskPalette.ink)
            Rectangle().fill(DeskPalette.divider).frame(height: 1)
            AgentDetailRow("擅长", role.summary, fallback: "暂未填写，可在编辑中补充职责")
            AgentDetailRow("工作原则", role.soul, fallback: "沿用智能体的默认工作方式")
            AgentDetailRow("能力", role.skills.joined(separator: "、"), fallback: "暂未添加能力标签")
            AgentDetailRow("工作目录", role.configuration.workingDirectory ?? "", fallback: "每次调用使用独立的临时目录")
            HStack(spacing: 12) {
                if !primary && role.enabled {
                    Button("设为主 Agent") { model.saveAgent(role, asPrimary: true) }
                        .disabled(!model.tasks.isEmpty)
                        .help("主 Agent 负责所有会话的自主咨询和讨论汇总")
                }
                Spacer()
                Button { model.inviteToCurrent(role) } label: {
                    Label("在当前会话中提问", systemImage: "at")
                }
                .disabled(!role.enabled)
            }
        }
    }

    private func context(_ role: AgentProfile) -> some View {
        let current = model.grants.filter {
            $0.active && $0.recipientID == role.id && $0.project == model.session.project
        }
        return VStack(alignment: .leading, spacing: 11) {
            Rectangle().fill(DeskPalette.divider).frame(height: 1).padding(.bottom, 5)
            HStack {
                Text("本机工作上下文").font(.system(size: 14, weight: .semibold)).foregroundStyle(DeskPalette.ink)
                Spacer()
                Button("读取记录") { model.page = .audit }
                Button("管理共享授权") { model.page = .grants }
            }
            Text(current.isEmpty
                 ? "在「\(model.session.project)」中，这个角色没有额外授权的资料。"
                 : "在「\(model.session.project)」中，这个角色可按授权条件读取 \(current.count) 段资料。")
                .font(.system(size: 13)).foregroundStyle(DeskPalette.soft)
            ForEach(current.prefix(4)) { grant in
                HStack(spacing: 8) {
                    Image(systemName: grant.source.kind == .document ? "book" : "bubble.left")
                    Text(grant.source.title).lineLimit(1)
                    Text(grant.disclosure).foregroundStyle(DeskPalette.dim)
                }
                .font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
            }
        }
    }

    private func changeState(_ role: AgentProfile) {
        var copy = role
        copy.enabled.toggle()
        model.saveAgent(copy, asPrimary: false)
    }

    private func availability(_ role: AgentProfile) -> String {
        let engine = role.provider.displayName
        if model.isDemo { return "\(engine) · 离线演示" }
        let found = ACPClient.resolvedExecutable(for: role.configuration) != nil
        return engine + (found ? " · 已找到程序" : " · 未找到 ACP 程序")
    }
}

private struct AgentDetailRow: View {
    let title: String
    let value: String
    let fallback: String

    init(_ title: String, _ value: String, fallback: String) {
        self.title = title
        self.value = value
        self.fallback = fallback
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).foregroundStyle(DeskPalette.dim).frame(width: 76, alignment: .leading)
            Text(value.trimmed.isEmpty ? fallback : value)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(value.trimmed.isEmpty ? DeskPalette.soft : DeskPalette.ink)
        }
        .font(.system(size: 13)).lineSpacing(4)
    }
}

struct LocalMembersView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var search = ""

    private struct Entry: Identifiable {
        let person: Person
        let roles: [AgentProfile]
        var id: String { person.id }
    }

    private var matches: [Entry] {
        let query = search.trimmed
        let groups = Dictionary(grouping: model.agents, by: \.personID)
        return model.people.filter { !$0.isMine }.compactMap { person in
            let byName = query.isEmpty || person.name.localizedCaseInsensitiveContains(query)
            let results = (groups[person.id] ?? []).filter { role in
                byName || ([role.role, role.summary, role.provider.displayName] + role.skills).contains {
                    $0.localizedCaseInsensitiveContains(query)
                }
            }
            return results.isEmpty && !byName ? nil : Entry(person: person, roles: results)
        }
    }

    var body: some View {
        let visible = matches
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if model.isDemo { TeamDemoNotice() }
                HStack(spacing: 12) {
                    Text(model.isDemo ? "本机示例成员" : "本机成员")
                        .font(.system(size: 15, weight: .semibold)).foregroundStyle(DeskPalette.ink)
                    Spacer()
                    Button { model.panel = .person } label: {
                        Label("添加本机成员", systemImage: "plus")
                    }
                }
                Text("这些角色运行在你的 Mac 上。添加本机成员不会向同事发送邀请。")
                    .font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                DeskLibrarySearch(placeholder: "查找成员、角色或擅长的工作", text: $search)
                if visible.isEmpty {
                    empty
                } else {
                    Text("\(visible.count) 名成员 · \(visible.reduce(0) { $0 + $1.roles.count }) 个角色")
                        .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visible) { entry in
                            member(entry)
                            Rectangle().fill(DeskPalette.divider).frame(height: 1)
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: search.trimmed.isEmpty ? "person.2" : "magnifyingglass")
                .font(.system(size: 23)).foregroundStyle(DeskPalette.dim)
            Text(search.trimmed.isEmpty ? "还没有本机成员" : "没有找到匹配的角色")
                .font(.system(size: 14, weight: .semibold)).foregroundStyle(DeskPalette.ink)
            Text(search.trimmed.isEmpty ? "添加成员后，可为同一个人配置多个角色。" : "试试其他成员姓名、角色或能力。")
                .font(.system(size: 13)).foregroundStyle(DeskPalette.soft)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 84)
    }

    private func member(_ entry: Entry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            DeskAvatar(agent: entry.roles.first, size: 34)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(entry.person.name).lineLimit(1).help(entry.person.name)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(DeskPalette.ink)
                    Spacer()
                    Button {
                        model.panel = .agent(.create(for: entry.person, provider: model.primary.provider))
                    } label: {
                        Label("添加角色", systemImage: "plus")
                            .font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                            .padding(.horizontal, 7).frame(height: 23)
                    }
                    .buttonStyle(DeskButtonStyle())
                    .accessibilityLabel("给\(entry.person.name)添加角色")
                }
                ForEach(entry.roles) { role in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 7) {
                                Text(role.role).lineLimit(1).help(role.role)
                                    .font(.system(size: 13, weight: .medium)).foregroundStyle(DeskPalette.ink)
                                Text(role.provider.displayName).font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                                if !role.enabled { RoleBadge("已停用") }
                                else if model.session.participantIDs.contains(role.id) { RoleBadge("已参与") }
                            }
                            if !role.summary.isEmpty {
                                Text(role.summary).font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                                    .lineLimit(2).help(role.summary)
                            }
                        }
                        Spacer(minLength: 4)
                        DeskIconButton(name: "pencil", hint: "编辑\(role.label)", size: 13) {
                            model.panel = .agent(role)
                        }
                        Button { model.inviteToCurrent(role) } label: {
                            let selected = model.session.targetIDs.contains(role.id)
                            Label(selected ? "继续提问" : "点名提问", systemImage: selected ? "bubble.left" : "at")
                        }
                        .disabled(!role.enabled)
                        .help(role.enabled ? "在当前会话中指定\(role.label)，不会立即发送消息" : "编辑角色并启用后即可提问")
                    }
                    .padding(.bottom, 4)
                }
            }
        }
        .padding(.vertical, 13)
    }
}

private struct RoleBadge: View {
    let value: String
    init(_ value: String) { self.value = value }

    var body: some View {
        Text(value).font(.system(size: 11)).foregroundStyle(DeskPalette.soft)
            .padding(.horizontal, 7).padding(.vertical, 3).fixedSize()
            .background(DeskPalette.bubble, in: Capsule())
    }
}

struct LocalAgentHint: View {
    @EnvironmentObject private var model: WorkspaceModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: model.isDemo ? "play.rectangle" : "laptopcomputer")
            Text(model.isDemo
                 ? "离线演示只使用本机示例，不会调用真实智能体或联系同事。"
                 : "本机角色可在「局域网团队」里发布。提问或起草答复时，所选程序可能使用在线模型。")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
    }
}
