#!/usr/bin/env swift
// 在发布者本机运行。私钥不经命令行、仓库、网络和标准输出。
// swift Scripts/sign-update.swift generate
// swift Scripts/sign-update.swift public
// swift Scripts/sign-update.swift sign 0.8.0 Build/Bro-0.8.0-macOS-arm64.zip

import CryptoKit
import Foundation
import Darwin

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let args = Array(CommandLine.arguments.dropFirst())
let fm = FileManager.default
let base: URL
if CommandLine.arguments.dropFirst().first == "--sandbox" {
    guard args.count >= 3, args[1].hasPrefix("/"), !args[1].contains("/../") else { fail("需要隔离测试目录。") }
    let directory = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
    guard ["/tmp", "/private/tmp"].contains(directory.deletingLastPathComponent().path),
          directory.lastPathComponent.hasPrefix("bro-"),
          fm.fileExists(atPath: directory.appendingPathComponent(".bro-install-test").path)
    else { fail("测试目录须位于 /tmp/bro-… 且含 .bro-install-test 标记文件。") }
    base = directory.appendingPathComponent("BroPublisher", isDirectory: true)
} else {
    base = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/BroPublisher", isDirectory: true)
}
let action = Array(args.dropFirst(args.first == "--sandbox" ? 2 : 0))
let key = "ed25519.key"
let generate = action == ["generate"]
umask(0o077)

func privateKey() throws -> Curve25519.Signing.PrivateKey {
    let parent = base.deletingLastPathComponent()
    guard parent.resolvingSymlinksInPath().path == parent.standardizedFileURL.path else {
        fail("发布者目录的上级路径不能含有符号链接。")
    }
    if generate {
        guard mkdir(base.path, 0o700) == 0 || errno == EEXIST else { fail("无法创建发布密钥目录。") }
    }
    let folder = open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard folder >= 0 else { fail("未找到发布者目录。首次使用时先运行 generate。") }
    defer { close(folder) }
    var info = stat()
    guard fstat(folder, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
        fail("发布者目录必须仅本人可访问。")
    }
    if generate {
        let fd = openat(folder, key, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { fail("密钥已存在或无法创建。查看现有公钥请用 public，不会覆盖原密钥。") }
        let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let value = Curve25519.Signing.PrivateKey()
        try output.write(contentsOf: value.rawRepresentation)
        try output.synchronize()
        try output.close()
        return value
    }
    let fd = openat(folder, key, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { fail("无法读取发布密钥。") }
    let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
          info.st_mode & 0o077 == 0, info.st_nlink == 1, info.st_size == 32,
          let bytes = try input.read(upToCount: 33), bytes.count == 32 else { fail("发布密钥的文件类型、权限或大小不正确。") }
    return try Curve25519.Signing.PrivateKey(rawRepresentation: bytes)
}

do {
    if action == ["public"] || generate {
        print(try privateKey().publicKey.rawRepresentation.base64EncodedString())
    } else if action.count == 3 && (action[0] == "sign" || action[0] == "sign-plugin") {
        let plugin = action[0] == "sign-plugin"
        let version = action[1]
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        let file = URL(fileURLWithPath: action[2])
        guard parts.count == 3,
              parts.allSatisfy({ part in part.count <= 6 && Int(part).map({ $0 >= 0 && String($0) == part }) == true }),
              version != "0.0.0", file.lastPathComponent == (plugin ? "bro.cjs" : "Bro-\(version)-macOS-arm64.zip") else {
            fail("版本号或安装包文件名不符合约定。")
        }
        let metadata = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink == false,
              let bytes = metadata.fileSize, (1...(128 << 20)).contains(bytes) else { fail("安装包文件类型或大小不正确。") }
        let signer = try privateKey()
        let pinned = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Bro/Updates/Publisher.swift")
        if args.first != "--sandbox" {
            let expected = signer.publicKey.rawRepresentation.base64EncodedString()
            guard try String(contentsOf: pinned, encoding: .utf8).contains("static let publicKey = \"\(expected)\"")
            else { fail("签名密钥与本次构建的发布者公钥不一致。") }
        }
        let fileData = try Data(contentsOf: file, options: .mappedIfSafe)
        if plugin {
            let hash = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
            let line = "bro-plugin-v1 version=\(version) sha256=\(hash)"
            let signature = try signer.signature(for: Data("lsm1103/Bro\n\(line)\n".utf8))
            print("<!-- \(line) ed25519=\(signature.base64EncodedString()) -->")
            exit(0)
        }
        guard fileData.starts(with: [0x50, 0x4b, 0x03, 0x04]) else { fail("请选择打包脚本生成的 ZIP 文件。") }
        let hash = SHA256.hash(data: fileData).map { String(format: "%02x", $0) }.joined()
        let line = "bro-update-v1 version=\(version) sha256=\(hash)"
        let signature = try signer.signature(for: Data("lsm1103/Bro\n\(line)\n".utf8))
        print("<!-- \(line) ed25519=\(signature.base64EncodedString()) -->")
    } else { fail("可用命令有 generate、public、sign 版本号 安装包路径。") }
} catch {
    fail("密钥或安装包处理失败，请检查文件与本机权限。")
}
