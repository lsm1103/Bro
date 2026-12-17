import Foundation
import Darwin

/// 交接只走两条私有管道。旧进程仍在运行时助手只能在暂存目录校验，不能切换应用或插件。
final class BroUpdateHandoff: @unchecked Sendable {
    private let worker: Process
    private let input: FileHandle

    private init(worker: Process, input: FileHandle) {
        self.worker = worker
        self.input = input
    }

    static func supported(_ app: URL, home: URL) -> Bool {
        let parent = app.deletingLastPathComponent()
        return app.lastPathComponent == "布洛.app" &&
            (parent.lastPathComponent == "Build" || parent.standardizedFileURL.path == home.appendingPathComponent("Applications").standardizedFileURL.path) &&
            !app.pathComponents.contains("AppTranslocation") &&
            app.resolvingSymlinksInPath().path == app.standardizedFileURL.path
    }

    static var installed: Bool {
        #if DEBUG
        return false
        #else
        let app = Bundle.main.bundleURL
        let files = FileManager.default
        return Bundle.main.bundleIdentifier == "com.tongzhuo.workspace" &&
            supported(app, home: files.homeDirectoryForCurrentUser) &&
            files.isExecutableFile(atPath: "/usr/bin/python3") &&
            files.fileExists(atPath: app.appendingPathComponent("Contents/Resources/install-update.py").path)
        #endif
    }

    static func prepare(_ archive: Data, manifest: BroUpdateManifest, current: BroVersion) throws -> BroUpdateHandoff {
        guard installed, current < manifest.version else { throw BroUpdateFailure.unsupported }
        try manifest.check(archive)
        let app = Bundle.main.bundleURL
        let script = app.appendingPathComponent("Contents/Resources/install-update.py")
        guard script.resolvingSymlinksInPath().path == script.standardizedFileURL.path else { throw BroUpdateFailure.staging }
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        verify.arguments = ["--verify", "--strict", "--deep", app.path]
        verify.standardOutput = FileHandle.nullDevice
        verify.standardError = FileHandle.nullDevice
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else { throw BroUpdateFailure.staging }

        let process = Process()
        let write = Pipe()
        let read = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", script.path]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = write
        process.standardOutput = read
        process.standardError = FileHandle.nullDevice
        let input = write.fileHandleForWriting
        _ = fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1)
        let header: [String: Any] = ["from": current.description, "to": manifest.version.description,
                                     "sha256": manifest.digest, "parent": getpid(), "size": archive.count]
        let line = try JSONSerialization.data(withJSONObject: header) + Data([10])
        try process.run()
        do {
            try input.write(contentsOf: line)
            try input.write(contentsOf: archive)
            let signal = try read.fileHandleForReading.read(upToCount: 1)
            guard signal == Data("+".utf8) else {
                throw signal == Data("p".utf8) ? BroUpdateFailure.plugin : BroUpdateFailure.staging
            }
            return BroUpdateHandoff(worker: process, input: input)
        } catch {
            try? input.close()
            throw error
        }
    }

    func cancel() { try? input.close() }

    func commit(background: Bool = false) throws {
        guard worker.isRunning else { throw BroUpdateFailure.staging }
        try input.write(contentsOf: Data((background ? "b" : "+").utf8))
        try? input.close()
    }

    /// 仅对启动自己的安装助手确认。非更新启动不创建监听端口，也不写任意地址的标记文件。
    @discardableResult
    static func acknowledge(_ success: Bool) -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let parent = env["BRO_UPDATE_PARENT"], parent == String(getppid()),
              let number = env["BRO_UPDATE_SOCKET"], let socket = Int32(number), socket > 2 else { return false }
        var state = stat()
        guard fstat(socket, &state) == 0, state.st_mode & S_IFMT == S_IFSOCK else { return false }
        _ = fcntl(socket, F_SETNOSIGPIPE, 1)
        var byte: UInt8 = success ? 43 : 45
        let sent = Darwin.write(socket, &byte, 1)
        close(socket)
        unsetenv("BRO_UPDATE_SOCKET")
        unsetenv("BRO_UPDATE_PARENT")
        return sent == 1
    }
}
