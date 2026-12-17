import CryptoKit
import Foundation

/// 仅接受三个十进制数字段，不接受预发布后缀、前导零或外部传入的下载地址。
struct BroVersion: Comparable, CustomStringConvertible, Sendable {
    private let parts: [Int]
    let description: String

    init?(_ value: String) {
        let values = value.split(separator: ".", omittingEmptySubsequences: false)
        guard values.count == 3,
              values.allSatisfy({ part in
                  part.utf8.count <= 6 && Int(part).map({ $0 >= 0 && String($0) == part }) == true
              }), value != "0.0.0" else { return nil }
        parts = values.compactMap { Int($0) }
        description = value
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.parts.lexicographicallyPrecedes(rhs.parts) }
}

enum BroUpdateFailure: Error, LocalizedError {
    case format, authenticity, integrity, network, staging, plugin, unsupported
    var errorDescription: String? {
        switch self {
        case .format: "更新说明中的版本信息不完整，已保留当前版本。"
        case .authenticity: "无法验证发布者签名，已拒绝这次更新。"
        case .integrity: "下载包校验失败，已保留当前版本。"
        case .network: "暂时连不上更新服务，稍后可重试。"
        case .staging: "未能准备更新。请检查磁盘空间、应用位置和文件权限。"
        case .plugin: "无法安全更新已安装的 Codex 插件，已保留原版本。"
        case .unsupported: "请在已安装的布洛正式应用中检查更新。"
        }
    }
}

struct BroUpdateManifest: Equatable, Sendable {
    static let address = URL(string: "https://raw.githubusercontent.com/lsm1103/Bro/main/install.md")!
    static let maxDocumentSize = 256 * 1024
    static let maxPackageSize = 128 * 1024 * 1024
    let version: BroVersion
    let digest: String

    var package: URL {
        URL(string: "https://github.com/lsm1103/Bro/releases/download/v\(version)/Bro-\(version)-macOS-arm64.zip")!
    }

    // 对 install.md 只认一整行有签名的版本声明。其余文字、网址和代码块均不参与更新。
    init(document data: Data, publicKey: String = BroPublisher.publicKey) throws {
        guard data.count <= Self.maxDocumentSize, let document = String(data: data, encoding: .utf8) else {
            throw BroUpdateFailure.format
        }
        let markers = document.split(whereSeparator: \.isNewline).filter { $0.contains("<!-- bro-update-") }
        guard markers.count == 1, let raw = markers.first, raw.utf8.count < 256,
              raw.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) else { throw BroUpdateFailure.format }
        let parts = raw.split(separator: " ", omittingEmptySubsequences: false)
        guard parts.count == 6, parts[0] == "<!--", parts[1] == "bro-update-v1",
              parts[2].hasPrefix("version="), parts[3].hasPrefix("sha256="),
              parts[4].hasPrefix("ed25519="), parts[5] == "-->",
              let number = BroVersion(String(parts[2].dropFirst("version=".count))) else {
            throw BroUpdateFailure.format
        }
        let hash = String(parts[3].dropFirst("sha256=".count))
        guard hash.utf8.count == 64, hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw BroUpdateFailure.format
        }
        let encoded = String(parts[4].dropFirst("ed25519=".count))
        let signed = Data("lsm1103/Bro\nbro-update-v1 version=\(number) sha256=\(hash)\n".utf8)
        guard let key = Data(base64Encoded: publicKey),
              let signer = try? Curve25519.Signing.PublicKey(rawRepresentation: key),
              let signature = Data(base64Encoded: encoded), signature.count == 64,
              signature.base64EncodedString() == encoded,
              signer.isValidSignature(signature, for: signed) else {
            throw BroUpdateFailure.authenticity
        }
        version = number
        digest = hash
    }

    func check(_ archive: Data) throws {
        guard !archive.isEmpty, archive.count <= Self.maxPackageSize,
              SHA256.hash(data: archive).map({ String(format: "%02x", $0) }).joined() == digest
        else { throw BroUpdateFailure.integrity }
    }
}

/// 每次下载单独会话，不读写 Cookie 和登录凭据。限定重定向和实际接收字节数。
private final class BroUpdateDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let source: URL
    private let limit: Int
    private let result: AsyncThrowingStream<Data, Error>.Continuation
    private var bytes = Data() // 仅由 URLSession 的串行委托队列读写。
    private var hops = 0

    private init(source: URL, limit: Int, result: AsyncThrowingStream<Data, Error>.Continuation) {
        self.source = source
        self.limit = limit
        self.result = result
    }

    static func read(_ url: URL, limit: Int) async throws -> Data {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let receiver = BroUpdateDownload(source: url, limit: limit, result: continuation)
        let options = URLSessionConfiguration.ephemeral
        options.httpCookieStorage = nil
        options.urlCredentialStorage = nil
        options.urlCache = nil
        options.requestCachePolicy = .reloadIgnoringLocalCacheData
        options.timeoutIntervalForRequest = 30
        options.timeoutIntervalForResource = 180
        let session = URLSession(configuration: options, delegate: receiver, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: url).resume()
        for try await value in stream {
            try Task.checkCancellation()
            return value
        }
        try Task.checkCancellation()
        throw BroUpdateFailure.network
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        hops += 1
        guard hops <= 3, let url = request.url, BroUpdateSource.permitted(url, from: source) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = response.url, BroUpdateSource.permitted(url, from: source),
              response.expectedContentLength <= Int64(limit) else {
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard data.count <= limit - bytes.count else {
            result.finish(throwing: BroUpdateFailure.integrity)
            dataTask.cancel()
            return
        }
        bytes.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard error == nil, !bytes.isEmpty else {
            result.finish(throwing: BroUpdateFailure.network)
            return
        }
        result.yield(bytes)
        result.finish()
    }
}

enum BroUpdateSource {
    static func permitted(_ target: URL, from source: URL) -> Bool {
        if target == source { return true }
        guard source.host == "github.com", target.scheme == "https", target.port == nil,
              target.user == nil, target.password == nil,
              let host = target.host?.lowercased() else { return false }
        return ["release-assets.githubusercontent.com", "objects.githubusercontent.com",
                "github-releases.githubusercontent.com"].contains(host)
    }

    static func check() async throws -> BroUpdateManifest {
        let body = try await BroUpdateDownload.read(BroUpdateManifest.address, limit: BroUpdateManifest.maxDocumentSize)
        return try BroUpdateManifest(document: body)
    }

    static func download(_ manifest: BroUpdateManifest) async throws -> Data {
        let archive = try await BroUpdateDownload.read(manifest.package, limit: BroUpdateManifest.maxPackageSize)
        try manifest.check(archive)
        return archive
    }
}
