import Foundation

public enum StoreTable: String, CaseIterable, Sendable {
    case projects, sessions, messages, agents, members, grants, audits, settings
}

/// 一个目录对应一个本机工作区。公开方法同步执行，跨表操作可组合成事务。
public final class LocalStore: @unchecked Sendable {
    public let directory: URL
    public let knowledgeDirectory: URL
    public let databaseURL: URL
    let sql: SQLite
    let notes: PrivateDirectory

    /// 已有工作区继续使用原位置，避免改名后出现空白会话。仅安装适配器不算创建了工作区。
    public static func dataRoot(in location: URL) -> URL {
        let current = location.appendingPathComponent("Bro", isDirectory: true)
        let previous = location.appendingPathComponent("TongZhuo", isDirectory: true)
        func exists(_ base: URL) -> Bool {
            ["Workspace", "Examples"].contains { child in
                FileManager.default.fileExists(atPath: base.appendingPathComponent(child).path)
            } || FileManager.default.fileExists(atPath: base.appendingPathComponent("TongZhuo.sqlite3").path)
              || FileManager.default.fileExists(atPath: base.appendingPathComponent("Bro.sqlite3").path)
        }
        return exists(current) || !exists(previous) ? current : previous
    }

    public init(directory: URL? = nil) throws {
        let location = try directory ?? Self.dataRoot(in: FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
        let root = try PrivateDirectory(location)
        self.directory = root.url
        knowledgeDirectory = root.url.appendingPathComponent("Knowledge", isDirectory: true)
        notes = try PrivateDirectory(knowledgeDirectory)
        let useExisting = try root.stamp("Bro.sqlite3") == nil && root.stamp("TongZhuo.sqlite3") != nil
        databaseURL = root.url.appendingPathComponent(useExisting ? "TongZhuo.sqlite3" : "Bro.sqlite3")
        try root.prepareDatabase(databaseURL.lastPathComponent)
        sql = try SQLite(file: databaseURL)
        try prepareSchema()
    }

    private func prepareSchema() throws {
        try transaction {
            let version = try sql.query("PRAGMA user_version") { $0.integer(0) }.first ?? 0
            guard version <= 1 else { throw StoreError.newerSchema }
            for table in StoreTable.allCases {
                // 仅使用枚举内固定的表名。编号及全部业务数据均绑定为参数。
                let name = table.rawValue
                let required = table == .messages ? "NOT NULL" : ""
                try sql.execute("""
                    CREATE TABLE IF NOT EXISTS \(name) (
                        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                        id TEXT NOT NULL UNIQUE,
                        session_id TEXT \(required),
                        payload BLOB NOT NULL
                    )
                    """)
                try sql.execute("CREATE INDEX IF NOT EXISTS idx_\(name)_session ON \(name)(session_id, sequence)")
            }
            try prepareKnowledgeIndex()
            if version == 0 { try sql.execute("PRAGMA user_version = 1") }
        }
    }

    @discardableResult
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        try sql.transaction(body)
    }

    /// 相同编号重复写入只更新数据，不改变原顺序。已存在的消息不能转移到另一会话。
    public func put<T: Encodable>(
        _ value: T, in table: StoreTable, id: String, sessionID: String? = nil
    ) throws {
        try Self.checkID(id)
        if let sessionID { try Self.checkID(sessionID) }
        if table == .messages && sessionID == nil { throw StoreError.messageSessionRequired }
        let bytes = try JSONEncoder().encode(value)
        let sameSession = table == .messages ? "WHERE session_id IS excluded.session_id" : ""
        let changed = try sql.execute("""
            INSERT INTO \(table.rawValue) (id, session_id, payload) VALUES (?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET session_id = excluded.session_id, payload = excluded.payload
            \(sameSession)
            """, [.text(id), sessionID.map(SQLValue.text) ?? .null, .blob(bytes)])
        if table == .messages, changed == 0 { throw StoreError.messageSessionConflict }
    }

    public func get<T: Decodable>(_ type: T.Type, from table: StoreTable, id: String) throws -> T? {
        try Self.checkID(id)
        let rows = try sql.query("SELECT payload FROM \(table.rawValue) WHERE id = ?", [.text(id)]) { $0.data(0) }
        return try rows.first.map { try JSONDecoder().decode(type, from: $0) }
    }

    public func all<T: Decodable>(
        _ type: T.Type, from table: StoreTable, sessionID: String? = nil
    ) throws -> [T] {
        if let sessionID { try Self.checkID(sessionID) }
        let clause = sessionID == nil ? "" : "WHERE session_id = ?"
        let rows = try sql.query(
            "SELECT payload FROM \(table.rawValue) \(clause) ORDER BY sequence",
            sessionID.map { [.text($0)] } ?? []
        ) { $0.data(0) }
        let decoder = JSONDecoder()
        return try rows.map { try decoder.decode(type, from: $0) }
    }

    public func delete(from table: StoreTable, id: String) throws {
        try Self.checkID(id)
        try sql.execute("DELETE FROM \(table.rawValue) WHERE id = ?", [.text(id)])
    }

    /// 删除指定会话及其消息，保留授权和审计。外部知识文档不随会话删除。
    public func deleteSession(id: String) throws {
        try Self.checkID(id)
        try transaction {
            try sql.execute("DELETE FROM messages WHERE session_id = ?", [.text(id)])
            try delete(from: .sessions, id: id)
        }
    }

    private static func checkID(_ id: String) throws {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !id.contains("\0")
        else { throw StoreError.invalidID }
    }
}
