import SwiftUI

struct DeskComposer: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Binding var focusTicket: Int
    @State private var showRoles = false
    @State private var showModes = false
    @State private var mention: DeskMention?
    @State private var cursor = 0
    @State private var focused = false

    private var candidates: [AgentProfile] {
        guard let mention else { return [] }
        if mention.filter.isEmpty { return model.availableAgents }
        return model.availableAgents.filter { $0.label.localizedCaseInsensitiveContains(mention.filter) }
    }
    private var needsTarget: Bool {
        (model.mode == .direct && model.targets.count != 1) ||
        (model.mode == .discuss && model.targets.count < 2)
    }

    var body: some View {
        let sessionID = model.session.id
        // 上一个会话失去焦点时，输入法可能还会提交最后一次文本变更。
        let draft = Binding<String>(
            get: { model.session.id == sessionID ? model.draft : "" },
            set: { if model.session.id == sessionID { model.draft = $0 } }
        )
        VStack(spacing: 6) {
            if model.isRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(model.status.isEmpty ? "正在处理…" : model.status)
                        .lineLimit(1).font(.system(size: 12))
                        .foregroundStyle(DeskPalette.soft)
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 4)
            }
            VStack(alignment: .leading, spacing: 6) {
                if !model.targets.isEmpty {
                    recipients
                }
                DeskPromptEditor(draft: draft, mention: $mention,
                                 isFocused: $focused, focusTicket: focusTicket,
                                 placeholder: model.messages.isEmpty
                                     ? "描述你的问题，输入 @ 指定联系人或项目成员"
                                     : "继续跟进，输入 @ 指定联系人或项目成员",
                                 shortcut: { command in
                                     model.session.id == sessionID ? handle(command) : true
                                 })
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 4)
                HStack(spacing: 3) {
                    DeskIconButton(name: "at", hint: "本轮问谁", size: 17) {
                        mention = nil
                        showRoles = true
                    }
                    .popover(isPresented: $showRoles, arrowEdge: .top) {
                        DeskParticipants(showParticipants: false, isPresented: $showRoles)
                            .environmentObject(model)
                    }
                    Button {
                        mention = nil
                        showModes = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: model.mode.icon).font(.system(size: 14))
                            Text(model.mode.title).font(.system(size: 13))
                            Image(systemName: "chevron.down").font(.system(size: 10))
                        }
                        .foregroundStyle(DeskPalette.soft)
                        .padding(.horizontal, 7)
                        .frame(height: 29)
                    }
                    .buttonStyle(DeskButtonStyle())
                    .help(model.mode.detail)
                    .popover(isPresented: $showModes, arrowEdge: .top) { modeMenu }
                    if needsTarget {
                        Button(model.mode == .direct ? "选择提问对象" : "选择至少两位") {
                            showRoles = true
                        }
                        .font(.system(size: 12))
                        .buttonStyle(.link)
                    }
                    Spacer(minLength: 5)
                    sendButton
                }
            }
            .padding(.top, 12)
            .padding(.bottom, 10)
            .padding(.horizontal, 12)
            .background {
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .fill(DeskPalette.compose)
                    .shadow(color: .black.opacity(0.055), radius: 5, y: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .stroke(focused ? DeskPalette.dim.opacity(0.75) : DeskPalette.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) {
                if mention != nil {
                    mentions
                        .alignmentGuide(.top) { $0[.bottom] + 6 }
                }
            }
            .zIndex(1)
            HStack(spacing: 10) {
                Button {
                    model.memberProject = model.session.project
                    model.page = .grants
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.shield").font(.system(size: 13))
                        Text(model.isDemo ? model.grantSummary : model.session.project.isEmpty ? "个人资料权限" : "项目共享授权").lineLimit(1)
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(DeskPalette.soft)
                    .padding(.horizontal, 6).frame(height: 25)
                }
                .buttonStyle(DeskButtonStyle())
                .help("查看共享授权")
                Spacer(minLength: 0)
                Label(model.session.project.isEmpty ? "不指定项目" : model.session.project, systemImage: model.session.project.isEmpty ? "bubble.left.and.bubble.right" : "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(DeskPalette.dim)
                    .lineLimit(1)
                    .padding(.trailing, 6)
                    .help(model.session.project.isEmpty ? "未限定项目，按本轮问题判断范围" : model.session.project)
            }
        }
        .frame(maxWidth: 780)
        .padding(.horizontal, 28)
        .padding(.bottom, 14)
        .padding(.top, 6)
        .onChange(of: mention) { _, _ in cursor = 0 }
        .onChange(of: showRoles) { _, shown in
            if !shown { focusTicket += 1 }
        }
    }

    private var recipients: some View {
        HStack(spacing: 7) {
            Text(model.mode == .discuss ? "本轮公开发言互见" : "仅本轮")
                .foregroundStyle(DeskPalette.dim).font(.system(size: 11)).fixedSize()
                .help(model.mode.detail)
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(model.targets) { agent in
                        Button { model.toggleTarget(agent.id) } label: {
                            HStack(spacing: 5) {
                                DeskAvatar(agent: agent, size: 18)
                                Text(agent.isMine ? "我的布洛" : agent.name).font(.system(size: 12)).lineLimit(1)
                                Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                            }
                            .foregroundStyle(DeskPalette.soft)
                            .padding(.leading, 4).padding(.trailing, 8)
                            .frame(height: 25)
                            .background(DeskPalette.bubble, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("取消选择 \(agent.label)")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: 26)
        }
        .padding(.horizontal, 4)
    }

    private var modeMenu: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach([ChatMode.auto, .direct, .discuss, .solo], id: \.self) { mode in
                Button {
                    model.mode = mode
                    showModes = false
                    if needsTarget {
                        DispatchQueue.main.async { showRoles = true }
                    } else {
                        focusTicket += 1
                    }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: mode.icon).font(.system(size: 15)).frame(width: 18)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(mode.title).font(.system(size: 13, weight: .medium))
                            Text(mode.detail).font(.system(size: 12)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 2)
                        if model.mode == mode {
                            Image(systemName: "checkmark").font(.system(size: 12, weight: .semibold))
                        }
                    }
                    .padding(.vertical, 9).padding(.horizontal, 10)
                }
                .buttonStyle(DeskButtonStyle(selected: model.mode == mode))
            }
        }
        .frame(width: 315)
        .padding(7)
    }

    private var sendButton: some View {
        let active = model.isRunning || (model.canSend && !needsTarget && mention == nil)
        return Button {
            if model.isRunning { model.cancel() } else { submit() }
        } label: {
            Image(systemName: model.isRunning ? "stop.fill" : "arrow.up")
                .font(.system(size: model.isRunning ? 12 : 16, weight: .semibold))
                .foregroundStyle(active ? DeskPalette.onButton : DeskPalette.dim)
                .frame(width: 31, height: 31)
                .background(active ? DeskPalette.button : DeskPalette.selected, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!active)
        .help(model.isRunning ? "停止生成（Esc）" : "发送（回车），换行（⇧ 回车）")
        .accessibilityLabel(model.isRunning ? "停止生成" : "发送消息")
    }

    private var mentions: some View {
        let people = candidates
        return VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("本轮问谁").font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                Spacer()
                DeskIconButton(name: "xmark", hint: "关闭选择", size: 11, side: 21) {
                    mention = nil
                }
            }
            .padding(.horizontal, 8).frame(height: 25)
            if people.isEmpty {
                Text("没有匹配的联系人或项目成员")
                    .font(.system(size: 13)).foregroundStyle(.secondary)
                    .padding(.horizontal, 8).frame(height: 36)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(Array(people.enumerated()), id: \.element.id) { index, person in
                                let picked = model.targets.contains { $0.id == person.id }
                                Button { choose(person) } label: {
                                    HStack(spacing: 9) {
                                        DeskAvatar(agent: person, size: 23)
                                        Text(person.isMine ? "我的布洛" : person.label).font(.system(size: 13)).lineLimit(1)
                                        if person.isRemote { Text("局域网").font(.caption2).foregroundStyle(DeskPalette.success) }
                                        Spacer()
                                        Text(picked ? "已选择" : "加入本轮")
                                            .font(.system(size: 11))
                                            .foregroundStyle(DeskPalette.dim)
                                    }
                                    .padding(.horizontal, 9).frame(height: 36)
                                }
                                .buttonStyle(DeskButtonStyle(selected: index == cursor))
                                .id(index)
                            }
                        }
                    }
                    .frame(height: min(185, CGFloat(people.count) * 37))
                    .onChange(of: cursor) { _, next in proxy.scrollTo(next) }
                }
            }
        }
        .padding(7)
        .frame(maxWidth: 385)
        .background(DeskPalette.paper, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(DeskPalette.border))
        .shadow(color: .black.opacity(0.1), radius: 10, y: 2)
    }

    private func handle(_ command: DeskPromptAction) -> Bool {
        if mention != nil {
            let people = candidates
            switch command {
            case .submit:
                if people.indices.contains(cursor) { choose(people[cursor]) }
            case .next:
                cursor = people.isEmpty ? 0 : (cursor + 1) % people.count
            case .previous:
                cursor = people.isEmpty ? 0 : (cursor + people.count - 1) % people.count
            case .dismiss:
                mention = nil
            }
            return true
        }
        if command == .submit {
            submit()
            return true
        }
        if command == .dismiss && model.isRunning {
            model.cancel()
            return true
        }
        return false
    }

    private func choose(_ agent: AgentProfile) {
        if let mention { model.draft = mention.removingToken(from: model.draft) }
        mention = nil
        if !model.targets.contains(where: { $0.id == agent.id }) {
            model.toggleTarget(agent.id)
        }
        focusTicket += 1
    }

    private func submit() {
        guard !model.isRunning else { return }
        if needsTarget { showRoles = true; return }
        guard model.canSend else { return }
        mention = nil
        model.send()
        focusTicket += 1
    }
}
