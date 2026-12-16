import AppKit
import SwiftUI
import BroStorage

struct KnowledgeView: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var query = ""
    @Binding var project: String?
    @State private var hits: [KnowledgeDocument] = []
    @State private var searching = false

    private struct Search: Equatable {
        let query: String
        let project: String?
        let notes: [KnowledgeDocument]
    }

    private var projects: [String] {
        Array(Set(model.projects + model.documents.map(\.project))).sorted()
    }

    var body: some View {
        let search = Search(query: query.trimmed, project: project, notes: model.documents)
        let results = query.trimmed.isEmpty && project == nil ? model.documents : hits
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    DeskLibrarySearch(placeholder: "搜索标题、正文或来源", text: $query)
                    Picker("筛选项目", selection: $project) {
                        Text("全部项目").tag(String?.none)
                        ForEach(projects, id: \.self) { name in
                            Text(name.isEmpty ? "不指定项目" : name).tag(String?.some(name))
                        }
                    }
                    .labelsHidden().frame(width: 128)
                    DeskIconButton(name: "folder", hint: "打开知识库目录") { model.openKnowledgeDirectory() }
                    DeskIconButton(name: "arrow.clockwise", hint: "刷新本机文档") { model.refreshNotes() }
                }
                HStack(spacing: 6) {
                    Text("\(results.count) 篇文档")
                    Text("·")
                    Text("保存在本机，按授权共享").lineLimit(1)
                    Spacer()
                    Button("重建索引") { model.rebuildKnowledgeIndex() }
                        .buttonStyle(.plain)
                        .help("从本机 Markdown 文档重新生成索引，保留原文件")
                }
                .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                .padding(.top, 16).padding(.bottom, 11)
                Rectangle().fill(DeskPalette.divider).frame(height: 1)
                if searching && results.isEmpty {
                    ProgressView().controlSize(.small).padding(.top, 36).frame(maxWidth: .infinity)
                } else if results.isEmpty {
                    ContentUnavailableView {
                        Label(model.documents.isEmpty ? "还没有知识文档" : "没有匹配的文档", systemImage: "book.closed")
                    } description: {
                        Text(model.documents.isEmpty
                             ? "从会话答复中选择「存到知识库」，或把 Markdown 文件放进知识库目录。"
                             : "试试其他关键词，或切换到全部项目。")
                    } actions: {
                        if model.documents.isEmpty {
                            Button("打开知识库目录") { model.openKnowledgeDirectory() }
                        } else {
                            Button("清除筛选") { project = nil; query = "" }
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    ForEach(results) { note in
                        NoteLine(document: note)
                        Rectangle().fill(DeskPalette.divider).frame(height: 1)
                    }
                }
            }
            .frame(maxWidth: 760)
            .padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: projects) { _, values in
            if let project, !values.contains(project) { self.project = nil }
        }
        .task(id: search) {
            guard !search.query.isEmpty || search.project != nil else {
                searching = false
                hits = []
                return
            }
            let db = model.store
            searching = true
            hits = []
            do {
                if !search.query.isEmpty { try await Task.sleep(for: .milliseconds(140)) }
                let matches = try await Task.detached(priority: .userInitiated) {
                    try db.documents(project: search.project, query: search.query)
                }.value
                try Task.checkCancellation()
                guard db === model.store else { return }
                hits = matches
                searching = false
            } catch {
                guard !Task.isCancelled && db === model.store else { return }
                model.errorMessage = error.localizedDescription
                searching = false
            }
        }
    }
}

struct DeskLibrarySearch: View {
    let placeholder: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(DeskPalette.dim)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .accessibilityLabel(placeholder)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(DeskPalette.dim)
                }
                .buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 11).frame(height: 34)
        .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 9))
    }
}

private struct NoteLine: View {
    @EnvironmentObject private var model: WorkspaceModel
    let document: KnowledgeDocument

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button { model.panel = .note(document) } label: {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "doc.text")
                        .font(.system(size: 17)).foregroundStyle(DeskPalette.soft)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(document.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DeskPalette.ink).lineLimit(1)
                        Text(verbatim: String(document.body.prefix(450)).singleLine.shortened(180))
                            .foregroundStyle(DeskPalette.soft)
                            .font(.system(size: 13)).lineSpacing(3).lineLimit(2)
                        HStack(spacing: 6) {
                            Text(document.project.isEmpty ? "不指定项目" : document.project)
                            if !document.source.isEmpty {
                                Text("·")
                                Text(document.source.singleLine).truncationMode(.tail)
                            }
                            Text("·")
                            Text(document.updatedAt, format: .dateTime.month().day().hour().minute())
                                .fixedSize()
                        }
                        .font(.system(size: 11.5)).foregroundStyle(DeskPalette.dim).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8).contentShape(Rectangle())
            }
            .buttonStyle(DeskButtonStyle())
            .accessibilityHint("查看或编辑知识")
            HStack(spacing: 2) {
                if !model.isDemo, let project = model.bro.project(named: document.project) {
                    TeamNoteButton(bro: model.bro, desk: model.team.desk, project: project, document: document)
                }
                if document.sourceSessionID != nil {
                    NoteOrigin(document: document, canNavigate: true)
                }
                DeskIconButton(name: "arrow.up.forward.square", hint: "打开原始 Markdown 文件") {
                    model.openNoteFile(document)
                }
                DeskIconButton(name: "pencil", hint: "编辑文档") { model.panel = .note(document) }
            }
            .padding(.top, 3)
        }
        .padding(.vertical, 9)
    }
}

private struct TeamNoteButton: View {
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @ObservedObject var desk: TeamAnswerDesk
    let project: BroProject
    let document: KnowledgeDocument
    @State private var presented = false

    var body: some View {
        let grants = desk.shares.filter { $0.active && $0.teamID == project.authority && $0.documentID == document.id }
        if desk.canShare(document) {
            Button(grants.isEmpty ? "共享" : "管理共享") {
                if grants.isEmpty { presented = true } else { model.memberProject = project.name; model.page = .grants }
            }.disabled(grants.isEmpty && (!bro.ready || bro.paused || desk.issue != nil))
            .help(grants.isEmpty ? "选择原文和接收范围" : grants.map(\.audience).joined(separator: "、"))
            .sheet(isPresented: $presented) {
                ProjectShareSheet(bro: bro, desk: desk, project: project, documentID: document.id)
                    .environmentObject(model)
            }
        }
    }
}

private extension WorkspaceModel {
    func openNoteFile(_ doc: KnowledgeDocument) {
        perform {
            let url = try store.documentURL(id: doc.id)
            guard FileManager.default.fileExists(atPath: url.path), NSWorkspace.shared.open(url)
            else { throw BroError.message("无法打开原文件，请刷新知识库后重试。") }
        }
    }
}

private struct NoteOrigin: View {
    @EnvironmentObject private var model: WorkspaceModel
    let document: KnowledgeDocument
    let canNavigate: Bool
    @State private var presented = false

    var body: some View {
        DeskIconButton(name: "text.bubble", hint: "查看来源消息") { presented = true }
            .popover(isPresented: $presented) {
                let session = model.allSessions.first { $0.id == document.sourceSessionID }
                let message = session.flatMap { origin in
                    model.histories[origin.id]?.first { $0.id == document.sourceMessageID }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text(session?.title ?? "来源会话不可用").font(.headline).lineLimit(2)
                    if let message {
                        Text(message.authorLabel ?? model.agent(message.authorID)?.label ?? "我")
                            .font(.caption).foregroundStyle(DeskPalette.dim)
                        ScrollView {
                            Text(verbatim: message.text).lineSpacing(4).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 185)
                    } else {
                        Text("没有可定位的原始消息。").foregroundStyle(DeskPalette.dim)
                    }
                    if let session, session.archived {
                        Text("来源会话已归档，可在设置中恢复。").foregroundStyle(DeskPalette.dim)
                    } else if let session, canNavigate {
                        Button("打开原会话") { presented = false; model.openSession(session.id) }
                    }
                }
                .frame(width: 340, alignment: .leading).padding(18)
            }
    }
}

struct NoteEditor: View {
    @EnvironmentObject private var model: WorkspaceModel
    @State private var draft: KnowledgeDocument
    @State private var deleting = false
    private let original: KnowledgeDocument
    private var existing: Bool { original.updatedAt != .distantPast }

    init(document: KnowledgeDocument) {
        original = document
        _draft = State(initialValue: document)
    }

    private var projects: [String] {
        Array(Set(model.projects + [original.project, ""])).sorted()
    }

    private var shared: Bool {
        model.grants.contains { $0.active && $0.source.kind == .document && $0.source.id == original.id } ||
            model.team.desk.shares.contains { $0.active && $0.documentID == original.id } ||
            model.team.desk.rules.contains { $0.active && $0.source?.kind == .document && $0.source?.id == original.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(existing ? "编辑知识" : "保存到知识库")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                if existing {
                    DeskIconButton(name: "arrow.up.forward.square", hint: "打开原始 Markdown 文件") {
                        model.openNoteFile(original)
                    }
                }
            }
            HStack(spacing: 14) {
                TextField("文档标题", text: $draft.title)
                    .textFieldStyle(.plain).font(.system(size: 16, weight: .medium))
                Picker("所属项目", selection: $draft.project) {
                    ForEach(projects, id: \.self) { name in
                        Text(name.isEmpty ? "不指定项目" : name).tag(name)
                    }
                }
                .labelsHidden().frame(width: 142)
            }
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("正文 · Markdown")
                    Spacer()
                    Text("\(draft.body.count) 字").monospacedDigit()
                }
                .font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                TextEditor(text: $draft.body)
                    .font(.system(size: 14)).lineSpacing(4).scrollContentBackground(.hidden)
                    .padding(10).frame(minHeight: 160)
                    .background(DeskPalette.compose, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(DeskPalette.border))
                    .accessibilityLabel("文档正文")
            }
            HStack(spacing: 8) {
                Text("来源").foregroundStyle(DeskPalette.dim)
                if draft.sourceSessionID != nil {
                    Text(draft.source.isEmpty ? "会话消息" : draft.source).lineLimit(1)
                    NoteOrigin(document: original, canNavigate: draft == original && existing)
                } else {
                    TextField("可选，填写文档名称或出处", text: $draft.source).textFieldStyle(.plain)
                }
            }
            .frame(height: 24)
            HStack {
                if existing {
                    Button("删除", role: .destructive) { deleting = true }
                        .foregroundStyle(.red).buttonStyle(.plain)
                }
                Text(shared ? "更改标题、正文或项目会撤销此文档的已有授权。" : "保存到本机，不会自动共享。")
                    .font(.system(size: 12))
                    .foregroundStyle(shared ? DeskPalette.warm : DeskPalette.dim)
                Spacer()
                Button("取消") { model.panel = nil }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    draft.title = draft.title.trimmed
                    model.saveNote(draft)
                }
                .keyboardShortcut("s", modifiers: .command)
                .buttonStyle(.borderedProminent).tint(DeskPalette.button)
                .disabled(draft.title.trimmed.isEmpty || draft.body.trimmed.isEmpty || (existing && draft == original))
            }
        }
        .padding(24).frame(width: 614, height: 510)
        .background(DeskPalette.paper)
        .alert("删除这篇知识文档？", isPresented: $deleting) {
            Button("取消", role: .cancel) {}
            Button("删除文档", role: .destructive) { model.deleteNote(original) }
        } message: {
            Text("将删除本机 Markdown 原文件并撤销相关授权。原始会话与读取记录保留。")
        }
    }
}
