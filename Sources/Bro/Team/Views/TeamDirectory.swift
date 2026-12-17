import SwiftUI

struct PeopleView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @State private var tab: Area = .contacts
    @State private var selection: String?
    @State private var query = ""
    @State private var prompt: Prompt?
    @State private var initialized = false

    @State private var sharingPlugin = false
    private let installLine = "请阅读 https://raw.githubusercontent.com/lsm1103/Bro/main/install.md ，识别我的操作系统，按对应步骤为当前应用安装或升级布洛，保留现有数据并验证安装结果。授权、绑定和邀请由我确认。"
    @State private var enteringCode = false
    @State private var shortCode = ""

    private enum Area { case contacts, nearby, requests }
    private enum Prompt: Identifiable {
        case check(PeerBinding)
        case release(PeerPerson)
        var id: String {
            switch self {
            case .check(let request): "check." + request.id
            case .release(let person): "release." + person.id
            }
        }
    }

    private var nearby: [PeerPerson] {
        let known = Set(bro.contacts.map(\.id) + bro.network.requests.map(\.person.id) + [bro.myID])
        return bro.network.nearby.filter { !known.contains($0.id) }
    }

    var body: some View {
        BroPageBody {
            if model.isDemo {
                BroDemoNotice()
                preview
            } else {
                HStack {
                    Text("同事还没安装布洛？").teamCaption()
                    Spacer()
                    Button { sharingPlugin = true } label: {
                        Label("分享插件", systemImage: "square.and.arrow.up")
                    }
                }
                .sheet(isPresented: $sharingPlugin) {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("分享布洛插件").font(.title2.bold())
                        Text("让同事把下面这句话粘贴到 Codex、Claude Code 或 Antigravity。").teamCaption()
                        Text(installLine).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Spacer()
                            Button("关闭") { sharingPlugin = false }.keyboardShortcut(.cancelAction)
                            Button("复制安装说明") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(installLine, forType: .string)
                                sharingPlugin = false
                                model.announce("已复制安装说明")
                            }.keyboardShortcut(.defaultAction)
                        }
                    }.padding(24).frame(width: 480)
                }
                if let host = model.setupHost { BroPluginNotice(host: host) }
                if !bro.ready {
                    BroIdentityEditor(bro: bro, onboarding: true)
                } else {
                    BroNetworkBanner(bro: bro)
                    navigation
                    if bro.network.running && !bro.network.requests.contains(where: { $0.viaCode }) {
                        codePanel
                    }
                    switch tab {
                    case .contacts: contacts
                    case .nearby: discovery
                    case .requests: requests
                    }
                }
            }
        }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            if !bro.network.requests.isEmpty { tab = .requests }
            else if bro.contacts.isEmpty { tab = .nearby }
        }
        .onChange(of: bro.network.requests.map(\.id)) { _, _ in
            if bro.network.requests.contains(where: { $0.viaCode }) {
                tab = .requests
                enteringCode = false
                shortCode = ""
            }
        }
        .onChange(of: bro.ready) { _, ready in if ready { tab = .nearby } }
        .onChange(of: bro.contacts.map(\.id)) { before, after in
            if tab == .requests && bro.network.requests.isEmpty && !Set(after).subtracting(before).isEmpty {
                tab = .contacts
                model.announce("绑定完成，已添加到联系人")
            }
        }
        .onChange(of: tab) { _, _ in query = "" }
        .sheet(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } })) {
            if let selection {
                ContactDetails(bro: bro, id: selection)
                    .environmentObject(model)
            }
        }
        .alert(item: $prompt) { item in
            switch item {
            case .check(let request):
                Alert(title: Text("确认两边都是 \(request.code) 吗？"),
                      message: Text("请和\(request.person.name)本人核对号码。双方确认后可以直接对话，个人资料按各自的授权回答。"),
                      primaryButton: .default(Text("号码相同，确认绑定")) { confirm(request) },
                      secondaryButton: .cancel(Text("返回核对")))
            case .release(let person):
                Alert(title: Text("解除与\(person.name)的绑定？"),
                      message: Text("对方将无法再通过联系人权限询问个人资料。共同项目和历史会话保留，仍可按项目权限提问。"),
                      primaryButton: .destructive(Text("解除绑定")) {
                          _ = model.perform { try bro.manage("unbind", ["id": person.id]) }
                      },
                      secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private var codePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let invite = bro.network.codeInvitation {
                HStack {
                    Text(verbatim: invite.digits).font(.title2.monospacedDigit()).textSelection(.enabled)
                    Spacer()
                    Button("复制邀请码") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(invite.digits, forType: .string)
                        model.announce("已复制邀请码")
                    }
                    Button("作废") { _ = model.perform { try bro.manage("cancelCode") } }
                }
                Text("仅发给对方，\(invite.expiry.formatted(date: .omitted, time: .standard)) 前有效，限一次。收到申请后点同意即可添加联系人，不会自动加入项目。").teamCaption()
            } else if bro.network.codeSearch != nil {
                HStack {
                    Text("正在查找邀请…")
                    Spacer()
                    Button("取消申请") { _ = model.perform { try bro.manage("cancelCode") } }
                }
            } else if enteringCode {
                HStack {
                    TextField("八位数字邀请码", text: $shortCode).onSubmit(submitCode)
                    Button("取消") { enteringCode = false; shortCode = "" }
                    Button("申请添加", action: submitCode)
                }
                Text("发送你的名字和布洛名，等对方同意后添加为联系人。").teamCaption()
            } else {
                HStack {
                    Text("附近找不到人？同一局域网内可用邀请码。").teamCaption()
                    Spacer()
                    Button("生成邀请码") { _ = model.perform { try bro.manage("makeCode") } }
                    Button("输入邀请码") { enteringCode = true }
                }
            }
        }.padding(12).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
    }

    private func submitCode() {
        if model.perform({ try bro.manage("useCode", ["code": shortCode]) }) {
            shortCode = ""
            enteringCode = false
        }
    }

    private var navigation: some View {
        HStack(spacing: 12) {
            Picker("联系人页面", selection: $tab) {
                Text("我的联系人 · \(bro.contacts.count)").tag(Area.contacts)
                Text("附近的人").tag(Area.nearby)
                Text(bro.network.requests.isEmpty ? "绑定申请" : "绑定申请 · \(bro.network.requests.count)").tag(Area.requests)
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer(minLength: 0)
            Button { model.page = .agents } label: {
                Label(bro.visible ? "附近可见" : "附近隐藏", systemImage: bro.visible ? "eye" : "eye.slash")
            }.buttonStyle(.plain).foregroundStyle(DeskPalette.soft).font(.system(size: 12))
                .help("在「我的布洛」中修改附近可见性")
        }
    }

    @ViewBuilder private var contacts: some View {
        if bro.contacts.isEmpty {
            ContentUnavailableView {
                Label("还没有联系人", systemImage: "person.crop.circle.badge.plus")
            } description: {
                Text("绑定后可以直接提问，无需先创建项目。")
            } actions: {
                Button("查看附近的人") { tab = .nearby }
            }.frame(minHeight: 235)
        } else {
            let entries = bro.contacts.filter(matches)
            DeskLibrarySearch(placeholder: "搜索联系人或布洛名称", text: $query)
            if entries.isEmpty {
                ContentUnavailableView("没有匹配的联系人", systemImage: "magnifyingglass")
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(entries, id: \.id) { person in
                    let count = commonProjects(for: person.id).count
                    let online = bro.online(person.id)
                    let shared = count > 0 ? "\(count) 个共同项目" : "暂无共同项目"
                    BroIdentityRow(person, online: online, detail: "\(person.broName) · \(shared)") {
                        HStack(spacing: 9) {
                            Button("对话") { model.startChat(with: person.id) }
                                .disabled(!online).help(online ? "开始一条直接对话" : "对方上线后可提问")
                                .accessibilityLabel("和\(person.name)对话")
                            Button("详情") { selection = person.id }
                                .accessibilityLabel("查看\(person.name)的详情")
                            Menu {
                                Button("解除绑定…", role: .destructive) { prompt = .release(person) }
                            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
                                .menuIndicator(.hidden).menuStyle(.button)
                                .buttonStyle(DeskButtonStyle()).fixedSize()
                                .accessibilityLabel("管理联系人\(person.name)")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var discovery: some View {
        if nearby.isEmpty {
            ContentUnavailableView {
                Label(bro.network.running ? "暂未发现新联系人" : "连接已关闭", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text("让对方在同一局域网打开布洛，并在「我的布洛」中允许附近的人发现。已绑定和申请中的人会自动隐藏。")
            }.frame(minHeight: 240)
        } else {
            Text("只显示同一局域网中愿意被发现的人。发送申请后，请和对方核对两边的号码。").teamCaption()
            if nearby.count > 6 || !query.isEmpty {
                DeskLibrarySearch(placeholder: "搜索附近的人", text: $query)
            }
            let entries = nearby.filter(matches)
            if entries.isEmpty { Text("没有匹配的人").teamCaption() }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(entries, id: \.id) { person in
                    BroIdentityRow(person, detail: person.broName) {
                        Button("申请绑定") {
                            if model.perform({ try bro.manage("bind", ["id": person.id]) }) {
                                tab = .requests
                            }
                        }
                        .buttonStyle(TeamActionStyle()).disabled(!bro.network.running)
                        .accessibilityLabel("申请绑定\(person.name)")
                    }
                }
            }
        }
    }

    @ViewBuilder private var requests: some View {
        if bro.network.requests.isEmpty {
            ContentUnavailableView {
                Label("没有待处理的绑定申请", systemImage: "person.badge.clock")
            } description: {
                Text("你可以在「附近的人」中申请绑定。")
            } actions: {
                Button(bro.contacts.isEmpty ? "查看附近的人" : "返回联系人") {
                    tab = bro.contacts.isEmpty ? .nearby : .contacts
                }
            }.frame(minHeight: 235)
        } else {
            if bro.network.requests.contains(where: { !$0.viaCode }) {
                Text("通过附近的人添加时，请先和对方核对两边的号码。").teamCaption()
            }
            ForEach(bro.network.requests, id: \.id) { request in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        BroAvatar(name: request.person.name)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: request.person.name).fontWeight(.semibold).lineLimit(1)
                            Text(request.incoming ? "希望与你绑定" : "你发出的申请").teamCaption()
                        }
                        Spacer()
                        if request.viaCode {
                            Text(request.person.broName).teamCaption()
                        } else {
                            Text(verbatim: request.code).font(.system(size: 21, weight: .medium, design: .monospaced))
                                .tracking(2).textSelection(.enabled)
                                .accessibilityLabel("核对号码 \(request.code)")
                        }
                    }
                    HStack(spacing: 10) {
                        if request.viaCode {
                            Text(request.incoming ? "对方使用了你的邀请码，请确认是你邀请的人。" : "已发送申请，等待对方同意。").teamCaption()
                        } else if request.confirmed { Text("你已确认，正在等对方确认。").teamCaption() }
                        else if request.code.isEmpty { Text("正在建立连接…").teamCaption() }
                        Spacer()
                        Button(request.incoming ? "拒绝" : "取消申请", role: .destructive) {
                            _ = model.perform { try bro.manage("refuse", ["id": request.id]) }
                        }
                        if request.viaCode && request.incoming && !request.confirmed {
                            Button("同意") {
                                _ = model.perform { try bro.manage("approveCode", ["id": request.id]) }
                            }.buttonStyle(TeamActionStyle())
                        } else if !request.viaCode && !request.confirmed {
                            Button("核对并确认") {
                                prompt = .check(request)
                            }.buttonStyle(TeamActionStyle()).disabled(request.code.isEmpty)
                        }
                    }
                }.padding(16).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("示例联系人").teamPageTitle().padding(.bottom, 8)
            ForEach(model.agents.filter { !$0.isMine && $0.enabled }) { profile in
                HStack(spacing: 12) {
                    DeskAvatar(agent: profile, size: 32)
                    Text(profile.label)
                    Spacer()
                    Button("试着提问") {
                        model.newSession()
                        model.inviteToCurrent(profile)
                    }
                }.padding(.vertical, 12).teamDivider()
            }
        }
    }

    private func confirm(_ check: PeerBinding) {
        guard bro.network.requests.contains(where: { $0 == check && !$0.confirmed }) else {
            model.announce("申请已变化，请重新核对")
            return
        }
        _ = model.perform { try bro.manage("confirm", ["id": check.id, "code": check.code]) }
    }

    private func commonProjects(for id: String) -> [BroProject] {
        bro.projects.filter { p in p.members.contains { $0.id == id } }
    }

    private func matches(_ person: PeerPerson) -> Bool {
        query.trimmed.isEmpty || [person.name, person.broName].contains { $0.localizedStandardContains(query.trimmed) }
    }
}

private struct ContactDetails: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var bro: BroDirectory
    let id: String
    @State private var editing: BroField?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("联系人详情").teamPageTitle()
                Spacer()
                DeskIconButton(name: "xmark", hint: "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let person = bro.contacts.first(where: { $0.id == id }) {
                BroIdentityRow(person, online: bro.online(id), detail: person.broName) {
                    Button("对话") {
                        dismiss()
                        model.startChat(with: id)
                    }.buttonStyle(TeamActionStyle()).disabled(!bro.online(id))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        let projects = bro.projects.filter { $0.members.contains { $0.id == id } }
                        Text("共同项目 · \(projects.count)").fontWeight(.semibold)
                        if projects.isEmpty { Text("没有共同项目，仍可询问已授权的个人信息。").teamCaption() }
                        ForEach(projects, id: \.id) { project in
                            HStack {
                                Label(project.name, systemImage: "folder").lineLimit(1)
                                Spacer()
                                Button("查看成员") {
                                    dismiss()
                                    model.openMembers(for: project.name)
                                }
                            }.padding(.vertical, 3)
                        }
                        Divider().padding(.vertical, 6)
                        Text("我对\(person.name)开放的个人资料").fontWeight(.semibold)
                        Text("点开一项可调整这项资料的内容和可询问的联系人。").teamCaption()
                        ForEach(BroField.allCases) { field in
                            let allowed = bro.allows(field, to: id)
                            Button { editing = field } label: {
                                HStack {
                                    Label(field.title, systemImage: field.broIcon)
                                    Spacer()
                                    TeamPill(allowed ? "可以问" : "不公开", active: allowed)
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary).font(.caption)
                                }.padding(7)
                            }.buttonStyle(DeskButtonStyle())
                        }
                    }.padding(.trailing, 5)
                }
            } else {
                ContentUnavailableView("这位联系人已解除绑定", systemImage: "person.crop.circle.badge.xmark")
            }
        }.padding(22).frame(width: 496, height: 512)
        .sheet(item: $editing) { field in PersonalFieldEditor(bro: bro, field: field) }
    }
}
