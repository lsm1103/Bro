import Darwin
import Foundation

enum LANAddress {
    /// 只读取本机的活动接口地址，选择私网地址供邀请直连。没有扫描网段或请求邻居列表。
    static func localAddress() -> String {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let start = list else { return "127.0.0.1" }
        defer { freeifaddrs(list) }
        var options = [(String, String)]()
        for element in sequence(first: start, next: { $0.pointee.ifa_next }) {
            let value = element.pointee
            guard let address = value.ifa_addr, address.pointee.sa_family == AF_INET,
                  value.ifa_flags & UInt32(IFF_UP) != 0, value.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: value.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: buffer)
            let parts = ip.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 4, parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) ||
                    (parts[0] == 192 && parts[1] == 168) || (parts[0] == 169 && parts[1] == 254) else { continue }
            options.append((name, ip))
        }
        return options.sorted { a, b in
            if a.1.hasPrefix("169.") != b.1.hasPrefix("169.") { return b.1.hasPrefix("169.") }
            return a.0.localizedStandardCompare(b.0) == .orderedAscending
        }.first?.1 ?? "127.0.0.1"
    }
}
