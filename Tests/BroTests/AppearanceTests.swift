import AppKit
import SwiftUI
import XCTest
@testable import Bro

final class AppearanceTests: XCTestCase {
    func testInspectorReservesRoomForOneComposer() {
        XCTAssertTrue(InspectorLayout(available: 623, sidebar: true).floating)
        XCTAssertFalse(InspectorLayout(available: 893, sidebar: true).floating)
        XCTAssertFalse(InspectorLayout(available: 1010, sidebar: false).floating)
        XCTAssertLessThanOrEqual(InspectorLayout(available: 1860, sidebar: false).width, 360)
    }

    func testGrowthDoesNotCountAsScrollingUp() {
        var position = TranscriptPosition()
        position.update(CGRect(x: 0, y: -200, width: 760, height: 800), viewport: 600)
        position.update(CGRect(x: 0, y: -200, width: 760, height: 1010), viewport: 600)
        XCTAssertTrue(position.following)
        position.update(CGRect(x: 0, y: -410, width: 760, height: 1010), viewport: 600)
        position.update(CGRect(x: 0, y: -270, width: 760, height: 1010), viewport: 600)
        XCTAssertFalse(position.following)
        position.update(CGRect(x: 0, y: -270, width: 760, height: 1350), viewport: 600)
        XCTAssertFalse(position.following)
        position.update(CGRect(x: 0, y: -750, width: 760, height: 1350), viewport: 600)
        XCTAssertTrue(position.following)
    }

    @MainActor
    func testNativeWorkspaceRendering() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("DeskRendering-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try WorkspaceModel(root: root, demo: true)
        let path = ProcessInfo.processInfo.environment["BRO_PREVIEW_DIRECTORY"]
        let host = NSHostingView(rootView: WorkspaceView().environmentObject(model).environment(\.locale, Locale(identifier: "zh_Hans_CN")))
        let rect = NSRect(x: 0, y: 0, width: 1130, height: 774)
        let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        host.frame = rect
        window.contentView = host
        defer { window.close() }
        let names = ["会话", "角色", "团队", "知识库", "授权", "读取记录"]
        for (idx, page) in Page.allCases.enumerated() {
            model.page = page
            window.appearance = NSAppearance(named: .aqua)
            try await Task.sleep(for: .milliseconds(90))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, rect.width, accuracy: 1)
            XCTAssertGreaterThanOrEqual(host.bounds.height, rect.height)
            if let path {
                let folder = URL(fileURLWithPath: path)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try capture(host, at: folder.appendingPathComponent(names[idx] + ".png"))
                if page == .chat {
                    window.appearance = NSAppearance(named: .darkAqua)
                    try await Task.sleep(for: .milliseconds(100))
                    try capture(host, at: folder.appendingPathComponent("深色会话.png"))
                }
            }
        }
        model.page = .chat
        model.inspect()
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, rect.width, accuracy: 1)
        if let path { try capture(host, at: URL(fileURLWithPath: path).appendingPathComponent("会话分栏.png")) }
        window.setContentSize(NSSize(width: 860, height: 610))
        try await Task.sleep(for: .milliseconds(120))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 860, accuracy: 1)
        if let path { try capture(host, at: URL(fileURLWithPath: path).appendingPathComponent("窄窗协作.png")) }
        model.inspectorVisible = false
        model.page = .team
        try await Task.sleep(for: .milliseconds(110))
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(host.bounds.width, 860, accuracy: 1)
        window.setContentSize(rect.size)
        model.page = .chat
        model.toggleTarget("api")
        model.draft = "只问后端，超时后能换个提交编号吗？"
        model.send()
        let task = try XCTUnwrap(model.tasks[model.session.id])
        await task.value
        let direct = try XCTUnwrap(model.messages.last)
        XCTAssertEqual(direct.mode, .direct)
        XCTAssertEqual(direct.authorLabel, "林澈 · 后端研发")
        XCTAssertEqual(model.mode, .auto)
        model.inspect(direct)
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        if let path { try capture(host, at: URL(fileURLWithPath: path).appendingPathComponent("点名回复.png")) }
        model.newSession()
        model.draft = "确认一下弱网交卷超时的重试边界"
        model.send()
        let automatic = try XCTUnwrap(model.tasks[model.session.id])
        await automatic.value
        let relay = try XCTUnwrap(model.turnRecords.first { $0.stage == .relay })
        XCTAssertEqual(relay.relayedExcerpt?.text, "若返回“已提交”，先查询结果")
        XCTAssertEqual(relay.agentID, "product")
        XCTAssertEqual(model.turnRecords.last?.stage, .summarize)
        XCTAssertEqual(model.messages.filter { $0.kind == .consultation }.count, 3)
        try await Task.sleep(for: .milliseconds(125))
        host.layoutSubtreeIfNeeded()
        if let path { try capture(host, at: URL(fileURLWithPath: path).appendingPathComponent("定向转述.png")) }
    }

    @MainActor
    private func capture(_ view: NSView, at url: URL) throws {
        view.displayIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 15_000)
        try data.write(to: url)
    }
}
