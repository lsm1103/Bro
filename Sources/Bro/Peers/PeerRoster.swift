import CryptoKit
import Foundation

/// 两端只交换彼此的成员轮次。知道某人的名字、同属某个旧项目，都不能推导出私人授权。
struct PeerScope: Codable, Equatable {
    let sender: String
    let recipient: String

    init?(_ project: PeerProject, sender: String, recipient: String) {
        guard let a = project.memberships[sender], let b = project.memberships[recipient] else { return nil }
        self.sender = a
        self.recipient = b
    }

    var valid: Bool { UUID(uuidString: sender) != nil && UUID(uuidString: recipient) != nil }
}

/// 名单可以从任意现有成员收到，签名必须能追溯到本机已确认的管理设备。
protocol PeerStatement: Codable, Equatable {
    static var domain: String { get }
}

struct PeerSigned<Body: PeerStatement>: Codable, Equatable {
    let body: Body
    let key: Data
    let signature: Data

    private static func bytes(_ body: Body) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Data((Body.domain + "\n").utf8) + (try encoder.encode(body))
    }

    init(_ body: Body, by identity: LANIdentity) throws {
        self.body = body
        key = identity.publicKey
        signature = try identity.proof(for: Self.bytes(body))
    }

    func verified(by pin: String) -> Bool {
        guard key.count == 65, signature.count == 64,
              SHA256.hash(data: key).map({ String(format: "%02x", $0) }).joined() == pin,
              let publicKey = try? P256.Signing.PublicKey(x963Representation: key),
              let proof = try? P256.Signing.ECDSASignature(rawRepresentation: signature),
              let data = try? Self.bytes(body) else { return false }
        return publicKey.isValidSignature(proof, for: data)
    }
}

struct PeerRoster: PeerStatement {
    static let domain = "bro-project-roster-1"
    let project: PeerProject
    let generation: UInt64
    // 创建者本人的设备由原有的双向核验确定。旧版未核验的成员只有名字，不能发起问答。
    let cards: [String: PeerCard]

    var valid: Bool {
        guard generation > 0, project.valid, cards.count < PeerLedger.memberLimit,
              Set(cards.values.map(\.pin)).count == cards.count else { return false }
        return cards.allSatisfy { id, card in
            id != project.ownerID && card.valid && card.person.id == id && project.members.contains(card.person)
        }
    }
}

/// 离开、移除和停止协作分别签名。不再属于项目的人只能收到自己的失效通知，收不到新名单。
struct PeerRevocation: PeerStatement {
    static let domain = "bro-project-revoke-1"
    enum Kind: String, Codable { case leave, remove, stop }
    let kind: Kind
    let projectID: String
    let ownerID: String
    let memberID: String
    let membership: String

    var id: String { [projectID, memberID, membership, kind.rawValue].joined(separator: ".") }
    var signer: String { kind == .leave ? memberID : ownerID }

    func applies(to project: PeerProject) -> Bool {
        project.id == projectID && project.ownerID == ownerID && project.memberships[memberID] == membership &&
        (kind == .stop ? memberID == ownerID : memberID != ownerID)
    }
}

struct PeerDelivery: Codable, Equatable {
    let notice: PeerSigned<PeerRevocation>
    var pending: Set<String>
}

/// 只带共同项目。老版本解码目录时会跳过此字段，不能借此取得其他成员的临时公钥。
struct PeerMesh: Codable {
    var scopes = [String: PeerScope]()
    var rosters = [PeerSigned<PeerRoster>]()
    var notices = [PeerSigned<PeerRevocation>]()

    var valid: Bool {
        scopes.count <= PeerLedger.projectLimit && rosters.count <= PeerLedger.projectLimit &&
        notices.count <= Self.batch + Self.rosterBatch * PeerLedger.memberLimit &&
        Set(rosters.map(\.body.project.id)).count == rosters.count &&
        Set(notices.map(\.body.id)).count == notices.count &&
        scopes.allSatisfy { UUID(uuidString: $0.key) != nil && $0.value.valid }
    }

    // 目录还要容纳旧格式的成员、邀请和凭据，分批发送以保持在单帧大小上限内。
    static let rosterBatch = 8
    static let batch = 64
}
