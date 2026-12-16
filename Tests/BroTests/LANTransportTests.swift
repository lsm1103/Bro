import XCTest
import Network
import Security
@testable import Bro

@MainActor
final class LANTransportTests: XCTestCase {
    private func temporaryRoot() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BroTLS-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition() {
            guard ContinuousClock.now < end else { throw LANError("等待本机测试连接超时。") }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    private func listen(_ host: LANHost, advertisedName: String? = nil) async throws -> UInt16 {
        var port: UInt16?
        var error: String?
        host.onReady = { port = $0 }
        host.onError = { error = $0 }
        try host.start(name: advertisedName ?? "布洛回环验证", loopbackOnly: advertisedName == nil)
        try await waitUntil { port != nil || error != nil }
        if let error { throw LANError(error) }
        return try XCTUnwrap(port)
    }

    func testIdentityIsPrivatePersistentAndFailsClosed() async throws {
        let root = temporaryRoot()
        let first = try LANHost(directory: root)
        let second = try LANHost(directory: root)
        XCTAssertEqual(first.pin.count, 64)
        XCTAssertEqual(first.pin, second.pin)
        XCTAssertNotEqual(first.pin, try LANHost(directory: temporaryRoot()).pin)
        let folder = root.appendingPathComponent("Transport")
        let file = folder.appendingPathComponent("server.key")
        let manager = FileManager.default
        XCTAssertEqual(try manager.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int, 0o700)
        XCTAssertEqual(try manager.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        let other = root.appendingPathComponent("other")
        try manager.linkItem(at: file, to: other)
        XCTAssertThrowsError(try LANHost(directory: root))
        try manager.removeItem(at: file)
        try manager.createSymbolicLink(at: file, withDestinationURL: other)
        XCTAssertThrowsError(try LANHost(directory: root))
        try manager.removeItem(at: file)
        try Data([0]).write(to: file)
        XCTAssertThrowsError(try LANHost(directory: root))
        XCTAssertEqual(try Data(contentsOf: file), Data([0]))
    }

    func testRejectMalformedInputsWithoutOpeningNetwork() async throws {
        let valid = String(repeating: "1", count: 64)
        for host in ["", "\u{0}", "example.com", "127.0.0.1:443", "https://example.local", "203.0.113.5"] {
            XCTAssertThrowsError(try LANChannel(host: host, port: 8080, pin: valid))
        }
        for host in ["127.0.0.1", "::1", "192.168.1.120", "172.31.0.8", "10.0.1.8", "device.local"] {
            XCTAssertNoThrow(try LANChannel(host: host, port: 8080, pin: valid))
        }
        XCTAssertThrowsError(try LANChannel(host: "127.0.0.1", port: 0, pin: valid))
        XCTAssertThrowsError(try LANChannel(host: "127.0.0.1", port: 8080, pin: ""))
        XCTAssertThrowsError(try LANChannel(host: "127.0.0.1", port: 8080, pin: String(repeating: "z", count: 64)))
        let host = try LANHost(directory: temporaryRoot())
        XCTAssertThrowsError(try host.start(name: "\n", loopbackOnly: true))
        XCTAssertThrowsError(try host.start(name: String(repeating: "布", count: 22), loopbackOnly: true))
    }

    func testTLSFramingAndGracefulShutdown() async throws {
        let root = temporaryRoot()
        let pin = try LANHost(directory: root).pin
        let host = try LANHost(directory: root)
        defer { host.stop() }
        let packets = [Data("中文\n测试".utf8), Data(repeating: 83, count: LANChannel.maximumFrameSize), Data([0,1,0])]
        var received = [Data]()
        var echoed = [Data]()
        var disconnected = 0
        host.onAccept = { channel in
            channel.onFrame = { [weak channel] data in
                received.append(data)
                XCTAssertTrue(channel?.send(data) == true)
                if received.count == packets.count { channel?.closeAfterSending() }
            }
        }
        let port = try await listen(host)
        let client = try LANChannel(host: "127.0.0.1", port: port, pin: pin)
        defer { client.close() }
        XCTAssertFalse(client.send(packets[0]))
        client.onReady = { [weak client] in
            guard let client else { return XCTFail("客户端意外释放。") }
            XCTAssertFalse(client.send(Data()))
            XCTAssertFalse(client.send(Data(repeating: 0, count: LANChannel.maximumFrameSize + 1)))
            for packet in packets { XCTAssertTrue(client.send(packet)) }
        }
        client.onFrame = { echoed.append($0) }
        client.onClose = { _ in disconnected += 1 }
        client.start()
        client.start()
        try await waitUntil { disconnected > 0 }
        XCTAssertEqual(received, packets)
        XCTAssertEqual(echoed, packets)
        client.close()
        XCTAssertEqual(disconnected, 1)
        XCTAssertFalse(client.send(packets[0]))
    }

    func testIncorrectPinNeverSendsOrAccepts() async throws {
        let host = try LANHost(directory: temporaryRoot())
        defer { host.stop() }
        var accepted = false
        host.onAccept = { _ in accepted = true }
        let port = try await listen(host)
        let other = try LANHost(directory: temporaryRoot())
        let client = try LANChannel(host: "127.0.0.1", port: port, pin: other.pin)
        defer { client.close() }
        var reason: String?
        client.onReady = { XCTFail("错误指纹不得进入可发消息的状态。") }
        client.onClose = { reason = $0 }
        client.start()
        try await waitUntil { reason != nil }
        XCTAssertFalse(accepted)
        XCTAssertTrue(reason?.contains("指纹") == true)
        XCTAssertFalse(client.send(Data([42])))
    }

    func testRejectInvalidInboundFrameBeforeAllocation() async throws {
        let host = try LANHost(directory: temporaryRoot())
        defer { host.stop() }
        let port = try await listen(host)
        let pin = host.pin
        for header in [Data(repeating: 0, count: 4), Data(repeating: 255, count: 4)] {
            var reason: String?
            host.onAccept = { channel in
                channel.onFrame = { _ in XCTFail("收到非法帧。") }
                channel.onClose = { reason = $0 }
            }
            let tls = LANChannel.tlsOptions()
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
                complete(LANIdentity.accepts(sec_trust_copy_ref(trust).takeRetainedValue(), pin: pin))
            }, .global())
            let client = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(.init(rawValue: port)),
                                      using: LANChannel.parameters(tls: tls))
            defer { client.cancel() }
            client.start(queue: .main)
            client.send(content: header, completion: .contentProcessed { _ in })
            try await waitUntil { reason != nil }
            XCTAssertTrue(reason?.contains("长度") == true)
        }
    }

    /// 默认回归仅使用回环。显式开启时才发布并查找一个随机名称的测试服务。
    func testBonjourDiscoveryAndPinnedConnection() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["BRO_TEST_BONJOUR"] == "1",
                          "设置 BRO_TEST_BONJOUR=1 后验证本地网络发现。")
        let name = "布洛验证-" + UUID().uuidString
        let host = try LANHost(directory: temporaryRoot())
        let browser = LANDiscovery()
        defer { browser.stop(); host.stop() }
        var service: LANService?
        var contents: Data?
        browser.onChange = { teams in service = teams.first { $0.name == name } }
        host.onAccept = { channel in channel.onFrame = { contents = $0 } }
        try browser.start()
        _ = try await listen(host, advertisedName: name)
        try await waitUntil { service != nil }
        let client = try LANChannel(service: XCTUnwrap(service), pin: host.pin)
        defer { client.close() }
        let packet = Data("虚构测试".utf8)
        client.onReady = { [weak client] in XCTAssertTrue(client?.send(packet) == true) }
        client.start()
        try await waitUntil { contents != nil }
        XCTAssertEqual(contents, packet)
    }
}
