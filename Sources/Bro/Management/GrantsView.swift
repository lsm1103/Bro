import SwiftUI

struct GrantsView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var history = false
    @State private var pending: Revocation?

    private struct Revocation: Identifiable {
        let id = UUID()
        let ids: Set<String>
        let prompt: String
    }

    private var active: [Grant] {
        model.grants.filter(\.active)
    }

    private var events: [GrantEvent] {
        model.grants.flatMap { grant in
            var entries = [GrantEvent(grant: grant, date: grant.issuedAt, revoked: false)]
            if let date = grant.revokedAt {
                entries.append(GrantEvent(grant: grant, date: date, revoked: true))
            }
            return entries
        }.sorted { $0.date > $1.date }
    }

    var body: some View {
        let rules = active
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack {
                    Picker("授权状态", selection: $history) {
                        Text("生效中 · \(rules.count)").tag(false)
                        Text("授权变更").tag(true)
                    }
                    .labelsHidden().pickerStyle(.segmented).frame(width: 210, alignment: .leading)
                    Spacer()
                    Button("读取记录") { model.page = .audit }
                        .buttonStyle(.plain).foregroundStyle(DeskPalette.soft)
                    if !history && !rules.isEmpty {
                        Button("撤销全部", role: .destructive) {
                            pending = Revocation(ids: Set(rules.map(\.id)), prompt: "撤销所有项目中的 \(rules.count) 条授权？")
                        }
                        .buttonStyle(.plain).foregroundStyle(.red).padding(.leading, 10)
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: history ? "clock.arrow.circlepath" : "checkmark.shield")
                    Text(history ? "这里保留每次授权与撤销时的内容。"
                         : model.isDemo ? "离线演示中的本机授权按项目和关键词匹配。每次最多附加 5 段。"
                         : "这里保留旧版的本机授权。新的项目知识可前往「项目授权」设置。")
                        .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
                .font(.system(size: 12.5)).foregroundStyle(DeskPalette.soft)
                .padding(.vertical, 18)
                Rectangle().fill(DeskPalette.divider).frame(height: 1)
                if history && !model.grants.isEmpty {
                    ForEach(events) { event in
                        GrantLine(grant: event.grant, event: event)
                    }
                } else if !history && !rules.isEmpty {
                    ForEach(rules) { grant in
                        GrantLine(grant: grant, revoke: {
                            pending = Revocation(ids: [grant.id], prompt: "撤销「\(grant.recipient)」对这段资料的授权？")
                        })
                    }
                } else {
                    ContentUnavailableView {
                        Label(history ? "还没有授权变更" : "没有生效的授权", systemImage: "lock.shield")
                    } description: {
                        Text(model.isDemo ? "你可以用演示角色试用本机授权。" : "旧版本机授权可在这里查看和撤销。新的知识共享请前往「项目授权」。")
                    }
                    .frame(maxWidth: .infinity, minHeight: 300)
                }
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .onAppear { model.refreshNotes() }
        .alert(item: $pending) { request in
            Alert(title: Text(request.prompt),
                  message: Text("后续请求将无法使用这些资料。正在使用该授权的任务会停止。已发出的内容无法收回，历史记录保留。"),
                  primaryButton: .destructive(Text("确认撤销")) { model.revoke(ids: request.ids) },
                  secondaryButton: .cancel(Text("取消")))
        }
    }
}

private struct GrantEvent: Identifiable {
    let grant: Grant
    let date: Date
    let revoked: Bool
    var id: String { grant.id + (revoked ? ".revoked" : ".issued") }
}

private struct GrantLine: View {
    @EnvironmentObject private var model: WorkspaceModel
    let grant: Grant
    var event: GrantEvent?
    var revoke: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            DeskAvatar(agent: model.agent(grant.recipientID), size: 28)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(grant.recipient).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if let event {
                        Text(event.revoked ? "已撤销" : "已授权")
                            .foregroundStyle(event.revoked ? DeskPalette.warm : DeskPalette.success)
                    }
                    Spacer()
                    Text(event?.date ?? grant.issuedAt, format: .dateTime.year().month().day().hour().minute())
                        .font(.system(size: 11.5)).foregroundStyle(DeskPalette.dim)
                    if let revoke {
                        Button("撤销", action: revoke)
                            .buttonStyle(.plain).foregroundStyle(DeskPalette.soft)
                            .padding(.leading, 6)
                    }
                }
                Text("\(grant.project) · \(grant.source.kind == .document ? "文档" : "消息") · \(grant.source.title)")
                    .lineLimit(2)
                Text("关键词  \(grant.topics.joined(separator: "、"))")
                    .foregroundStyle(DeskPalette.soft)
                if event?.revoked == true { Text(grant.reason).foregroundStyle(DeskPalette.warm) }
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10)).frame(width: 10)
                        Text(grant.disclosure)
                        Text("· \(grant.value.count) 字")
                    }
                    .font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("查看允许发送的内容")
                if expanded {
                    let text = Text(verbatim: grant.value)
                        .lineSpacing(4).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ViewThatFits(in: .vertical) {
                        text
                        ScrollView { text }
                    }
                    .frame(maxHeight: 175).clipped()
                    .padding(12).background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 9))
                    if let last = model.records.first(where: { $0.grantIDs.contains(grant.id) }) {
                        Button("查看最近一次读取") { model.openAudit(last.id) }.buttonStyle(.link)
                    }
                } else {
                    Text(verbatim: String(grant.value.prefix(300)).singleLine.shortened(120)).lineLimit(1)
                        .foregroundStyle(DeskPalette.dim)
                }
            }
        }
        .font(.system(size: 13))
        .padding(.vertical, 18)
        .overlay(alignment: .bottom) { Rectangle().fill(DeskPalette.divider).frame(height: 1) }
    }
}

private struct GrantChoice: Identifiable {
    let source: SourceExcerpt
    var id: String { source.kind.rawValue + "." + source.id }
}

private struct GrantReview {
    let role: AgentProfile
    let project: String
    let selected: [SourceExcerpt]
    let topics: [String]
    let summary: String
}

struct GrantEditor: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var recipientID = ""
    @State private var project = ""
    @State private var keywords = ""
    @State private var query = ""
    @State private var filter = SourceFilter.all
    @State private var selected = [SourceExcerpt]()
    @State private var summarized = false
    @State private var summary = ""
    @State private var review: GrantReview?

    private enum SourceFilter { case all, messages, notes, selected }

    private var topics: [String] {
        var seen = Set<String>()
        return keywords.keywords.filter { seen.insert($0.lowercased()).inserted }
    }

    private var choices: [GrantChoice] {
        let term = query.trimmed
        return model.grantChoices(project: project).filter { source in
            switch filter {
            case .messages where source.kind != .message: return false
            case .notes where source.kind != .document: return false
            case .selected where !selected.contains(source): return false
            default: break
            }
            return term.isEmpty || [source.title, source.origin, source.text].contains { $0.localizedStandardContains(term) }
        }.map { GrantChoice(source: $0) }
    }

    private var issue: String? {
        if model.agent(recipientID)?.enabled != true { return "选择接收资料的人。" }
        if topics.isEmpty { return "填写至少一个关键词。" }
        if selected.isEmpty { return "勾选可以共享的消息或文档。" }
        if summarized {
            if selected.count != 1 { return "共享摘要时只能选择一段资料。" }
            if summary.trimmed.isEmpty { return "填写允许发出的摘要。" }
            if summary.trimmed.count > 12_000 { return "摘要不能超过 12,000 字。" }
        } else if selected.contains(where: { $0.text.count > 12_000 }) {
            return "单段原文超过 12,000 字，请单选后填写摘要。"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(review == nil ? "新建共享授权" : "核对共享内容")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Label("三级共享", systemImage: "checkmark.shield")
                    .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
            }
            if let review {
                reviewPage(review)
            } else {
                audience
                sourcePicker
                disclosure
                actions
            }
        }
        .padding(24).frame(width: 688, height: 572)
        .background(DeskPalette.paper)
        .onAppear { if project.isEmpty { project = model.session.project } }
        .onChange(of: project) { _, _ in
            clearSelection()
            keywords = ""
        }
        .onChange(of: recipientID) { old, _ in
            if !old.isEmpty { clearSelection() }
            else { selected.removeAll(where: alreadyGranted) }
        }
        .onChange(of: filter) { _, next in if next == .selected { query = "" } }
    }

    private var audience: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("项目")
                Picker("项目", selection: $project) {
                    if project.isEmpty { Text("请选择项目").tag("") }
                    ForEach(model.projects, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden().frame(width: 164, alignment: .leading)
                Text("接收人")
                Picker("接收人", selection: $recipientID) {
                    Text("请选择接收人").tag("")
                    ForEach(model.agents.filter(\.enabled)) { role in
                        Text("\(role.label) · \(role.provider.displayName)").tag(role.id)
                    }
                }
                .labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Text("关键词")
                TextField("例如，交卷、重试、草稿", text: $keywords)
                    .textFieldStyle(.roundedBorder)
            }
            Text("原问题与发给接收人的问题须同时包含同一个关键词。用顿号或逗号分隔多个词。")
                .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
        }
    }

    private var sourcePicker: some View {
        let options = choices
        return VStack(spacing: 8) {
            HStack(spacing: 14) {
                Picker("筛选内容", selection: $filter) {
                    Text("全部").tag(SourceFilter.all)
                    Text("会话消息").tag(SourceFilter.messages)
                    Text("文档").tag(SourceFilter.notes)
                    Text("已选 \(selected.count)").tag(SourceFilter.selected)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 314)
                DeskLibrarySearch(placeholder: "搜索当前项目的内容", text: $query)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(options) { choice in
                        let source = choice.source
                        let checked = selected.contains(source)
                        GrantCheckLine(source: source, checked: checked,
                                       unavailable: alreadyGranted(source) ? "已授权"
                                           : summarized && !selected.isEmpty && !checked ? "仅限单选" : nil) {
                            if checked { selected.removeAll { $0 == source } }
                            else { selected.append(source) }
                            summary = ""
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: .infinity)
            .overlay {
                if options.isEmpty {
                    Text(filter == .selected && selected.isEmpty ? "还没有选择内容" : "没有符合条件的消息或文档")
                        .foregroundStyle(DeskPalette.dim)
                }
            }
            .background(DeskPalette.compose, in: RoundedRectangle(cornerRadius: 10))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(DeskPalette.border))
        }
    }

    private var disclosure: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Picker("附加内容", selection: $summarized) {
                    Text("所选原文").tag(false)
                    Text("仅指定摘要").tag(true)
                }
                .pickerStyle(.segmented).frame(width: 240)
                .disabled(selected.count > 1)
                Spacer()
                Text(selected.count > 1 ? "多选会按原文授权，单选可填写摘要。"
                     : summarized ? "摘要仅限一段，取消勾选可更换。" : "之后新增的消息不会自动加入。")
                    .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
            }
            if summarized {
                TextField("填写你允许作为补充资料发送的摘要", text: $summary, axis: .vertical)
                    .lineLimit(2...3).textFieldStyle(.roundedBorder)
            }
        }
    }

    private var actions: some View {
        HStack {
            Text(issue ?? "已选 \(selected.count) 段资料，下一步核对实际发送的内容。")
                .font(.system(size: 12)).foregroundStyle(DeskPalette.soft).lineLimit(2)
            Spacer()
            Button("取消") { model.panel = nil }.keyboardShortcut(.cancelAction)
            Button("核对授权") {
                guard let role = model.agent(recipientID), issue == nil else { return }
                review = GrantReview(role: role, project: project, selected: selected,
                                     topics: topics, summary: summarized ? summary.trimmed : "")
            }
            .keyboardShortcut(.defaultAction).disabled(issue != nil)
        }
    }

    @ViewBuilder private func reviewPage(_ item: GrantReview) -> some View {
        HStack(spacing: 10) {
            DeskAvatar(agent: item.role, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(item.role.label) · \(item.role.provider.displayName)").font(.headline)
                Text("\(item.project) · 命中 \(item.topics.joined(separator: "、")) 中的任一关键词")
                    .foregroundStyle(DeskPalette.soft).lineLimit(2)
            }
        }
        Text(item.summary.isEmpty ? "允许附加以下 \(item.selected.count) 段原文，每次按授权顺序最多附加 5 段。" : "这条授权只允许附加以下摘要。")
            .font(.system(size: 13, weight: .medium))
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(item.selected.map { GrantChoice(source: $0) }) { choice in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(choice.source.title) · \(choice.source.origin)")
                            .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                        Text(verbatim: item.summary.isEmpty ? choice.source.text : item.summary)
                            .lineSpacing(4).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 10))
        Text(reviewNotice(item.role))
            .font(.system(size: 12)).foregroundStyle(DeskPalette.soft).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
        HStack {
            Button("返回修改") { review = nil }
            Spacer()
            Button("取消") { model.panel = nil }.keyboardShortcut(.cancelAction)
            Button("确认授权") {
                model.authorize(excerpts: item.selected, for: item.role, topics: item.topics, summary: item.summary)
                if model.errorMessage != nil { review = nil }
            }
            .buttonStyle(.borderedProminent).tint(DeskPalette.button)
        }
    }

    private func reviewNotice(_ role: AgentProfile) -> String {
        if model.isDemo { return "这是离线演示，资料不会发送到外部。" }
        let context = role.id == model.primary.id
            ? "我的布洛还可使用本会话最近六轮已完成的问答。"
            : "参与咨询和讨论时，对方的答复会交给我的布洛汇总。"
        return context + "适配器可能将资料发送给模型服务商。撤销可阻止后续使用，已发出的内容无法收回。"
    }

    private func alreadyGranted(_ source: SourceExcerpt) -> Bool {
        model.grants.contains {
            $0.active && $0.project == project && $0.recipientID == recipientID &&
                $0.source.kind == source.kind && $0.source.id == source.id
        }
    }

    private func clearSelection() {
        selected = []
        filter = .all
        query = ""
        summary = ""
        summarized = false
    }
}

private struct GrantCheckLine: View {
    let source: SourceExcerpt
    let checked: Bool
    let unavailable: String?
    let toggle: () -> Void
    @State private var showOriginal = false

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { checked }, set: { value in if checked != value { toggle() } })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(source.title) · \(source.origin)").font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(verbatim: String(source.text.prefix(300)).singleLine.shortened(95))
                        .font(.system(size: 12)).foregroundStyle(DeskPalette.soft).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .toggleStyle(.checkbox).disabled(unavailable != nil)
            if let unavailable {
                Text(unavailable).font(.caption).foregroundStyle(DeskPalette.dim).fixedSize()
            }
            DeskIconButton(name: "eye", hint: "查看原文") { showOriginal = true }
                .popover(isPresented: $showOriginal) {
                    ScrollView {
                        Text(verbatim: source.text).textSelection(.enabled).lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(width: 362, height: 218).padding(14)
                }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(checked ? DeskPalette.rail : Color.clear)
        .overlay(alignment: .bottom) { Rectangle().fill(DeskPalette.divider).frame(height: 1) }
    }
}
