// 使用和客户端完全相同的公钥与下载路径。仅校验，不执行安装操作。
// swiftc -j 2 Sources/Bro/Updates/{Publisher,UpdateManifest}.swift Tests/Updates/verify-public.swift -o .build/verify-public
// 发布前用 .build/verify-public 0.8.0 install.md Build/Bro-0.8.0-macOS-arm64.zip
// 发布后用 .build/verify-public 0.8.0
import Foundation

@main
struct CheckPublicUpdate {
    static func main() async {
        let args = CommandLine.arguments
        guard [2, 4].contains(args.count), let version = BroVersion(args[1]) else {
            print("用法为 verify-public 版本号 [本地安装说明 本地安装包]")
            exit(2)
        }
        do {
            let update: BroUpdateManifest
            if args.count == 4 {
                update = try BroUpdateManifest(document: Data(contentsOf: URL(fileURLWithPath: args[2])))
            } else {
                update = try await BroUpdateSource.check()
            }
            guard update.version == version else {
                print("实际版本 \(update.version) 与指定版本 \(version) 不同。")
                exit(1)
            }
            if args.count == 4 {
                try update.check(Data(contentsOf: URL(fileURLWithPath: args[3])))
            } else {
                _ = try await BroUpdateSource.download(update)
            }
            print("布洛 \(version) 发布者签名和安装包校验通过。")
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
    }
}
