import Foundation

/// 面向使用者的错误不拼接第三方返回的原始错误、命令、日志或会话内容。
struct ACPFailure: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

enum ACPAction {
    case send(Data)
    case emit(ACPEvent)
    case complete
}

/// 单轮 ACP v1 协议状态。只接收当前会话的可见回复，不将思考、工具输出或其他会话并入正文。
struct ACPExchange {
    private typealias Object = [String: Any]
    private enum Step: Int {
        case initialize = 1, newSession, prompt
    }

    private var step: Step = .initialize
    private var sessionID: String?
    private var hasText = false
    private var prompt: String?
    private let directory: String
    private let provider: ACPProvider?
    private let textOnly: Bool

    init(prompt: String?, directory: String, provider: ACPProvider? = nil, textOnly: Bool = false) {
        self.prompt = prompt
        self.directory = directory
        self.provider = provider
        self.textOnly = textOnly
    }

    private static func encode(_ message: Object) throws -> Data {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0a)
        return data
    }

    private func request(_ method: String, params: Object) throws -> Data {
        try Self.encode(["jsonrpc": "2.0", "id": step.rawValue, "method": method, "params": params])
    }

    func initialize() throws -> Data {
        try request("initialize", params: [
            "protocolVersion": 1,
            "clientInfo": ["name": "bro", "title": "布洛", "version": "0.8.4"],
            "clientCapabilities": [
                "fs": ["readTextFile": false, "writeTextFile": false],
                "terminal": false
            ] as Object
        ])
    }

    func cancellation() throws -> Data? {
        guard let sessionID else { return nil }
        return try Self.encode([
            "jsonrpc": "2.0", "method": "session/cancel", "params": ["sessionId": sessionID]
        ])
    }

    mutating func receive(_ line: Data) throws -> [ACPAction] {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? Object,
              message["jsonrpc"] as? String == "2.0" else {
            throw ACPFailure("收到无效的 ACP 消息。请确认使用的是支持标准输入输出的 ACP 适配器。")
        }
        if let method = message["method"] as? String {
            let params = message["params"] as? Object ?? [:]
            if textOnly {
                if method == "session/update", let update = params["update"] as? Object,
                   let kind = update["sessionUpdate"] as? String, ["tool_call", "tool_call_update"].contains(kind) {
                    throw ACPFailure("团队问答拒绝工具调用。")
                }
                if method == "session/request_permission" || method.hasPrefix("fs/") || method.hasPrefix("terminal/") {
                    throw ACPFailure("团队问答拒绝文件、终端或权限请求。")
                }
            }
            if let id = message["id"] {
                return try respond(to: method, params: params, id: id)
            }
            return notification(method, params: params)
        }

        guard message["id"] as? Int == step.rawValue else {
            throw ACPFailure("ACP 应答编号与本轮请求不一致。")
        }
        if let error = message["error"] as? Object {
            let code = error["code"] as? Int ?? -32603
            switch code {
            case -32000:
                throw ACPFailure("智能体需要身份验证，请先在对应的命令行工具中登录后重试。")
            case -32601:
                throw ACPFailure("该程序不支持所需的 ACP 方法。请检查适配器及其版本。")
            case -32602:
                throw ACPFailure("适配器拒绝了 ACP 请求参数。请检查版本和工作目录。")
            default:
                throw ACPFailure("智能体返回错误（\(code)）。请检查登录状态、网络和可用配额。")
            }
        }
        guard let result = message["result"] as? Object else {
            throw ACPFailure("ACP 应答缺少有效结果。")
        }
        switch step {
        case .initialize:
            guard result["protocolVersion"] as? Int == 1 else {
                throw ACPFailure("该适配器没有协商到本客户端支持的 ACP v1。")
            }
            guard prompt != nil else { return [.complete] }
            step = .newSession
            return [
                .emit(.status("正在建立独立会话")),
                .send(try request("session/new", params: sessionParameters()))
            ]
        case .newSession:
            guard let prompt, let id = result["sessionId"] as? String, !id.isEmpty else {
                throw ACPFailure("适配器没有返回有效的 ACP 会话编号。")
            }
            if provider == .codex {
                // 组织配置可能限制只读模式，适配器也可能回退到可写模式。在送出正文前检查。
                let modes = result["modes"] as? Object
                let options = result["configOptions"] as? [Object]
                let mode = options?.first(where: { $0["category"] as? String == "mode" })
                let active = [modes?["currentModeId"] as? String, mode?["currentValue"] as? String].compactMap { $0 }
                guard !active.isEmpty, active.allSatisfy({ $0 == "read-only" }) else {
                    throw ACPFailure("Codex 未确认只读模式，未发送本次问题。请检查适配器版本与权限配置。")
                }
            }
            sessionID = id
            step = .prompt
            let data = try request("session/prompt", params: [
                "sessionId": id,
                "prompt": [["type": "text", "text": prompt]]
            ])
            self.prompt = nil
            return [.emit(.status("等待智能体回复")), .send(data)]
        case .prompt:
            switch result["stopReason"] as? String {
            case "end_turn":
                guard hasText else { throw ACPFailure("本轮已结束，智能体没有返回可见的文字回复。") }
                return [.complete]
            case "cancelled": throw CancellationError()
            case "max_tokens": throw ACPFailure("回复达到长度上限，内容可能不完整。")
            case "max_turn_requests": throw ACPFailure("本轮达到了智能体的请求次数上限。")
            case "refusal": throw ACPFailure("智能体拒绝了此次请求。")
            default: throw ACPFailure("智能体没有正常完成本轮回复。")
            }
        }
    }

    private func sessionParameters() -> Object {
        var params: Object = ["cwd": directory, "mcpServers": []]
        if provider == .claude {
            // 适配器向 Claude Agent SDK 转交的每会话选项。只允许文本问答。
            let options: Object = [
                "tools": [], "strictMcpConfig": true,
                "allowDangerouslySkipPermissions": false, "persistSession": false
            ]
            params["_meta"] = ["claudeCode": ["options": options]]
        }
        return params
    }

    private mutating func notification(_ method: String, params: Object) -> [ACPAction] {
        guard let sessionID, method == "session/update",
              params["sessionId"] as? String == sessionID,
              let update = params["update"] as? Object,
              update["sessionUpdate"] as? String == "agent_message_chunk",
              let content = update["content"] as? Object,
              content["type"] as? String == "text",
              let text = content["text"] as? String, !text.isEmpty else { return [] }
        if !hasText { hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return [.emit(.text(text))]
    }

    private func respond(to method: String, params: Object, id: Any) throws -> [ACPAction] {
        guard id is String || id is NSNumber else { throw ACPFailure("ACP 请求编号无效。") }
        var response: Object = ["jsonrpc": "2.0", "id": id]
        var events: [ACPAction] = []
        if method == "session/request_permission" {
            // 只拒绝这一次。缺少单次拒绝选项时取消请求，不替用户写入永久选项。
            var decision = ["outcome": "cancelled"]
            if let sessionID, params["sessionId"] as? String == sessionID,
               let options = params["options"] as? [Object],
               let option = options.first(where: { $0["kind"] as? String == "reject_once" }),
               let value = option["optionId"] as? String, !value.isEmpty {
                decision = ["outcome": "selected", "optionId": value]
            }
            response["result"] = ["outcome": decision]
            events.append(.emit(.permissionDenied("已拒绝智能体的工具授权请求")))
        } else {
            response["error"] = ["code": -32601, "message": "客户端未提供此能力"] as Object
            if method.hasPrefix("fs/") || method.hasPrefix("terminal/") {
                events.append(.emit(.permissionDenied("已拒绝通过客户端访问文件或终端")))
            }
        }
        events.append(.send(try Self.encode(response)))
        return events
    }
}
