import Foundation

/// 主机自检只处理本机已创建的服务名和公钥指纹。收到身份挑战就关闭，不创建申请或访问角色。
@main
@MainActor
struct CheckTeam {
    struct Config: Decodable {
        let name: String
        let id: String
        let address: String
        let port: UInt16
        let pin: String
        let visibility: String?
    }

    struct Welcome: Decodable {
        struct Challenge: Decodable { let teamID: String; let nonce: Data }
        let challenge: Challenge
    }

    static func probe(_ channel: LANChannel, target: Config) async throws {
        var finished = false
        var failure: String?
        channel.onFrame = { data in
            guard let message = try? JSONDecoder().decode(Welcome.self, from: data),
                  message.challenge.teamID == target.id, message.challenge.nonce.count == 32 else {
                failure = "服务与已保存的团队不匹配。"
                return
            }
            finished = true
        }
        channel.onClose = { text in if !finished { failure = text } }
        defer { channel.close() }
        channel.start()
        for _ in 0..<300 {
            if finished { return }
            if let failure { throw LANError(failure) }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw LANError("未收到团队验证请求。")
    }

    static func run(_ config: Config) async throws {
        let discovery = LANDiscovery()
        var service: LANService?
        discovery.onChange = { values in
            service = values.first { service in
                if config.visibility == "listed" { return service.listing?.teamID == config.id && service.listing?.pin == config.pin }
                return service.name == config.name && service.listing == nil
            }
        }
        discovery.onError = { print($0) }
        if config.visibility != "hidden" { try discovery.start() }
        defer { discovery.stop() }
        let current = LANAddress.localAddress()
        if current != config.address { print("局域网地址已变化，改用这台 Mac 的当前地址。") }
        let channel = try LANChannel(host: current, port: config.port, pin: config.pin)
        try await probe(channel, target: config)
        print("主机地址直连、公钥验证和团队身份挑战均通过。")
        if config.visibility == "hidden" { print("项目已隐藏，跳过附近发现检查。"); return }
        for _ in 0..<100 where service == nil { try await Task.sleep(for: .milliseconds(50)) }
        guard let service else { throw LANError("未发现当前团队的广播，请检查主机本地网络权限。") }
        let peer = try LANChannel(service: service, pin: config.pin)
        try await probe(peer, target: config)
        print("附近团队发现、公钥验证和团队身份挑战均通过。未申请加入。")
    }

    static func main() async {
        do {
            let input = FileHandle.standardInput.readDataToEndOfFile()
            try await run(JSONDecoder().decode(Config.self, from: input))
        } catch {
            print("主机自检未完成。\(error.localizedDescription)")
            exit(1)
        }
    }
}
