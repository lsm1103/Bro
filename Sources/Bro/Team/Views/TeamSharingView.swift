import BroStorage
import SwiftUI

struct TeamSharingView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var team: TeamCoordinator
    @ObservedObject var desk: TeamAnswerDesk
    @State private var creating = false
    @State private var adjusting: TeamSharedAnswer?
    @State private var editing = false
    @State private var confirmPause = false
    @State private var previous = false
    @State private var showRoles = false
    @State private var revoking: TeamSharedAnswer?

    private var roles: [AgentProfile] { model.agents.filter(\.isMine) }
    private var currentShares: [TeamSharedAnswer] {
        desk.shares.filter { $0.active && $0.teamID == team.settings?.teamID && $0.project == model.managedProject }
    }

    var body: some View {
        if let identity = team.identity(for: model.managedProject) {
            let policy = team.policy(for: identity.project)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("我的共享").teamPageTitle()
                    TeamProjectPicker(team: team)
                    if team.paused { TeamPill("已暂停") }
                    Spacer(minLength: 0)
                    Button(team.paused ? "恢复接收" : "暂停接收") {
                        if team.paused { team.setPaused(false) } else { confirmPause = true }
                    }.disabled(!team.connected)
                }
                Text("同事可以直接问「\(identity.displayName)」关于「\(identity.project)」的问题。不需要发布角色，也不需要先共享资料。")
                    .teamCaption()
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("\(identity.project) · \(policy.work.title)")
                            .font(.system(size: 14, weight: .semibold))
                        Text("其他项目 · \(policy.other.title)　未共享文件 · \(policy.files.title)　私人问题 · \(policy.personal.title)")
                            .teamCaption()
                    }
                    Spacer(minLength: 0)
                    Button("调整范围") { editing = true }
                }.padding(16).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
            }
            .confirmationDialog("暂停接收咨询？", isPresented: $confirmPause, titleVisibility: .visible) {
                Button("暂停接收") { team.setPaused(true) }
                Button("取消", role: .cancel) {}
            } message: {
                Text("正在处理的咨询会停止。恢复后，有效共享会继续生效。")
            }
            .sheet(isPresented: $editing) { ProjectPolicySheet(team: team, project: identity.project) }
            VStack(alignment: .leading, spacing: 11) {
                HStack {
                    Text("共享的知识 · \(currentShares.count)").font(.system(size: 14, weight: .semibold))
                    Spacer()
                    Button("新建项目文档") {
                        model.panel = .note(KnowledgeDocument(title: "", body: "", project: identity.project))
                    }
                    Button {
                        model.refreshNotes()
                        if model.errorMessage == nil { creating = true }
                    } label: { Label("共享知识", systemImage: "plus") }
                    .buttonStyle(TeamActionStyle()).disabled(team.paused || !team.connected || desk.issue != nil)
                }
                if currentShares.isEmpty {
                    Text(policy.work == .manual ? "尚未共享资料。由你直接回复同事，不会调用模型。" :
                         "尚未共享资料。AI 可讨论工作建议，涉及具体约定时会请你确认。").teamCaption()
                }
                ForEach(currentShares) { item in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text(verbatim: item.title).lineLimit(1).fontWeight(.medium)
                            TeamPill(item.audience, active: true)
                            Spacer(minLength: 0)
                            Button("调整") { adjusting = item }
                            Button("撤销") { revoking = item }
                        }
                        DisclosureGroup("允许用来回答的原文") {
                            TeamTextBlock(text: item.excerpt)
                        }.font(.system(size: 12.5))
                    }.padding(.vertical, 9).teamDivider()
                }
            }
            .sheet(isPresented: $creating) {
                ProjectShareSheet(team: team, desk: desk, identity: identity).environmentObject(model)
            }
            .sheet(item: $adjusting) { grant in
                ProjectShareSheet(team: team, desk: desk, identity: identity, previous: grant).environmentObject(model)
            }
            .alert(item: $revoking) { item in
                Alert(title: Text("撤销「\(item.title)」？"),
                      message: Text("\(item.audience) 后续无法再通过此共享使用资料。已发出的答复不会收回。"),
                      primaryButton: .destructive(Text("撤销")) { desk.revokeShare(item.id) },
                      secondaryButton: .cancel(Text("取消")))
            }
            DisclosureGroup("可选角色 · 已发布 \(team.published(in: identity.project).count) 个", isExpanded: $showRoles) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("新发布的角色沿用上述工作范围。").teamCaption()
                        Spacer()
                        Button("配置角色") { model.page = .agents }
                    }.padding(.vertical, 12).teamDivider()
                    ForEach(roles) { role in
                        TeamPublishRow(team: team, role: role, project: identity.project).padding(.vertical, 13).teamDivider()
                    }
                }
            }
        } else if team.settings != nil {
            Text("还没有协作项目。请在项目旁的「…」中选择成员，或联系团队管理员。").teamCaption()
        }
        if !desk.rules.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("旧版授权").font(.system(size: 14, weight: .semibold))
                Text("之前授予的范围保持不变。旧授权可查看和撤销。").teamCaption()
                TimelineView(.periodic(from: .now, by: 15)) { clock in rules(at: clock.date) }
            }
        }
    }

    private func rules(at now: Date) -> some View {
        let current = desk.rules.filter {
            $0.teamID == team.settings?.teamID && $0.project == model.managedProject && $0.expiresAt > now && $0.active
        }
        let ids = Set(current.map(\.id))
        let others = desk.rules.filter { !ids.contains($0.id) }
        return VStack(alignment: .leading, spacing: 0) {
            if !others.isEmpty && team.settings != nil {
                Picker("授权状态", selection: $previous) {
                    Text("生效中 · \(current.count)").tag(false)
                    Text("历史记录 · \(others.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 238).padding(.vertical, 6)
            }
            let shown = (previous && !others.isEmpty) || team.settings == nil ? others : current
            if shown.isEmpty {
                Text("当前没有生效的旧授权。").teamCaption().padding(.vertical, 14)
            }
            ForEach(shown) { rule in
                TeamRuleRow(desk: desk, rule: rule, sameTeam: rule.teamID == team.settings?.teamID)
                    .padding(.vertical, 12).teamDivider()
            }
        }
    }
}

private struct TeamPublishRow: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var team: TeamCoordinator
    let role: AgentProfile
    let project: String
    @State private var confirming: AgentProfile?
    @State private var removing = false

    var body: some View {
        let published = team.published(in: project).contains(role.id)
        HStack(spacing: 10) {
            DeskAvatar(agent: role, size: 30)
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(verbatim: role.role).fontWeight(.medium).lineLimit(1).help(role.role)
                    TeamPill(!role.enabled ? "已停用" : published ? "已发布" : "仅本机", active: published)
                }
                if !role.summary.isEmpty {
                    Text(verbatim: role.summary).font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                        .lineLimit(2).help(role.summary)
                }
            }
            Spacer(minLength: 0)
            Button(published ? "下架" : "发布角色") {
                if published { removing = true } else { confirming = role }
            }
            .disabled(!team.connected || !role.enabled)
            .accessibilityLabel((published ? "下架" : "发布") + role.role)
        }
        .font(.system(size: 13))
        .alert("发布到「\(project)」？", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { snapshot in
            Button("确认发布") {
                guard model.agent(snapshot.id) == snapshot else {
                    model.announce("角色已变化，请重新核对")
                    return
                }
                team.publish(snapshot.id, enabled: true, projectScope: true, project: project)
            }
            Button("取消", role: .cancel) {}
        } message: { snapshot in
            let summary = String(snapshot.summary.singleLine.prefix(240))
            Text("同事将看到以下内容\n\n\(team.settings?.displayName ?? "") · \(snapshot.role.trimmed)\n\(summary.isEmpty ? "（无简介）" : summary)\n\n按当前项目问答范围接收问题。不会发布工作原则或工具配置。")
        }
        .confirmationDialog("下架「\(role.role)」？", isPresented: $removing, titleVisibility: .visible) {
            Button("下架并撤销相关授权", role: .destructive) { team.publish(role.id, enabled: false, project: project) }
            Button("取消", role: .cancel) {}
        } message: { Text("同事将无法再单独咨询此角色，仍可以直接问你项目问题。") }
    }
}

private struct TeamRuleRow: View {
    @ObservedObject var desk: TeamAnswerDesk
    let rule: TeamAnswerRule
    let sameTeam: Bool
    @State private var expanded = false
    @State private var revoking = false

    private var status: String {
        if !sameTeam { return "原团队" }
        if rule.revokedAt != nil { return "已撤销" }
        if rule.expiresAt <= Date() { return "已过期" }
        if rule.used >= rule.quota { return "已用完" }
        return "生效中"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Text("\(rule.requesterName) → \(rule.roleLabel)").fontWeight(.medium).lineLimit(1)
                    .help("\(rule.requesterName) → \(rule.roleLabel)")
                TeamPill(status, active: rule.active && sameTeam)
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
