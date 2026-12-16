import SwiftUI

struct InspectorLayout {
    let width: CGFloat
    let floating: Bool

    init(available: CGFloat, sidebar: Bool) {
        width = min(360, max(302, (available * 0.35).rounded()))
        floating = available - width < (sidebar ? 540 : 628)
    }
}

/// 分栏没有第二个输入框。切换轮次只改变正在查看的内容，不改变下一句的接收者。
struct SessionInspector: View {
    @EnvironmentObject private var model: WorkspaceModel
    private var questions: [ChatMessage] { model.messages.reversed().filter { $0.kind == .user } }

    var body: some View {
        let messages = model.turnMessages
        let records = model.turnRecords
        let scope = messages.first { $0.kind == .user }?.broProject ?? model.session.project
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("本次协作").font(.system(size: 14, weight: .semibold))
                Spacer()
                DeskIconButton(name: "arrow.up.left.and.arrow.down.right", hint: "打开布洛工作区", size: 13) {
                    model.openWorkspace()
                }
                DeskIconButton(name: "xmark", hint: "关闭分栏", size: 13) { model.inspectorVisible = false }
            }.frame(height: 54).padding(.leading, 19).padding(.trailing, 12)
            if let prompt = messages.first(where: { $0.kind == .user }) {
                selector(prompt)
                Divider().padding(.top, 14)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(messages.filter { $0.kind != .user }) { message in
                                if message.kind == .notice {
                                    Label(message.text, systemImage: "info.circle").font(.callout)
                                        .foregroundStyle(DeskPalette.warm)
                                } else {
                                    InspectorReply(message: message, log: records.first { $0.id == message.auditID })
                                        .id(message.id)
                                }
                            }
                            if model.isRunning && model.inspectedTurn == model.messages.last?.turnID {
                                HStack(spacing: 7) {
                                    ProgressView().controlSize(.mini)
                                    Text(model.status).font(.callout).foregroundStyle(DeskPalette.soft)
                                }
                            }
                            if !records.isEmpty { history(records) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 19).padding(.vertical, 19)
                    }
                    .id(prompt.turnID)
                    .onChange(of: model.inspectedMessageID, initial: true) { _, id in
                        guard let id else { return }
                        DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
                    }
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "bubble.left.and.bubble.right").font(.title2)
                    Text("还没有发起协作").fontWeight(.medium).foregroundStyle(DeskPalette.ink)
                    Text("在对话框里提问，或用 @ 指定联系人。\n发出的提问和回复会显示在这里。")
                        .font(.callout).lineSpacing(4).multilineTextAlignment(.center)
                }
                .foregroundStyle(DeskPalette.dim)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Rectangle().fill(DeskPalette.divider).frame(height: 1)
            Button {
                model.memberProject = scope
                model.page = .grants
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "checkmark.shield")
                    Text("共享授权")
                    Spacer()
                    Text(scope.isEmpty ? "个人资料" : scope).lineLimit(1)
                    Image(systemName: "chevron.right").font(.caption2)
                }.padding(.horizontal, 9).frame(height: 32)
                .font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
            }.buttonStyle(DeskButtonStyle()).padding(10)
        }
        .foregroundStyle(DeskPalette.ink)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("布洛会话分栏")
    }

    private func selector(_ question: ChatMessage) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(question.mode.title).font(.system(size: 12, weight: .medium))
                Spacer()
                Menu {
                    ForEach(questions) { item in
                        Button {
                            model.inspect(item)
                        } label: {
                            let name = item.text.singleLine.shortened(26)
                            if item.turnID == question.turnID { Label(name, systemImage: "checkmark") }
                            else { Text(name) }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(question.turnID == questions.first?.turnID ? "最新一轮" : "较早一轮")
                        if questions.count > 1 { Image(systemName: "chevron.down").font(.caption2) }
                    }.font(.system(size: 12)).padding(.vertical, 3)
                }
                .menuIndicator(.hidden).menuStyle(.button).buttonStyle(.plain)
                .disabled(questions.count < 2)
                .fixedSize().help("切换要查看的轮次")
            }.foregroundStyle(DeskPalette.dim)
            if let scope = question.broProject {
                Label(scope.isEmpty ? "联系人直问" : scope, systemImage: scope.isEmpty ? "person" : "folder")
                    .font(.system(size: 11.5)).foregroundStyle(DeskPalette.dim).lineLimit(1)
            }
            Text(verbatim: question.text).font(.system(size: 13, weight: .medium))
                .lineSpacing(4).lineLimit(3).help(question.text).textSelection(.enabled)
        }.padding(.horizontal, 19)
    }

    private func history(_ records: [ReadRecord]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider().padding(.bottom, 6)
            Text("读取记录").font(.system(size: 12, weight: .medium)).foregroundStyle(DeskPalette.dim)
            ForEach(records) { log in
                Button { model.openAudit(log.id) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                        Text(log.stage.rawValue)
                        Text("·")
                        Text(log.recipient).lineLimit(1)
                        Spacer(minLength: 4)
                        if log.finishedAt == nil {
                            Text("进行中")
                        } else if !["已完成", "演示完成"].contains(log.outcome) {
                            Text(log.outcome).foregroundStyle(DeskPalette.warm)
                        } else if log.sources.isEmpty { Text("无附加资料") }
                        else { Text("\(log.sources.count) 段") }
                        Image(systemName: "chevron.right").font(.system(size: 9))
                    }.font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                    .padding(.vertical, 6).padding(.horizontal, 4)
                }.buttonStyle(DeskButtonStyle()).help("查看发送内容、读取来源和授权")
            }
        }
    }
}

private struct InspectorReply: View {
    @EnvironmentObject private var model: WorkspaceModel
    let message: ChatMessage
    let log: ReadRecord?
    @State private var expanded = false

    var body: some View {
        let profile = model.agent(message.authorID)
        let conclusion = message.kind == .answer && message.mode != .direct
        let name = message.authorLabel ?? profile?.label ?? "参与者"
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                DeskAvatar(agent: profile, size: 21)
                Text(message.authorID == CodexService.hostID ? (message.authorLabel ?? "Codex · 主持") + "结论" : conclusion ? "我的布洛的结论" : name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1).help(name)
                Spacer(minLength: 2)
                if message.interrupted {
                    Text("已中断").font(.caption).foregroundStyle(DeskPalette.warm)
                } else if conclusion && !message.isStreaming {
                    let saved = model.isSaved(message)
                    DeskIconButton(name: saved ? "bookmark.fill" : "bookmark",
                                   hint: saved ? "查看知识" : "存到知识库", size: 12, side: 22) {
                        model.saveAsKnowledge(message)
                    }
                }
            }
            if let log, let fragment = log.relayedExcerpt {
                VStack(alignment: .leading, spacing: 4) {
                    Button { model.openAudit(log.id) } label: {
                        Label(fragment.origin, systemImage: "arrowshape.turn.up.right")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .help("核对转述的原话和接收范围")
                    Text(verbatim: fragment.text).font(.system(size: 12.5))
                        .lineSpacing(4).textSelection(.enabled)
                }
                .padding(.leading, 9)
                .overlay(alignment: .leading) { Rectangle().fill(DeskPalette.border).frame(width: 2) }
                .foregroundStyle(DeskPalette.soft)
            } else if log?.stage == .respond {
                Text("回应本轮公开发言").font(.caption).foregroundStyle(DeskPalette.dim)
            } else if message.kind == .consultation && message.mode != .discuss && !message.question.isEmpty {
                Text(verbatim: message.question)
                    .font(.system(size: 12.5)).foregroundStyle(DeskPalette.soft).lineSpacing(4)
                    .padding(.leading, 9)
                    .overlay(alignment: .leading) { Rectangle().fill(DeskPalette.border).frame(width: 2) }
                    .textSelection(.enabled)
            }
            if !message.text.isEmpty {
                Text(verbatim: expanded ? message.text : message.text.shortened(240))
                    .font(.system(size: 13)).lineSpacing(4).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if message.text.count > 240 {
                    Button(expanded ? "收起回复" : "展开回复") { expanded.toggle() }
                        .buttonStyle(.link).font(.caption)
                }
            }
            if let log, message.kind == .consultation {
                Text(log.disclosureLabel).font(.system(size: 11.5)).foregroundStyle(DeskPalette.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if message.id == model.inspectedMessageID {
                RoundedRectangle(cornerRadius: 10).fill(DeskPalette.rail).padding(-9)
            }
        }
    }
}
