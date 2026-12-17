import Foundation
import CryptoKit

// project 保留原版首次入组的项目名。实时可访问项目以主机下发的成员目录为准。
struct TeamIdentity: Codable, Hashable {
    var teamID: String
    var name: String
    var project: String
    var memberID: String
    var displayName: String
    var isHost: Bool
}

struct TeamMember: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var online: Bool
    var isHost: Bool
    var paused: Bool
    var roles: [TeamRole]
    var savedBroName: String?
    // 只有接收者自己的目录行带有这一份授权清单。旧版会忽略新增字段。
    var projects: [TeamProject]?
    var multiProject: Bool?
    var transfer: PeerCard?
    var broName: String { roles.first(where: \.isContact)?.broName ?? savedBroName ?? "\(name)的布洛" }

    var valid: Bool {
        UUID(uuidString: id) != nil && TeamCheck.line(name, max: 24) && TeamCheck.valid(roles)
            && (savedBroName == nil || TeamCheck.line(savedBroName ?? "", max: 24))
    }
}

struct TeamRole: Codable, Identifiable, Hashable {
    // 复用 0.4 已有的角色目录。这个入口只代表接收问题的本人，不代表任何本机模型。
    static let contactID = "bro_direct_v5"
    static let contact = TeamRole(id: contactID, role: "项目问答", summary: "可以直接讨论本项目工作。")
    var isContact: Bool { id == Self.contactID }
    var id: String
    var role: String
    var summary: String
    var revision: Int = 1
    var allowsProjectAI: Bool?
    var broName: String?
    // 项目编号 -> 是否允许自主咨询。旧角色只属于旧版默认项目。
    var projectAccess: [String: Bool]?
    var transfer: PeerCard?

    func isPublished(in id: String, teamID: String) -> Bool {
        if let projectAccess { return projectAccess[id] != nil }
        return id == teamID
    }
}

struct TeamJoinRequest: Identifiable, Hashable {
    var id: String
    var name: String
    var code: String
    var nearby = false
    var approved = false
    var canChooseProject = false
}

struct TeamInquiry: Codable, Hashable, Identifiable {
    var id: String
    var teamID: String
    var project: String
    var requesterID: String
    var requesterName: String
    var roleID: String
    var question: String
}

enum TeamReplyStatus: String, Codable, Hashable {
    case answered, denied, unavailable, cancelled, failed
}

struct TeamResponse: Codable, Hashable {
    var status: TeamReplyStatus
    var text: String = ""
    var source: String = ""

    var valid: Bool {
        (status != .answered || !text.trimmed.isEmpty) && text.count <= 4000 && text.utf8.count <= 24_000 &&
        source.count <= 80 && source.utf8.count <= 480 && !text.contains("\0") && !source.contains("\0")
    }
}

enum TeamCheck {
    static func line(_ value: String, max: Int) -> Bool {
        !value.isEmpty && value.trimmed == value && value.count <= max && value.utf8.count <= max * 6 &&
        !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) }
    }

    static func valid(_ roles: [TeamRole]) -> Bool {
        roles.count <= 16 && Set(roles.map(\.id)).count == roles.count && roles.allSatisfy {
            (1...58).contains($0.id.utf8.count) && $0.id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            } && line($0.role, max: 48) && $0.revision > 0 && ($0.summary.isEmpty || line($0.summary, max: 240)) &&
            ($0.broName == nil || ($0.isContact && line($0.broName ?? "", max: 24))) &&
            ($0.projectAccess?.count ?? 0) <= TeamProject.limit &&
            ($0.projectAccess?.keys.allSatisfy { UUID(uuidString: $0) != nil } ?? true)
        }
    }

    static func question(_ text: String) -> Bool {
        !text.trimmed.isEmpty && !text.contains("\0") && text.count <= 4000 && text.utf8.count <= 24_000
    }

    static func newSecret() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }
}

/// 只有主机保存成员公钥。客户端签名密钥仅保留在本机工作区，不进入邀请和成员目录。
struct TeamAccount: Codable, Equatable {
    var id: String
    var name: String
    var key: Data
    var broName: String?
}

enum GroupVisibility: String, Codable, CaseIterable {
    case listed, invitation, hidden
    var title: String {
        switch self {
        case .listed: return "可申请加入"
        case .invitation: return "只显示团队名"
        case .hidden: return "隐藏项目组"
        }
    }
    var detail: String {
        switch self {
        case .listed: return "附近的人可见团队名和项目名。双方核对号码并同意后，才能看到成员。"
        case .invitation: return "附近的人只看得到团队名，加入需要一次性邀请。"
        case .hidden: return "不在附近显示。新成员凭邀请加入，已加入的成员仍可连接。"
        }
    }
}

struct TeamLocalState: Codable {
    static let key = "bro.lan.v1"
    var identity: TeamIdentity
    var address: String
    var port: UInt16
    var pin: String
    var privateKey: Data? = nil
    var accounts: [TeamAccount] = []
    var publications: [String: Int] = [:]
    var paused = false
    var resume = false
    var autoConsult = false
    var projectPolicy: ProjectPolicy?
    var projectRoles: Set<String>?
    var broName: String?
    var visibility: GroupVisibility?
    var projects: [TeamProject]?
    var projectPreferences: [String: TeamProjectPreferences]?
    var groupVisibility: GroupVisibility { visibility ?? .invitation }
    var effectiveName: String { broName ?? "\(identity.displayName)的布洛" }
}

struct TeamInvite: Codable {
    let teamID: String
    let host: String
    let port: UInt16
    let pin: String
    let secret: Data
    let expiry: Date

    func encoded() throws -> String {
        let value = try JSONEncoder().encode(self).base64EncodedString()
        return "BRO4-" + value.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
    }

    static func decode(_ input: String) throws -> TeamInvite {
        let raw = input.trimmed
        let body = String(raw.dropFirst(5)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard raw.hasPrefix("BRO4-"), raw.utf8.count < 2048, let data = Data(base64Encoded: body),
              let token = try? JSONDecoder().decode(Self.self, from: data),
              token.secret.count == 32, token.port > 0, token.pin.utf8.count == 64,
              token.pin.allSatisfy(\.isHexDigit), TeamCheck.line(token.host, max: 255),
              UUID(uuidString: token.teamID) != nil else {
            throw BroError.message("邀请不完整，请粘贴主机生成的整段布洛邀请。")
        }
        guard token.expiry > Date() else { throw BroError.message("邀请已过期，请向发起人索取新邀请。") }
        return token
    }
}

struct TeamClaim: Codable {
    var memberID: String?
    var name: String
    var deviceKey: Data
    var proof: Data
    var invite: Data?
    var multiProject: Bool?

    // 每条已固定主机证书的 TLS 连接只使用一次随机挑战，重连不再使用邀请。
    static func signedBytes(teamID: String, challenge: Data, memberID: String?, name: String) -> Data {
        Data("bro-lan-4\n\(teamID)\n\(memberID ?? "")\n\(name)\n".utf8) + challenge
    }

    static func nearbyBytes(_ listing: LANListing, challenge: Data, name: String) -> Data {
        Data("bro-nearby-6\n\(listing.selectionID)\n\(name)\n".utf8) + challenge
    }

    // 主机先承诺随机数，收到设备签名后才揭示随机数。两台设备分别计算核对码。
    static func commitment(_ salt: Data) -> Data { Data(SHA256.hash(data: salt)) }

    static func checkCode(salt: Data, proof: Data) -> String {
        let digest = SHA256.hash(data: Data("bro-pair-6\n".utf8) + salt + proof)
        let value = digest.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return String(format: "%06d", Int(value % 1_000_000))
    }
}

/// 编码边界只包含一个独立子问题和一个受限答复，不接受远程路径、命令、授权或调用配置。
enum TeamFrame: Codable {
    case challenge(teamID: String, nonce: Data)
    case claim(TeamClaim)
    case applyNearby(TeamClaim)
    case nearbyReview(salt: Data)
    case confirmNearby
    case waiting(code: String)
    case welcome(TeamIdentity)
    case refused(String)
    case publish(roles: [TeamRole], paused: Bool)
    case roster([TeamMember])
    case ask(id: String, project: String, memberID: String, roleID: String, revision: Int, question: String)
    case deliver(TeamInquiry, revision: Int)
    case review(String)
    case reply(String, TeamResponse)
    case cancel(String)
    case leave
    case leaveProject(id: String, revision: String)
    case ping
    case pong
}
