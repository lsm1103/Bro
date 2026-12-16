import Foundation

public struct KnowledgeDocument: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var title: String
    public var body: String
    public var project: String
    public var source: String
    public var sourceSessionID: String?
    public var sourceMessageID: String?
    public internal(set) var updatedAt: Date
    var revision: String?
    private var otherFields: [String] = []

    public init(
        id: String = UUID().uuidString, title: String, body: String, project: String,
        source: String = "", sourceSessionID: String? = nil, sourceMessageID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.project = project
        self.source = source
        self.sourceSessionID = sourceSessionID
        self.sourceMessageID = sourceMessageID
        updatedAt = .distantPast
    }

    private static let fields = ["title", "project", "source", "sourceSessionID", "sourceMessageID"]

    /// 头部值按带引号的单行字符串写出。正文的缩进、空行、换行符均原样保留。
    func markdown() throws -> Data {
        let values = [title, project, source, sourceSessionID, sourceMessageID]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var lines = ["---"]
        for (key, value) in zip(Self.fields, values) {
            guard let value else { continue }
            let escaped = String(decoding: try encoder.encode(value), as: UTF8.self)
            lines.append("\(key): \(escaped)")
        }
        lines += otherFields
        lines.append("---")
        return Data((lines.joined(separator: "\n") + "\n" + body).utf8)
    }

    init(id: String, bytes: Data, stamp: FileStamp) throws {
        guard var text = String(data: bytes, encoding: .utf8) else { throw StoreError.documentEncoding }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        var metadata: [String: String] = [:]
        var extra: [String] = []
        if text.hasPrefix("---\n") || text.hasPrefix("---\r\n") {
            let marker = text.hasPrefix("---\r\n") ? "\r\n" : "\n"
            if let end = text.range(of: marker + "---" + marker) {
                let header = text[..<end.lowerBound].components(separatedBy: marker)
                for line in header.dropFirst() {
                    let pair = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                    guard pair.count == 2, Self.fields.contains(String(pair[0])) else {
                        extra.append(line)
                        continue
                    }
                    let raw = pair[1].trimmingCharacters(in: .whitespaces)
                    let value = (try? JSONDecoder().decode(String.self, from: Data(raw.utf8))) ?? raw
                    metadata[String(pair[0])] = value
                }
                text = String(text[end.upperBound...])
            }
        }
        let heading = text.split(whereSeparator: \.isNewline)
            .first { $0.hasPrefix("# ") }.map { String($0.dropFirst(2)) }
        self.init(
            id: id, title: metadata["title"] ?? heading ?? id, body: text, project: metadata["project"] ?? "",
            source: metadata["source"] ?? "", sourceSessionID: metadata["sourceSessionID"],
            sourceMessageID: metadata["sourceMessageID"]
        )
        revision = stamp.key
        updatedAt = stamp.modified
        otherFields = extra
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive],
                     locale: Locale(identifier: "zh_Hans_CN"))
    }

    var searchable: String {
        Self.normalize([title, body, source].joined(separator: "\n"))
    }
}
