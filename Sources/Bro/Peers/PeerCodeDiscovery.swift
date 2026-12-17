import Foundation
import Darwin

/// 临时邀请使用独立的 IPv4 广播，附近列表关闭或 Bonjour 不可用时仍可发现。
/// 探测只带随机数。仅持有有效邀请的设备响应，不传口令、姓名、项目或授权。
@MainActor
final class PeerCodeDiscovery {
    static let port: UInt16 = 49673
    private let fd: Int32
    private let loopback: Bool
    private var source: DispatchSourceRead?
    private var lastReply = Date.distantPast
    var onPacket: ((String, String, UInt16) -> Void)?

    init(host: Bool, loopback: Bool) throws {
        self.loopback = loopback
        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { throw BroError.message("无法开启局域网邀请。") }
        fd = sock
        var enabled: Int32 = 1
        var addr = Self.address(loopback ? "127.0.0.1" : "0.0.0.0", host ? Self.port : 0)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0, fcntl(sock, F_SETFL, O_NONBLOCK) == 0, fcntl(sock, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(sock, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            Darwin.close(sock)
            throw BroError.message("无法开启邀请码，请检查本地网络权限或是否已有邀请在运行。")
        }
        let stream = DispatchSource.makeReadSource(fileDescriptor: sock, queue: .main)
        stream.setEventHandler { [weak self] in self?.receive() }
        stream.setCancelHandler { Darwin.close(sock) }
        source = stream
        stream.resume()
    }

    deinit { source?.cancel() }

    private static func address(_ ip: String, _ port: UInt16) -> sockaddr_in {
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr(ip)
        return addr
    }

    func probe(_ nonce: String) {
        send("BRO-CODE-1 " + nonce, to: loopback ? "127.0.0.1" : "255.255.255.255", port: Self.port)
    }

    func reply(_ offer: String, to ip: String, port: UInt16) {
        guard Date().timeIntervalSince(lastReply) >= 0.2 else { return }
        lastReply = Date()
        send(offer, to: ip, port: port)
    }

    private func send(_ text: String, to ip: String, port: UInt16) {
        var addr = Self.address(ip, port)
        _ = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { dest in
                text.withCString { Darwin.sendto(fd, $0, text.utf8.count, 0, dest, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
    }

    private func receive() {
        var bytes = [UInt8](repeating: 0, count: 256)
        var addr = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        for _ in 0..<12 {
            let n = withUnsafeMutablePointer(to: &addr) { p in
                p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &bytes, 256, 0, $0, &length)
                }
            }
            guard n >= 0 else { return }
            guard n > 0, n < 256, addr.sin_port != 0 else { continue }
            let ip = String(cString: inet_ntoa(addr.sin_addr))
            let a = ip.split(separator: ".").compactMap { Int($0) }
            guard a.count == 4, loopback ? ip == "127.0.0.1" :
                (a[0] == 10 || (a[0] == 172 && (16...31).contains(a[1])) ||
                 (a[0] == 192 && a[1] == 168) || (a[0] == 169 && a[1] == 254)) else { continue }
            onPacket?(String(decoding: bytes.prefix(n), as: UTF8.self), ip, UInt16(bigEndian: addr.sin_port))
        }
    }
}
