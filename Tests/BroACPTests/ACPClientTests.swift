import Darwin
import Foundation
import XCTest
@testable import BroACP

final class ACPClientTests: XCTestCase {
    private func collect(_ configuration: ACPConfiguration, input: String = "测试",
                         timeout: TimeInterval = 5) async throws -> [ACPEvent] {
        var events: [ACPEvent] = []
        for try await event in ACPClient.stream(prompt: input, configuration: configuration, timeout: timeout) {
            events.append(event)
        }
        return events
    }

    private func texts(_ result: [ACPEvent]) -> [String] {
        result.compactMap { if case .text(let text) = $0 { return text }; return nil }
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("布洛 测试 \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("等待条件超时")
    }

    func testDefaultsAndPathDiscoveryWithoutShell() throws {
        XCTAssertEqual(ACPProvider.codex.configuration.executable, "codex-acp")
        XCTAssertEqual(ACPProvider.claude.configuration.executable, "claude-agent-acp")
        XCTAssertEqual(ACPProvider.antigravity.configuration.arguments.first, "acp")
        XCTAssertTrue(ACPProvider.antigravity.configuration.arguments.contains("--sandbox"))
        XCTAssertNil(ACPClient.resolvedExecutable(for: ACPConfiguration(executable: "/usr/bin")))
        XCTAssertNil(ACPClient.resolvedExecutable(for: ACPConfiguration(executable: "./codex-acp")))
        XCTAssertNil(ACPClient.resolvedExecutable(for: ACPConfiguration(executable: "agy acp")))
        let home = try directory()
        let bin = home.appendingPathComponent(".nvm/versions/node/v22.0.0/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = bin.appendingPathComponent("codex-acp")
        try FileManager.default.createSymbolicLink(at: script, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
        let paths = ACPClient.searchPath(environment: ["PATH": ".:./skip"], home: home.path)
        XCTAssertFalse(paths.contains("."))
        XCTAssertTrue(paths.contains(bin.path))
        let selected = ACPClient.resolve("codex-acp", searchPath: [bin.path])
        XCTAssertEqual(selected, script.path)
        XCTAssertEqual(ACPClient.resolvedExecutable(for: .init(executable: script.path)), script.path)
    }

    func testStreamPreservesUTF8AndOnlyCurrentReply() async throws {
        let input = "第一行\n第二行 \"双引号\" $HOME <标签> 🫖"
        let result = try await collect(FakeACP.configuration("ok"), input: input)
        XCTAssertEqual(texts(result), ["您", "好！", input])
    }

    func testProbeOnlyInitializesAndRejectsUnsupportedProtocol() async throws {
        let marker = try directory().appendingPathComponent("握手")
        try await ACPClient.probe(configuration: FakeACP.configuration("probe", marker: marker))
        try await waitFor { (try? String(contentsOf: marker, encoding: .utf8)) == "握手结束\n" }
        do {
            try await ACPClient.probe(configuration: FakeACP.configuration("version"))
            XCTFail("不应接受不兼容的协议版本")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("ACP v1"))
        }
    }

    func testLargePromptWhenPipeMustResume() async throws {
        let input = String(repeating: "甲", count: 120_000)
        let reply = try await collect(FakeACP.configuration("length"), input: input)
        XCTAssertEqual(texts(reply), ["120000"])
    }

    func testPermissionAndHostOperationsAreDenied() async throws {
        let file = try directory().appendingPathComponent("未授权.md")
        let result = try await collect(FakeACP.configuration("denied", marker: file))
        XCTAssertEqual(result.filter { if case .permissionDenied = $0 { return true }; return false }.count, 5)
        XCTAssertEqual(texts(result), ["已拒绝全部请求"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testProtocolFailuresDoNotEchoSensitivePayloads() async throws {
        for (scene, hint) in [("malformed", "无效"), ("exit", "ACP"), ("auth", "登录"),
                              ("version", "ACP v1"), ("empty", "没有返回"), ("truncated", "长度上限")] {
            do {
                _ = try await collect(FakeACP.configuration(scene))
                XCTFail("此情形应失败，\(scene)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(hint), "\(scene) \(error.localizedDescription)")
                XCTAssertFalse(error.localizedDescription.contains("隐私信息"))
            }
        }
    }

    func testServerCancellationIsNotSuccess() async throws {
        do {
            _ = try await collect(FakeACP.configuration("cancelled"))
            XCTFail("应识别对端取消")
        } catch is CancellationError { }
    }

    func testMissingExecutableAndDirectoryFailBeforeLaunch() async throws {
        for config in [ACPConfiguration(executable: "/不存在的可执行文件"),
                       ACPConfiguration(executable: "/usr/bin/true", workingDirectory: "./本目录")] {
            do {
                _ = try await collect(config)
                XCTFail("无效配置仍然执行")
            } catch {
                XCTAssertTrue(error is ACPFailure)
            }
        }
    }

    func testTemporaryWorkspacesAreDistinctAndCleanedUp() async throws {
        let config = FakeACP.configuration("cwd")
        async let one = collect(config)
        async let two = collect(config)
        let (a, b) = try await (one, two)
        let first = try XCTUnwrap(texts(a).first)
        let second = try XCTUnwrap(texts(b).first)
        XCTAssertNotEqual(first, second)
        let custom = try directory()
        let reply = try await collect(FakeACP.configuration("cwd", directory: custom))
        // macOS 可把 /var 显示为 /private/var，以目录身份为准。
        let actual = try XCTUnwrap(texts(reply).first)
        let expected = try FileManager.default.attributesOfItem(atPath: custom.path)
        let found = try FileManager.default.attributesOfItem(atPath: actual)
        XCTAssertEqual(found[.systemFileNumber] as? NSNumber, expected[.systemFileNumber] as? NSNumber)
        try await waitFor {
            !FileManager.default.fileExists(atPath: first) && !FileManager.default.fileExists(atPath: second)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: custom.path))
    }

    func testUserCancellationSendsNotificationAndStopsHungChild() async throws {
        let marker = try directory().appendingPathComponent("取消")
        let config = FakeACP.configuration("cancel", marker: marker)
        let task = Task { try await collect(config) }
        defer { task.cancel() }
        try await waitFor { ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").contains("\n") }
        let pidString = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(Int32(pidString))
        task.cancel()
        _ = try? await task.value
        try await waitFor { ((try? String(contentsOf: marker, encoding: .utf8)) ?? "").contains("已取消") }
        try await waitFor { kill(pid, 0) == -1 && errno == ESRCH }
    }

    func testTimeoutDoesNotBlockWhenAgentStopsReadingInput() async throws {
        let marker = try directory().appendingPathComponent("超时")
        let config = FakeACP.configuration("stuck", marker: marker)
        let start = Date()
        do {
            _ = try await collect(config, input: String(repeating: "甲", count: 100_000), timeout: 1)
            XCTFail("适配器卡住时应超时")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("超时"), error.localizedDescription)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 4)
        let pidString = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(Int32(pidString))
        try await waitFor { kill(pid, 0) == -1 && errno == ESRCH }
    }
}
