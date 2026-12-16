import Foundation
import XCTest
import BroStorage
import BroACP
@testable import Bro

@MainActor
final class WorkspaceLifecycleTests: XCTestCase {
    private func workspace() throws -> WorkspaceModel {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("BroLifecycle-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let model = try WorkspaceModel(root: root, demo: false)
        model.transport = { _, _ in AsyncThrowingStream { $0.yield(.text("测试回复")); $0.finish() } }
        return model
    }

    private func send(_ text: String, in model: WorkspaceModel) async throws -> ChatSession {
        model.draft = text
        model.send()
        let task = try XCTUnwrap(model.tasks[model.session.id])
        await task.value
        return model.session
    }

    func testEmptyEditorAndUnsentDraftDoNotWriteSessionRows() async throws {
        let m = try workspace()
        let initial = m.session.id
        for _ in 0..<10 { m.newSession() }
        XCTAssertEqual(m.session.id, initial)
        XCTAssertTrue(m.sessions.isEmpty)
        for n in 0..<10 { m.newSession(project: "项目\(n % 2)") }
        m.mode = .solo
        m.draft = "  \n"
        XCTAssertEqual(m.prefs.editors.count, 1)
        XCTAssertTrue(m.sessions.isEmpty)
        XCTAssertTrue(try m.store.all(ChatSession.self, from: .sessions).isEmpty)
        m.draft = "保留尚未发送的计划"
        let draftID = m.session.id
        XCTAssertEqual(m.session.displayTitle, "保留尚未发送的计划")
        m.newSession(project: "另一个项目")
        XCTAssertEqual(m.sessions.map(\.id), [draftID])
        XCTAssertTrue(try m.store.all(ChatSession.self, from: .sessions).isEmpty)
        let restored = try WorkspaceModel(root: m.root, demo: false)
        XCTAssertEqual(restored.session.project, "另一个项目")
        restored.openSession(draftID)
        XCTAssertEqual(restored.draft, "保留尚未发送的计划")
        restored.transport = m.transport
        let saved = try await send("我的问题", in: restored)
        XCTAssertEqual(draftID, saved.id)
        XCTAssertTrue(restored.prefs.editors.isEmpty)
        XCTAssertEqual(try m.store.all(ChatSession.self, from: .sessions).map(\.id), [saved.id])
        XCTAssertEqual(restored.messages.map(\.kind), [.user, .answer])
        restored.newSession()
        restored.archiveSession(saved.id)
        XCTAssertTrue(restored.sessions.isEmpty)
        XCTAssertTrue(restored.deleteSession(saved.id))
        XCTAssertTrue(try m.store.all(ChatSession.self, from: .sessions).isEmpty)
    }

    func testLegacyPlaceholdersAreHiddenAndExplicitlyClearedPerProject() async throws {
        let m = try workspace()
        let empty = ChatSession(project: "我的项目")
        let custom = ChatSession(title: "我自己命名的会话", project: "我的项目")
        let draft = ChatSession(project: "我的项目", draft: "有内容")
        let archived = ChatSession(project: "我的项目", archived: true)
        let other = ChatSession(project: "项目二")
        try m.store.put(ProjectRecord(name: other.project), in: .projects, id: other.project)
        for row in [empty, custom, draft, archived, other] { try m.store.put(row, in: .sessions, id: row.id) }
        let old = Preferences(primaryID: m.primary.id, currentID: empty.id)
        try m.store.put(old, in: .settings, id: FirstRun.settingsID)
        let updated = try WorkspaceModel(root: m.root, demo: false)
        XCTAssertEqual(Set(updated.sessions.map(\.id)), Set([custom.id, draft.id]))
        XCTAssertEqual(try m.store.all(ChatSession.self, from: .sessions).count, 5)
        XCTAssertTrue(updated.clearEmptySessions(in: empty.project))
        let after = try WorkspaceModel(root: m.root, demo: false)
        XCTAssertEqual(Set(after.savedSessions.map(\.id)), Set([custom.id, draft.id, archived.id, other.id]))
        XCTAssertEqual(after.emptySessions.map(\.id), [other.id])
        XCTAssertNotEqual(after.session.id, empty.id)
    }

    func testDeleteCurrentSessionThenLastProjectIsDurableAndRevokesSources() async throws {
        let m = try workspace()
        let sent = try await send("只属于这个项目", in: m)
        let q = try XCTUnwrap(m.grantChoices(project: sent.project).first)
        m.authorize(excerpts: [q], for: m.primary, topics: ["这个项目"], summary: "")
        m.saveNote(.init(title: "独立保存", body: "只属于这个项目", project: sent.project,
                         sourceSessionID: sent.id, sourceMessageID: q.id))
        XCTAssertTrue(try XCTUnwrap(m.grants.first).active)
        XCTAssertTrue(m.deleteSession(sent.id))
        XCTAssertFalse(m.deleteSession(sent.id))
        XCTAssertFalse(try XCTUnwrap(m.grants.first).active)
        XCTAssertTrue(m.search("只属于这个项目").isEmpty)
        XCTAssertTrue(m.messages.isEmpty)
        XCTAssertFalse(m.records.isEmpty)
        XCTAssertTrue(try m.store.all(ChatMessage.self, from: .messages).isEmpty)
        let sent2 = try await send("第二条", in: m)
        m.archiveSession(sent2.id)
        m.draft = "仅草稿"
        XCTAssertTrue(m.deleteProject(sent.project))
        XCTAssertFalse(m.deleteProject(sent.project))
        let after = try WorkspaceModel(root: m.root, demo: false)
        XCTAssertTrue(after.allSessions.isEmpty)
        XCTAssertTrue(after.projects.isEmpty)
        XCTAssertTrue(after.session.project.isEmpty)
        XCTAssertFalse(after.canSend)
        XCTAssertEqual(after.documents.first?.title, "独立保存")
        after.newSession(project: "新项目")
        XCTAssertEqual(after.projects, ["新项目"])
        XCTAssertTrue(after.sessions.isEmpty)
        XCTAssertTrue(try after.store.all(ChatMessage.self, from: .messages).isEmpty)
    }

    func testRunningAndUnrelatedProjectsSurviveDeletion() async throws {
        let m = try workspace()
        let original = try await send("原项目", in: m)
        m.newSession(project: "保留项目")
        m.transport = { _, _ in AsyncThrowingStream { _ in } }
        m.draft = "还在生成"
        m.send()
        let active = m.session
        let task = try XCTUnwrap(m.tasks[active.id])
        XCTAssertFalse(m.deleteSession(active.id))
        XCTAssertFalse(m.deleteProject(active.project))
        XCTAssertTrue(m.deleteProject(original.project))
        XCTAssertEqual(m.session.id, active.id)
        XCTAssertTrue(m.isRunning)
        m.cancel()
        await task.value
        let copy = try WorkspaceModel(root: m.root, demo: false)
        XCTAssertEqual(copy.projects, ["保留项目"])
        XCTAssertEqual(copy.sessions.map(\.id), [active.id])
        XCTAssertEqual(copy.messages.first?.text, "还在生成")
    }
}
