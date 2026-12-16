import Foundation
import CryptoKit
import BroStorage

enum TeamAnswerLevel: String, Codable, Hashable, CaseIterable, Identifiable {
    case published, review, automatic

    var id: String { rawValue }
    var title: String {
        switch self {
        case .published: "一级 · 已发布答复"
        case .review: "二级 · 本人确认"
        case .automatic: "三级 · 授权事实自动答"
        }
    }
}

/// 仅保存在资料拥有者的个人工作区。团队规则独立于原有本机角色授权。
struct TeamAnswerRule: Identifiable, Codable, Hashable {
    let id: String
    let teamID: String
    let project: String
    let requesterID: String
    let requesterName: String
    let roleID: String
    let roleLabel: String
    let roleRevision: Int
    let level: TeamAnswerLevel
    let topics: [String]
    let source: SourceExcerpt?
    let summary: String
    let answer: String
    let createdAt: Date
    let expiresAt: Date
    let quota: Int
    var used = 0
    var revokedAt: Date?
    var reason = ""
    var documentUpdatedAt: Date?
    private let sourceHash: Data?

    init(teamID: String, project: String, requesterID: String, requesterName: String,
         role: AgentProfile, level: TeamAnswerLevel, topics: [String], source: SourceExcerpt?,
         summary: String, answer: String, expiresAt: Date, quota: Int) {
        self.id = UUID().uuidString
        self.teamID = teamID
        self.project = project
        self.requesterID = requesterID
        self.requesterName = requesterName
        self.roleID = role.id
        self.roleLabel = role.label
        self.roleRevision = role.revision
        self.level = level
        self.topics = topics.map(\.trimmed)
        self.summary = level == .published ? "" : summary.trimmed
        self.answer = level == .review ? "" : answer.trimmed
        self.createdAt = Date()
        self.expiresAt = expiresAt
        self.quota = quota
        self.sourceHash = source.map { Self.digest($0.text) }
        var selected = source
        // 只共享摘要时，本地规则也不额外复制未选用的私有原文。
        if !self.summary.isEmpty || level == .published { selected?.text = "" }
        self.source = selected
    }

    private static func digest(_ text: String) -> Data {
        Data(SHA256.hash(data: Data(text.utf8)))
    }

    func sourceMatches(_ text: String) -> Bool { sourceHash == Self.digest(text) }

    var active: Bool { revokedAt == nil && expiresAt > Date() && used < quota }
    var material: String { summary.isEmpty ? source?.text ?? "" : summary }

    var validationIssue: String? {
        guard !teamID.trimmed.isEmpty, !project.trimmed.isEmpty, !requesterID.trimmed.isEmpty,
              !requesterName.trimmed.isEmpty, !roleID.trimmed.isEmpty else {
            return "请选择团队、提问人和本人已发布的角色。"
        }
        guard (1...12).contains(topics.count), topics.allSatisfy({ (1...80).contains($0.count) }) else {
            return "请填写 1 至 12 个关键词，每个不超过 80 字。"
        }
        guard expiresAt > Date() else { return "授权已过期，请重新选择时间。" }
        guard (1...1_000).contains(quota) else { return "总次数应在 1 至 1,000 次之间。" }
        if let source, source.project != project { return "只能选择本项目的消息或文档。" }
        if level != .published {
            guard source != nil else { return "请选择一条消息或一份文档。" }
            guard !material.trimmed.isEmpty, material.count <= 12_000 else {
                return "允许使用的内容最多 12,000 字。原文较长时请填写摘要。"
            }
        }
        if level != .review, !(1...2_000).contains(answer.count) || !TeamCheck.question(answer) {
            return "请填写 1 至 2,000 字的可公开答复。"
        }
        if level == .automatic {
            guard let fields else { return "每行填写「字段名=值」，最多 12 行。名称不重复且不超过 40 字，值不超过 300 字。" }
            guard fields.allSatisfy({ Self.has($0.value, in: material, caseSensitive: true) }) else {
                return "每个值都必须能在所选原文或指定摘要中找到。"
            }
        }
        return nil
    }

    var preview: String {
        switch level {
        case .published: return answer
        case .review: return "你核对并确认的内容才会发送。"
        case .automatic: return display(fields ?? [])
        }
    }

    /// 固定可公开的字段和值，不把请求原文、资料或自由生成的文字拼入自动回复。
    func allowedFacts(for question: String) -> String {
        display((fields ?? []).filter { Self.has($0.name, in: question) })
    }

    func covers(_ question: String) -> Bool {
        topics.contains { Self.has($0, in: question) }
    }

    /// 中文短语按原样查找，英文编号和数字不能只命中更长编号的一部分。
    /// 例如「R17」不能授权「R170」，原文的「12 次」也不能当成「2 次」来发布。
    static func has(_ term: String, in text: String, caseSensitive: Bool = false) -> Bool {
        guard !term.isEmpty else { return false }
        func asciiWord(_ c: Character) -> Bool {
            c.isASCII && (c.isLetter || c.isNumber || c == "_")
        }
        var start = text.startIndex
        while start < text.endIndex, let match = text.range(of: term, options: caseSensitive ? [] : [.caseInsensitive],
                                                            range: start..<text.endIndex) {
            let left = match.lowerBound != text.startIndex && asciiWord(text[text.index(before: match.lowerBound)])
                && term.first.map(asciiWord) == true
            let right = match.upperBound != text.endIndex && asciiWord(text[match.upperBound])
                && term.last.map(asciiWord) == true
            if !left && !right { return true }
            start = text.index(after: match.lowerBound)
        }
        return false
    }

    private typealias Fact = (name: String, value: String)
    private var fields: [Fact]? {
        let lines = answer.split(whereSeparator: \.isNewline)
        guard (1...12).contains(lines.count) else { return nil }
        var facts = [Fact]()
        var keys = Set<String>()
        for line in lines {
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            let name = String(parts[0]).trimmed
            let value = String(parts[1]).trimmed
            guard (1...40).contains(name.count), (1...300).contains(value.count),
                  keys.insert(name.lowercased()).inserted else { return nil }
            facts.append((name, value))
        }
        return facts
    }

    private func display(_ facts: [Fact]) -> String {
        facts.map { "\($0.name)　\($0.value)" }.joined(separator: "\n")
    }
}

/// 记录中的资料、草稿、诊断仅供回答人回看。网络回复只能从白名单字段单独构造。
struct TeamIncomingRecord: Identifiable, Codable, Hashable {
    enum State: String, Codable {
        case preparing = "准备中"
        case drafting = "正在起草"
        case reviewing = "待本人确认"
        case sent = "已发出"
        case denied = "已拒绝"
        case stopped = "已取消"
        case failed = "未完成"
        case timeout = "已超时"
    }

    let id: String
    let teamID: String
    let project: String
    let requesterID: String
    let requesterName: String
    let roleID: String
    let roleLabel: String
    let question: String
    let createdAt: Date
    let expiresAt: Date
    var level: TeamAnswerLevel?
    var ruleID: String?
    var sourceTitle = ""
    var sourceText = ""
    var sentText = ""
    var projectPolicy: ProjectPolicy?
    var speakerID: String?
    var speakerRevision: Int?
    var sharedIDs: [String]?
    var scope: ProjectPolicy.Scope?
    var handling: String?
    var scopeLabel: String? {
        guard let handling else { return scope?.title }
        return [scope?.title, handling].compactMap { $0 }.joined(separator: " · ")
    }
    var catalogTitles: [String]?
    var catalogIDs: [String]?
    var draft = ""
    var answer = ""
    var state: State = .preparing
    var detail = ""
    var finishedAt: Date?

    var status: String { state.rawValue }
    var canReview: Bool { state == .reviewing && expiresAt > Date() }
    var method: String {
        if teamID.isEmpty && project.isEmpty { return detail.isEmpty ? "联系人问答" : detail }
        if let policy = projectPolicy {
            if state == .sent { return detail }
            return scope?.title ?? policy.work.title
        }
        return level?.title ?? "未匹配授权"
    }
}

/// 一张可撤销的知识卡只指向一个版本。未勾选的资料、后续编辑和新文档均不在范围内。
struct TeamSharedAnswer: Identifiable, Codable, Hashable {
    let id: String
    let teamID: String
    let project: String
    let memberID: String?
    let audience: String
    let documentID: String
    let title: String
    let version: String
    let excerpt: String
    let createdAt: Date
    var revokedAt: Date?
    var reason: String = ""
    var active: Bool { revokedAt == nil }

    static func version(of document: KnowledgeDocument) -> String {
        let data = [document.id, document.project, document.title, document.body,
                    document.sourceMessageID ?? "", document.sourceSessionID ?? "",
                    String(document.updatedAt.timeIntervalSinceReferenceDate.bitPattern)]
        return Data(SHA256.hash(data: (try? JSONEncoder().encode(data)) ?? Data())).base64EncodedString()
    }
}
