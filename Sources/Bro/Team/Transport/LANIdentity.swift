import CryptoKit
import Darwin
import Foundation
import Security

struct LANError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// 每个服务有独立的私钥。身份只从本机私有目录恢复，绝不自动修复成一把新密钥。
struct LANIdentity {
    let value: sec_identity_t
    let pin: String
    private let deviceKey: P256.Signing.PrivateKey

    // 双向联系人握手用同一把证书密钥证明发起方身份，私钥不离开本机。
    var publicKey: Data { deviceKey.publicKey.x963Representation }
    func proof(for challenge: Data) throws -> Data {
        try deviceKey.signature(for: challenge).rawRepresentation
    }

    init(directory: URL) throws {
        let privateKey: P256.Signing.PrivateKey
        do {
            privateKey = try Self.loadOrCreate(in: directory)
        } catch {
            throw LANError("无法读取或创建团队服务身份。请检查布洛数据目录及其访问权限。")
        }
        let error = LANError("团队服务身份无效。请恢复原始身份文件。")
        let options = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                       kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        let certificate = try Self.certificate(for: privateKey)
        guard let key = SecKeyCreateWithData(privateKey.x963Representation as CFData, options, nil),
              let identity = SecIdentityCreate(nil, certificate, key),
              let value = sec_identity_create(identity),
              let pin = Self.fingerprint(certificate) else { throw error }
        self.value = value
        self.pin = pin
        self.deviceKey = privateKey
    }

    /// 只固定服务端公钥。同一密钥续签证书后，已配对的设备仍然可以验证身份。
    private static func fingerprint(_ certificate: SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(certificate),
              let bytes = SecKeyCopyExternalRepresentation(key, nil) as Data? else { return nil }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    /// 邀请经可信渠道携带完整指纹。局域网中同名的 Bonjour 服务并不因此得到信任。
    static func accepts(_ trust: SecTrust, pin: String) -> Bool {
        guard SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, fingerprint(leaf) == pin,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, "bro-team.local" as CFString)) == errSecSuccess
        else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }

    private static func loadOrCreate(in root: URL) throws -> P256.Signing.PrivateKey {
        let invalid = LANError("团队服务身份目录不可用。")
        guard root.isFileURL else { throw invalid }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let base = open(root.path, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY)
        guard base >= 0 else { throw invalid }
        defer { close(base) }
        var info = stat()
        guard fstat(base, &info) == 0, info.st_uid == geteuid(),
              mkdirat(base, "Transport", 0o700) == 0 || errno == EEXIST else { throw invalid }
        let folder = openat(base, "Transport", O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_RDONLY)
        guard folder >= 0 else { throw invalid }
        defer { close(folder) }
        guard fstat(folder, &info) == 0, info.st_uid == geteuid(),
              fchmod(folder, 0o700) == 0 else { throw invalid }

        let name = "server.key"
        let file = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if file >= 0 {
            let input = FileHandle(fileDescriptor: file, closeOnDealloc: true)
            defer { try? input.close() }
            guard fstat(file, &info) == 0, info.st_uid == geteuid(),
                  info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_size == 32, fchmod(file, 0o600) == 0,
                  let bytes = try input.read(upToCount: 33), bytes.count == info.st_size
            else { throw invalid }
            return try P256.Signing.PrivateKey(rawRepresentation: bytes)
        }
        guard errno == ENOENT else { throw invalid }

        let key = P256.Signing.PrivateKey()
        let temp = ".\(UUID().uuidString).tmp"
        let created = openat(folder, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard created >= 0 else { throw invalid }
        defer { unlinkat(folder, temp, 0) }
        let output = FileHandle(fileDescriptor: created, closeOnDealloc: true)
        try output.write(contentsOf: key.rawRepresentation)
        try output.synchronize()
        try output.close()
        guard renameatx_np(folder, temp, folder, name, UInt32(RENAME_EXCL)) == 0 else { throw invalid }
        return key
    }

    /// 服务启动时签发短期自签证书。私钥通过管道递交，不放进参数、临时密钥文件或钥匙串。
    private static func certificate(for key: P256.Signing.PrivateKey) throws -> SecCertificate {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        process.environment = ["PATH": "/usr/bin:/bin", "LANG": "C"]
        process.arguments = [
            "req", "-new", "-x509", "-batch", "-sha256", "-key", "/dev/stdin",
            "-outform", "DER", "-subj", "/CN=bro-team.local", "-days", "90",
            "-addext", "basicConstraints=critical,CA:FALSE",
            "-addext", "keyUsage=critical,digitalSignature",
            "-addext", "extendedKeyUsage=serverAuth", "-addext", "subjectAltName=DNS:bro-team.local"
        ]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: Data((key.pemRepresentation + "\n").utf8))
        try input.fileHandleForWriting.close()
        let der = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let certificate = SecCertificateCreateWithData(nil, der as CFData)
        else { throw LANError("无法签发团队服务证书。") }
        return certificate
    }
}
