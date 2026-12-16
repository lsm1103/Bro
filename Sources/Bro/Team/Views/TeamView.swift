import SwiftUI
import BroACP

enum TeamArea: String {
    case members, sharing, inbox, local
}

struct TeamSidebarLink: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var team: TeamCoordinator
    @ObservedObject var desk: TeamAnswerDesk

    var body: some View {
        let count = team.pending.count + desk.pendingCount
        Button { model.page = .team } label: {
            HStack(spacing: 10) {
                Image(systemName: "person.2").font(.system(size: 15)).frame(width: 18)
                Text("局域网团队").font(.system(size: 14))
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count)").monospacedDigit().font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(DeskPalette.amber.0, in: Capsule()).foregroundStyle(DeskPalette.amber.1)
                } else if team.connected {
                    Circle().fill(DeskPalette.success).frame(width: 7, height: 7)
                }
            }
            .padding(.horizontal, 10).frame(height: 34)
        }
        .buttonStyle(DeskButtonStyle(selected: model.page == .team))
        .help(count > 0 ? "\(team.pending.count) 个加入申请，\(desk.pendingCount) 条咨询待确认" : "创建或加入团队，管理成员、共享与收到的咨询")
    }
}

struct TeamNetworkStatus: View {
    @ObservedObject var team: TeamCoordinator

    var body: some View {
        HStack(spacing: 7) {
            if team.busy { ProgressView().controlSize(.mini) }
            else { Circle().fill(team.connected ? DeskPalette.success : DeskPalette.dim).frame(width: 7, height: 7) }
            Text(team.status.isEmpty ? team.connected ? "已连接" : "未连接" : team.status).lineLimit(1).help(team.status)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(team.connected ? DeskPalette.success : DeskPalette.soft)
        .frame(maxWidth: 300, alignment: .trailing)
    }
}

struct TeamDemoNotice: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var confirm = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "network").font(.system(size: 22)).foregroundStyle(DeskPalette.soft)
            VStack(alignment: .leading, spacing: 5) {
                Text("和同事组建局域网团队").font(.system(size: 15, weight: .semibold))
                Text("当前使用离线示例。切换后可以创建团队，或使用同事发来的邀请。")
                    .teamCaption()
            }
            Spacer(minLength: 0)
            Button("切换到我的工作区") { confirm = true }
                .buttonStyle(TeamActionStyle()).disabled(!model.tasks.isEmpty)
                .help(model.tasks.isEmpty ? "保留演示记录，前往个人工作区" : "请先等待当前回复完成")
        }
        .padding(16).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 13))
        .confirmationDialog("切换到我的工作区？", isPresented: $confirm, titleVisibility: .visible) {
            Button("切换工作区") {
                model.switchWorkspace()
                if !model.isDemo { model.page = .team }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("演示数据单独保留，不会扫描历史对话。首次加入需要你确认，已启用的团队连接将自动恢复。选用真实模型可能产生用量。")
        }
    }
}

struct TeamView: View {
    @EnvironmentObject var model: WorkspaceModel
    @ObservedObject var team: TeamCoordinator
    @ObservedObject var desk: TeamAnswerDesk
    @Binding var area: TeamArea

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Picker("团队页面", selection: $area) {
                Text(team.pending.isEmpty ? "局域网团队" : "加入申请 · \(team.pending.count)").tag(TeamArea.members)
                if team.settings != nil || !desk.rules.isEmpty || area == .sharing {
                    Text("我的共享").tag(TeamArea.sharing)
                }
                if team.settings != nil || !desk.inbox.isEmpty || area == .inbox {
                    Text(desk.pendingCount > 0 ? "收到的咨询 · \(desk.pendingCount)" : "收到的咨询").tag(TeamArea.inbox)
                }
                Text("本机成员").tag(TeamArea.local)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize(horizontal: true, vertical: false)
            .frame(maxWidth: 760, alignment: .leading).padding(.horizontal, 28).padding(.top, 20)
            .frame(maxWidth: .infinity)

            if area == .local {
                LocalMembersView()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        if !team.issue.isEmpty { TeamNotice(team.issue, close: team.clearIssue) }
                        if let issue = desk.issue, !issue.isEmpty { TeamNotice(issue) }
                        switch area {
                        case .members:
                            if let host = model.setupHost, !model.isDemo {
                                setupCard(host)
                            }
                            if let identity = team.settings {
                                TeamDirectory(team: team, identity: identity, area: $area)
                            } else {
                                TeamStartView(team: team)
                            }
                        case .sharing:
                            TeamSharingView(team: team, desk: desk)
                        case .inbox:
                            TeamInboxView(team: team, desk: desk)
                        case .local: EmptyView()
                        }
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 34)
                    .frame(maxWidth: .infinity)
                }
                .id(area)
            }
        }
        .onAppear {
            if area == .members && team.pending.isEmpty && desk.pendingCount > 0 { area = .inbox }
        }
        .onChange(of: team.settings?.teamID) { _, _ in area = .members }
    }
    private func setupCard(_ host: ACPProvider) -> some View {
        let allowed = model.pluginAllowed(host)
        let name = host.displayName
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(allowed ? "\(name) 已连接" : "在 \(name) 里用布洛", systemImage: "link")
                    .font(.headline)
                Spacer()
                Button(allowed ? "知道了" : "稍后") { model.setupHost = nil }
            }
            if allowed {
                Text("加入项目组后，打开任意会话说「用布洛看看谁在线」。点名提问时只发送本轮子问题。").teamCaption()
            } else {
                Text(host == .codex
                     ? "允许 Codex 左栏管理项目、成员、共享和记录。对话里的 AI 只收到可用目录和本轮咨询结果。"
                     : "允许 \(name) 查看项目和成员目录、点名咨询、记录本轮答复。共享范围和入组审批留在客户端。").teamCaption()
                Text("本机连接使用当前系统用户的权限。只安装可信插件，随时可在设置中关闭。").teamCaption()
                Button("允许并记住") { _ = model.perform { try model.rememberPlugin(host, enabled: true) } }
                    .buttonStyle(TeamActionStyle()).disabled(model.codexConnectionIssue != nil)
            }
        }
        .padding(14).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct TeamActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12.5, weight: .medium)).lineLimit(1).fixedSize()
            .foregroundStyle(DeskPalette.onButton).padding(.horizontal, 13).frame(height: 31)
            .background(DeskPalette.button, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(!enabled ? 0.42 : configuration.isPressed ? 0.68 : hovering ? 0.86 : 1)
            .onHover { hovering = $0 }
    }
}

struct TeamNotice: View {
    let text: String
    let close: (() -> Void)?

    init(_ text: String, close: (() -> Void)? = nil) {
        self.text = text
        self.close = close
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "exclamationmark.circle")
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
            if let close { DeskIconButton(name: "xmark", hint: "关闭提示", size: 11, side: 20, action: close) }
        }
        .font(.system(size: 12.5)).foregroundStyle(DeskPalette.warm)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(DeskPalette.amber.0.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct TeamPill: View {
    let text: String
    var active = false

    init(_ text: String, active: Bool = false) {
        self.text = text
        self.active = active
    }

    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).fixedSize()
            .foregroundStyle(active ? DeskPalette.success : DeskPalette.soft)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(active ? DeskPalette.mint.0 : DeskPalette.bubble, in: Capsule())
    }
}

extension View {
    func teamCaption() -> some View {
        font(.system(size: 12.5)).foregroundStyle(DeskPalette.soft)
            .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
    }

    func teamPageTitle() -> some View {
        font(.system(size: 19, weight: .semibold)).foregroundStyle(DeskPalette.ink)
    }

    func teamDivider() -> some View {
        overlay(alignment: .bottom) { Rectangle().fill(DeskPalette.divider).frame(height: 1) }
    }
}
