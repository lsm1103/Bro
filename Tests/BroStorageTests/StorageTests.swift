import Foundation
import XCTest
@testable import BroStorage

private enum Rollback: Error { case requested }

final class StorageTests: XCTestCase {
    private let files = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        root = files.temporaryDirectory.appendingPathComponent("布洛-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDownWithError() throws {
        if files.fileExists(atPath: root.path) { try files.removeItem(at: root) }
    }

    func testNameChangeReusesExistingWorkspaceWithoutMovingFiles() throws {
        XCTAssertEqual(LocalStore.dataRoot(in: root).lastPathComponent, "Bro")
        let old = root.appendingPathComponent("TongZhuo/Workspace")
        let current = root.appendingPathComponent("Bro")
        try files.createDirectory(at: current.appendingPathComponent("Adapters"), withIntermediateDirectories: true)
        do {
            let legacy = try LocalStore(directory: old)
            try legacy.put("保留草稿", in: .sessions, id: "工作")
            try legacy.saveDocument(KnowledgeDocument(title: "保留知识", body: "已有正文", project: "本机"))
        }
        let oldFile = old.appendingPathComponent("TongZhuo.sqlite3")
        try files.moveItem(at: old.appendingPathComponent("Bro.sqlite3"), to: oldFile)
        let chosen = LocalStore.dataRoot(in: root)
        XCTAssertEqual(chosen.lastPathComponent, "TongZhuo")
        let restored = try LocalStore(directory: chosen.appendingPathComponent("Workspace"))
        XCTAssertEqual(restored.databaseURL.lastPathComponent, "TongZhuo.sqlite3")
        XCTAssertEqual(try restored.get(String.self, from: .sessions, id: "工作"), "保留草稿")
        XCTAssertEqual(try restored.documents().first?.body, "已有正文")
        XCTAssertFalse(files.fileExists(atPath: old.appendingPathComponent("Bro.sqlite3").path))
        try files.createDirectory(at: current.appendingPathComponent("Workspace"), withIntermediateDirectories: true)
        XCTAssertEqual(LocalStore.dataRoot(in: root).lastPathComponent, "Bro")
        XCTAssertTrue(files.fileExists(atPath: oldFile.path))
    }

    func testOrderedMessagesAndIsolationSurviveRestart() throws {
        do {
            let db = try LocalStore(directory: root)
            try db.put("旧标题", in: .sessions, id: "甲")
            try db.put("首条", in: .messages, id: "z", sessionID: "甲")
            try db.put("乙的消息", in: .messages, id: "b", sessionID: "乙")
            try db.put("第二条", in: .messages, id: "a", sessionID: "甲")
            try db.put("首条已结束", in: .messages, id: "z", sessionID: "甲")
            try db.put("改名", in: .sessions, id: "甲")
            try db.put("咨询记录", in: .audits, id: "查", sessionID: "甲")
            XCTAssertThrowsError(try db.put("失败", in: .messages, id: "z", sessionID: "乙"))
            XCTAssertThrowsError(try db.put("失败", in: .messages, id: "无会话"))
            XCTAssertThrowsError(try db.put("失败", in: .settings, id: " \n"))
        }
        let db = try LocalStore(directory: root)
        XCTAssertEqual(try db.get(String.self, from: .sessions, id: "甲"), "改名")
        XCTAssertEqual(try db.all(String.self, from: .messages, sessionID: "甲"), ["首条已结束", "第二条"])
        XCTAssertEqual(try db.all(String.self, from: .messages, sessionID: "乙"), ["乙的消息"])
        try db.deleteSession(id: "甲")
        XCTAssertNil(try db.get(String.self, from: .sessions, id: "甲"))
        XCTAssertEqual(try db.all(String.self, from: .messages), ["乙的消息"])
        XCTAssertEqual(try db.all(String.self, from: .audits, sessionID: "甲"), ["咨询记录"])
    }

    func testBoundIdentifiersAndCodableRecords() throws {
        struct Item: Codable, Equatable {
            var value: String
            var date = Date()
        }
        let db = try LocalStore(directory: root)
        let id = "甲'; DROP TABLE grants;--"
        for table in StoreTable.allCases {
            let item = Item(value: "\(table.rawValue)\0「中文」\n")
            try db.put(item, in: table, id: id, sessionID: id)
            XCTAssertEqual(try db.get(Item.self, from: table, id: id), item)
            XCTAssertEqual(try db.all(Item.self, from: table, sessionID: id), [item])
            XCTAssertThrowsError(try db.all(Int.self, from: table))
        }
        try db.delete(from: .grants, id: id)
        XCTAssertNil(try db.get(Item.self, from: .grants, id: id))
        XCTAssertNotNil(try db.get(Item.self, from: .members, id: id))
    }

    func testAtomicCommitNestedRollbackAndNoFileChangesInsideTransactions() throws {
        let db = try LocalStore(directory: root)
        let doc = KnowledgeDocument(title: "草稿", body: "内容", project: "")
        let value = try db.transaction {
            try db.put("授权", in: .grants, id: "1")
            XCTAssertThrowsError(try db.transaction {
                try db.put("错误", in: .grants, id: "1")
                try db.put("错误", in: .audits, id: "2")
                throw Rollback.requested
            } as Void)
            XCTAssertThrowsError(try db.saveDocument(doc))
            return try db.get(String.self, from: .grants, id: "1")
        }
        XCTAssertEqual(value, "授权")
        XCTAssertNil(try db.document(id: doc.id))
        XCTAssertThrowsError(try db.transaction {
            try db.delete(from: .grants, id: "1")
            try db.transaction { try db.put("错误", in: .audits, id: "3") }
            throw Rollback.requested
        } as Void)
        XCTAssertEqual(try db.all(String.self, from: .grants), ["授权"])
        XCTAssertEqual(try db.all(String.self, from: .audits), [])
    }

    func testConcurrentWritesAcrossTwoConnections() throws {
        let stores = try [LocalStore(directory: root), LocalStore(directory: root)]
        DispatchQueue.concurrentPerform(iterations: 50) { i in
            let db = stores[i % stores.count]
            do {
                try db.transaction {
                    let count = try db.get(Int.self, from: .settings, id: "计数") ?? 0
                    try db.put(count + 1, in: .settings, id: "计数")
                }
            } catch {
                XCTFail("并发提交失败 \(error)")
            }
        }
        XCTAssertEqual(try stores[0].get(Int.self, from: .settings, id: "计数"), 50)
    }

    func testMarkdownRoundTripSearchAndRebuild() throws {
        let source = "弱网方案「原文」\n含引号 \"、\\ 和冒号 :"
        let text = "\n# 重试说明\r\n保留草稿，使用 submitID。\n---\n\n"
        let note = KnowledgeDocument(
            id: "交卷", title: "提交流程", body: text, project: "练习",
            source: source, sourceSessionID: "会话", sourceMessageID: "消息"
        )
        do {
            let db = try LocalStore(directory: root)
            let saved = try db.saveDocument(note)
            XCTAssertEqual(try db.document(id: note.id), saved)
            try db.saveDocument(.init(title: "提交流程", body: "草稿_%", project: "课堂"))
            try db.saveDocument(.init(title: "私人", body: "草稿", project: ""))
            let file = try db.documentURL(id: note.id)
            XCTAssertEqual(file.pathExtension, "md")
            XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).hasSuffix(text))
        }
        let db = try LocalStore(directory: root)
        try db.rebuildIndex()
        XCTAssertEqual(try db.documents(project: "课堂", query: "_%").count, 1)
        XCTAssertEqual(try db.documents(query: "_%").count, 1)
        XCTAssertEqual(try db.documents(project: "", query: "草").map(\.title), ["私人"])
        XCTAssertTrue(try db.documents(project: "练习", query: "私人").isEmpty)
        let matches = try db.documents(project: "练习", query: "原文 草稿 ＳＵＢＭＩＴＩＤ")
        XCTAssertEqual(matches.count, 1)
        let item = try XCTUnwrap(matches.first)
        XCTAssertEqual(item.body, text)
        XCTAssertEqual(item.source, source)
        XCTAssertEqual(item.sourceSessionID, "会话")
        XCTAssertEqual(item.sourceMessageID, "消息")
        try db.deleteDocument(id: note.id)
        XCTAssertNil(try db.document(id: note.id))
        XCTAssertTrue(try db.documents(project: "练习").isEmpty)
    }

    func testExternalEditsDeletionAndConflictProtection() throws {
        let db = try LocalStore(directory: root)
        let path = db.knowledgeDirectory.appendingPathComponent("平铺文档.MD")
        try "# 中文标题\n普通笔记".write(to: path, atomically: true, encoding: .utf8)
        let previous = try XCTUnwrap(db.documents(project: "", query: "普通").first)
        XCTAssertEqual(previous.title, "中文标题")
        let edited = "---\r\nproject: 测试\r\ntitle: 已更新\r\nextra: 保留字段\r\n---\r\n修改后的内容"
        try edited.write(to: path, atomically: true, encoding: .utf8)
        XCTAssertTrue(try db.documents(query: "普通").isEmpty)
        XCTAssertThrowsError(try db.saveDocument(previous))
        XCTAssertThrowsError(try db.deleteDocument(previous))
        var current = try XCTUnwrap(db.documents(project: "测试", query: "修改").first)
        XCTAssertEqual(current.title, "已更新")
        XCTAssertEqual(current.body, "修改后的内容")
        current.body = "更新后的内容"
        let saved = try db.saveDocument(current)
        XCTAssertTrue(try String(contentsOf: path, encoding: .utf8).contains("extra: 保留字段"))
        try db.deleteDocument(saved)
        XCTAssertFalse(files.fileExists(atPath: path.path))
        try "外部新增".write(to: path, atomically: true, encoding: .utf8)
        XCTAssertEqual(try db.documents().map(\.body), ["外部新增"])
        try files.removeItem(at: path)
        XCTAssertTrue(try db.documents().isEmpty)
        XCTAssertNil(try db.document(id: current.id))
        XCTAssertThrowsError(try db.saveDocument(current))
    }

    func testUnsafePathsLinksAndDirectoriesNeverEnterIndex() throws {
        let db = try LocalStore(directory: root)
        for invalid in ["", "..", "/tmp/外部", "../逃逸", "前缀/后缀", "前缀\\后缀", ".隐藏", "名字\0"] {
            XCTAssertThrowsError(try db.documentURL(id: invalid))
            XCTAssertThrowsError(try db.saveDocument(.init(id: invalid, title: "测试", body: "", project: "")))
            XCTAssertThrowsError(try db.deleteDocument(id: invalid))
        }
        let outside = root.appendingPathComponent("目录外.md")
        try "私密".write(to: outside, atomically: true, encoding: .utf8)
        let doc = try db.saveDocument(.init(title: "旧内容", body: "曾被索引", project: "甲"))
        let path = try db.documentURL(id: doc.id)
        try files.removeItem(at: path)
        try files.createSymbolicLink(at: path, withDestinationURL: outside)
        try files.linkItem(at: outside, to: db.knowledgeDirectory.appendingPathComponent("硬链接.md"))
        try files.createDirectory(at: db.knowledgeDirectory.appendingPathComponent("目录.md"), withIntermediateDirectories: false)
        try Data([0xff, 0xfe]).write(to: db.knowledgeDirectory.appendingPathComponent("无效.md"))
        XCTAssertTrue(try db.documents().isEmpty)
        XCTAssertThrowsError(try db.document(id: doc.id))
        XCTAssertThrowsError(try db.documentURL(id: doc.id))
        XCTAssertThrowsError(try db.saveDocument(doc))
        XCTAssertThrowsError(try db.deleteDocument(id: doc.id))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "私密")
    }

    func testDirectorySubstitutionAndLinkedDatabaseRefused() throws {
        let db = try LocalStore(directory: root)
        let real = root.appendingPathComponent("原目录")
        try files.moveItem(at: db.knowledgeDirectory, to: real)
        try files.createSymbolicLink(at: db.knowledgeDirectory, withDestinationURL: root)
        XCTAssertThrowsError(try db.documents())
        XCTAssertThrowsError(try db.saveDocument(.init(title: "拒绝", body: "", project: "")))
        XCTAssertThrowsError(try LocalStore(directory: root))
        try files.createSymbolicLink(at: real.appendingPathComponent(db.databaseURL.lastPathComponent),
                                     withDestinationURL: db.databaseURL)
        XCTAssertThrowsError(try LocalStore(directory: real))
    }

    func testRecoveryFromMarkdownOnlyAndPrivateFilePermissions() throws {
        let db = try LocalStore(directory: root)
        let doc = try db.saveDocument(.init(title: "恢复", body: "保留", project: "项目"))
        let path = try db.documentURL(id: doc.id)
        for url in [db.directory, db.databaseURL, db.knowledgeDirectory, path] {
            let mode = try XCTUnwrap(files.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
            XCTAssertEqual(mode.intValue & 0o077, 0)
        }
        let other = try LocalStore(directory: root.appendingPathComponent("恢复到新目录"))
        try files.copyItem(at: path, to: other.knowledgeDirectory.appendingPathComponent(path.lastPathComponent))
        XCTAssertEqual(try other.documents(project: "项目", query: "保留").map(\.id), [doc.id])
        XCTAssertTrue(try other.all(String.self, from: .sessions).isEmpty)
    }
}
