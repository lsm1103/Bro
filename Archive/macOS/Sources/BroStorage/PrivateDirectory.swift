import Darwin
import Foundation

/// 文件名相同但内容被外部编辑器替换时，文件标识或变更时间也会变化。
struct FileStamp: Equatable {
    let key: String
    let modified: Date

    init(_ info: stat) throws {
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1, info.st_uid == geteuid()
        else { throw StoreError.unsafeFile }
        let m = info.st_mtimespec
        let c = info.st_ctimespec
        key = "\(info.st_dev):\(info.st_ino):\(info.st_size):\(m.tv_sec):\(m.tv_nsec):\(c.tv_sec):\(c.tv_nsec)"
        modified = Date(timeIntervalSince1970: Double(m.tv_sec) + Double(m.tv_nsec) / 1e9)
    }
}

/// 所有文件操作均使用已打开的目录和单一文件名。拒绝跟随软链接、硬链接及特殊文件。
final class PrivateDirectory {
    let url: URL
    private let fd: Int32
    private let identity: stat

    init(_ location: URL) throws {
        guard location.isFileURL else { throw StoreError.unsafeFile }
        let target = location.standardizedFileURL
        try FileManager.default.createDirectory(
            at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        let descriptor = open(target.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
        guard descriptor >= 0 else { throw StoreError.unsafeFile }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == geteuid() else {
            close(descriptor)
            throw StoreError.unsafeFile
        }
        // Foundation 会把 /private/var 缩写成 /var，而 SQLite 的 NOFOLLOW 会拒绝这条系统链接。
        guard let canonical = realpath(target.path, nil) else {
            close(descriptor)
            throw StoreError.unsafeFile
        }
        defer { free(canonical) }
        identity = info
        fd = descriptor
        url = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        try validate()
    }

    deinit {
        close(fd)
    }

    func validate() throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_dev == identity.st_dev, info.st_ino == identity.st_ino
        else { throw StoreError.unsafeFile }
    }

    func prepareDatabase(_ name: String) throws {
        try validate()
        for suffix in ["", "-wal", "-shm", "-journal"] {
            _ = try stamp(name + suffix)
        }
        let file = openat(fd, name, O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_CREAT | O_NONBLOCK, 0o600)
        guard file >= 0 else { throw posixError() }
        defer { close(file) }
        _ = try checkedStamp(file)
        guard fchmod(file, 0o600) == 0 else { throw posixError() }
    }

    func markdownFiles() throws -> [String] {
        try validate()
        let listing = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard listing >= 0 else { throw posixError() }
        guard let stream = fdopendir(listing) else {
            let error = posixError()
            close(listing)
            throw error
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw posixError() }
                break
            }
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                String(bytes: $0.prefix(length), encoding: .utf8)
            }
            guard let name, !name.hasPrefix("."), name.lowercased().hasSuffix(".md") else { continue }
            names.append(name)
        }
        return names
    }

    func stamp(_ name: String) throws -> FileStamp? {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw posixError()
        }
        return try FileStamp(info)
    }

    func read(_ name: String, expected: FileStamp) throws -> Data {
        try validate()
        let file = openat(fd, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard file >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { try? handle.close() }
        guard try checkedStamp(file) == expected else { throw StoreError.documentConflict }
        let bytes = try handle.readToEnd() ?? Data()
        guard try checkedStamp(file) == expected, try stamp(name) == expected else {
            throw StoreError.documentConflict
        }
        return bytes
    }

    /// 临时文件在同一个目录，内容全部落盘后再原子替换旧文件。
    func replace(_ name: String, with bytes: Data, expected: FileStamp?) throws -> FileStamp {
        try validate()
        let temp = ".\(UUID().uuidString).tmp"
        let file = openat(fd, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw posixError() }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        defer { unlinkat(fd, temp, 0) }
        try handle.write(contentsOf: bytes)
        try handle.synchronize()
        try handle.close()
        try validate()
        guard try stamp(name) == expected else { throw StoreError.documentConflict }
        let flags = expected == nil ? UInt32(RENAME_EXCL) : 0
        guard renameatx_np(fd, temp, fd, name, flags) == 0 else { throw posixError() }
        guard let current = try stamp(name) else { throw StoreError.documentConflict }
        return current
    }

    func remove(_ name: String, expected: FileStamp) throws {
        try validate()
        guard try stamp(name) == expected else { throw StoreError.documentConflict }
        guard unlinkat(fd, name, 0) == 0 else { throw posixError() }
    }

    private func checkedStamp(_ descriptor: Int32) throws -> FileStamp {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw posixError() }
        return try FileStamp(info)
    }

    private func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
