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
            (!pendingOnly || record.canReview || desk.setups[record.id] != nil)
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
            if !desk.inbox.isEmpty { DeskLibrarySearch(placeholder: "查找提问人、项目或问题", text: $query) }
            let records = results
            if records.isEmpty {
                ContentUnavailableView {
                    Label(query.trimmed.isEmpty ? pendingOnly ? "没有待确认的咨询" : "还没有收到咨询" : "没有匹配的咨询",
                          systemImage: query.trimmed.isEmpty ? "tray" : "magnifyingglass")
                } description: {
                    Text(query.trimmed.isEmpty ? "同事向你的布洛提问时，问题和读取范围会出现在这里。" : "试试其他关键词。")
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
                    TeamPill(desk.setups[item.id] == nil ? item.status : "待授权", active: item.canReview || desk.setups[item.id] != nil)
                    Spacer(minLength: 0)
                    Text(item.createdAt, format: .dateTime.month().day().hour().minute())
                        .font(.system(size: 12)).foregroundStyle(DeskPalette.dim).fixedSize()
                }
                Text(verbatim: item.question).lineLimit(2).multilineTextAlignment(.leading)
                Text("\(item.project.isEmpty ? "个人信息" : item.project) · \(item.method)")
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
    var closeWindow: (() -> Void)? = nil
    private func close() { if let closeWindow { closeWindow() } else { dismiss() } }
    @EnvironmentObject private var model: WorkspaceModel
    @State private var projectName: String?
    @State private var linked = false
    @State private var editor: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let record = desk.inbox.first(where: { $0.id == id }) {
                HStack {
                    Text(record.canReview ? "确认答复" : "咨询详情").font(.system(size: 17, weight: .semibold))
                    TeamPill(record.status, active: record.canReview)
                    Spacer()
                    DeskIconButton(name: "xmark", hint: "关闭") { close() }.keyboardShortcut(.cancelAction)
                }.padding(.horizontal, 22).padding(.vertical, 14).teamDivider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 15) {
                        Text("\(record.requesterName) → \(record.roleLabel)").font(.system(size: 15, weight: .semibold))
                        Text("\(record.project.isEmpty ? "个人信息" : record.project) · \(record.method) · \(record.createdAt.formatted(date: .numeric, time: .shortened))")
                            .teamCaption()
                        Text("实际收到的问题").fontWeight(.medium)
                        TeamTextBlock(text: record.question)
                        if !record.detail.isEmpty { Text(verbatim: record.detail).teamCaption() }
                        if let step = desk.setups[id] {
                            InquirySetupForm(record: record, step: step, projectName: $projectName, linked:$linked)
                                .id(step.kind + (step.original?.value ?? ""))
                        } else if record.canReview {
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
                            Button("完成") { close() }
                        }
                    }
                }
                .padding(.horizontal, 22).padding(.vertical, 14)
            } else {
                Button("返回咨询列表") { close() }
            }
        }
        .alert(linked ? "邀请同事加入已关联项目？" : "创建项目并邀请同事？", isPresented: Binding(get: { projectName != nil }, set: { if !$0 { projectName = nil } })) {
            TextField("项目名称", text: Binding(get: { projectName ?? "" }, set: { projectName = $0 })).disabled(linked)
            Button("暂不创建", role: .cancel) {}
            Button(linked ? "邀请" : "创建并邀请") {
                guard let name = projectName?.trimmed, let record = desk.inbox.first(where: { $0.id == id }) else { return }
                do {
                    guard linked || !model.projects.contains(name) else { throw BroError.message("已有同名项目。") }
                    try CodexService(model:model).createLocalProject(.init(op:"project",fields:["project":name]))
                    try model.bro.manage("invite", ["project":name,"id":record.requesterID,"revision":model.bro.project(named:name)?.revision ?? ""])
                } catch { self.error = error.localizedDescription }
            }
        } message: { Text("原问题会继续回答。对方接受邀请后才会加入，文件夹不会持续共享。") }
        .frame(width: 566, height: 512)
        .font(.system(size: 13))
    }

    @ViewBuilder
    private func evidence(_ record: TeamIncomingRecord) -> some View {
        Divider()
        Text("读取记录").fontWeight(.semibold)
        if let label = record.scopeLabel { Text("范围判断 · \(label)").teamCaption() }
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
            DisclosureGroup("发给模型的内容") {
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
                close()
            }
            Button("确认发送") {
                do {
                    try desk.approve(record.id, text: answer)
                    close()
                } catch { self.error = error.localizedDescription }
            }
            .buttonStyle(TeamActionStyle()).disabled(answer.isEmpty || answer.count > 2_000)
        }
    }
}

private struct InquirySetupForm: View {
    @EnvironmentObject private var model: WorkspaceModel
    let record: TeamIncomingRecord
    let step: TeamAnswerDesk.Setup
    @Binding var projectName: String?
    @Binding var linked: Bool
    @State private var source: CodexMemoryView.Mode?
    @State private var memoryID = ""
    @State private var text = ""
    @State private var folder = ""
    @State private var issue = ""
    @State private var reading = false

    var body: some View {
        let field = BroField(rawValue: step.kind)
        VStack(alignment: .leading, spacing: 10) {
            if let field {
                Text("向\(record.requesterName)开放「\(field.title)」？").fontWeight(.medium)
                Text(field.detail + " 保存后继续回答，以后也可以问这一项。").teamCaption()
            } else if step.kind == "folder" {
                HStack {
                    Button("文件夹") { selectFolder() }
                    Button("Codex 对话"){source = .threads}
                    Button("Codex 项目"){source = .projects}
                }.disabled(reading)
                if !memoryID.isEmpty {
                    Button("记忆不够？查找对话原话"){ fetchOriginal() }.disabled(reading)
                }
                Text("仅本次使用。请在交给回答模型之前删除敏感片段。").teamCaption()
            }
            if field?.live != true {
                TeamTextEditor(value: $text, label: step.kind == "folder" ? "本次摘录" : "允许提供的内容",
                               limit: step.kind == "folder" ? 12000 : field == .knowledge ? 4000 : field == nil ? 2000 : 1000, height: 116)
                    .disabled(reading || (field != nil && !(step.original?.recipients.isEmpty ?? true)))
            }
            if !issue.isEmpty { TeamNotice(issue) }
            HStack {
                Button("不授权并礼貌回复") { submit(skip:true) }
                Button(step.kind == "confirm" ? "确认发送" : "同意并继续回答") { submit(skip:false) }
                    .disabled(reading || (field?.live != true && text.trimmed.isEmpty))
            }
        }
        .sheet(item:$source) { mode in
            CodexMemoryView(bro:model.bro,mode:mode,question:record.question) { body,name,key in
                text = body; folder = name; memoryID = key; linked = !key.isEmpty
                if body.isEmpty && linked {fetchOriginal()}
            }
        }
        .onAppear { text = step.original?.value ?? step.draft }
    }

    private func submit(skip: Bool) {
        var input = BroControl(op:skip ? "reject" : "reply", fields:["id":record.id,"kind":step.kind])
        if !skip, let field = BroField(rawValue: step.kind) {
            input.op = "personal"
            input.fields["audience"] = "selected"
            input.fields["members"] = model.bro.recipients(field).union([step.requester]).joined(separator:",")
            input.fields["value"] = text
        } else if !skip {
            input.fields[step.kind == "folder" ? "body" : "answer"] = text
        }
        do {
            let service = CodexService(model:model)
            guard try service.handleSetup(input) else { throw service.staleConsole }
            if !skip, step.kind == "folder", record.project.isEmpty {
                if linked, let p = model.bro.project(named:folder), (!p.mine || p.includes(record.requesterID)) { return }
                projectName = folder
            }
        } catch { issue = error.localizedDescription }
    }

    private func fetchOriginal(){
        reading = true
        Task {
            defer {reading = false}
            do {
                let result = try await CodexService(model:model).history(["kind":"historyQuote","id":memoryID,"answer":record.question])
                text = result["body"] as? String ?? ""
                issue = text.isEmpty ? "没有匹配的对话原文。" : ""
            } catch {issue = error.localizedDescription}
        }
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        linked = false; memoryID = ""
        folder = url.lastPathComponent
        reading = true
        let question = record.question
        Task {
            text = await Task.detached { Self.excerpts(url, question:question) }.value
            reading = false
            issue = text.isEmpty ? "未找到可用的文本，请换个文件夹或粘贴摘录。" : ""
        }
    }

    nonisolated private static func excerpts(_ root: URL, question: String) -> String {
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
        guard let items = FileManager.default.enumerator(at:root, includingPropertiesForKeys:Array(keys),
                  options:[.skipsHiddenFiles,.skipsPackageDescendants]) else { return "" }
        let types = Set("md txt rst js ts tsx jsx py swift kt java go rs vue html css c cpp h".split(separator:" ").map(String.init))
        let chars = Array(question.lowercased().prefix(256))
        let terms = Set(zip(chars,chars.dropFirst()).map { String([$0,$1]) })
        var files = 0, visited = 0
        var chunks: [(Int,String)] = []
        for case let url as URL in items {
            visited += 1
            if files >= 60 || visited > 10000 { break }
            let name = url.lastPathComponent
            if name.range(of:"(?i)^(node_modules|vendor|build|dist)$|secret|credential|password|private[_-]?key|密钥|密码",options:.regularExpression) != nil {
                items.skipDescendants()
                continue
            }
            guard types.contains(url.pathExtension.lowercased()),
                  let info = try? url.resourceValues(forKeys:keys), info.isRegularFile == true,
                  info.isSymbolicLink == false, (info.fileSize ?? Int.max) <= 512000,
                  let handle = try? FileHandle(forReadingFrom:url) else { continue }
            defer { try? handle.close() }
            files += 1
            guard let bytes = try? handle.read(upToCount:64000), !bytes.contains(0) else { continue }
            let content = String(decoding:bytes,as:UTF8.self)
            guard content.range(of:#"(?i)BEGIN .*PRIVATE KEY|(?:api[_-]?key|password|token|secret)\s*[:=]|sk-[\w-]{16,}"#, options:.regularExpression) == nil else { continue }
            var rest = content[...]
            while !rest.isEmpty {
                let part = "【" + name + "】\n" + rest.prefix(1400)
                let lower = part.lowercased()
                chunks.append((terms.filter { lower.contains($0) }.count,String(part)))
                rest = rest.dropFirst(1400)
            }
        }
        return String(chunks.sorted { $0.0 > $1.0 }.prefix(8).map(\.1).joined(separator:"\n\n").prefix(12000))
    }
}
