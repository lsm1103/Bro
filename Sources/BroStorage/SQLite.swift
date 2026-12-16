import CSQLite
import Foundation

public enum StoreError: LocalizedError {
    case database(Int32)
    case newerSchema
    case invalidID
    case messageSessionRequired
    case messageSessionConflict
    case unsafeFile
    case documentConflict
    case documentEncoding
    case documentInTransaction

    public var errorDescription: String? {
        switch self {
        case let .database(code): return "本机数据库操作失败（\(code)）。"
        case .newerSchema: return "数据由新版布洛创建，请升级后再打开。"
        case .invalidID: return "记录编号为空或含有无效字符。"
        case .messageSessionRequired: return "保存消息时必须指定所属会话。"
        case .messageSessionConflict: return "此消息已经属于另一个会话。"
        case .unsafeFile: return "为了保护本机数据，无法使用链接或异常文件。"
        case .documentConflict: return "文档已在其他地方更改，请重新打开后再保存。"
        case .documentEncoding: return "无法读取该知识文档，请使用 UTF-8 编码。"
        case .documentInTransaction: return "请在会话数据事务结束后单独修改知识文档。"
        }
    }
}

enum SQLValue {
    case text(String)
    case blob(Data)
    case null

    func bind(to statement: OpaquePointer, at index: Int32) throws {
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let result: Int32
        switch self {
        case let .text(text):
            result = text.withCString {
                sqlite3_bind_text64(statement, index, $0, UInt64(text.utf8.count), copy, UInt8(SQLITE_UTF8))
            }
        case let .blob(data):
            result = data.withUnsafeBytes {
                sqlite3_bind_blob64(statement, index, $0.baseAddress, UInt64(data.count), copy)
            }
        case .null:
            result = sqlite3_bind_null(statement, index)
        }
        guard result == SQLITE_OK else { throw StoreError.database(result) }
    }
}

struct SQLRow {
    fileprivate let statement: OpaquePointer

    func integer(_ index: Int32) -> Int32 {
        sqlite3_column_int(statement, index)
    }

    func text(_ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(statement, index) else { return "" }
        let count = Int(sqlite3_column_bytes(statement, index))
        return String(decoding: UnsafeBufferPointer(start: ptr, count: count), as: UTF8.self)
    }

    func data(_ index: Int32) -> Data {
        guard let ptr = sqlite3_column_blob(statement, index) else { return Data() }
        return Data(bytes: ptr, count: Int(sqlite3_column_bytes(statement, index)))
    }
}

/// 同一连接的事务、普通读写和嵌套保存点共用一把可重入锁。
final class SQLite {
    private let handle: OpaquePointer
    private let lock = NSRecursiveLock()
    private var depth = 0

    init(file: URL) throws {
        var pointer: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW
        let result = sqlite3_open_v2(file.path, &pointer, flags, nil)
        guard result == SQLITE_OK, let pointer else {
            sqlite3_close_v2(pointer)
            throw StoreError.database(result)
        }
        handle = pointer
        sqlite3_busy_timeout(pointer, 5_000)
        sqlite3_extended_result_codes(pointer, 1)
        try execute("PRAGMA trusted_schema = OFF")
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA synchronous = FULL")
        try execute("PRAGMA secure_delete = ON")
        try execute("PRAGMA temp_store = MEMORY")
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    func transaction<T>(documentWrite: Bool = false, _ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if depth > 0, documentWrite { throw StoreError.documentInTransaction }
        let outermost = depth == 0
        let name = "savepoint_\(depth)"
        try execute(outermost ? "BEGIN IMMEDIATE" : "SAVEPOINT \(name)")
        depth += 1
        defer { depth -= 1 }
        do {
            let output = try body()
            try execute(outermost ? "COMMIT" : "RELEASE \(name)")
            return output
        } catch {
            if outermost {
                _ = try? execute("ROLLBACK")
            } else {
                _ = try? execute("ROLLBACK TO \(name)")
                _ = try? execute("RELEASE \(name)")
            }
            throw error
        }
    }

    @discardableResult
    func execute(_ sql: String, _ values: [SQLValue] = []) throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        _ = try query(sql, values) { _ in () }
        return sqlite3_changes(handle)
    }

    func query<T>(_ sql: String, _ values: [SQLValue] = [], map: (SQLRow) throws -> T) throws -> [T] {
        lock.lock()
        defer { lock.unlock() }
        var pointer: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &pointer, nil)
        guard result == SQLITE_OK, let statement = pointer else { throw StoreError.database(result) }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            try value.bind(to: statement, at: Int32(index + 1))
        }
        var rows = [T]()
        while true {
            let rc = sqlite3_step(statement)
            switch rc {
            case SQLITE_ROW: rows.append(try map(SQLRow(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw StoreError.database(rc)
            }
        }
    }
}
