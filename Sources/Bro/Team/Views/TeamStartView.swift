import SwiftUI
import BroACP

/// 新用户先预览会显示在附近的名称。未经本人确认，不从系统账户取名或开启展示。
struct BroIdentityEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    var onboarding = false
    @State private var name = ""
    @State private var nickname = ""
    @State private var visible = false
    @State private var issue = ""
    @State private var initial: [String: String]?
    @FocusState private var focus: Field?
    private enum Field { case person, bro }

    private var entry: [String: String] {
        ["name": bro.name, "broName": bro.broName, "visible": String(bro.visible)]
    }

    private var valid: Bool {
        TeamCheck.line(name.trimmed, max: 24) && TeamCheck.line(nickname.trimmed, max: 24)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if onboarding {
                Text("先认识一下").font(.system(size: 21, weight: .semibold))
                Text("只需设置一次。自己的布洛会在你允许的范围内替你回答。").teamCaption()
            } else {
                Text("编辑名片").teamPageTitle()
            }
            HStack(spacing: 16) {
                BroAvatar(name: name.trimmed.isEmpty ? "布" : name.trimmed, size: 52, mine: true)
                VStack(spacing: 12) {
                    LabeledContent("我的显示名") {
                        TextField("同事如何称呼你", text: $name)
                            .accessibilityLabel("我的显示名")
                            .focused($focus, equals: .person).onSubmit { focus = .bro }
                    }
                    LabeledContent("布洛的名字") {
                        TextField("给你的布洛起个名字", text: $nickname)
                            .accessibilityLabel("布洛的名字")
                            .focused($focus, equals: .bro)
                    }
                }.textFieldStyle(.roundedBorder).controlSize(.large)
            }
            if max(name.trimmed.count, nickname.trimmed.count) > 24 {
                Text("每个名字最多 24 个字。").font(.callout).foregroundStyle(DeskPalette.warm)
            }
            VStack(alignment: .leading, spacing: 7) {
                Toggle("允许附近的人发现我", isOn: $visible)
                Text(visible
                     ? "同一局域网的人可以看到这两个名字并申请绑定。双方核对后才会成为联系人。"
                     : "你仍可寻找附近的人，已绑定的联系人和项目成员不变。")
                    .teamCaption()
            }
            if !issue.isEmpty { TeamNotice(issue) }
            else if !bro.ready && !bro.issue.isEmpty { TeamNotice(bro.issue) }
            HStack(spacing: 10) {
                if onboarding {
                    Text("个人资料默认不公开。").teamCaption()
                }
                Spacer()
                if !onboarding { Button("取消") { dismiss() }.keyboardShortcut(.cancelAction) }
                Button(onboarding ? "完成并查看附近的人" : "保存", action: save)
                    .buttonStyle(TeamActionStyle()).disabled(!valid)
            }
        }
        .padding(onboarding ? 0 : 24)
        .frame(width: onboarding ? nil : 470)
        .onAppear {
            if initial == nil {
                initial = entry
                name = bro.name
                nickname = bro.broName
                visible = bro.ready ? bro.visible : true
                if onboarding { focus = .person }
            }
        }
    }

    private func save() {
        guard valid, initial == entry else {
            issue = "名片已经更新，请重新打开后核对。"
            return
        }
        do {
            try bro.manage("profile", ["name": name.trimmed, "broName": nickname.trimmed, "visible": String(visible)])
            if onboarding { model.page = .team }
            else { dismiss() }
        } catch { issue = error.localizedDescription }
    }
}

struct BroPluginNotice: View {
    @EnvironmentObject private var model: WorkspaceModel
    let host: ACPProvider

    var body: some View {
        let allowed = model.pluginAllowed(host)
        let name = host.displayName
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(allowed ? "\(name) 已连接" : "在 \(name) 里用布洛", systemImage: "link")
                    .font(.headline)
                Spacer()
                Button(allowed ? "知道了" : "稍后") { model.setupHost = nil }
            }
            if allowed {
                Text("打开任意会话说「用布洛看看谁在线」。点名提问时只发出本轮子问题。").teamCaption()
            } else {
                Text(host == .codex
                     ? "允许 Codex 左栏管理联系人、项目、共享和记录。对话里的 AI 只收到可用目录和本轮咨询结果。"
                     : "允许 \(name) 查看项目和联系人、点名咨询、记录本轮答复。资料授权和申请确认在布洛中完成。").teamCaption()
                Text(model.codexConnectionIssue ?? "本机连接使用当前系统用户的权限。只安装可信插件，随时可以从设置关闭。").teamCaption()
                Button("允许并记住") { _ = model.perform { try model.rememberPlugin(host, enabled: true) } }
                    .buttonStyle(TeamActionStyle()).disabled(model.codexConnectionIssue != nil)
            }
        }
        .padding(14).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
    }
}
