import SwiftUI
import BroACP

struct MyBroView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @State private var editing = false
    @State private var prompt: Prompt?
    private enum Prompt: String, Identifiable {
        case disconnect, pause
        var id: String { rawValue }
    }

    var body: some View {
        BroPageBody {
            if model.isDemo {
                BroDemoNotice()
            } else {
                if let host = model.setupHost { BroPluginNotice(host: host) }
                if bro.ready {
                    profile
                    if bro.settings.grants.isEmpty {
                        HStack {
                            Text("可以先添加联系人，等有人问起再填写个人资料。").teamCaption()
                            Button("去共享授权") { model.memberProject = ""; model.page = .grants }
                        }
                    }
                    if !bro.issue.isEmpty { TeamNotice(bro.issue) }
                    network
                    HStack {
                        Text("即使关闭插件页，点击系统通知也能处理授权。").teamCaption()
                        Button("测试系统通知") { InquiryNotifications.shared.test() }
                    }
                } else {
                    BroIdentityEditor(bro: bro, onboarding: true)
                }
                connection
                BroUpdateSettings(updates: model.updates)
                    .padding(16).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
                if bro.ready { PersonalAccessView(bro: bro) }
            }
        }
        .sheet(isPresented: $editing) { BroIdentityEditor(bro: bro) }
        .alert(item: $prompt) { item in
            switch item {
            case .disconnect:
                Alert(title: Text("关闭本机连接？"),
                      message: Text("本机参与的咨询会中断。其他在线成员仍可互问，已有联系人、项目和授权都会保留。"),
                      primaryButton: .destructive(Text("关闭连接")) { set("network", false) },
                      secondaryButton: .cancel(Text("取消")))
            case .pause:
                Alert(title: Text("暂停接收咨询？"),
                      message: Text("正在处理的咨询会停止。恢复后继续使用原有授权。"),
                      primaryButton: .default(Text("暂停接收")) { set("pause", true) },
                      secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private func set(_ op: String, _ value: Bool) {
        _ = model.perform { try bro.manage(op, ["enabled": String(value)]) }
    }

    private var profile: some View {
        HStack(spacing: 14) {
            BroAvatar(name: bro.name, size: 52, mine: true)
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: bro.broName).teamPageTitle().lineLimit(2)
                Text("\(bro.name) · \(bro.contacts.count) 位联系人 · \(bro.projects.count) 个协作项目")
                    .teamCaption()
            }
            Spacer(minLength: 0)
            Button("编辑名片") { editing = true }.fixedSize()
        }.padding(.vertical, 6)
    }

    private var network: some View {
        VStack(alignment: .leading, spacing: 0) {
            setting("本机连接", "让联系人和项目成员可以通过局域网联系你。", isOn: bro.network.running) {
                if $0 { set("network", true) } else { prompt = .disconnect }
            }
            Divider()
            setting("允许附近的人发现我", "其他人可以看到你的显示名和布洛名称。双方确认后才能绑定。", isOn: bro.visible) { show in
                _ = model.perform {
                    try bro.manage("profile", ["name": bro.name, "broName": bro.broName, "visible": String(show)])
                }
            }
            Divider()
            setting("接收咨询", "布洛按你的个人资料和项目授权回答。", isOn: !bro.paused) {
                if $0 { set("pause", false) } else { prompt = .pause }
            }.disabled(!bro.network.running)
        }
        .padding(.horizontal, 16)
        .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
    }

    private func setting(_ title: String, _ detail: String, isOn: Bool,
                         set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: set)) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .medium))
                Text(detail).teamCaption()
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).padding(.vertical, 12)
    }

    private var connection: some View {
        HStack(spacing: 12) {
            Image(systemName: "cpu").font(.system(size: 17)).foregroundStyle(DeskPalette.soft)
            VStack(alignment: .leading, spacing: 4) {
                Text("默认模型 · \(model.primary.provider.displayName)").font(.system(size: 14, weight: .medium))
                Text("用于布洛客户端里的新问题和获准的自动答复。").teamCaption()
            }
            Spacer(minLength: 0)
            Button("更改连接") { model.panel = .agent(model.primary) }.fixedSize()
        }
    }
}

struct PersonalAccessView: View {
    @ObservedObject var bro: BroDirectory
    @State private var editing: BroField?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("个人资料权限").font(.system(size: 15, weight: .semibold))
            Text("每一项都由你决定谁可以问。只有共同项目、没有绑定的人不能查看个人资料。")
                .teamCaption().padding(.top, 6).padding(.bottom, 10)
            ForEach(BroField.allCases) { field in
                let audience = bro.audience(field)
                Button { editing = field } label: {
                    HStack(spacing: 12) {
                        Image(systemName: field.broIcon).font(.system(size: 15)).frame(width: 22).foregroundStyle(DeskPalette.soft)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(field.title).font(.system(size: 13.5, weight: .medium))
                            Text(field.live || bro.value(field).trimmed.isEmpty ? field.detail : "已填写 · 点击查看或修改")
                                .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                                .multilineTextAlignment(.leading).lineLimit(2)
                        }
                        Spacer(minLength: 4)
                        TeamPill(audience == "all" ? "所有联系人" : audience == "selected" ? "指定 \(bro.recipients(field).count) 人" : "不公开",
                                 active: audience == "all" || audience == "selected")
                        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(DeskPalette.dim)
                    }
                    .padding(.vertical, 12).padding(.horizontal, 7)
                }.buttonStyle(DeskButtonStyle()).teamDivider()
            }
        }
        .sheet(item: $editing) { field in PersonalFieldEditor(bro: bro, field: field) }
    }
}

extension BroField {
    var broIcon: String {
        switch self {
        case .identity: "person.crop.circle"
        case .job: "briefcase"
        case .skills: "sparkles"
        case .status: "calendar"
        case .time: "clock"
        case .device: "laptopcomputer"
        case .knowledge: "book"
        }
    }
}

struct PersonalFieldEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var bro: BroDirectory
    let field: BroField
    @State private var audience: String
    @State private var text: String
    @State private var selected: Set<String>
    @State private var issue = ""
    @State private var original: Input

    private struct Input: Equatable {
        var text: String
        var audience: String
        var selected: Set<String>
    }

    @MainActor
    init(bro: BroDirectory, field: BroField) {
        self.bro = bro
        self.field = field
        let input = Input(text: field.live ? "" : bro.value(field), audience: bro.audience(field), selected: bro.recipients(field))
        _original = State(initialValue: input)
        _text = State(initialValue: input.text)
        _audience = State(initialValue: input.audience)
        _selected = State(initialValue: input.selected)
    }

    private var limit: Int { field == .knowledge ? 4000 : 1000 }
    private var liveSelection: Set<String> {
        selected.intersection(bro.contacts.filter { bro.network.bindingID($0.id) != nil }.map(\.id))
    }
    private var valid: Bool {
        guard audience != "selected" || !liveSelection.isEmpty else { return false }
        return field.live || (text.trimmed.count <= limit && (audience == "none" || !text.trimmed.isEmpty))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(field.title, systemImage: field.broIcon).teamPageTitle()
            Text(field.detail).teamCaption()
            if field.live {
                let value = bro.value(field)
                Text(verbatim: value.isEmpty ? "授权后，布洛会在有人提问时读取这一项。" : value)
                    .font(.system(size: 13)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 9))
            } else {
                TeamTextEditor(value: $text, label: "用于回答的内容", limit: limit, height: 92)
            }
            Picker("谁可以问", selection: $audience) {
                Text("不公开").tag("none")
                Text("所有联系人").tag("all")
                Text("指定联系人").tag("selected")
            }.pickerStyle(.segmented)
            switch audience {
            case "selected":
                if bro.contacts.isEmpty {
                    Text("还没有绑定联系人。请先选择「不公开」保存。").teamCaption()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(bro.contacts, id: \.id) { person in
                                Toggle("\(person.name) · \(person.broName)", isOn: Binding(
                                    get: { selected.contains(person.id) },
                                    set: { if $0 { selected.insert(person.id) } else { selected.remove(person.id) } }
                                )).toggleStyle(.checkbox).lineLimit(1)
                                .disabled(bro.network.bindingID(person.id) == nil)
                                .help(bro.network.bindingID(person.id) == nil ? "请等待对方升级并完成绑定" : person.name)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    }.frame(height: min(120, CGFloat(bro.contacts.count) * 26 + 20))
                        .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 9))
                }
            case "all":
                Text("当前和以后绑定的所有联系人都可以询问这一项。").teamCaption()
            default:
                Text("仅保存在这台 Mac 上。关闭后，布洛不会再用这一项回答。").teamCaption()
            }
            if !issue.isEmpty { TeamNotice(issue) }
            HStack(spacing: 10) {
                if original.audience != "none" {
                    Button("关闭此项共享", role: .destructive) { save(privateOnly: true) }
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .padding(23).frame(width: 505)
    }

    private func save(privateOnly: Bool = false) {
        let current = Input(text: field.live ? "" : bro.value(field), audience: bro.audience(field),
                            selected: bro.recipients(field))
        guard original == current else {
            issue = "这项授权已在其他位置修改，请关闭后重新核对。"
            return
        }
        let scope = privateOnly ? "none" : audience
        let fields = ["kind": field.rawValue, "value": privateOnly ? original.text : text.trimmed,
                      "audience": scope, "members": scope == "selected" ? liveSelection.sorted().joined(separator: ",") : ""]
        do {
            try bro.manage("personal", fields)
            dismiss()
        } catch { issue = error.localizedDescription }
    }
}
