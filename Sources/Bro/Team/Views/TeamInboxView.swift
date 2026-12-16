import SwiftUI

struct TeamInboxView: View {
    @ObservedObject var team: TeamCoordinator
    @ObservedObject var desk: TeamAnswerDesk
    @State private var query = ""
    @State private var pendingOnly = false
    @State private var selected: TeamIncomingRecord?

    private var results: [TeamIncomingRecord] {
        let term = query.trimmed
        return desk.inbox.filter { record in
            (!pendingOnly || record.canReview)
            && (term.isEmpty || [record.requesterName, record.roleLabel, record.question, record.project].contains {
                $0.localizedCaseInsensitiveContains(term)
            })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("收到的咨询").teamPageTitle()
                Spacer()
                Picker("筛选咨询", selection: $pendingOnly) {
                    Text("全部").tag(false)
                    Text("待确认 · \(desk.pendingCount)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 184)
            }
            Text("仅你可以在这里核对对方的问题、实际使用的资料、模型请求和外发结果。待确认的草稿不会自动发送。")
                .teamCaption()
            if !desk.inbox.isEmpty { DeskLibrarySearch(placeholder: "查找提问人、角色或问题", text: $query) }
            let records = results
            if records.isEmpty {
                ContentUnavailableView {
                    Label(query.trimmed.isEmpty ? pendingOnly ? "没有待确认的咨询" : "还没有收到咨询" : "没有匹配的咨询",
                          systemImage: query.trimmed.isEmpty ? "tray" : "magnifyingglass")
                } description: {
                    Text(query.trimmed.isEmpty ? "同事直接问你或你发布的角色时，问题和读取范围会出现在这里。" : "试试其他关键词。")
                }
                .frame(maxWidth: .infinity, minHeight: 218)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(records) { record in
                        Button { selected = record } label: {
                            line(record).padding(.vertical, 14).padding(.horizontal, 8)
                        }
                        .buttonStyle(DeskButtonStyle()).teamDivider()
                    }
                }
            }
        }
        .sheet(item: $selected) { item in
            TeamConsultationSheet(desk: desk, id: item.id)
        }
    }

    private func line(_ item: TeamIncomingRecord) -> some View {
        HStack(spacing: 13) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Text("\(item.requesterName) → \(item.roleLabel)").fontWeight(.medium).lineLimit(1)
                    TeamPill(item.status, active: item.canReview)
                    if item.teamID != team.settings?.teamID { TeamPill("原团队") }
                    Spacer(minLength: 0)
                    Text(item.createdAt, format: .dateTime.month().day().hour().minute())
                        .font(.system(size: 12)).foregroundStyle(DeskPalette.dim).fixedSize()
                }
                Text(verbatim: item.question).lineLimit(2).multilineTextAlignment(.leading)
                Text("\(item.project) · \(item.method)")
                    .font(.system(size: 12)).foregroundStyle(DeskPalette.dim).lineLimit(1)
            }
            Image(systemName: "chevron.right").foregroundStyle(DeskPalette.dim)
        }.font(.system(size: 13))
    }
}

struct TeamConsultationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var desk: TeamAnswerDesk
    let id: String
    @State private var editor: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let record = desk.inbox.first(where: { $0.id == id }) {
                HStack {
                    Text(record.canReview ? "确认答复" : "咨询详情").font(.system(size: 17, weight: .semibold))
                    TeamPill(record.status, active: record.canReview)
                    Spacer()
                    DeskIconButton(name: "xmark", hint: "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 22).padding(.vertical, 14).teamDivider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        Text("\(record.requesterName) → \(record.roleLabel)").font(.system(size: 15, weight: .semibold))
                        Text("\(record.project) · \(record.method) · \(record.createdAt.formatted(date: .numeric, time: .shortened))")
                            .teamCaption()
                        Text("实际收到的问题").fontWeight(.medium)
                        TeamTextBlock(text: record.question)
                        if !record.detail.isEmpty { Text(verbatim: record.detail).teamCaption() }
                        if record.canReview {
                            TeamTextEditor(value: Binding(get: { editor ?? record.draft }, set: { editor = $0 }),
                                           label: "发送给\(record.requesterName)的内容", limit: 2_000, height: 112)
                            Text("请核对准确性与披露范围。只有此处确认的正文会发给提问者。").teamCaption()
                        } else if !record.answer.isEmpty {
                            Text("已发出的答复").fontWeight(.medium)
                            TeamTextBlock(text: record.answer)
                        }
                        evidence(record)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(22)
                }
                Divider()
                VStack(alignment: .leading, spacing: 9) {
                    if let error { TeamNotice(error, close: { self.error = nil }) }
                    if record.canReview {
                        actions(record)
                    } else {
                        HStack {
                            Text("此记录仅保存在本机。").teamCaption()
                            Spacer()
                            Button("完成") { dismiss() }
                        }
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 14)
            } else {
                Button("返回咨询列表") { dismiss() }
            }
        }
        .frame(width: 566, height: 512)
        .font(.system(size: 13))
    }

    @ViewBuilder
    private func evidence(_ record: TeamIncomingRecord) -> some View {
        Divider()
        Text("读取记录").fontWeight(.semibold)
        if let scope = record.scope { Text("范围判断 · \(scope.title)").teamCaption() }
        if let titles = record.catalogTitles, !titles.isEmpty {
            DisclosureGroup("模型可见的目录标题 · \(titles.count)") {
                TeamTextBlock(text: titles.joined(separator: "\n")).padding(.top, 7)
            }
        }
        if !record.sourceText.isEmpty {
            DisclosureGroup("使用的资料 · \(record.sourceTitle)") {
                TeamTextBlock(text: record.sourceText).padding(.top, 7)
            }
        } else {
            Text("本次未使用会话或文档正文。").teamCaption()
        }
        if !record.sentText.isEmpty {
            DisclosureGroup("发给角色模型的内容") {
                TeamTextBlock(text: record.sentText).padding(.top, 7)
            }
        } else {
            Text("本次没有请求模型。").teamCaption()
        }
        if !record.draft.isEmpty {
            DisclosureGroup("原始草稿 · 仅你可见") {
                TeamTextBlock(text: record.draft).padding(.top, 7)
            }
        }
        Text("请求编号　\(record.id)").font(.system(size: 11.5)).foregroundStyle(DeskPalette.dim)
            .textSelection(.enabled)
    }

    private func actions(_ record: TeamIncomingRecord) -> some View {
        let answer = (editor ?? record.draft).trimmed
        return HStack(spacing: 12) {
            Image(systemName: "clock").foregroundStyle(DeskPalette.warm)
            Text(record.expiresAt, style: .timer).monospacedDigit()
            Text("后停止等待").teamCaption()
            Spacer(minLength: 0)
            Button("拒绝发送", role: .destructive) {
                desk.reject(record.id)
                dismiss()
            }
            Button("确认发送") {
                do {
                    try desk.approve(record.id, text: answer)
                    dismiss()
                } catch { self.error = error.localizedDescription }
            }
            .buttonStyle(TeamActionStyle()).disabled(answer.isEmpty || answer.count > 2_000)
        }
    }
}
