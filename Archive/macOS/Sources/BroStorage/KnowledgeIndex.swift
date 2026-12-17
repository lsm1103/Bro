import Foundation

private struct NoteFile {
    let name: String
    let stamp: FileStamp
    var id: String { String(name.dropLast(3)).precomposedStringWithCanonicalMapping }
}

extension LocalStore {
    func prepareKnowledgeIndex() throws {
        try sql.execute("""
            CREATE TABLE IF NOT EXISTS knowledge_index (
                id TEXT PRIMARY KEY NOT NULL,
                fingerprint TEXT NOT NULL,
                project TEXT NOT NULL,
                searchable TEXT NOT NULL
            )
            """)
        try sql.execute("CREATE INDEX IF NOT EXISTS knowledge_project ON knowledge_index(project)")
    }

    /// 提交前比较初次读取的版本，避免覆盖在编辑器中另存的内容。
    @discardableResult
    public func saveDocument(_ document: KnowledgeDocument) throws -> KnowledgeDocument {
        try sql.transaction(documentWrite: true) {
            let (name, previous) = try locate(document.id)
            if let expected = document.revision, expected != previous?.key { throw StoreError.documentConflict }
            let bytes = try document.markdown()
            let stamp = try notes.replace(name, with: bytes, expected: previous)
            guard try notes.read(name, expected: stamp) == bytes else { throw StoreError.documentConflict }
            let current = try KnowledgeDocument(id: document.id, bytes: bytes, stamp: stamp)
            try index(current, stamp: stamp)
            return current
        }
    }

    public func deleteDocument(id: String) throws {
        try delete(id: id, expected: nil)
    }

    /// 从编辑页删除时使用打开时的版本，保留此后在其他编辑器中修改过的文档。
    public func deleteDocument(_ document: KnowledgeDocument) throws {
        guard let expected = document.revision else { throw StoreError.documentConflict }
        try delete(id: document.id, expected: expected)
    }

    private func delete(id: String, expected: String?) throws {
        try sql.transaction(documentWrite: true) {
            let (name, stamp) = try locate(id)
            if let expected, expected != stamp?.key { throw StoreError.documentConflict }
            if let stamp { try notes.remove(name, expected: stamp) }
            try removeFromIndex(id)
        }
    }

    public func documentURL(id: String) throws -> URL {
        let (name, _) = try locate(id)
        return knowledgeDirectory.appendingPathComponent(name)
    }

    public func document(id: String) throws -> KnowledgeDocument? {
        try sql.transaction {
            let (name, stamp) = try locate(id)
            guard let stamp else {
                try removeFromIndex(id)
                return nil
            }
            let doc = try read(NoteFile(name: name, stamp: stamp))
            try index(doc, stamp: stamp)
            return doc
        }
    }

    /// nil 查阅所有项目，空字符串仅查阅未分组文档。多个词同时命中才会返回。
    public func documents(project: String? = nil, query: String = "") throws -> [KnowledgeDocument] {
        try sql.transaction {
            let files = try synchronizeIndex()
            let terms = KnowledgeDocument.normalize(query).split(whereSeparator: \.isWhitespace).map(String.init)
            var filters = [String]()
            var parameters = [SQLValue]()
            if let project {
                filters.append("project = ?")
                parameters.append(.text(project.precomposedStringWithCanonicalMapping))
            }
            // 短中文词和特殊符号也必须命中，避免依赖空格分词及 LIKE 的通配符。
            for term in terms.prefix(32) {
                filters.append("instr(searchable, ?) > 0")
                parameters.append(.text(term))
            }
            let clause = filters.isEmpty ? "" : " WHERE " + filters.joined(separator: " AND ")
            let ids = try sql.query("SELECT id FROM knowledge_index" + clause, parameters) { $0.text(0) }
            var result: [KnowledgeDocument] = []
            for id in ids {
                guard let file = files[id] else { continue }
                // 结果始终从原始文档读取，索引不能单独充当来源。
                let doc = try read(file)
                if let project, doc.project != project { continue }
                if terms.count > 32 {
                    let text = doc.searchable
                    guard terms.dropFirst(32).allSatisfy({ text.contains($0) }) else { continue }
                }
                result.append(doc)
            }
            return result.sorted {
                $0.updatedAt == $1.updatedAt ? $0.id < $1.id : $0.updatedAt > $1.updatedAt
            }
        }
    }

    public func rebuildIndex() throws {
        try sql.transaction {
            try sql.execute("DROP TABLE IF EXISTS knowledge_index")
            try prepareKnowledgeIndex()
            _ = try synchronizeIndex()
        }
    }

    private func synchronizeIndex() throws -> [String: NoteFile] {
        let rows = try sql.query("SELECT id, fingerprint FROM knowledge_index") { ($0.text(0), $0.text(1)) }
        let existing = Dictionary(rows, uniquingKeysWith: { first, _ in first })
        var files: [String: NoteFile] = [:]
        for name in try notes.markdownFiles() {
            do {
                guard let stamp = try notes.stamp(name) else { continue }
                let file = NoteFile(name: name, stamp: stamp)
                try Self.checkFileID(file.id)
                guard files[file.id] == nil else { throw StoreError.documentConflict }
                if existing[file.id] != stamp.key { try index(read(file), stamp: stamp) }
                files[file.id] = file
            } catch StoreError.unsafeFile, StoreError.invalidID, StoreError.documentEncoding {
                // 被替换为链接或无效内容时，一并清除旧索引，不能继续返回旧内容。
                continue
            }
        }
        for (id, _) in rows where files[id] == nil { try removeFromIndex(id) }
        return files
    }

    private func index(_ document: KnowledgeDocument, stamp: FileStamp) throws {
        try sql.execute("""
            INSERT INTO knowledge_index (id, fingerprint, project, searchable) VALUES (?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET fingerprint=excluded.fingerprint,
                project=excluded.project, searchable=excluded.searchable
            WHERE fingerprint <> excluded.fingerprint
            """, [
                .text(document.id.precomposedStringWithCanonicalMapping), .text(stamp.key),
                .text(document.project.precomposedStringWithCanonicalMapping), .text(document.searchable)
            ])
    }

    private func removeFromIndex(_ id: String) throws {
        try sql.execute("DELETE FROM knowledge_index WHERE id = ?", [.text(id.precomposedStringWithCanonicalMapping)])
    }

    private func read(_ file: NoteFile) throws -> KnowledgeDocument {
        let contents = try notes.read(file.name, expected: file.stamp)
        return try KnowledgeDocument(id: file.id, bytes: contents, stamp: file.stamp)
    }

    private static func checkFileID(_ id: String) throws {
        guard !id.isEmpty, !id.hasPrefix("."), id.utf8.count <= 252,
              id.rangeOfCharacter(from: .controlCharacters) == nil,
              id.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\:")) == nil
        else { throw StoreError.invalidID }
    }

    private func locate(_ id: String) throws -> (name: String, stamp: FileStamp?) {
        try Self.checkFileID(id)
        let matches = try notes.markdownFiles().filter { $0.dropLast(3) == id }
        guard matches.count <= 1 else { throw StoreError.documentConflict }
        let name = matches.first ?? (id + ".md")
        let stamp = try notes.stamp(name)
        // 不允许在忽略大小写的文件系统上将不同编号绑定到同一文件。
        if matches.isEmpty, stamp != nil { throw StoreError.documentConflict }
        return (name, stamp)
    }
}
