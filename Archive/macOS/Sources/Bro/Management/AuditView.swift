import SwiftUI

struct AuditView: View {
    @EnvironmentObject var model: WorkspaceModel
    @State private var query = ""
    @State private var filter: String?
    private var projectNames: [String] {
        Set(model.projects + model.records.map(\.project)).subtracting([""]).sorted()
    }
    private var records: [ReadRecord] {
        model.records.filter { record in
            (filter == nil || record.project == filter) &&
            (query.trimmed.isEmpty || [record.recipient, record.question, record.sessionTitle, record.stage.rawValue,
                                       record.sources.map(\.title).joined(separator: " ")].contains { $0.localizedCaseInsensitiveContains(query.trimmed) })
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(DeskPalette.dim)
                        TextField("搜索问题、提问对象或来源", text: $query).textFieldStyle(.plain)
                        if !query.isEmpty { DeskIconButton(name: "xmark.circle.fill", hint: "清除搜索", size: 12, side: 15) { query = "" } }
                    }.padding(.horizontal, 11).frame(height: 34)
                        .background(DeskPalette.rail, in: RoundedRectangle(cornerRadius: 9))
                    Picker("项目", selection: $filter) {
                        Text("全部范围").tag(String?.none)
                        Text("直接对话").tag(String?.some(""))
                        ForEach(projectNames, id: \.self) { Text($0).tag(String?.some($0)) }
                    }.labelsHidden().fixedSize()
                }
                Text("每次调用分别记录，可查看实际提供给对方的资料与完整请求。")
                    .font(.system(size: 12)).foregroundStyle(DeskPalette.dim).padding(.top, 14).padding(.bottom, 12)
                if records.isEmpty {
                    ContentUnavailableView("没有匹配的记录", systemImage: "clock.arrow.circlepath",
                                           description: Text("发送问题后，可以在这里核对每位参与者收到的内容。"))
                        .frame(maxWidth: .infinity).padding(.top, 64)
                }
                ForEach(records) { record in
                    Button { model.openAudit(record.id) } label: {
                        HStack(alignment: .top, spacing: 13) {
                            DeskAvatar(agent: model.agent(record.agentID), size: 30)
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Text(record.recipient).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                                    Text(record.stage.rawValue).font(.system(size: 12)).foregroundStyle(DeskPalette.soft)
                                    Spacer()
                                    Text(record.createdAt, format: .dateTime.month().day().hour().minute())
                                        .foregroundStyle(DeskPalette.dim).font(.system(size: 11.5))
                                }
                                Text(verbatim: record.question).font(.system(size: 13.5)).lineLimit(2)
                                    .foregroundStyle(DeskPalette.ink).multilineTextAlignment(.leading)
                                HStack(spacing: 8) {
                                    Text(record.project.isEmpty ? "直接对话" : record.project).lineLimit(1)
                                    Text("·")
                                    Text(record.sources.isEmpty ? "未附加资料" : "附加 \(record.sources.count) 段资料")
                                    Text("·")
                                    Text(record.outcome)
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption2)
                                }.font(.system(size: 12)).foregroundStyle(DeskPalette.dim)
                            }
                        }.padding(.vertical, 15).padding(.horizontal, 9).contentShape(Rectangle())
                    }.buttonStyle(DeskButtonStyle())
                    Divider()
                }
            }.frame(maxWidth: 760).padding(.horizontal, 28).padding(.top, 22).padding(.bottom, 34)
                .frame(maxWidth: .infinity)
        }
    }
}

struct ReadDetails: View {
    @EnvironmentObject var model: WorkspaceModel
    let id: String
    @State private var revoking = false
    private var log: ReadRecord? { model.records.first { $0.id == id } }
    private var activeIDs: Set<String> {
        Set(model.grants.filter { grant in grant.active && (log?.dependentGrants.contains(grant.id) ?? false) }.map(\.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Text("读取详情").font(.system(size: 17, weight: .semibold))
                Label("仅你可见", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                Spacer()
                DeskIconButton(name: "xmark", hint: "关闭") { model.panel = nil }
            }.padding(.bottom, 16)
            Divider()
            if let log {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        HStack(spacing: 10) {
                            DeskAvatar(agent: model.agent(log.agentID), size: 32)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(log.recipient).font(.headline)
                                Text("\(log.engine) · \(log.stage.rawValue) · \(log.outcome)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(log.createdAt.formatted(date: .abbreviated, time: .standard)).font(.caption).foregroundStyle(.secondary)
                        }
                        Label(log.project.isEmpty ? "直接对话" : log.project, systemImage: log.project.isEmpty ? "person" : "folder")
                            .font(.callout).foregroundStyle(DeskPalette.soft)
                        block("本轮问题", log.question)
                        if log.audience != nil { block("答复范围", log.disclosureLabel) }
                        VStack(alignment: .leading, spacing: 10) {
                            Text("提供的资料（\(log.sources.count)）").font(.headline)
                            if log.sources.isEmpty {
                                Text("未补充任何对话或知识文档。").foregroundStyle(.secondary)
                            }
                            ForEach(Array(log.sources.enumerated()), id: \.offset) { index, excerpt in
                                DisclosureGroup {
                                    VStack(alignment: .leading, spacing: 9) {
                                        Text(verbatim: excerpt.text).textSelection(.enabled).lineSpacing(3)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        if let sid = excerpt.sessionID, model.sessions.contains(where: { $0.id == sid }) {
                                            Button("查看来源会话") { model.openSession(sid) }.buttonStyle(.link)
                                        }
                                    }.padding(.vertical, 7)
                                } label: {
                                    HStack {
                                        Text("\(index + 1). \(excerpt.title)").lineLimit(1)
                                        Spacer()
                                        Text(excerpt.origin).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Divider()
                            }
                        }
                        if !log.dependentGrants.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("本次涉及的授权").font(.headline)
                                ForEach(model.grants.filter { log.dependentGrants.contains($0.id) }) { grant in
                                    HStack {
                                        Text("\(grant.source.title) · \(grant.topics.joined(separator: "、")) · \(grant.disclosure)")
                                        if !log.grantIDs.contains(grant.id) { Text("经历史答复").foregroundStyle(.secondary) }
                                        Spacer()
                                        Text(grant.active ? "生效中" : "已撤销").foregroundStyle(.secondary)
                                    }.font(.system(size: 12.5))
                                }
                            }
                        }
                        if !log.answer.isEmpty { block([.plan, .coordinate].contains(log.stage) ? "我的布洛的选择" : "收到的答复", log.answer) }
                        if !log.events.isEmpty { block("处理记录", log.events.joined(separator: "\n")) }
                        DisclosureGroup("完整请求正文") {
                            Text(verbatim: log.sentText).font(.system(size: 12.5, design: .monospaced))
                                .lineSpacing(3).textSelection(.enabled).padding(.top, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Text("这里只能核对布洛传给适配器的内容。适配器内部读取的文件、服务端记忆和模型内部处理不在这份记录内。")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 18).padding(.trailing, 8)
                }
                Divider()
                HStack {
                    if !activeIDs.isEmpty {
                        Button("撤销本次授权", role: .destructive) { revoking = true }
                    }
                    Spacer()
                    if model.sessions.contains(where: { $0.id == log.sessionID }) {
                        Button("回到会话") { model.openSession(log.sessionID) }
                    }
                    Button("完成") { model.panel = nil }.keyboardShortcut(.defaultAction)
                }.padding(.top, 15)
            } else {
                ContentUnavailableView("记录不存在", systemImage: "clock")
            }
        }.padding(24).frame(width: 660, height: 568)
            .confirmationDialog("撤销这次使用的 \(activeIDs.count) 项授权？", isPresented: $revoking, titleVisibility: .visible) {
                Button("撤销授权", role: .destructive) { model.revoke(ids: activeIDs) }
                Button("取消", role: .cancel) {}
            } message: { Text("阻止后续读取，停止正在使用这些授权的请求。已发出的内容无法收回，历史记录仍会保留。") }
    }

    private func block(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline)
            Text(verbatim: value).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}
