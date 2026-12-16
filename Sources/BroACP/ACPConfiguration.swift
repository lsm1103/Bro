import Foundation

/// 预设只指定真正提供 ACP 的入口。检测时不运行命令，也不触发下载或登录。
public enum ACPProvider: String, CaseIterable, Codable, Sendable {
    case codex, claude, antigravity

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .claude: return "Claude Code"
        case .antigravity: return "Antigravity"
        }
    }

    public var configuration: ACPConfiguration {
        switch self {
        case .codex: return ACPConfiguration(executable: "codex-acp")
        case .claude: return ACPConfiguration(executable: "claude-agent-acp")
        case .antigravity:
            return ACPConfiguration(
                executable: "agy",
                arguments: ["acp", "--process-per-session", "--sandbox", "--disable-telemetry"]
            )
        }
    }

    public var setupHint: String {
        switch self {
        case .codex:
            return "请安装 @agentclientprotocol/codex-acp，选择 codex-acp 并先在终端登录 Codex。"
        case .claude:
            return "请安装 @agentclientprotocol/claude-agent-acp，选择 claude-agent-acp 并先在终端登录 Claude Code。"
        case .antigravity:
            return "请安装或更新 Antigravity CLI，先在终端登录 agy，再用 agy acp --help 确认支持 ACP。"
        }
    }
}

public struct ACPConfiguration: Codable, Equatable, Sendable {
    public var executable: String
    /// 每个元素是单独的参数，不经过命令行解释器。
    public var arguments: [String]
    /// 未指定时，每次调用单独创建空目录，用完即清理。
    public var workingDirectory: String?
    /// 团队问答只接受文本。对方输入不能要求适配器调用工具。
    public var restrictedTeamTurn: Bool?

    public init(executable: String, arguments: [String] = [], workingDirectory: String? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
    }
}

public enum ACPEvent: Equatable, Sendable {
    case text(String)
    case status(String)
    case permissionDenied(String)
}

public enum ACPClient {
    /// 只检测本机已安装的可执行文件，不代表协议握手、登录或模型调用成功。
    public static func resolvedExecutable(for configuration: ACPConfiguration) -> String? {
        resolve(configuration.executable, searchPath: searchPath())
    }

    /// 每次在新进程、新会话中执行一轮。只将调用方显式传入的正文交给该会话。
    public static func stream(
        prompt: String, configuration: ACPConfiguration, timeout: TimeInterval = 180
    ) -> AsyncThrowingStream<ACPEvent, Error> {
        messages(prompt: prompt, configuration: configuration, timeout: timeout)
    }

    /// 仅检查程序是否能完成 ACP v1 握手，不发起登录、不创建会话、不请求模型。
    /// 自定义可执行文件本身会被启动，因此只应在用户主动测试时调用。
    public static func probe(configuration: ACPConfiguration, timeout: TimeInterval = 10) async throws {
        try Task.checkCancellation()
        for try await _ in messages(prompt: nil, configuration: configuration, timeout: timeout) {
            try Task.checkCancellation()
        }
        try Task.checkCancellation()
    }

    private static func messages(
        prompt: String?, configuration: ACPConfiguration, timeout: TimeInterval
    ) -> AsyncThrowingStream<ACPEvent, Error> {
        AsyncThrowingStream { continuation in
            guard !Task.isCancelled else {
                continuation.finish(throwing: CancellationError())
                return
            }
            let turn = ACPTurn(continuation: continuation)
            continuation.onTermination = { [weak turn] _ in turn?.cancel() }
            turn.start(prompt: prompt, configuration: configuration, timeout: timeout)
        }
    }

    static func resolve(_ name: String, searchPath: [String]) -> String? {
        let file = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !file.isEmpty, !file.utf8.contains(0) else { return nil }
        let candidates: [String]
        if file.hasPrefix("/") || file.hasPrefix("~/") {
            candidates = [(file as NSString).expandingTildeInPath]
        } else {
            // 不从临时目录或当前项目隐式执行同名脚本。
            guard !file.contains("/") else { return nil }
            candidates = searchPath.filter { $0.hasPrefix("/") }.map { $0 + "/" + file }
        }
        return candidates.first { path in
            var directory: ObjCBool = false
            let fm = FileManager.default
            return fm.fileExists(atPath: path, isDirectory: &directory)
                && !directory.boolValue && fm.isExecutableFile(atPath: path)
        }
    }

    /// 图形应用通常不加载用户的命令行配置。仅检查常见安装路径，不执行 shell 配置脚本。
    static func searchPath(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: String = FileManager.default.homeDirectoryForCurrentUser.path
    ) -> [String] {
        var paths = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        paths += [
            home + "/Library/Application Support/Bro/Adapters/node_modules/.bin",
            home + "/Library/Application Support/TongZhuo/Adapters/node_modules/.bin",
            home + "/.local/bin", home + "/.npm-global/bin", home + "/.volta/bin",
            home + "/.bun/bin", home + "/.asdf/shims", home + "/.local/share/mise/shims",
            home + "/.local/share/fnm/aliases/default/bin",
            home + "/Library/Application Support/fnm/aliases/default/bin",
            "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"
        ]
        let roots = [
            (home + "/.nvm/versions/node", "/bin"),
            (home + "/.local/share/fnm/node-versions", "/installation/bin"),
            (home + "/Library/Application Support/fnm/node-versions", "/installation/bin")
        ]
        for (root, suffix) in roots {
            guard let versions = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for version in versions.filter({ $0.first == "v" && !$0.contains(":") })
                .sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
                paths.append(root + "/" + version + suffix)
            }
        }
        var seen = Set<String>()
        return paths.filter { $0.hasPrefix("/") && seen.insert($0).inserted }
    }
}
