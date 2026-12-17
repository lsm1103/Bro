import CryptoKit
import Foundation

/// 显示名、布洛名可以变动。联系人由本机保存的编号和设备证书公钥共同确定。
struct PeerPerson: Identifiable, Codable, Hashable {
    var id: String
    var name: String
    var broName: String

    var valid: Bool {
        UUID(uuidString: id) != nil && TeamCheck.line(name, max: 24) && TeamCheck.line(broName, max: 24)
    }

    static func ordered(_ a: PeerPerson, _ b: PeerPerson) -> Bool {
        if a.name == b.name { return a.id < b.id }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

struct PeerCard: Codable, Hashable {
    var person: PeerPerson
    var pin: String
    var address: String
    var port: UInt16

    var valid: Bool {
        person.valid && Self.validPin(pin) && TeamCheck.line(address, max: 254) && port > 0
    }

    static func validPin(_ pin: String) -> Bool {
        pin.utf8.count == 64 && pin.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

struct PeerBinding: Identifiable, Hashable {
    let id: String
    let person: PeerPerson
    let code: String
    let incoming: Bool
    var confirmed: Bool
    var viaCode = false
}

struct PeerInvitation: Identifiable, Codable, Hashable {
    let id: String
    let projectID: String
    let project: String
    var person: PeerPerson
    let incoming: Bool
}

struct PeerProject: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    let ownerID: String
    var members: [PeerPerson]
    var revision: String
    var memberships: [String: String]

    var memberIDs: Set<String> { Set(memberships.keys) }
    func includes(_ id: String) -> Bool { memberships[id] != nil }

    var valid: Bool {
        UUID(uuidString: id) != nil && TeamCheck.line(name, max: 48) &&
        UUID(uuidString: revision) != nil && includes(ownerID) &&
        members.count <= PeerLedger.memberLimit && members.count == memberships.count &&
        Set(members.map(\.id)) == memberIDs && members.allSatisfy(\.valid) &&
        memberships.values.allSatisfy { UUID(uuidString: $0) != nil }
    }

    mutating func remove(_ id: String) {
        members.removeAll { $0.id == id }
        memberships[id] = nil
        revision = UUID().uuidString
    }
}

struct PeerLink: Codable, Equatable {
    var card: PeerCard
    // 为 nil 时只保留项目所需的地址和身份，不允许点对点私人询问。
    var bindingID: String?
}

struct PeerDeparture: Codable, Hashable {
    let ownerID: String
    let projectID: String
    let membership: String
}

/// 仅在本人的工作区保存。每条发送中的咨询只存在于内存，重启不会自动重问。
struct PeerLedger: Codable, Equatable {
    static let storageKey = "bro.peers.v1"
    static let memberLimit = 16
    static let projectLimit = 64
    static let invitationLimit = 128

    var me: PeerPerson
    var pin: String
    var visible: Bool
    var port: UInt16 = 0
    var links = [String: PeerLink]()
    var projects = [PeerProject]()
    var invitations = [PeerInvitation]()
    // 拒绝为 ""，同意时保存受邀人的随机数。成员轮次由双方共同生成。
    var decisions = [String: String]()
    var departures = [PeerDeparture]()
    var importedProjects = Set<String>()
    var retiredContacts = Set<String>()
    // 旧项目中的成员编号不是设备凭据。只有旧通道核实过的新公钥可以承接原来的权限。
    var verifiedMigrations = Set<String>()
    var awaitingMigration = [String: Set<String>]()
    // 非联系人的设备指纹首次由已核验的项目创建者提供。退出再加入或同一人建另一个项目也不替换指纹。
    var relayPins: [String: String]?
    // 保留旧存储键，首次打开 0.8.0 工作区时按需补齐，不重建任何项目或授权。
    var rosters: [String: PeerSigned<PeerRoster>]?
    var revocations: [String: PeerDelivery]?
    var recentInquiries = [String]()
    var needsDelivery = Set<String>()

    func reserved(_ id: String) -> Bool { awaitingMigration.values.contains { $0.contains(id) } }

    func trusted(_ member: String, in project: String) -> Bool {
        awaitingMigration[project]?.contains(member) != true
    }

    func uses(_ id: String) -> Bool {
        if links[id]?.bindingID != nil || needsDelivery.contains(id) || departures.contains(where: { $0.ownerID == id }) {
            return true
        }
        if revocations?.values.contains(where: { $0.pending.contains(id) }) == true { return true }
        return projects.contains { canTalk(to: id, in: $0) }
    }

    mutating func updatePerson(_ person: PeerPerson) {
        if person.id == me.id {
            me = person
        } else {
            links[person.id]?.card.person = person
        }
        // 已直连的项目成员可以直接更新显示名。签名原件单独保留，不让名字变化影响权限。
        for i in projects.indices where person.id == me.id || canTalk(to: person.id, in: projects[i]) {
            if let index = projects[i].members.firstIndex(where: { $0.id == person.id }) {
                projects[i].members[index] = person
            }
        }
        for i in invitations.indices where invitations[i].person.id == person.id {
            invitations[i].person = person
        }
    }

    // 解除绑定不移除共同项目。所有待处理的邀请立即作废，重新绑定后不恢复。
    mutating func unbind(_ id: String) {
        retiredContacts.insert(id)
        links[id]?.bindingID = nil
        for invitation in invitations where invitation.person.id == id {
            decisions[invitation.id] = nil
        }
        invitations.removeAll { $0.person.id == id }
    }

    mutating func retire(_ id: String) {
        if let project = projects.first(where: { $0.id == id }), project.ownerID == me.id {
            needsDelivery.formUnion(project.memberIDs.subtracting([me.id]))
        }
        projects.removeAll { $0.id == id }
        rosters?[id] = nil
        awaitingMigration[id] = nil
        for invitation in invitations where invitation.projectID == id { decisions[invitation.id] = nil }
        invitations.removeAll { $0.projectID == id }
        importedProjects.insert(id)
    }
}

struct PeerOffer: Codable {
    let id: String
    let projectID: String
    let name: String
}

struct PeerDirectory: Codable {
    let receipt: String
    let person: PeerPerson
    let bindingID: String?
    let projects: [PeerProject]
    let online: Set<String>
    let offers: [PeerOffer]
    let decisions: [String: String]
    let departures: [PeerDeparture]
    let keys: [String: PeerEnvelopeKey]
    var mesh: PeerMesh?
}

struct PeerQuestion: Codable {
    let id: String
    let from: String
    let to: String
    let projectID: String?
    let fromMembership: String
    let toMembership: String
    var text: String
    let automatic: Bool
    var encrypted: Data?
}

// 发起方用自己的证书密钥签名。挑战绑定协议、对方编号、公钥、双方资料和申请意图。
struct PeerProof: Codable {
    let person: PeerPerson
    let port: UInt16
    let key: Data
    let signature: Data
    let pairing: Bool
    // 已加入的新人可以向尚未见过自己的同项目成员出示创建者签过的名单。
    var introduction: PeerSigned<PeerRoster>?

    static func transcript(_ nonce: Data, target: String, pin: String, sender: PeerPerson,
                           port: UInt16, pairing: Bool) -> Data {
        let fields = ["bro-pair-8", target, pin, sender.id, sender.name, sender.broName,
                      String(port), pairing ? "bind" : "reconnect", ""]
        return Data(fields.joined(separator: "\n").utf8) + nonce
    }

    var pin: String { SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined() }

    func verifies(_ nonce: Data, target: PeerCard) -> Bool {
        guard person.valid, port > 0, key.count == 65, signature.count == 64,
              let key = try? P256.Signing.PublicKey(x963Representation: key),
              let proof = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        let message = Self.transcript(nonce, target: target.person.id, pin: target.pin,
                                     sender: person, port: port, pairing: pairing)
        return key.isValidSignature(proof, for: message)
    }
}

enum PeerFrame: Codable {
    case challenge(Data, Data)
    case codeProof(String, String, Data, Data)
    case codeAccepted(PeerPerson, Data)
    case proof(PeerProof)
    case verified(PeerPerson, UInt16, Data)
    case confirm
    case declined
    case directory(PeerDirectory)
    case delivered(String)
    case ask(PeerQuestion)
    case review(String)
    case reply(String, TeamResponse)
    case sealedReply(String, Data)
    case cancel(String)
    case ping
    case pong
}
