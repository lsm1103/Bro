// 仅由 Tests/Updates/verify-update.py 编译到临时目录，发起真实安装交接或模拟启动健康状态。
// 不加载用户资料或图形窗口。
import Foundation

@main
struct BroUpdateProbe {
    static func main() throws {
        guard let home = ProcessInfo.processInfo.environment["HOME"], home.hasPrefix("/private/tmp/bro-"),
              FileManager.default.fileExists(atPath: home + "/.bro-install-test") else {
            throw BroUpdateFailure.unsupported
        }
        let info = Bundle.main.infoDictionary!
        let current = BroVersion(info["CFBundleShortVersionString"] as! String)!
        if ProcessInfo.processInfo.environment["BRO_UPDATE_SOCKET"] != nil {
            let mode = info["ProbeMode"] as! String
            if ProcessInfo.processInfo.environment["BRO_RESTART_BACKGROUND"] != "1" { exit(4) }
            if mode == "crash" { exit(1) }
            BroUpdateHandoff.acknowledge(mode == "ready")
            if mode == "ready" { Thread.sleep(forTimeInterval: 2) }
            return
        }
        let options = CommandLine.arguments
        if options.count == 1 {
            let flag = URL(fileURLWithPath: home).appendingPathComponent("restarted-\(current)")
            try Data().write(to: flag)
            return
        }
        guard options.count == 5 else { throw BroUpdateFailure.unsupported }
        do {
            let manifest = try BroUpdateManifest(document: Data(contentsOf: URL(fileURLWithPath: options[1])),
                                                 publicKey: options[2])
            let archive = try Data(contentsOf: URL(fileURLWithPath: options[3]))
            let worker = try BroUpdateHandoff.prepare(archive, manifest: manifest, current: current)
            if options[4] == "abort" { worker.cancel(); return }
            try worker.commit(background: true)
            // 验证在旧进程退出前安装程序不会替换正在使用的应用。
            Thread.sleep(forTimeInterval: 0.4)
            let data = try Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Info.plist"))
            let snapshot = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as! [String: Any]
            guard snapshot["CFBundleShortVersionString"] as? String == current.description else { exit(3) }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(2)
        }
    }
}
