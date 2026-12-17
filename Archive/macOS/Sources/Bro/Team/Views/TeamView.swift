import SwiftUI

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

/// 各管理页面共用内容宽度。顶部导航由工作区统一提供。
struct BroPageBody<Content: View>: View {
    let content: Content

    init(@ViewBuilder _ content: () -> Content) { self.content = content() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 22).padding(.bottom, 34)
                .frame(maxWidth: .infinity)
        }
    }
}

struct BroDemoNotice: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var confirm = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.rectangle").font(.system(size: 21)).foregroundStyle(DeskPalette.soft)
            VStack(alignment: .leading, spacing: 5) {
                Text("正在使用离线演示").font(.system(size: 14, weight: .semibold))
                Text("演示资料单独保存。切换到个人工作区后，可以绑定联系人、互邀项目。").teamCaption()
            }
            Spacer(minLength: 0)
            Button("切换到我的工作区") { confirm = true }
                .buttonStyle(TeamActionStyle()).disabled(!model.tasks.isEmpty)
        }
        .padding(16).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
        .confirmationDialog("切换到我的工作区？", isPresented: $confirm, titleVisibility: .visible) {
            Button("切换工作区") {
                model.switchWorkspace()
                if !model.isDemo { model.page = .team }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("已有的联系和项目会恢复。使用真实模型时可能产生用量。")
        }
    }
}

struct BroAvatar: View {
    var name: String
    var online: Bool? = nil
    var size: CGFloat = 36
    var mine = false

    private var colors: (Color, Color) {
        if mine { return (DeskPalette.button, DeskPalette.onButton) }
        let index = name.utf8.reduce(0) { ($0 + Int($1)) % 4 }
        return [DeskPalette.purple, DeskPalette.blue, DeskPalette.amber, DeskPalette.mint][index]
    }

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.43, weight: .medium))
            .frame(width: size, height: size)
            .foregroundStyle(colors.1)
            .background(colors.0, in: Circle())
            .overlay(alignment: .bottomTrailing) {
                if let online {
                    Circle().fill(online ? DeskPalette.success : DeskPalette.dim)
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(DeskPalette.paper, lineWidth: 2))
                }
            }
            .accessibilityHidden(true)
    }
}

struct BroIdentityRow<Trailing: View>: View {
    let person: PeerPerson
    let online: Bool?
    let detail: String
    let mine: Bool
    let trailing: Trailing

    init(_ person: PeerPerson, online: Bool? = nil, detail: String, mine: Bool = false,
         @ViewBuilder trailing: () -> Trailing) {
        self.person = person
        self.online = online
        self.detail = detail
        self.mine = mine
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 12) {
            BroAvatar(name: person.name, online: online, mine: mine)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    Text(verbatim: person.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        .help(person.name)
                    if mine { TeamPill("我") }
                    if let online {
                        Text(online ? "在线" : "离线").font(.system(size: 12))
                            .foregroundStyle(online ? DeskPalette.success : DeskPalette.dim).fixedSize()
                    }
                }
                Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                    .lineLimit(2).help(detail)
            }
            Spacer(minLength: 0)
            trailing
        }
        .padding(.vertical, 13)
        .teamDivider()
    }
}

struct BroNetworkStatus: View {
    @ObservedObject var bro: BroDirectory

    var body: some View {
        HStack(spacing: 7) {
            let online = bro.ready && bro.network.running
            Circle().fill(online ? DeskPalette.success : DeskPalette.dim).frame(width: 7, height: 7)
            Text(!bro.ready ? "待设置" : !online ? "已离线" : bro.paused ? "已暂停接收" : "本机在线")
                .font(.system(size: 12))
                .foregroundStyle(online && !bro.paused ? DeskPalette.success : DeskPalette.soft)
        }
    }
}

/// 公共样式。按钮只提交界面上明确显示和确认的意图。
struct BroSectionTitle<Trailing: View>: View {
    let title: String
    let trailing: Trailing
    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: 9) {
            Text(verbatim: title).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DeskPalette.ink).lineLimit(2)
            Spacer(minLength: 0)
            trailing
        }
    }
}

struct BroNetworkBanner: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory

    var body: some View {
        if !bro.issue.isEmpty { TeamNotice(bro.issue) }
        if bro.ready && (!bro.network.running || bro.paused) {
            HStack(spacing: 12) {
                Image(systemName: bro.network.running ? "pause.circle" : "wifi.slash")
                    .foregroundStyle(DeskPalette.soft)
                Text(bro.network.running ? "已暂停接收咨询。其他人暂时无法向你的布洛提问。" : "连接已关闭，你仍可以查看本机记录。")
                    .teamCaption()
                Spacer(minLength: 0)
                Button(bro.network.running ? "恢复接收" : "开启连接") {
                    let resume = bro.network.running
                    _ = model.perform { try bro.manage(resume ? "pause" : "network", ["enabled": resume ? "false" : "true"]) }
                }.fixedSize()
            }.padding(14).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}
