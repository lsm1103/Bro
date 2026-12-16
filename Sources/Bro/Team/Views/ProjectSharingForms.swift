import SwiftUI
import BroStorage

struct ProjectPolicySheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var bro: BroDirectory
    @State private var draft: ProjectPolicy
    @State private var original: BroProject
    @State private var issue = ""

    init(bro: BroDirectory, project: BroProject) {
        self.bro = bro
        _original = State(initialValue: project)
        _draft = State(initialValue: project.policy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("谁来回答 · \(original.name)").teamPageTitle().lineLimit(2)
            Picker("本项目的工作问题", selection: $draft.work) {
                ForEach(ProjectPolicy.Work.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            Text("项目职责（可选）").fontWeight(.medium)
            TextField("例如，负责练习系统的作答、提交和错题回顾。", text: $draft.purpose, axis: .vertical)
                .lineLimit(2...4).textFieldStyle(.roundedBorder)
            Text("AI 会参考职责判断问题是否属于这个项目。判断不清时转给你。").teamCaption()
            Divider()
            boundary("其他项目的事务", $draft.other)
            boundary("未共享的文件或文件夹", $draft.files)
            boundary("个人隐私与私事", $draft.personal)
            Text("「只转给我」由你决定是否手动回复，不会开放资料。AI 判断范围时会收到这次问题和获准的目录标题，可能产生模型用量。")
                .teamCaption()
            if !issue.isEmpty { Text(issue).foregroundStyle(DeskPalette.warm) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存范围") {
                    guard let current = bro.project(named: original.name),
                          current.id == original.id, current.revision == original.revision,
                          current.policy == original.policy else {
                        issue = "工作范围已变更，请关闭后重新打开。"
                        return
                    }
                    do {
                        draft.purpose = draft.purpose.trimmed
                        try bro.manage("policy", [
                            "project": original.name, "revision": original.revision,
                            "work": draft.work.rawValue, "purpose": draft.purpose,
                            "files": draft.files.rawValue, "other": draft.other.rawValue,
                            "personal": draft.personal.rawValue
                        ])
                        dismiss()
                    } catch { issue = error.localizedDescription }
                }.buttonStyle(TeamActionStyle()).disabled(draft.purpose.count > 600)
            }
        }.padding(25).frame(width: 530)
    }

    private func boundary(_ label: String, _ choice: Binding<ProjectPolicy.Boundary>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Picker(label, selection: choice) {
                ForEach(ProjectPolicy.Boundary.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 210)
        }
    }
}

struct ProjectShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: WorkspaceModel
    @ObservedObject var bro: BroDirectory
    @ObservedObject var desk: TeamAnswerDesk
    let project: BroProject
    var previous: TeamSharedAnswer? = nil
    var documentID: String? = nil
    @State private var original: BroProject?
    @State private var selected: KnowledgeDocument?
    @State private var recipient = "all"
    @State private var excerpt = ""
    @State private var issue = ""

    private var choices: [KnowledgeDocument] {
        model.documents.filter { $0.project == project.name && desk.canShare($0) }
    }
    private var peers: [PeerPerson] {
        (original ?? project).members.filter { $0.id != bro.myID }
    }
    private var changed: Bool {
        guard let original else { return false }
        guard let current = bro.project(named: original.name), current.id == original.id,
              original.revision == current.revision, original.authority == current.authority else { return true }
        if let prior = previous, !desk.shares.contains(where: { $0.active && $0.id == prior.id }) { return true }
        if let selected {
            return !choices.contains { $0.id == selected.id && $0.updatedAt == selected.updatedAt }
        }
        return documentID != nil || previous != nil
    }
    private var canSend: Bool {
        guard let selected, !changed, original != nil, !bro.paused, desk.issue == nil else { return false }
        return !excerpt.trimmed.isEmpty && excerpt.trimmed.count <= 12000 &&
            selected.body.range(of: excerpt.trimmed, options: .literal) != nil &&
            (recipient == "all" || peers.contains { $0.id == recipient })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(previous == nil ? "共享项目知识" : "调整共享范围").teamPageTitle()
            if changed {
                TeamNotice("成员、原文或授权已变化，请关闭后重新预览。")
                Spacer()
            } else if choices.isEmpty {
                Text("「\(project.name)」里还没有可共享的知识。可以先新建一份项目文档。").teamCaption()
                Button("新建项目文档") {
                    dismiss()
                    model.panel = .note(KnowledgeDocument(title: "", body: "", project: project.name))
                }
                Spacer()
            } else {
                Picker("项目文档", selection: Binding(get: { selected?.id ?? "" }, set: select)) {
                    if selected == nil { Text("请选择文档").tag("") }
                    ForEach(choices) { doc in Text(verbatim: doc.title).tag(doc.id) }
                }.disabled(previous != nil || documentID != nil)
                Picker("谁可以问", selection: $recipient) {
                    Text("「\(project.name)」全体成员（含以后加入的人）").tag("all")
                    if recipient != "all" && !peers.contains(where: { $0.id == recipient }) {
                        Text("原成员已离开").tag(recipient)
                    }
                    ForEach(peers) { member in Text("仅 \(member.name) · \(member.broName)").tag(member.id) }
                }
                HStack {
                    Text("允许用来回答的原文").fontWeight(.medium)
                    Spacer()
                    Text("\(excerpt.trimmed.count) / 12,000").teamCaption()
                }
                TextEditor(text: $excerpt).font(.system(size: 13))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(DeskPalette.dim.opacity(0.28)))
                Text("可删去首尾，只留一段连续原文。同事能收到回答，不能直接打开文档。原文修改或删除后，旧共享失效。").teamCaption()
                if let selected, !excerpt.trimmed.isEmpty, selected.body.range(of: excerpt.trimmed, options: .literal) == nil {
                    Text("这段内容和原文不一致，请保留连续的一段。").foregroundStyle(DeskPalette.warm)
                }
                if !issue.isEmpty { Text(issue).foregroundStyle(DeskPalette.warm).fixedSize(horizontal: false, vertical: true) }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if !changed && !choices.isEmpty {
                    Button(previous == nil ? "确认共享" : "保存共享") {
                        guard let doc = selected, let original, canSend else { return }
                        do {
                            try bro.manage("share", [
                                "project": original.name, "revision": original.revision, "id": doc.id,
                                "version": TeamSharedAnswer.version(of: doc), "member": recipient,
                                "excerpt": excerpt.trimmed, "previous": previous?.id ?? ""
                            ])
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(TeamActionStyle()).disabled(!canSend)
                }
            }
        }
        .padding(24).frame(width: 540, height: 462)
        .onAppear {
            guard original == nil else { return }
            original = project
            if let previous {
                select(previous.documentID)
                excerpt = previous.excerpt
                recipient = previous.memberID ?? "all"
            } else if let documentID { select(documentID) }
            else if selected == nil, let first = choices.first { select(first.id) }
        }
    }

    private func select(_ id: String) {
        selected = choices.first { $0.id == id }
        excerpt = selected?.body ?? ""
        issue = ""
    }
}

struct TeamTextEditor: View {
    @Binding var value: String
    let label: String
    let limit: Int
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(label).font(.system(size: 12.5)).foregroundStyle(DeskPalette.soft)
                Spacer()
                Text("\(value.trimmed.count) / \(limit)").font(.system(size: 11)).monospacedDigit()
                    .foregroundStyle(value.trimmed.count > limit ? DeskPalette.warm : DeskPalette.dim)
            }
            TextEditor(text: $value)
                .font(.system(size: 13)).lineSpacing(3).scrollContentBackground(.hidden)
                .frame(height: height).padding(8)
                .background(DeskPalette.compose, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).stroke(DeskPalette.border, lineWidth: 1) }
                .accessibilityLabel(label)
        }
    }
}
