import Foundation
import Darwin

/// 插件只连本机套接字。独立的团队网络由 TeamCoordinator 管理，不转发插件协议。
final class CodexBridge: @unchecked Sendable {
    private let listener: Int32
    private let lock: Int32
    private let path: String
    private let service: CodexService
    private let limit = DispatchSemaphore(value: 8)
    private let worker = DispatchQueue(label: "bro.plugin.io", qos: .userInitiated, attributes: .concurrent)
    private let rejected = BroError.message("布洛本机服务启动失败。请检查是否已启动另一个布洛客户端。")

    @MainActor
    init(model: WorkspaceModel, directory: URL) throws {
        service = CodexService(model: model)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                    attributes: [.posixPermissions: 0o700])
        var info = stat()
        guard lstat(directory.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == geteuid(), chmod(directory.path, 0o700) == 0 else { throw rejected }
        let path = directory.appendingPathComponent("bro.sock").path
        self.path = path
        var address = sockaddr_un()
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw rejected }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = Darwin.open(path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw rejected }
        self.lock = fd
        var started = false
        defer { if !started { Darwin.close(fd) } }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw rejected }
        if lstat(path, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFSOCK, info.st_uid == geteuid(), unlink(path) == 0 else { throw rejected }
        }
        let server = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard server >= 0 else { throw rejected }
        self.listener = server
        _ = fcntl(server, F_SETFD, FD_CLOEXEC)
        defer { if !started { Darwin.close(server) } }
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(server, 8) == 0 else { throw rejected }
        started = true
        worker.async { [weak self] in
            while true {
                let client = Darwin.accept(server, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    break
                }
                guard let self else { Darwin.close(client); break }
                _ = fcntl(client, F_SETFD, FD_CLOEXEC)
                guard self.limit.wait(timeout: .now()) == .success else { Darwin.close(client); continue }
                self.worker.async {
                    defer { Darwin.close(client); self.limit.signal() }
                    self.handle(client)
                }
            }
        }
    }

    deinit {
        Darwin.shutdown(listener, SHUT_RDWR)
        Darwin.close(listener)
        unlink(path)
        Darwin.close(lock)
    }

    private final class Delivery: @unchecked Sendable {
        let ready = DispatchSemaphore(value: 0)
        var data = Data()
    }

    private func handle(_ fd: Int32) {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { return }
        var flag: Int32 = 1
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0 else { return }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while data.count <= 65536 {
            let count = Darwin.read(fd, &buf, buf.count)
            guard count > 0 else { return }
            data.append(contentsOf: buf.prefix(count))
            if buf.prefix(count).contains(10) { break }
        }
        guard data.last == 10, data.count <= 65536, let request = try? JSONDecoder().decode(CodexRequest.self, from: data) else { return }
        let delivery = Delivery()
        let active = Task { @MainActor [service] in
            defer { delivery.ready.signal() }
            let result: [String: Any]
            do {
                if service.model.bro.enabled, ["control","workspace"].contains(request.action), request.consoleVersion != 8 {
                    throw BroError.message("布洛已更新。请关闭旧页面，在 Codex 中重新打开布洛。若仍显示此提示，请在方便时重新启动 Codex。")
                }
                result = try await service.run(request)
            } catch {
                // 不把数据库路径、原始适配器错误或系统详情送回宿主。
                let message = (error as? BroError)?.errorDescription ?? "本机操作未完成，请在布洛检查记录。"
                result = ["error": message]
            }
            if let answer = try? JSONSerialization.data(withJSONObject: result), answer.count < 2 * 1024 * 1024 {
                delivery.data = answer
            } else {
                delivery.data = Data(#"{"error":"结果过长，请在布洛内查看。"}"#.utf8)
            }
            delivery.data.append(10)
        }
        let deadline = DispatchTime.now() + 170
        while delivery.ready.wait(timeout: .now() + .milliseconds(150)) != .success {
            var event = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            if Darwin.poll(&event, 1, 0) > 0 || DispatchTime.now() > deadline {
                active.cancel()
                return
            }
        }
        delivery.data.withUnsafeBytes { bytes in
            guard let ptr = bytes.baseAddress else { return }
            var written = 0
            while written < bytes.count {
                let count = Darwin.write(fd, ptr.advanced(by: written), bytes.count - written)
                if count <= 0 { return }
                written += count
            }
        }
    }
}
