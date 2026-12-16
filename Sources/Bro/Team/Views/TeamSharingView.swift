import BroStorage
import SwiftUI

struct BroSharingView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @ObservedObject var desk: TeamAnswerDesk
    @State private var tab: Area = .project
    private enum Area { case project, personal, history, local }

    private var current: BroProject? {
        if let name = model.memberProject, !name.isEmpty { return bro.project(named: name) }
        return bro.project(named: model.session.project) ?? bro.projects.first
    }

    private var history: [TeamSharedAnswer] {
        desk.shares.filter { !$0.active || bro.project(named: $0.project)?.authority != $0.teamID }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if !model.isDemo {
                    Picker("授权类型", selection: $tab) {
                        Text("项目授权").tag(Area.project)
                        Text("个人资料").tag(Area.personal)
                        if !desk.rules.isEmpty || !history.isEmpty || tab == .history {
                            Text("历史授权").tag(Area.history)
                        }
                        if !model.grants.isEmpty || tab == .local {
                            Text("本机授权").tag(Area.local)
                        }
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                } else {
                    Text("本机演示授权").font(.headline)
                }
                Spacer(minLength: 0)
                if model.isDemo {
                    Button("新建演示授权") { model.panel = .grant }
                }
            }.frame(maxWidth: 760).padding(.horizontal, 28).padding(.top, 18)
            if model.isDemo || tab == .local {
                GrantsView()
            } else {
                BroPageBody {
                    if let issue = desk.issue { TeamNotice(issue) }
                    BroNetworkBanner(bro: bro)
                    switch tab {
                    case .project: projects
                    case .personal:
                        if bro.ready { PersonalAccessView(bro: bro) }
                        else { BroIdentityEditor(bro: bro, onboarding: true) }
                    case .history: previous
                    case .local: EmptyView()
                    }
                }.id(tab)
            }
        }
        .onChange(of: model.memberProject, initial: true) { _, name in
            tab = name == "" ? .personal : .project
        }
    }

    @ViewBuilder private var projects: some View {
        if !bro.projects.isEmpty {
            HStack(spacing: 10) {
                Picker("协作项目", selection: Binding(get: { current?.name ?? "" }, set: { model.memberProject = $0 })) {
                    if current == nil { Text("选择项目").tag("") }
                    ForEach(bro.projects) { project in Text(verbatim: project.name).tag(project.name) }
                }.frame(maxWidth: 380)
                Spacer()
                if let current {
                    Button("查看成员") { model.openMembers(for: current.name) }
                }
            }
        }
        if let current {
            ProjectAccessView(bro: bro, desk: desk, project: current).id(current.id)
        } else {
            ContentUnavailableView {
                Label(bro.projects.isEmpty ? "还没有协作项目" : "请选择一个协作项目", systemImage: "folder.badge.person.crop")
            } description: {
                Text("可以在「我的项目」中邀请联系人，或接受对方的项目邀请。本机项目的资料默认只留在本机。")
            } actions: {
                Button("查看我的项目") { model.memberProject = nil; model.page = .projects }
            }.frame(minHeight: 240)
        }
    }

    @ViewBuilder private var previous: some View {
        if !history.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                BroSectionTitle("已撤销和原项目的知识授权") {}
                ForEach(history) { entry in
                    BroSharedExcerpt(desk: desk, item: entry)
                }
            }
        }
        if !desk.rules.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                BroSectionTitle("旧版授权") {}
                Text("你可以查看旧版授权的具体内容，也可以逐条撤销。").teamCaption()
                ForEach(desk.rules) { rule in
                    TeamRuleRow(desk: desk, rule: rule, sameProject: bro.project(named: rule.project)?.authority == rule.teamID)
                        .padding(.vertical, 10).teamDivider()
                }
            }
        }
    }
}

private struct ProjectAccessView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @ObservedObject var desk: TeamAnswerDesk
    let project: BroProject
    @State private var creating = false
    @State private var adjusting: TeamSharedAnswer?
    @State private var editing = false

    private var active: [TeamSharedAnswer] {
        desk.shares.filter { $0.active && $0.teamID == project.authority && $0.project == project.name }
    }

    var body: some View {
        let policy = project.policy
        VStack(alignment: .leading, spacing: 12) {
            BroSectionTitle("本项目的问题 · \(policy.work.title)") {
                Button("调整范围") { editing = true }
            }
            Text("其他项目 · \(policy.other.title)　未共享文件 · \(policy.files.title)　个人隐私 · \(policy.personal.title)")
                .teamCaption()
            if !policy.purpose.isEmpty {
                Text(verbatim: policy.purpose).teamCaption().textSelection(.enabled)
            }
        }.padding(16).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
        .sheet(isPresented: $editing) { ProjectPolicySheet(bro: bro, project: project) }

        VStack(alignment: .leading, spacing: 12) {
            BroSectionTitle("共享的知识 · \(active.count)") {
                Button("新建项目文档") {
                    model.panel = .note(KnowledgeDocument(title: "", body: "", project: project.name))
                }
                Button {
                    model.refreshNotes()
                    if model.errorMessage == nil { creating = true }
                } label: { Label("共享知识", systemImage: "plus") }
                .buttonStyle(TeamActionStyle()).disabled(bro.paused || desk.issue != nil)
            }
            Text(active.isEmpty ? "还没有共享文档。成员可以问你项目问题，不能直接查看你的会话和知识库。" :
                 "项目成员只能收到答复。撤销后，新的答复无法再使用对应资料。").teamCaption()
            ForEach(active) { item in
                BroSharedExcerpt(desk: desk, item: item) { adjusting = item }
            }
        }
        .sheet(isPresented: $creating) {
            ProjectShareSheet(bro: bro, desk: desk, project: project).environmentObject(model)
        }
        .sheet(item: $adjusting) { item in
            ProjectShareSheet(bro: bro, desk: desk, project: project, previous: item).environmentObject(model)
        }
    }
}

private struct BroSharedExcerpt: View {
    @ObservedObject var desk: TeamAnswerDesk
    let item: TeamSharedAnswer
    var edit: (() -> Void)?
    @State private var revoke = false

    private var audience: String { item.memberID == nil ? "项目全体成员" : "仅 \(item.audience)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Text(verbatim: item.title).fontWeight(.medium).lineLimit(1).help(item.title)
                TeamPill(audience, active: item.active && edit != nil)
                Spacer(minLength: 0)
                if let edit { Button("调整", action: edit) }
                if item.active { Button("撤销", role: .destructive) { revoke = true } }
            }
            if edit == nil {
                Text("\(item.project) · \(item.active ? "原项目" : "已撤销")  \(item.reason)").teamCaption()
            }
            DisclosureGroup(item.active ? "允许用来回答的原文" : "当时授权的原文") {
                TeamTextBlock(text: item.excerpt)
            }.font(.system(size: 12.5))
        }.padding(.vertical, 10).teamDivider()
        .alert("撤销「\(item.title)」？", isPresented: $revoke) {
            Button("撤销", role: .destructive) { desk.revokeShare(item.id) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这项共享将停止，已送达的答复不会收回。")
        }
    }
}

private struct TeamRuleRow: View {
    @ObservedObject var desk: TeamAnswerDesk
    let rule: TeamAnswerRule
    let sameProject: Bool
    @State private var expanded = false
    @State private var revoking = false

    private var status: String {
        if rule.revokedAt != nil { return "已撤销" }
        if rule.expiresAt <= Date() { return "已过期" }
        if rule.used >= rule.quota { return "已用完" }
        return sameProject ? "生效中" : "原项目"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Text("\(rule.requesterName) → \(rule.roleLabel)").fontWeight(.medium).lineLimit(1)
                    .help("\(rule.requesterName) → \(rule.roleLabel)")
                TeamPill(status, active: rule.active && sameProject)
                Spacer(minLength: 0)
                if rule.revokedAt == nil && rule.expiresAt > Date() {
                    Button("撤销") { revoking = true }
                }
            }
            Text("\(rule.level.title) · \(rule.project) · 已使用 \(rule.used) / \(rule.quota) 次").teamCaption()
            Text("关键词　\(rule.topics.joined(separator: "、"))").lineLimit(expanded ? nil : 2)
            DisclosureGroup("授权详情", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("截止 \(rule.expiresAt.formatted(date: .numeric, time: .shortened))")
                    if !rule.reason.isEmpty { Text(verbatim: rule.reason).foregroundStyle(DeskPalette.warm) }
                    if expanded { TeamRulePreview(rule: rule) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }.font(.system(size: 12.5))
        }
        .font(.system(size: 13))
        .confirmationDialog("撤销「\(rule.requesterName)」的这条授权？", isPresented: $revoking, titleVisibility: .visible) {
            Button("确认撤销", role: .destructive) { desk.revoke(rule.id) }
            Button("取消", role: .cancel) {}
        } message: { Text("未发出的答复会被阻止。已送达的内容无法收回，历史记录保留。") }
    }
}

struct TeamRulePreview: View {
    let rule: TeamAnswerRule

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let source = rule.source {
                Text("本机资料 · \(source.title) · \(rule.summary.isEmpty ? "所选原文" : "指定摘要")")
                    .fontWeight(.medium)
                TeamTextBlock(text: rule.material)
            }
            Text(rule.level == .review ? "发给同事前" : "允许对外返回的内容").fontWeight(.medium)
            TeamTextBlock(text: rule.preview)
            if rule.level == .automatic {
                Text("只回复问题中点名的字段。没有匹配项时不发出资料。").teamCaption()
            }
        }
    }
}

struct TeamTextBlock: View {
    let text: String

    var body: some View {
        let body = Text(verbatim: text)
            .font(.system(size: 13)).lineSpacing(3).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
        ViewThatFits(in: .vertical) {
            body
            ScrollView { body }
        }
        .frame(maxHeight: 150).clipped().padding(11)
        .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 9))
    }
}
