import Foundation
import XCTest
@testable import BroACP

final class ACPModeTests: XCTestCase {
    private let initialized = Data(#"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}"#.utf8)

    func testCodexOnlyReleasesPromptInReadOnlyMode() throws {
        for current in ["workspace-write", "read-only", "agent-full-access", ""] {
            var exchange = ACPExchange(prompt: "需要保护的内容", directory: "/tmp", provider: .codex)
            _ = try exchange.receive(initialized)
            let response = Data(#"{"jsonrpc":"2.0","id":2,"result":{"sessionId":"a","modes":{"currentModeId":"\#(current)"}}}"#.utf8)
            if current != "read-only" {
                XCTAssertThrowsError(try exchange.receive(response))
            } else {
                let actions = try exchange.receive(response)
                guard case let .send(frame) = actions.last else { return XCTFail("应发出问题") }
                XCTAssertTrue(String(decoding: frame, as: UTF8.self).contains("需要保护的内容"))
            }
        }
    }

    func testClaudeDisablesBuiltInToolsAndImplicitMCP() throws {
        var exchange = ACPExchange(prompt: "需要保护的内容", directory: "/tmp", provider: .claude)
        let actions = try exchange.receive(initialized)
        guard case let .send(frame) = actions.last else { return XCTFail("应请求新会话") }
        let message = try XCTUnwrap(JSONSerialization.jsonObject(with: frame) as? [String: Any])
        let params = try XCTUnwrap(message["params"] as? [String: Any])
        let meta = try XCTUnwrap(params["_meta"] as? [String: Any])
        let settings = try XCTUnwrap(meta["claudeCode"] as? [String: Any])
        let options = try XCTUnwrap(settings["options"] as? [String: Any])
        XCTAssertEqual(options["tools"] as? [String], [])
        XCTAssertEqual(options["strictMcpConfig"] as? Bool, true)
        XCTAssertEqual(options["allowDangerouslySkipPermissions"] as? Bool, false)
        XCTAssertEqual(options["persistSession"] as? Bool, false)
        XCTAssertFalse(String(decoding: frame, as: UTF8.self).contains("需要保护的内容"))
    }
}

extension ACPModeTests {
    func testRestrictedModeNeverHonorsToolRequests() throws {
        for method in ["session/request_permission", "fs/read_text_file", "terminal/create", "session/update"] {
            var exchange = ACPExchange(prompt: "工作问题", directory: "/tmp", provider: .codex, textOnly: true)
            _ = try exchange.receive(initialized)
            _ = try exchange.receive(Data(#"{"jsonrpc":"2.0","id":2,"result":{"sessionId":"a","modes":{"currentModeId":"read-only"}}}"#.utf8))
            let raw = #"{"jsonrpc":"2.0","method":"\#(method)","params":{"sessionId":"a","update":{"sessionUpdate":"tool_call"}}}"#
            XCTAssertThrowsError(try exchange.receive(Data(raw.utf8)))
        }
    }

    func testOnlyExplicitLocalStaticProxyIsInherited() {
        let input: [String: Any] = ["HTTPSEnable":1, "HTTPSProxy":"127.0.0.1", "HTTPSPort":8787,
                                    "HTTPEnable":1, "HTTPProxy":"remote.invalid", "HTTPPort":8777,
                                    "ExceptionsList":["*.internal", "abc@bad", "https://remote.invalid"]]
        let output = ACPTurn.loopbackProxy(input)
        XCTAssertEqual(output["HTTPS_PROXY"], "http://127.0.0.1:8787")
        XCTAssertNil(output["HTTP_PROXY"])
        XCTAssertEqual(output["NO_PROXY"], "localhost,127.0.0.1,::1,.local,*.internal")
        for (key,v) in ["ProxyAutoConfigEnable":1,"ProxyAutoDiscoveryEnable":1,"HTTPSEnable":0,"HTTPSPort":65536] {
            var copy = input
            copy[key] = v
            XCTAssertTrue(ACPTurn.loopbackProxy(copy).isEmpty)
        }
    }
}
