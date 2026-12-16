import CryptoKit
import Foundation

/// 设备签名保证每次重启更换的临时公钥仍属于同一人。分发时不包含地址、通讯录或私钥。
struct PeerEnvelopeKey: Codable, Hashable {
    let signing: Data
    let agreement: Data
    let signature: Data

    var pin: String {
        SHA256.hash(data: signing).map { String(format: "%02x", $0) }.joined()
    }

    fileprivate static func transcript(_ personID: String, _ key: Data) -> Data {
        Data("bro-exchange-8\n\(personID)\n".utf8) + key
    }

    func valid(for personID: String) -> Bool {
        guard UUID(uuidString: personID) != nil, signing.count == 65, agreement.count == 32, signature.count == 64,
              let device = try? P256.Signing.PublicKey(x963Representation: signing),
              let proof = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
        return device.isValidSignature(proof, for: Self.transcript(personID, agreement))
    }
}

/// 项目创建者只需核对成员关系、请求编号和有效期。问题和答复仅由两端的临时密钥加解密。
struct PeerCipher {
    private let secret = Curve25519.KeyAgreement.PrivateKey()
    let publicKey: PeerEnvelopeKey

    init(identity: LANIdentity, personID: String) throws {
        let key = secret.publicKey.rawRepresentation
        let signature = try identity.proof(for: PeerEnvelopeKey.transcript(personID, key))
        publicKey = PeerEnvelopeKey(signing: identity.publicKey, agreement: key, signature: signature)
    }

    private func parameters(for route: PeerRoute, key: PeerEnvelopeKey, reply: Bool) throws -> (SymmetricKey, Data) {
        guard let project = route.projectID else { throw BroError.message("转发问题需要共同项目。") }
        let fields = ["bro-relay-8", reply ? "reply" : "ask", project, route.id, route.from, route.to,
                      route.fromMembership, route.toMembership, route.automatic ? "1" : "0"]
        let context = Data(fields.joined(separator: "\n").utf8)
        let remote = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: key.agreement)
        let shared = try secret.sharedSecretFromKeyAgreement(with: remote)
        let symmetric = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data("bro-relay-8".utf8),
                                                       sharedInfo: context, outputByteCount: 32)
        return (symmetric, context)
    }

    func seal(_ body: Data, route: PeerRoute, key: PeerEnvelopeKey, reply: Bool) throws -> Data {
        let (derived, context) = try parameters(for: route, key: key, reply: reply)
        return try ChaChaPoly.seal(body, using: derived, authenticating: context).combined
    }

    func open(_ body: Data, route: PeerRoute, key: PeerEnvelopeKey, reply: Bool) throws -> Data {
        let (derived, context) = try parameters(for: route, key: key, reply: reply)
        return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: body), using: derived, authenticating: context)
    }
}
