import AppKit
import SwiftUI

struct DeskSidebar: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Binding var editing: DeskEdit?
    @State private var collapsed: Set<String> = []

    var body: some View {
        let byProject = Dictionary(grouping: model.sessions, by: \.project)
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                DeskIconButton(name: "sidebar.left", hint: "收起侧栏") {
                    model.sidebarVisible = false
                }
            }.frame(height: 54)

            VStack(spacing: 1) {
                navButton("新建会话", icon: "square.and.pencil", shortcut: "⌘N") {
                    model.newSession()
                }
                navButton("搜索会话", icon: "magnifyingglass", shortcut: "⌘F") {
                    model.searchVisible = true
                }
                navButton("布洛", icon: "bubble.left.and.bubble.right", selected: model.page != .chat && model.page != .team) {
                    if model.page == .team { model.page = .agents } else { model.openWorkspace() }
                }
                if model.isDemo {
                    navButton("局域网团队", icon: "person.2", selected: model.page == .team) { model.page = .team }
                } else {
                    TeamSidebarLink(team: model.team, desk: model.team.desk)
                }
            }

            HStack(spacing: 4) {
                Text("项目")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(DeskPalette.dim)
                Spacer()
                DeskIconButton(name: "folder.badge.plus", hint: "新建项目", size: 13, side: 25) {
                    editing = .project(current: false)
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, 2)
            .padding(.top, 16)
            .padding(.bottom, 3)

            TimelineView(.periodic(from: .now, by: 60)) { clock in
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(model.projects, id: \.self) { name in
                                project(name)
                                    .padding(.top, name == model.projects.first ? 0 : 8)
                                if !collapsed.contains(name) {
                                    ForEach(byProject[name] ?? []) { chat in
                                        thread(chat, now: clock.date)
                                            .id(chat.id)
                                    }
                                }
                            }
                        }.padding(.bottom, 20)
                    }
                    .onChange(of: model.session.id) { _, id in
                        collapsed.remove(model.session.project)
                        DispatchQueue.main.async { reader.scrollTo(id) }
                    }
                }
            }

            Rectangle().fill(DeskPalette.divider).frame(height: 1)
            Button { model.showSettings() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "person.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(DeskPalette.soft)
                        .frame(width: 30, height: 30)
                        .background(DeskPalette.selected, in: Circle())
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.primary.name)
                            .font(.system(size: 13, weight: .semibold))
                        Text(model.isDemo ? "本机演示 · 配置接入" : "本机工作区 · ACP")
                            .font(.system(size: 11))
                            .foregroundStyle(model.isDemo ? DeskPalette.warm : DeskPalette.dim)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14))
                        .foregroundStyle(DeskPalette.soft)
                }
                .padding(.horizontal, 8)
                .frame(height: 48)
            }
            .buttonStyle(DeskButtonStyle())
            .padding(.top, 6)
            .help(model.isDemo ? "当前为本机演示。点此配置 ACP 智能体。" : "工作身份与设置  ⌘,")
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
        .foregroundStyle(DeskPalette.ink)
        .background(DeskPalette.rail)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("会话侧栏")
    }

    private func navButton(_ title: String, icon: String, selected: Bool = false,
                           shortcut: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: 18)
                Text(title).font(.system(size: 14))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
        }
        .buttonStyle(DeskButtonStyle(selected: selected))
        .help(shortcut.map { "\(title)  \($0)" } ?? title)
    }

    private func project(_ name: String) -> some View {
        let folded = collapsed.contains(name)
        return HStack(spacing: 2) {
            Button {
                if folded { collapsed.remove(name) } else { collapsed.insert(name) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: folded ? "folder" : "folder.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(folded ? DeskPalette.soft : DeskPalette.dim)
                        .frame(width: 17)
                    Text(name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 2)
                    if folded {
                        Image(systemName: "chevron.right").font(.system(size: 10))
                    }
                }
                .foregroundStyle(DeskPalette.soft)
                .padding(.horizontal, 9)
                .frame(height: 30)
            }
            .buttonStyle(DeskButtonStyle())
            .help((folded ? "展开 " : "收起 ") + name)
            DeskIconButton(name: "square.and.pencil", hint: "在「\(name)」新建会话", size: 13, side: 27) {
                collapsed.remove(name)
                model.newSession(project: name)
            }
        }
    }

    private func thread(_ session: ChatSession, now: Date) -> some View {
        let selected = model.page == .chat && session.id == model.session.id
        let hasDraft = !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let title = hasDraft && session.title == "新会话" ? session.draft.singleLine.shortened(32) : session.title
        return Button {
            model.openSession(session.id)
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.tasks[session.id] != nil {
                    ProgressView().controlSize(.mini).accessibilityLabel("正在回复")
                } else {
                    Text(hasDraft ? "草稿" : deskSessionTime(session.updatedAt, now: now))
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(hasDraft ? DeskPalette.warm : DeskPalette.dim)
                        .fixedSize()
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 9)
            .frame(height: 32)
        }
        .buttonStyle(DeskButtonStyle(selected: selected))
        .help(title)
        .contextMenu {
            DeskSessionActions(session: session, editing: $editing)
        }
    }
}

struct DeskSessionActions: View {
    let session: ChatSession
    @Binding var editing: DeskEdit?

    var body: some View {
        Button {
            editing = .rename(session)
        } label: {
            Label("重命名…", systemImage: "pencil")
        }
        Button {
            editing = .archive(session)
        } label: {
            Label("归档会话…", systemImage: "archivebox")
        }
    }
}

private func deskSessionTime(_ date: Date, now: Date) -> String {
    let calendar = Calendar.current
    let elapsed = max(0, Int(now.timeIntervalSince(date)))
    if elapsed < 60 { return "刚刚" }
    if elapsed < 3600 { return "\(elapsed / 60) 分钟" }
    if calendar.isDate(date, inSameDayAs: now) { return "\(elapsed / 3600) 小时" }
    if calendar.isDateInYesterday(date) { return "昨天" }
    return "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date))"
}

enum DeskEdit: Identifiable {
    case rename(ChatSession)
    case archive(ChatSession)
    case project(current: Bool)

    var id: String {
        switch self {
        case .rename(let session): return "rename-" + session.id
        case .archive(let session): return "archive-" + session.id
        case .project(let current): return "project-\(current)"
        }
    }

    var title: String {
        switch self {
        case .rename: return "重命名会话"
        case .archive: return "归档会话"
        case .project: return "新建项目"
        }
    }
}

struct DeskEditSheet: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    let request: DeskEdit
    @State private var name = ""
    @FocusState private var focused: Bool

    private var value: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        if case .project = request { return model.projects.contains(value) }
        return false
    }
    private var archiveTarget: ChatSession? {
        if case .archive(let session) = request { return session }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.title).font(.headline)
            if let session = archiveTarget {
                Text("归档后，「\(session.title)」将从侧栏移除。")
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                TextField("名称", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .controlSize(.large)
                    .onSubmit(commit)
                if duplicate {
                    Text("这个项目已经存在。").foregroundStyle(DeskPalette.warm)
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(archiveTarget == nil ? "确定" : "归档", action: commit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(archiveTarget == nil && (value.isEmpty || duplicate))
            }
        }
        .padding(22)
        .frame(width: 370)
        .onAppear {
            if case .rename(let chat) = request { name = chat.title }
            focused = true
        }
    }

    private func commit() {
        if archiveTarget == nil && (value.isEmpty || duplicate) { return }
        switch request {
        case .rename(let session): model.renameSession(session.id, to: value)
        case .archive(let session): model.archiveSession(session.id)
        case .project(let current):
            if current { model.setProject(value) } else { model.newSession(project: value) }
        }
        dismiss()
    }
}

struct DeskSearchSheet: View {
    @EnvironmentObject private var model: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var current = 0

    var body: some View {
        let matches = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? model.sessions : model.search(query)
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                DeskSearchField(query: $query) { action in
                    switch action {
                    case .previous: current = max(0, current - 1)
                    case .next: current = min(current + 1, max(0, matches.count - 1))
                    case .submit: if matches.indices.contains(current) { open(matches[current]) }
                    case .dismiss: dismiss()
                    }
                }
                .frame(height: 23)
                DeskIconButton(name: "xmark.circle.fill", hint: "关闭搜索") { dismiss() }
            }
            .padding(.horizontal, 17)
            .frame(height: 55)
            Divider()
            if matches.isEmpty {
                Text("未找到相关会话")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(matches.enumerated()), id: \.element.id) { index, item in
                                Button { open(item) } label: {
                                    HStack(spacing: 11) {
                                        Image(systemName: "text.bubble")
                                            .foregroundStyle(.secondary)
                                        Text(item.title).lineLimit(1)
                                        Spacer()
                                        Text(item.project)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        if index == current {
                                            Image(systemName: "return")
                                                .font(.system(size: 12))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 39)
                                }
                                .buttonStyle(DeskButtonStyle(selected: index == current))
                                .id(index)
                            }
                        }
                        .padding(9)
                    }
                    .onChange(of: current) { _, index in proxy.scrollTo(index) }
                    .onChange(of: query) { _, _ in proxy.scrollTo(0, anchor: .top) }
                }
            }
        }
        .frame(width: 545, height: 387)
        .background(DeskPalette.paper)
        .onChange(of: query) { _, _ in current = 0 }
        .onExitCommand { dismiss() }
    }

    private func open(_ session: ChatSession) {
        dismiss()
        model.openSession(session.id)
    }
}

/// 搜索时让系统输入法先处理选词。上屏之后，光标留在搜索框，方向键移动结果。
private struct DeskSearchField: NSViewRepresentable {
    @Binding var query: String
    let action: (DeskPromptAction) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: query)
        field.placeholderString = "搜索会话标题和内容"
        field.setAccessibilityLabel("搜索会话标题和内容")
        field.font = .systemFont(ofSize: 15)
        field.usesSingleLineMode = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.owner = self
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var owner: DeskSearchField
        init(_ owner: DeskSearchField) { self.owner = owner }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            owner.query = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)): owner.action(.previous)
            case #selector(NSResponder.moveDown(_:)): owner.action(.next)
            case #selector(NSResponder.insertNewline(_:)): owner.action(.submit)
            case #selector(NSResponder.cancelOperation(_:)): owner.action(.dismiss)
            default: return false
            }
            return true
        }
    }
}
