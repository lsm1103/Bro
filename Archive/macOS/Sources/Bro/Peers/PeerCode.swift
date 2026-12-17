import CommonCrypto
import CryptoKit
import Foundation

/// 口令只在本机短暂持有。挑战、申请方随机数和两端公钥指纹共同绑定本次 TLS 会话。
/// 口令验证只用于首次添加联系人。项目成员关系及授权仍由原有邀请流程处理。
struct CodeAuthenticator: Sendable {
    private let key: SymmetricKey

    static func derive(code: String, ticket: String, host: String, client: String,
                       nonce: Data, random: Data) async -> Self? {
        await Task.detached(priority: .userInitiated) {
            let salt = Array(Data("bro-code-1\n\(ticket)\n\(host)\n\(client)\n".utf8) + nonce + random)
            var bytes = [UInt8](repeating: 0, count: 32)
            let status = code.withCString {
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), $0, code.utf8.count, salt, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
            }
            guard status == kCCSuccess else { return nil }
            return Self(key: SymmetricKey(data: bytes))
        }.value
    }

    private func body(_ person: PeerPerson?) -> Data {
        guard let person else { return Data("applicant".utf8) }
        return Data("issuer\n\(person.id)\n\(person.name)\n\(person.broName)".utf8)
    }

    func tag(_ person: PeerPerson? = nil) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: body(person), using: key))
    }

    func accepts(_ tag: Data, person: PeerPerson? = nil) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(tag, authenticating: body(person), using: key)
    }
}

@MainActor
final class CodeInvitation {
    let token = UUID().uuidString
    let digits = String(format: "%08d", Int.random(in: 0..<100_000_000))
    let expiry = Date().addingTimeInterval(600)
    let socket: PeerCodeDiscovery
    var remaining = 5
    var verifying = false
    init(loopback: Bool) throws { socket = try PeerCodeDiscovery(host: true, loopback: loopback) }
}

@MainActor
final class CodeSearch {
    let nonce = UUID().uuidString
    let expiry = Date().addingTimeInterval(12)
    let socket: PeerCodeDiscovery
    let digits: String
    var seen = Set<String>()
    var offers: [PeerCard] = []
    var attempt: String?
    var probes = 0

    init(_ digits: String, loopback: Bool) throws {
        self.digits = digits
        socket = try PeerCodeDiscovery(host: false, loopback: loopback)
    }
}

extension PeerNetwork {
    func makeCode() throws {
        guard let card, codeSearch == nil else { throw Issue.message("请先连接布洛并完成当前申请。") }
        if let codeInvitation, codeInvitation.expiry > Date() { return }
        codeInvitation = nil
        let invitation = try CodeInvitation(loopback: loopbackOnly)
        invitation.socket.onPacket = { [weak self, weak invitation] packet, address, port in
            let fields = packet.split(separator: " ")
            guard let self, let invitation, self.codeInvitation === invitation, invitation.expiry > Date(),
                  fields.count == 2, fields[0] == "BRO-CODE-1", UUID(uuidString: String(fields[1])) != nil else { return }
            let answer = "BRO-OFFER-1 \(fields[1]) \(invitation.token) \(card.pin) \(card.port)"
            invitation.socket.reply(answer, to: address, port: port)
        }
        issue = ""
        codeInvitation = invitation
        changed()
    }

    func cancelCode() {
        if let id = codeSearch?.attempt {
            let link = sessions.values.first { $0.id == id }
            link?.pairing = false
            link?.channel.close()
        }
        codeInvitation = nil
        codeSearch = nil
        changed()
    }

    func useCode(_ raw: String) throws {
        let digits = raw.filter { $0 != " " && $0 != "-" }
        guard digits.utf8.count == 8, digits.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw Issue.message("请输入八位数字邀请码。")
        }
        guard let mine = card, codeInvitation == nil, codeSearch == nil, requests.count < 10,
              !requests.contains(where: { $0.viaCode && !$0.incoming }) else {
            throw Issue.message("请先连接布洛，或完成已有的邀请。")
        }
        let search = try CodeSearch(digits, loopback: loopbackOnly)
        search.socket.onPacket = { [weak self, weak search] packet, address, port in
            let fields = packet.split(separator: " ").map(String.init)
            guard let self, let search, self.codeSearch === search, search.expiry > Date(),
                  port == PeerCodeDiscovery.port, fields.count == 5, fields[0] == "BRO-OFFER-1",
                  fields[1] == search.nonce, UUID(uuidString: fields[2]) != nil,
                  PeerCard.validPin(fields[3]), fields[3] != mine.pin,
                  let tcp = UInt16(fields[4]), tcp > 0, search.seen.count < 6,
                  search.seen.insert(fields[3]).inserted else { return }
            // 仅作连接占位，验证通过前不接受任何公开名片，也不发出自己的姓名。
            let placeholder = PeerPerson(id: fields[2], name: "", broName: "")
            search.offers.append(PeerCard(person: placeholder, pin: fields[3], address: address, port: tcp))
            self.tryNextOffer(search)
        }
        issue = ""
        codeSearch = search
        expireCodes(Date())
        changed()
    }

    private func tryNextOffer(_ search: CodeSearch) {
        guard search.attempt == nil, !search.offers.isEmpty, sessions.count < 48 else { return }
        let target = PeerEndpoint(search.offers.removeFirst())
        guard let channel = try? target.open() else { return }
        let link = PeerConnection(channel, target: target, pairing: true)
        link.codeTicket = target.person.id
        link.expiry = min(search.expiry, Date().addingTimeInterval(3))
        search.attempt = link.id
        install(link)
        channel.start()
    }

    func expireCodes(_ now: Date) {
        if let invite = codeInvitation, invite.expiry <= now {
            codeInvitation = nil
            issue = "邀请码已过期，请重新生成。"
            changed()
        }
        if let search = codeSearch {
            if search.expiry <= now || (search.probes >= 3 && search.attempt == nil && search.offers.isEmpty) {
                issue = "没有匹配的邀请。请核对八位码，并确认双方在允许设备互通和广播的同一局域网。"
                cancelCode()
            } else {
                if search.probes < 3 { search.probes += 1; search.socket.probe(search.nonce) }
                tryNextOffer(search)
            }
        }
    }

    func proveCode(_ link: PeerConnection, nonce: Data, commitment: Data) throws {
        guard let search = codeSearch, search.attempt == link.id, let ticket = link.codeTicket,
              let target = link.target, let pin = identity?.pin, link.challenge == nil else {
            throw Issue.message("邀请已结束。")
        }
        link.challenge = nonce
        link.commitment = commitment
        link.checkingCode = true
        let random = TeamCheck.newSecret()
        Task { [weak self, weak link] in
            let auth = await CodeAuthenticator.derive(code: search.digits, ticket: ticket, host: target.pin,
                                                      client: pin, nonce: nonce, random: random)
            guard let self, let link, self.sessions[link.channel.id] === link else { return }
            guard self.codeSearch === search, search.expiry > Date(), let auth else { link.channel.close(); return }
            link.checkingCode = false
            link.codeAuth = auth
            link.send(.codeProof(ticket, pin, random, auth.tag()))
        }
    }

    func verifyCode(_ link: PeerConnection, ticket: String, pin: String, random: Data, tag: Data) throws {
        guard link.incoming, link.remote == nil, link.codePin == nil, let nonce = link.challenge,
              let mine = card, let invite = codeInvitation, invite.token == ticket, invite.expiry > Date(),
              !invite.verifying, invite.remaining > 0, random.count == 32, tag.count == 32,
              PeerCard.validPin(pin), pin != mine.pin else { throw Issue.message("邀请无效。") }
        invite.verifying = true
        invite.remaining -= 1
        link.checkingCode = true
        Task { [weak self, weak link] in
            let auth = await CodeAuthenticator.derive(code: invite.digits, ticket: ticket, host: mine.pin,
                                                      client: pin, nonce: nonce, random: random)
            invite.verifying = false
            guard let self, self.codeInvitation === invite else { link?.channel.close(); return }
            guard let auth, auth.accepts(tag), invite.expiry > Date() else {
                if invite.remaining == 0 {
                    self.codeInvitation = nil
                    self.issue = "邀请码核验失败次数过多，已作废。"
                }
                link?.channel.close()
                return
            }
            self.codeInvitation = nil
            self.changed()
            guard let link, self.sessions[link.channel.id] === link else { return }
            link.codePin = pin
            link.checkingCode = false
            link.send(.codeAccepted(self.me, auth.tag(self.me)))
        }
    }
}
