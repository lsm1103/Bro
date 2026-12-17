import AppKit
import SwiftUI

struct DeskSidebar: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @ObservedObject var desk: TeamAnswerDesk
    @Binding var editing: DeskEdit?
    @State private var collapsed: Set<String> = []
    @State private var hoveredSession: String?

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
                    model.newSession(project: model.isDemo ? nil : "")
                }
                navButton("搜索会话", icon: "magnifyingglass", shortcut: "⌘F") {
                    model.searchVisible = true
                }
                Rectangle().fill(DeskPalette.divider).frame(height: 1).padding(.horizontal, 9).padding(.vertical, 7)
                navButton("联系人", icon: "person.2", selected: model.page == .team,
                          count: bro.network.requests.filter { !$0.confirmed }.count) { model.page = .team }
                navButton("我的项目", icon: "folder", selected: model.page == .projects,
                          count: bro.network.invitations.filter(\.incoming).count) {
                    model.memberProject = nil
                    model.page = .projects
                }
                navButton("知识库", icon: "book", selected: model.page == .knowledge) { model.page = .knowledge }
                navButton("共享授权", icon: "checkmark.shield", selected: model.page == .grants) { model.page = .grants }
                navButton("读取记录", icon: "clock.arrow.circlepath", selected: model.page == .audit, count: desk.pendingCount) {
                    model.page = .audit
                }
            }

            HStack(spacing: 4) {
                Text("会话")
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
                            if let recent = byProject[""], !recent.isEmpty {
                                Button {
                                    if collapsed.contains("") { collapsed.remove("") } else { collapsed.insert("") }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "bubble.left.and.bubble.right").frame(width: 17)
                                        Text("直接对话")
                                        Spacer()
                                        if collapsed.contains("") { Image(systemName: "chevron.right").font(.caption2) }
                                    }
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(DeskPalette.soft)
                                    .padding(.horizontal, 9).frame(height: 30)
                                }.buttonStyle(DeskButtonStyle()).id("")
                                if !collapsed.contains("") {
                                    ForEach(recent) { chat in thread(chat, now: clock.date).id(chat.id) }
                                }
                                Rectangle().fill(DeskPalette.divider).frame(height: 1)
                                    .padding(.horizontal, 9).padding(.vertical, 7)
                            }
                            ForEach(model.projects, id: \.self) { name in
                                project(name)
                                    .id(name)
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
                        let target = byProject[model.session.project]?.contains { $0.id == id } == true ? id : model.session.project
                        DispatchQueue.main.async { reader.scrollTo(target) }
                    }
                }
            }

            Rectangle().fill(DeskPalette.divider).frame(height: 1)
            HStack(spacing: 4) {
                Button { model.page = .agents } label: {
                    HStack(spacing: 10) {
                        BroAvatar(name: model.isDemo || !bro.ready ? "布" : bro.name,
                                  online: !model.isDemo && bro.ready ? bro.network.running : nil, size: 30, mine: true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("我的布洛").font(.system(size: 13, weight: .semibold))
                            Text(model.isDemo ? "离线演示" : bro.ready ? bro.broName : "设置名字")
                                .font(.system(size: 11.5))
                                .foregroundStyle(model.isDemo ? DeskPalette.warm : DeskPalette.dim)
                        }.lineLimit(1)
                        Spacer(minLength: 3)
                    }.padding(.horizontal, 8).frame(height: 48)
                }
                .buttonStyle(DeskButtonStyle(selected: model.page == .agents))
                .help("查看个人资料、授权和软件更新")
                DeskIconButton(name: "slider.horizontal.3", hint: "工作区设置  ⌘,") { model.showSettings() }
            }.padding(.top, 6)
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 9)
        .foregroundStyle(DeskPalette.ink)
        .background(DeskPalette.rail)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("会话侧栏")
    }

    private func navButton(_ title: String, icon: String, selected: Bool = false,
                           shortcut: String? = nil, count: Int = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: 18)
                Text(title).font(.system(size: 14))
                Spacer(minLength: 0)
                if count > 0 {
                    Text("\(count)").monospacedDigit().font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 6).frame(height: 18)
                        .background(DeskPalette.amber.0, in: Capsule()).foregroundStyle(DeskPalette.amber.1)
                        .accessibilityLabel("\(count) 项待处理")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
        }
        .buttonStyle(DeskButtonStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(shortcut.map { "\(title)  \($0)" } ?? title)
    }

    private func project(_ name: String) -> some View {
        let folded = collapsed.contains(name)
        let linked = bro.project(named: name) != nil
        return HStack(spacing: 2) {
            Button {
                if folded { collapsed.remove(name) } else { collapsed.insert(name) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: linked ? "person.2.fill" : folded ? "folder" : "folder.fill")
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
            Menu {
                projectActions(name)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(DeskPalette.soft).frame(width: 24, height: 26)
            }
            .menuIndicator(.hidden).menuStyle(.button).buttonStyle(DeskButtonStyle()).fixedSize()
            .help("管理「\(name)」的成员和项目")
            .accessibilityLabel("「\(name)」项目选项")
            DeskIconButton(name: "square.and.pencil", hint: "在「\(name)」新建会话", size: 13, side: 27) {
                collapsed.remove(name)
                model.newSession(project: name)
            }
        }
        .contextMenu { projectActions(name) }
    }

    @ViewBuilder private func projectActions(_ name: String) -> some View {
        Button {
            collapsed.remove(name)
            model.newSession(project: name)
        } label: { Label("新建会话", systemImage: "square.and.pencil") }
        if !model.isDemo {
            Button {
                model.openMembers(for: name)
            } label: {
                if let p = bro.project(named: name) {
                    Label(p.mine ? "管理项目成员…" : "查看项目成员…", systemImage: "person.2")
                } else {
                    Label("邀请联系人…", systemImage: "person.badge.plus")
                }
            }
            if bro.project(named: name) != nil {
                Button {
                    model.memberProject = name
                    model.page = .grants
                } label: { Label("项目授权…", systemImage: "checkmark.shield") }
            }
        }
        Divider()
        let count = model.emptySessions.filter { $0.project == name }.count
        if count > 0 {
            Button {
                editing = .clear(name)
            } label: { Label("清理 \(count) 条空会话…", systemImage: "eraser") }
        }
        Button(role: .destructive) {
            editing = .deleteProject(name)
        } label: { Label("删除项目…", systemImage: "trash") }
    }

    private func thread(_ session: ChatSession, now: Date) -> some View {
        let selected = model.page == .chat && session.id == model.session.id
        let hasDraft = !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let title = session.displayTitle
        let busy = model.tasks[session.id] != nil
        let menu = hoveredSession == session.id || selected
        return HStack(spacing: 0) {
            Button { model.openSession(session.id) } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if busy {
                        ProgressView().controlSize(.mini).accessibilityLabel("正在回复")
                    } else if !menu || hasDraft {
                        Text(hasDraft ? "草稿" : deskSessionTime(session.updatedAt, now: now))
                            .font(.system(size: 11)).monospacedDigit()
                            .foregroundStyle(hasDraft ? DeskPalette.warm : DeskPalette.dim).fixedSize()
                    }
                }
                .padding(.leading, 18).padding(.trailing, menu ? 2 : 9).frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(title)
            if menu {
                Menu { DeskSessionActions(session: session, editing: $editing) } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(DeskPalette.soft).frame(width: 26, height: 26)
                }
                .menuIndicator(.hidden).menuStyle(.button).buttonStyle(DeskButtonStyle()).fixedSize()
                .accessibilityLabel("「\(title)」会话选项").help("会话选项")
            }
        }
        .background(selected ? DeskPalette.selected : menu ? DeskPalette.hover : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .onHover { over in
            if over { hoveredSession = session.id } else if hoveredSession == session.id { hoveredSession = nil }
        }
        .contextMenu { DeskSessionActions(session: session, editing: $editing) }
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
        Divider()
        Button(role: .destructive) {
            editing = .delete(session)
        } label: { Label("删除会话…", systemImage: "trash") }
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
    case delete(ChatSession), deleteProject(String), clear(String)
    case project(current: Bool)

    var id: String {
        switch self {
        case .rename(let session): return "rename-" + session.id
        case .archive(let session): return "archive-" + session.id
        case .delete(let s): return "delete-" + s.id
        case .deleteProject(let p): return "remove-" + p
        case .clear(let p): return "clear-" + p
        case .project(let current): return "project-\(current)"
        }
    }

    var title: String {
        switch self {
        case .rename: return "重命名会话"
        case .archive: return "归档会话"
        case .delete: return "删除会话"
        case .deleteProject: return "删除项目"
        case .clear: return "清理空会话"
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
    private var invalidName: Bool {
        if case .project = request, !value.isEmpty { return !TeamCheck.line(value, max: 48) }
        return false
    }
    private var archiveTarget: ChatSession? {
        if case .archive(let session) = request { return session }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.title).font(.headline)
            if let detail = deletionDetail {
                Text(detail).fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(3)
            } else if let session = archiveTarget {
                Text("归档后，「\(session.displayTitle)」将从侧栏移除。")
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                TextField("名称", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .controlSize(.large)
                    .onSubmit(commit)
                if invalidName {
                    Text("项目名最多 48 个字，请使用单行文字。").foregroundStyle(DeskPalette.warm)
                } else if duplicate {
                    Text("这个项目已经存在。").foregroundStyle(DeskPalette.warm)
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if let project = linkedProject {
                    Button("管理项目成员") { dismiss(); model.openMembers(for: project) }
                } else if deletionDetail != nil {
                    Button(request.title, role: .destructive, action: commit)
                        .disabled(deletionBlocked)
                } else {
                    Button(archiveTarget == nil ? "确定" : "归档", action: commit)
                        .keyboardShortcut(.defaultAction)
                        .disabled(archiveTarget == nil && (value.isEmpty || invalidName || duplicate))
                }
            }
        }
        .padding(22)
        .frame(width: 370)
        .onAppear {
            if case .rename(let chat) = request { name = chat.displayTitle }
            focused = deletionDetail == nil && archiveTarget == nil
        }
    }

    private var linkedProject: String? {
        if case .deleteProject(let name) = request, model.bro.protects(name) { return name }
        return nil
    }

    private var deletionBlocked: Bool {
        switch request {
        case .delete(let s): return model.tasks[s.id] != nil || !model.allSessions.contains(s)
        case .deleteProject(let name):
            return !model.projects.contains(name) || model.allSessions.contains { $0.project == name && model.tasks[$0.id] != nil }
        default: return false
        }
    }

    private var deletionDetail: String? {
        if let name = linkedProject {
            guard let project = model.bro.project(named: name) else {
                return "「\(name)」正在等待同步。为了保留原成员和授权，暂时不能删除。"
            }
            let action = project.mine ? "停止项目协作" : "退出项目"
            return "「\(name)」仍在协作。请先在项目成员页\(action)，再删除本机项目。联系人和其他项目不受影响。"
        }
        if deletionBlocked { return "会话仍在运行，或内容已经更新。请先结束回复，重新打开菜单确认。" }
        switch request {
        case .delete(let s):
            if model.histories[s.id, default: []].isEmpty && !s.draft.trimmed.isEmpty {
                return "确定删除「\(s.displayTitle)」的未发送草稿吗？删除后无法恢复。"
            }
            return "确定删除「\(s.displayTitle)」及其所有消息吗？\n\n来源授权将撤销，已保存的知识和读取记录保留。删除后无法恢复。"
        case .deleteProject(let name):
            let count = model.allSessions.filter { $0.project == name && !model.isPlaceholder($0) }.count
            let detail = count > 0 ? "同时删除其中的 \(count) 条会话（含草稿和归档）及所有消息，撤销本项目授权。" : "项目下没有会话。"
            return "确定删除本机项目「\(name)」吗？\n\n\(detail)已保存的知识和读取记录保留。删除后无法恢复。"
        case .clear(let name):
            return "只清理「\(name)」中旧版本留下的空会话。已发送的对话、草稿和归档会话都会保留。"
        default: return nil
        }
    }

    private func commit() {
        if deletionDetail != nil {
            guard !deletionBlocked, linkedProject == nil else { return }
        } else if archiveTarget == nil && (value.isEmpty || invalidName || duplicate) { return }
        switch request {
        case .rename(let session): model.renameSession(session.id, to: value)
        case .archive(let session): model.archiveSession(session.id)
        case .delete(let session): model.deleteSession(session.id)
        case .deleteProject(let name): model.deleteProject(name)
        case .clear(let name): model.clearEmptySessions(in: name)
        case .project(let current):
            let fromProjects = model.page == .projects
            if current { model.setProject(value) } else { model.newSession(project: value) }
            if fromProjects && model.projects.contains(value) {
                model.memberProject = value
                model.page = .projects
            }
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
                                        Text(item.displayTitle).lineLimit(1)
                                        Spacer()
                                        Text(item.project.isEmpty ? "直接对话" : item.project)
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
