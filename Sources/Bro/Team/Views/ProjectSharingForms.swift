import SwiftUI
import BroStorage

struct ProjectPolicySheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var team: TeamCoordinator
    @State private var draft: ProjectPolicy
    @State private var issue = ""
    private let initial: ProjectPolicy
    private let teamID: String?

    private let project: String
    init(team: TeamCoordinator, project: String? = nil) {
        self.project = project ?? team.defaultProject
        self.team = team
        initial = team.policy(for: self.project)
        teamID = team.settings?.teamID
        _draft = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("谁来回答").teamPageTitle()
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
                    guard team.settings?.teamID == teamID, initial == team.policy(for: project) else {
                        issue = "工作范围已变更，请关闭后重新打开。"
                        return
                    }
                    do {
                        draft.purpose = draft.purpose.trimmed
                        try team.setPolicy(draft, project: project)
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
    @ObservedObject var team: TeamCoordinator
    @ObservedObject var desk: TeamAnswerDesk
    let identity: TeamIdentity
    var previous: TeamSharedAnswer? = nil
    var documentID: String? = nil
    @State private var selected: KnowledgeDocument?
    @State private var recipient = ""
    @State private var excerpt = ""
    @State private var issue = ""

    private var choices: [KnowledgeDocument] { model.documents.filter { $0.project == identity.project && desk.canShare($0) } }
    private var peers: [TeamMember] { team.participants(in: identity.project).filter { $0.id != identity.memberID } }
    private var canSend: Bool {
        selected != nil && !excerpt.trimmed.isEmpty && excerpt.trimmed.count <= 12000 &&
        (recipient.isEmpty || peers.contains { $0.id == recipient }) && team.identity(for: identity.project) == identity
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(previous == nil ? "共享项目知识" : "调整共享范围").teamPageTitle()
            if choices.isEmpty {
                Text("「\(identity.project)」里还没有可共享的知识。可以先新建一份项目文档。").teamCaption()
                Button("新建项目文档") {
                    dismiss()
                    model.panel = .note(KnowledgeDocument(title: "", body: "", project: identity.project))
                }
                Spacer()
            } else {
                Picker("项目文档", selection: Binding(get: { selected?.id ?? "" }, set: select)) {
                    ForEach(choices) { doc in Text(verbatim: doc.title).tag(doc.id) }
                }.disabled(previous != nil || documentID != nil)
                Picker("谁可以问", selection: $recipient) {
                    Text("当前项目全组（含以后加入的成员）").tag("")
                    ForEach(peers) { member in Text("仅 \(member.name)").tag(member.id) }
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
                if !issue.isEmpty { Text(issue).foregroundStyle(DeskPalette.warm).fixedSize(horizontal: false, vertical: true) }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if !choices.isEmpty {
                    Button(previous == nil ? "确认共享" : "保存共享") {
                        guard let doc = selected, canSend else { return }
                        do {
                            try desk.share(documentID: doc.id, version: TeamSharedAnswer.version(of: doc),
                                           recipient: recipient.isEmpty ? nil : recipient, excerpt: excerpt, replacing: previous?.id)
                            dismiss()
                        } catch { issue = error.localizedDescription }
                    }.buttonStyle(TeamActionStyle()).disabled(!canSend)
                }
            }
        }
        .padding(24).frame(width: 540, height: 462)
        .onAppear {
            if let previous {
                select(previous.documentID)
                excerpt = previous.excerpt
                recipient = previous.memberID ?? ""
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
