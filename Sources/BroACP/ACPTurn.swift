import Darwin
import Foundation
import SystemConfiguration

/// 每轮一条串行队列管理进程、解析器和结束信号。始终采用非阻塞管道，避免异常适配器
/// 在拒绝读取输入时拖住取消、超时处理或应用主线程。
final class ACPTurn: @unchecked Sendable {
    typealias Continuation = AsyncThrowingStream<ACPEvent, Error>.Continuation

    private let queue = DispatchQueue(label: "com.bro.acp.turn", qos: .userInitiated)
    private let continuation: Continuation
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var reader: DispatchSourceRead?
    private var exchange: ACPExchange?
    private var pendingInput = Data()
    private var partialLine = Data()
    private var receivedBytes = 0
    private var ended = false
    private var temporaryDirectory: URL?
    private var processGroup: pid_t?
    private var launched = false

    init(continuation: Continuation) {
        self.continuation = continuation
    }

    func start(prompt: String?, configuration: ACPConfiguration, timeout: TimeInterval) {
        queue.async { [self] in
            guard !self.ended else { return }
            do {
                guard timeout.isFinite, timeout > 0 else { throw ACPFailure("等待时长必须大于零。") }
                if let prompt {
                    guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw ACPFailure("请输入要咨询的问题。")
                    }
                    guard prompt.utf8.count <= 4_194_304 else { throw ACPFailure("问题和上下文过长，请缩短后再试。") }
                }
                self.queue.asyncAfter(deadline: .now() + min(timeout, 86_400)) { [weak self] in
                    self?.finish(ACPFailure("等待 ACP 智能体超时，已停止本次调用。"))
                }
                try self.launch(prompt: prompt, configuration: configuration)
            } catch {
                self.finish(error)
            }
        }
    }

    func cancel() {
        queue.async { self.finish(CancellationError()) }
    }

    private func launch(prompt: String?, configuration: ACPConfiguration) throws {
        let paths = ACPClient.searchPath()
        guard let path = ACPClient.resolve(configuration.executable, searchPath: paths) else {
            let hint = ACPProvider.allCases.first {
                $0.configuration.executable == (configuration.executable as NSString).lastPathComponent
            }?.setupHint ?? "请在智能体配置中检查可执行文件的绝对路径和运行权限。"
            throw ACPFailure("未找到可执行的 ACP 适配器。\(hint)")
        }
        let executable = URL(fileURLWithPath: path)
        let args = configuration.arguments
        guard !args.contains(where: { $0.utf8.contains(0) }) else { throw ACPFailure("启动参数中包含无效字符。") }
        switch executable.lastPathComponent {
        case "claude": throw ACPFailure(ACPProvider.claude.setupHint)
        case "codex": throw ACPFailure(ACPProvider.codex.setupHint)
        case "agy" where args.first != "acp": throw ACPFailure(ACPProvider.antigravity.setupHint)
        default: break
        }

        let restricted = configuration.restrictedTeamTurn == true
        let cwd = try workingDirectory(restricted ? nil : configuration.workingDirectory)
        let directory = cwd.path
        let provider = ACPProvider.allCases.first { $0.configuration.executable == executable.lastPathComponent }
        if restricted {
            guard let provider, args == provider.configuration.arguments else {
                throw ACPFailure("团队问答需要使用标准适配器和默认启动参数。未发送问题。")
            }
        }
        exchange = ACPExchange(prompt: prompt, directory: directory, provider: provider, textOnly: restricted)
        process.executableURL = executable
        process.arguments = args
        process.currentDirectoryURL = cwd
        var environment = Self.environment(executable: executable, paths: paths, directory: directory)
        if restricted && provider == .codex {
            // 本轮独立进程，不更改本机 Codex 配置。关闭命令、记忆、联网搜索和额外建议。
            let config: [String: Any] = [
                "sandbox_mode": "read-only", "model_reasoning_effort": "low", "web_search": "disabled",
                "mcp_servers": [String: String](),
                "features": ["shell_tool": false, "shell_snapshot": false, "multi_agent": false,
                             "apps": false, "memories": false, "hooks": false, "skill_mcp_dependency_install": false]
            ]
            environment["CODEX_CONFIG"] = String(decoding: try JSONSerialization.data(withJSONObject: config), as: UTF8.self)
            environment["CODEX_ACP_PROMPT_SUGGESTIONS"] = "false"
        }
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        // 日志可能包含敏感数据，不持久化或转发到会话，也不创建无人排空的错误管道。
        process.standardError = FileHandle.nullDevice
        let out = output.fileHandleForReading
        let readFD = out.fileDescriptor
        let writeFD = input.fileHandleForWriting.fileDescriptor
        guard fcntl(readFD, F_SETFL, O_NONBLOCK) == 0,
              fcntl(writeFD, F_SETFL, O_NONBLOCK) == 0,
              fcntl(writeFD, F_SETNOSIGPIPE, 1) == 0 else {
            throw ACPFailure("无法建立 ACP 通信管道。")
        }

        continuation.yield(.status("正在连接 ACP"))
        do { try process.run() } catch {
            throw ACPFailure("无法启动 ACP 适配器。请检查程序、执行权限和工作目录。")
        }
        launched = true
        let pid = process.processIdentifier
        if pid > 1 && getpgid(pid) == pid { processGroup = pid }
        let source = DispatchSource.makeReadSource(fileDescriptor: readFD, queue: queue)
        reader = source
        source.setEventHandler { [self] in drain(readFD) }
        source.setCancelHandler { try? out.close() }
        source.resume()
        if let frame = try exchange?.initialize() { try enqueue(frame) }
    }

    private func workingDirectory(_ path: String?) throws -> URL {
        let fm = FileManager.default
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            guard expanded.hasPrefix("/"), !expanded.utf8.contains(0),
                  fm.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw ACPFailure("工作目录无效，请指定已有目录的绝对路径，或留空以使用临时目录。")
            }
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        let created = fm.temporaryDirectory.appendingPathComponent("Bro-ACP-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: created, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        temporaryDirectory = created
        return created
    }

    private static func environment(executable: URL, paths: [String], directory: String) -> [String: String] {
        // 允许标准客户端读取自己的登录状态，不将父进程中的任意令牌、服务凭据传给子进程。
        let allowed = Set(["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE", "SHELL"])
        var env = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        let bin = executable.deletingLastPathComponent().path
        env["PATH"] = ((bin.contains(":") ? [] : [bin]) + paths).joined(separator: ":")
        env["PWD"] = directory
        if ACPProvider.allCases.contains(where: { $0.configuration.executable == executable.lastPathComponent }),
           let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any] {
            for (key, value) in loopbackProxy(settings) { env[key] = value }
        }
        if executable.lastPathComponent == "codex-acp" { env["INITIAL_AGENT_MODE"] = "read-only" }
        return env
    }

    /// 部分命令行客户端不读取系统网络偏好。只沿用用户已经启用的本机静态代理。
    /// 不复制代理凭据、远程地址或自动配置脚本，回环通信保持直连。
    static func loopbackProxy(_ settings: [String: Any]) -> [String: String] {
        guard settings["ProxyAutoConfigEnable"] as? Int != 1,
              settings["ProxyAutoDiscoveryEnable"] as? Int != 1 else { return [:] }
        var result: [String: String] = [:]
        for scheme in ["HTTP", "HTTPS"] {
            guard settings[scheme + "Enable"] as? Int == 1,
                  let host = settings[scheme + "Proxy"] as? String,
                  ["127.0.0.1", "localhost", "::1"].contains(host),
                  let port = settings[scheme + "Port"] as? Int, (1...65535).contains(port) else { continue }
            result[scheme + "_PROXY"] = "http://" + (host == "::1" ? "[::1]" : host) + ":" + String(port)
        }
        if !result.isEmpty {
            let bypass = (settings["ExceptionsList"] as? [String] ?? []).filter {
                !$0.contains(",") && !$0.contains("\0") && !$0.contains("://") && !$0.contains("@") && $0.utf8.count <= 256
            }
            result["NO_PROXY"] = (["localhost","127.0.0.1","::1",".local"] + bypass.prefix(64)).joined(separator: ",")
        }
        return result
    }

    private func enqueue(_ frame: Data) throws {
        let start = pendingInput.isEmpty
        guard pendingInput.count + frame.count <= 16_777_216 else {
            throw ACPFailure("ACP 适配器没有及时读取输入。")
        }
        pendingInput.append(frame)
        if start { try flush() }
    }

    private func flush() throws {
        guard !ended else { return }
        let fd = input.fileHandleForWriting.fileDescriptor
        while !pendingInput.isEmpty {
            let n = pendingInput.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
            if n > 0 {
                pendingInput.removeFirst(n)
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && errno == EAGAIN {
                queue.asyncAfter(deadline: .now() + .milliseconds(10)) { [weak self] in
                    do { try self?.flush() } catch { self?.finish(error) }
                }
                return
            } else {
                throw ACPFailure("ACP 适配器已关闭输入。请检查登录状态及依赖是否齐全。")
            }
        }
    }

    private func drain(_ fd: Int32) {
        guard !ended else { return }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        do {
            // 限制每轮处理量，使持续输出的进程也能被及时取消。
            for _ in 0..<8 {
                let count = Darwin.read(fd, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                if count < 0 && errno == EAGAIN { return }
                guard count > 0 else {
                    throw ACPFailure("ACP 连接提前结束。请检查适配器、运行环境和登录状态。")
                }
                receivedBytes += count
                guard receivedBytes <= 33_554_432 else { throw ACPFailure("本轮 ACP 输出过长，已停止接收。") }
                for fragment in buffer.prefix(count).split(separator: 0x0a, omittingEmptySubsequences: false) {
                    if fragment.startIndex > 0 {
                        try consumeLine()
                        if ended { return }
                    }
                    partialLine.append(contentsOf: fragment)
                    guard partialLine.count <= 8_388_608 else { throw ACPFailure("单条 ACP 消息过长。") }
                }
            }
        } catch {
            finish(error)
        }
    }

    private func consumeLine() throws {
        if partialLine.last == 0x0d { partialLine.removeLast() }
        guard !partialLine.isEmpty else { return }
        let actions = try exchange?.receive(partialLine) ?? []
        partialLine.removeAll(keepingCapacity: true)
        for action in actions {
            switch action {
            case .send(let frame): try enqueue(frame)
            case .emit(let event):
                if case .terminated = continuation.yield(event) { finish(CancellationError()) }
            case .complete: finish(nil)
            }
            if ended { break }
        }
    }

    private func finish(_ error: Error?) {
        guard !ended else { return }
        ended = true
        if launched, error != nil, pendingInput.isEmpty, let frame = try? exchange?.cancellation() {
            let fd = input.fileHandleForWriting.fileDescriptor
            _ = frame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
        }
        try? input.fileHandleForWriting.close()
        reader?.cancel()
        reader = nil
        exchange = nil

        if launched {
            // 给适配器处理 session/cancel 与输入结束的时间，再回收不退出的进程和同组工作进程。
            queue.asyncAfter(deadline: .now() + .milliseconds(250)) { [self] in
                stop(SIGTERM)
                queue.asyncAfter(deadline: .now() + .milliseconds(500)) { [self] in
                    stop(SIGKILL)
                    removeTemporaryDirectory()
                }
            }
        } else {
            removeTemporaryDirectory()
        }
        if let error { continuation.finish(throwing: error) } else { continuation.finish() }
    }

    private func stop(_ signal: Int32) {
        if let group = processGroup, group > 1, group != getpgrp(), kill(-group, 0) == 0 {
            kill(-group, signal)
        } else if process.isRunning {
            kill(process.processIdentifier, signal)
        }
    }

    private func removeTemporaryDirectory() {
        if let temporaryDirectory { try? FileManager.default.removeItem(at: temporaryDirectory) }
        temporaryDirectory = nil
    }
}
