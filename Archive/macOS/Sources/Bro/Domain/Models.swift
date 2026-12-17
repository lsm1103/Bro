import Foundation
import BroACP

enum Page: String, CaseIterable {
    case chat, agents, team, projects, knowledge, grants, audit

    var title: String {
        switch self {
        case .chat: "会话"
        case .agents: "我的布洛"
        case .team: "联系人"
        case .projects: "我的项目"
        case .knowledge: "知识库"
        case .grants: "共享授权"
        case .audit: "读取记录"
        }
    }

    var icon: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .agents: "person.crop.circle"
        case .team: "person.2"
        case .projects: "folder"
        case .knowledge: "book"
        case .grants: "checkmark.shield"
        case .audit: "clock.arrow.circlepath"
        }
    }
}

enum ChatMode: String, CaseIterable, Codable, Hashable {
    case auto, solo, direct, discuss

    var title: String {
        switch self {
        case .auto: "自主咨询"
        case .solo: "仅我的布洛"
        case .direct: "直接对话"
        case .discuss: "多方讨论"
        }
    }

    var icon: String {
        switch self {
        case .auto: "point.3.connected.trianglepath.dotted"
        case .solo: "person"
        case .direct: "bubble.left"
        case .discuss: "bubble.left.and.bubble.right"
        }
    }

    var detail: String {
        switch self {
        case .auto: "由我的布洛 判断是否需要咨询，以及找谁"
        case .solo: "只让我的布洛 回答"
        case .direct: "点名一位联系人或项目成员，直接听取答复"
        case .discuss: "本轮发言互见，涉及授权的回复仅给主持人"
        }
    }
}

struct Person: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String
    var isMine = false
}

struct AgentProfile: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var personID: String
    var name: String
    var role: String
    var summary: String
    var isMine: Bool
    var enabled = true
    var provider: ACPProvider
    var configuration: ACPConfiguration
    var soul = ""
    var skills: [String] = []
    var label: String { "\(name) · \(role)" }

    // 角色的执行配置也属于身份。修改后旧授权不能被新端点继承。
    var revision: Int = 1

    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    static func create(for person: Person, provider: ACPProvider, role: String = "", summary: String = "") -> Self {
        .init(personID: person.id, name: person.name, role: role, summary: summary,
              isMine: person.isMine, provider: provider, configuration: provider.configuration)
    }
}

struct ChatSession: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var title = "新会话"
    var project: String
    var draft = ""
    var updatedAt = Date()
    var participantIDs: [String] = []
    var mode: ChatMode = .auto
    var targetIDs: [String] = []
    var excludedIDs: [String] = []
    var archived = false
    // 会话令牌与内部 SQLite 主键分开。旧数据与纯客户端会话没有此字段。
    var codexKey: String?
    var codexScope: String?
    var pluginHost: ACPProvider?

    var displayTitle: String {
        title == "新会话" && !draft.trimmed.isEmpty ? draft.trimmed.singleLine.shortened(32) : title
    }

    var blankEditor: Bool {
        codexKey == nil && codexScope == nil && pluginHost == nil && title == "新会话" && draft.trimmed.isEmpty && !archived
    }
}

enum MessageKind: String, Codable, Hashable {
    case user, consultation, answer, notice
}

struct ChatMessage: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var sessionID: String
    var turnID: String
    var text: String
    var authorID: String? = nil
    var kind: MessageKind
    var createdAt = Date()
    var mode: ChatMode
    var auditID: String? = nil
    var question: String = ""
    var isStreaming = false
    var authorRevision: Int? = nil
    var authorLabel: String? = nil
    var interrupted = false
    var codexRequestID: String?
    var codexQuestions: [ConsultationRequest]?
    // 仅提问行设置。旧数据沿用会话项目，空字符串表示直接询问已绑定的联系人。
    var broProject: String?
    var teamSource: String?
}

struct ProjectRecord: Codable {
    var name: String
}

struct Preferences: Codable {
    var primaryID: String
    var currentID: String
    var schema = 1
    var codexManagement: Bool?
    var otherPlugins: Set<ACPProvider>?

    // 未发送的文字与编辑器选择单独保存，不进入会话表。只有当前编辑器可以为空。
    var drafts: [ChatSession]?
    var editors: [ChatSession] { drafts ?? [] }

    mutating func select(_ session: ChatSession, saved: Bool) {
        currentID = session.id
        var items = editors.filter { !$0.blankEditor && $0.id != session.id }
        if !saved { items.append(session) }
        drafts = items.isEmpty ? nil : items
    }
}

enum GrantSource: String, Codable, Hashable {
    case message, document
}

struct SourceExcerpt: Codable, Hashable, Identifiable {
    var id: String
    var kind: GrantSource
    var title: String
    var text: String
    var sessionID: String?
    var origin: String
    var project: String
    var messageIDs: [String] = []
}

struct Grant: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var project: String
    var recipientID: String
    var recipientRevision: Int
    var recipient: String
    var source: SourceExcerpt
    var topics: [String] = []
    var summary: String = ""
    var issuedAt = Date()
    var revokedAt: Date? = nil
    var reason: String = ""
    var active: Bool { revokedAt == nil }
    var disclosure: String { summary.trimmed.isEmpty ? "所选原文" : "仅指定摘要" }
    var value: String { summary.trimmed.isEmpty ? source.text : summary.trimmed }
}

enum RunStage: String, Codable {
    case plan = "选择咨询对象"
    case consult = "咨询"
    case direct = "直接对话"
    case discuss = "参与讨论"
    case summarize = "汇总"
    case solo = "单独回答"
    case coordinate = "选择转述"
    case relay = "定向追问"
    case respond = "回应讨论"
}

enum ReplyAudience: String, Codable {
    case host, participants, selected
}

struct ReadRecord: Identifiable, Codable, Hashable {
    var id = UUID().uuidString
    var sessionID: String
    var sessionTitle: String
    var project: String
    var turnID: String
    var agentID: String
    var recipient: String
    var engine: String
    var stage: RunStage
    var question: String
    var sentText: String
    var sources: [SourceExcerpt]
    var grantIDs: [String]
    var answer = ""
    var outcome = "准备中"
    var createdAt = Date()
    var finishedAt: Date?
    var events: [String] = []
    var audience: ReplyAudience?
    var inheritedGrantIDs: [String]?
    var dependentGrants: Set<String> { Set(grantIDs).union(inheritedGrantIDs ?? []) }
    var teamSource: String?
    var relaySourceID: String?
    var relayedExcerpt: SourceExcerpt? {
        guard stage == .relay, let relaySourceID else { return nil }
        return sources.last { $0.id == relaySourceID }
    }

    var disclosureLabel: String {
        if finishedAt == nil { return "等待回复" }
        switch audience {
        case .participants: return "本轮参与者可见"
        case .selected: return "我的布洛 可在本轮定向转述片段"
        case .host: return grantIDs.isEmpty ? "仅回给我的布洛" : "使用了授权资料，仅回给我的布洛"
        case nil: return "仅回给我的布洛"
        }
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    func shortened(_ limit: Int) -> String {
        count > limit ? String(prefix(limit)) + "…" : self
    }
    var singleLine: String {
        split(whereSeparator: \.isNewline).joined(separator: " ").trimmed
    }
    var keywords: [String] {
        components(separatedBy: CharacterSet(charactersIn: "，,、\n；;")).map(\.trimmed).filter { !$0.isEmpty }
    }
}

enum BroError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}
