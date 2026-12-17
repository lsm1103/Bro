import AppKit
import SwiftUI

private struct DeskTurn: Identifiable {
    let id: String
    var messages: [ChatMessage] = []

    static func grouped(_ messages: [ChatMessage]) -> [DeskTurn] {
        var result = [DeskTurn]()
        for message in messages {
            if result.last?.id != message.turnID {
                result.append(DeskTurn(id: message.turnID))
            }
            result[result.count - 1].messages.append(message)
        }
        return result
    }
}

private struct DeskBounds: PreferenceKey {
    static let defaultValue = CGRect.zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

/// 新回复会拉高文档，只有可视区的起点向上移才代表用户正在翻看旧消息。
struct TranscriptPosition {
    private var previous: CGRect?
    var following = true

    mutating func update(_ frame: CGRect, viewport: CGFloat) {
        defer { previous = frame }
        if frame.maxY <= viewport + 30 {
            following = true
        } else if let previous, frame.minY > previous.minY + 0.5,
                  abs(frame.height - previous.height) < 0.5 {
            following = false
        }
    }
}

private extension View {
    @ViewBuilder
    func trackTranscript(_ changed: @escaping (CGRect) -> Void) -> some View {
        if #available(macOS 15.0, *) {
            onScrollGeometryChange(for: CGRect.self) { geometry in
                CGRect(x: 0, y: -geometry.visibleRect.minY,
                       width: geometry.contentSize.width, height: geometry.contentSize.height)
            } action: { _, frame in
                changed(frame)
            }
        } else {
            onPreferenceChange(DeskBounds.self, perform: changed)
        }
    }
}

struct DeskTranscript: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var position = TranscriptPosition()
    @State private var limit = 24
    private let bottom = "desk-transcript-bottom"

    var body: some View {
        let turns = DeskTurn.grouped(model.messages)
        let last = model.messages.last
        GeometryReader { area in
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 28) {
                        if turns.count > limit {
                            Button {
                                let anchor = turns.suffix(limit).first?.id
                                position.following = false
                                limit += 24
                                if let anchor {
                                    DispatchQueue.main.async { reader.scrollTo(anchor, anchor: .top) }
                                }
                            } label: {
                                Label("查看更早的 \(min(24, turns.count - limit)) 轮对话",
                                      systemImage: "chevron.up")
                                    .font(.system(size: 12))
                                    .foregroundStyle(DeskPalette.soft)
                                    .padding(8)
                            }
                            .buttonStyle(DeskButtonStyle())
                            .frame(maxWidth: .infinity)
                        }
                        ForEach(turns.suffix(limit)) { turn in
                            DeskTurnView(turn: turn).id(turn.id)
                        }
                        Color.clear.frame(height: 1).id(bottom)
                    }
                    .frame(maxWidth: 740, alignment: .leading)
                    .padding(.horizontal, 34)
                    .padding(.top, 24)
                    .frame(maxWidth: .infinity)
                    .background(GeometryReader { feed in
                        Color.clear.preference(key: DeskBounds.self, value: feed.frame(in: .named("desk-feed")))
                    })
                }
                .coordinateSpace(name: "desk-feed")
                .trackTranscript { frame in
                    position.update(frame, viewport: area.size.height)
                    if model.isRunning && position.following && frame.maxY > area.size.height + 1 {
                        DispatchQueue.main.async {
                            if position.following { reader.scrollTo(bottom, anchor: .bottom) }
                        }
                    }
                }
                .onAppear {
                    DispatchQueue.main.async { reader.scrollTo(bottom, anchor: .bottom) }
                }
                .onChange(of: last) { _, updated in
                    if updated?.kind == .user { position.following = true }
                    if position.following {
                        DispatchQueue.main.async {
                            if position.following { reader.scrollTo(bottom, anchor: .bottom) }
                        }
                    }
                }
                .onChange(of: model.isRunning) { _, running in
                    if !running && position.following {
                        DispatchQueue.main.async {
                            if position.following { reader.scrollTo(bottom, anchor: .bottom) }
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if !position.following {
                        Button {
                            position.following = true
                            reader.scrollTo(bottom, anchor: .bottom)
                        } label: {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(DeskPalette.soft)
                                .frame(width: 31, height: 31)
                                .background(DeskPalette.paper, in: Circle())
                                .overlay(Circle().stroke(DeskPalette.border))
                                .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                        }
                        .buttonStyle(.plain)
                        .padding(.bottom, 8)
                        .help("跳到最新消息")
                        .accessibilityLabel("跳到最新消息")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DeskTurnView: View {
    @EnvironmentObject private var model: WorkspaceModel
    let turn: DeskTurn
    @State private var expanded: Bool?

    private var consultations: [ChatMessage] { turn.messages.filter { $0.kind == .consultation } }
    private var isDiscussion: Bool { consultations.first?.mode == .discuss }
    private var isActive: Bool { consultations.contains(where: \.isStreaming) }
    private var isOpen: Bool { expanded ?? (isDiscussion && !model.inspectorVisible) }
    private var speakers: [ChatMessage] {
        var seen = Set<String>()
        return consultations.filter { seen.insert($0.authorID ?? $0.id).inserted }
    }
    private var processTitle: String {
        let count = Set(consultations.compactMap(\.authorID)).count
        if isDiscussion { return "\(count) 位同事 \(isActive ? "正在讨论" : "参与讨论")" }
        return "\(isActive ? "正在咨询" : "已咨询") \(count) 位同事"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(turn.messages) { message in
                switch message.kind {
                case .user:
                    HStack(alignment: .top, spacing: 0) {
                        Spacer(minLength: 84)
                        VStack(alignment: .trailing, spacing: 6) {
                            if let scope = message.broProject {
                                Label(scope.isEmpty ? "联系人直问" : scope, systemImage: scope.isEmpty ? "person" : "folder")
                                    .font(.system(size: 11.5)).foregroundStyle(DeskPalette.dim)
                                    .lineLimit(1).padding(.horizontal, 8)
                                    .help(scope.isEmpty ? "本轮直接向联系人提问" : "本轮项目 · \(scope)")
                            }
                            Text(verbatim: message.text)
                                .font(.system(size: 14.5))
                                .lineSpacing(5)
                                .foregroundStyle(DeskPalette.ink)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .background(DeskPalette.bubble,
                                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                .contextMenu {
                                    Button("复制问题") { deskCopy(message.text) }
                                }
                        }
                    }
                case .consultation:
                    if message.id == consultations.first?.id { process }
                case .answer:
                    DeskAnswer(message: message)
                case .notice:
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "info.circle")
                        Text(verbatim: message.text).lineSpacing(4).textSelection(.enabled)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(DeskPalette.warm)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var process: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Button { expanded = !isOpen } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 12)
                        Text(processTitle).font(.system(size: 12.5))
                    }
                    .foregroundStyle(DeskPalette.soft)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isOpen ? "收起协作过程" : "查看各位同事的回复")
                if !isOpen {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            ForEach(speakers) { message in
                                Button { model.inspect(message) } label: {
                                    HStack(spacing: 5) {
                                        DeskAvatar(agent: model.agent(message.authorID), size: 19)
                                        Text(message.authorLabel ?? "参与者").font(.system(size: 12.5))
                                            .foregroundStyle(DeskPalette.soft)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain).help("查看这位同事收到的问题与答复")
                            }
                        }.fixedSize()
                        Button { model.inspect(speakers.first) } label: {
                            DeskFaces(people: speakers.compactMap { model.agent($0.authorID) }, size: 20)
                        }.buttonStyle(.plain).help("在分栏查看协作过程").accessibilityLabel("查看参与者")
                    }
                }
            }
            .onChange(of: model.inspectorVisible) { _, visible in if visible { expanded = nil } }
            if isOpen {
                VStack(alignment: .leading, spacing: 17) {
                    ForEach(consultations) { message in
                        DeskConsultation(message: message)
                            .background(alignment: .leading) {
                                if message.id != consultations.last?.id {
                                    Rectangle()
                                        .fill(DeskPalette.divider)
                                        .frame(width: 1)
                                        .padding(.leading, 11.5)
                                        .padding(.top, 26)
                                        .padding(.bottom, -12)
                                }
                            }
                    }
                }
            }
        }
    }
}

private struct DeskConsultation: View {
    @EnvironmentObject private var model: WorkspaceModel
    let message: ChatMessage

    var body: some View {
        let profile = model.agent(message.authorID)
        let label = message.authorLabel ?? profile?.label ?? "参与者"
        HStack(alignment: .top, spacing: 10) {
            DeskAvatar(agent: profile)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Button { model.inspect(message) } label: {
                        HStack(spacing: 7) {
                            if let profile, profile.label == label {
                                Text(profile.name).fontWeight(.semibold)
                                    .foregroundStyle(DeskPalette.ink)
                                Text(profile.role).foregroundStyle(DeskPalette.dim)
                            } else {
                                Text(label).fontWeight(.medium).foregroundStyle(DeskPalette.ink)
                            }
                            if !message.question.isEmpty {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(DeskPalette.dim)
                            }
                        }
                        .font(.system(size: 13))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(message.question.isEmpty)
                    .help("在布洛分栏查看发给这位同事的问题")
                    if let record = message.auditID {
                        Button { model.openAudit(record) } label: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(.system(size: 12))
                                .foregroundStyle(DeskPalette.dim)
                        }
                        .buttonStyle(.plain)
                        .help("查看读取记录")
                        .accessibilityLabel("查看 \(label) 的读取记录")
                    }
                    if let source = message.teamSource { Text(source).font(.caption).foregroundStyle(DeskPalette.success).lineLimit(1) }
                    if message.interrupted {
                        Text("已中断").font(.caption).foregroundStyle(DeskPalette.warm)
                    }
                }
                .frame(minHeight: 24)
                DeskMessageText(message: message, compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct DeskAnswer: View {
    @EnvironmentObject private var model: WorkspaceModel
    let message: ChatMessage
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if message.authorID == CodexService.hostID {
                Button { model.inspect(message) } label: {
                    Label((message.authorLabel ?? "Codex · 主持") + "结论", systemImage: "text.alignleft")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(DeskPalette.soft)
                }.buttonStyle(.plain).help("在分栏查看各方答复")
            } else if message.mode == .direct {
                let agent = model.agent(message.authorID)
                Button { model.inspect(message) } label: {
                    HStack(spacing: 7) {
                        DeskAvatar(agent: agent, size: 22)
                        Text(message.authorLabel ?? agent?.label ?? "直接回复")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(DeskPalette.ink)
                        Text(message.teamSource ?? "布洛").font(.system(size: 11.5))
                            .foregroundStyle(message.teamSource == nil ? DeskPalette.dim : DeskPalette.success)
                            .lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(DeskPalette.dim)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("在布洛分栏查看本次提问和读取记录")
            } else if message.mode == .discuss {
                Button { model.inspect(message) } label: {
                    Label("讨论总结", systemImage: "text.alignleft")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeskPalette.soft)
                }.buttonStyle(.plain).help("在布洛分栏查看这次讨论")
            }
            DeskMessageText(message: message)
            if !message.isStreaming {
                HStack(spacing: 5) {
                    if message.interrupted {
                        Text("已中断").font(.caption).foregroundStyle(DeskPalette.warm)
                    }
                    if let id = message.auditID {
                        action("clock.arrow.circlepath", auditTitle(id)) { model.openAudit(id) }
                    }
                    if !message.text.isEmpty && !message.interrupted {
                        let saved = model.isSaved(message)
                        if message.auditID != nil { Rectangle().fill(DeskPalette.border).frame(width: 1, height: 12) }
                        action(saved ? "bookmark.fill" : "bookmark", saved ? "已存到知识库" : "存到知识库") {
                            model.saveAsKnowledge(message)
                        }
                    }
                    if !message.text.isEmpty {
                        action(copied ? "checkmark" : "doc.on.doc", copied ? "已复制" : "复制") {
                            deskCopy(message.text)
                            copied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                        }
                    }
                }
                .padding(.leading, -4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func auditTitle(_ id: String) -> String {
        guard let sources = model.records.first(where: { $0.id == id })?.sources,
              !sources.isEmpty else { return "读取记录" }
        let type = sources.allSatisfy { $0.kind == .message } ? "对话" : "资料"
        return "读取了 \(sources.count) 段\(type)"
    }

    private func action(_ symbol: String, _ title: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 13))
                Text(title).font(.system(size: 12))
            }
            .foregroundStyle(DeskPalette.soft)
            .padding(.horizontal, 5)
            .frame(height: 26)
        }
        .buttonStyle(DeskButtonStyle(radius: 6))
    }
}

@MainActor
func deskCopy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
