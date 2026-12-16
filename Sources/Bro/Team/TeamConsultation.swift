import Foundation
import BroACP

extension AgentProfile {
    var isRemote: Bool { id.hasPrefix("lan.") }
    var isContact: Bool { isRemote && id.hasSuffix("." + TeamRole.contactID) }
}

extension TeamCoordinator {
    struct Outgoing {
        var continuation: CheckedContinuation<TeamResponse, Never>
        var review: () -> Void
        var timeout: Task<Void, Never>?
    }

    static func remoteID(_ member: String, _ role: String) -> String { "lan.\(member).\(role)" }

    /// 远端项只是一份目录投影，不进入本地角色表或 ACP 配置编辑器。
    var profiles: [AgentProfile] { directoryProfiles.filter { !$0.isContact } }

    var directoryProfiles: [AgentProfile] {
        guard let me = settings, active else { return [] }
        return members.filter { $0.id != me.memberID }.flatMap { member in
            member.roles.map { item in
                let role = item.isContact ? TeamRole.contact : item
                return AgentProfile(id: Self.remoteID(member.id, role.id), personID: "lan." + member.id, name: member.name,
                             role: role.role, summary: role.summary, isMine: false,
                             enabled: connected && member.online && !member.paused,
                             provider: .codex, configuration: .init(executable: "", arguments: []), revision: role.revision)
            }
        }
    }

    func canConsultAutomatically(_ role: AgentProfile) -> Bool {
        guard let member = members.first(where: { "lan." + $0.id == role.personID }),
              member.online && !member.paused,
              let target = member.roles.first(where: { Self.remoteID(member.id, $0.id) == role.id }) else { return false }
        // 旧版显式发布的角色继续由原规则处理。新项目问答需对方明确支持自动回答。
        return target.allowsProjectAI ?? !target.isContact
    }

    func available(project: String) -> [AgentProfile] {
        guard connected, settings?.project == project else { return [] }
        return profiles.filter(\.enabled)
    }

    func process(_ message: TeamFrame) {
        guard connected, active, let me = settings else { return }
        switch message {
        case .roster(let values):
            guard values.count <= 16, values.allSatisfy(\.valid), Set(values.map(\.id)).count == values.count,
                  values.filter(\.isHost).count == 1,
                  values.contains(where: { $0.id == me.memberID && $0.online && $0.isHost == me.isHost && $0.name == me.displayName }) else {
                abortConnection("成员目录无法核实，已断开连接。")
                return
            }
            members = values
            let permitted = Set(values.map(\.id))
            for rule in desk.rules where rule.teamID == me.teamID && !permitted.contains(rule.requesterID) && rule.revokedAt == nil {
                desk.revoke(rule.id)
            }
            desk.pruneShares(teamID: me.teamID, members: permitted)
            desk.revalidate()
            model?.objectWillChange.send()
        case let .deliver(envelope, revision):
            guard envelope.teamID == me.teamID, envelope.project == me.project,
                  UUID(uuidString: envelope.id) != nil, TeamCheck.question(envelope.question),
                  members.contains(where: { $0.id == envelope.requesterID && $0.name == envelope.requesterName && $0.online }),
                  publishedDirectory.contains(where: { $0.id == envelope.roleID && $0.revision == revision }),
                  desk.mayAnswer(me.teamID, me.project, envelope.requesterID, envelope.roleID) else {
                outbound(.reply(envelope.id, .init(status: .denied)))
                return
            }
            let connection = generation
            desk.receive(envelope) { [weak self] result in
                guard let self, self.generation == connection, self.connected else { return }
                if result.status == .answered {
                    guard result.valid, self.publishedDirectory.contains(where: { $0.id == envelope.roleID && $0.revision == revision }),
                          self.members.contains(where: { $0.id == envelope.requesterID && $0.online }),
                          self.desk.mayAnswer(me.teamID, me.project, envelope.requesterID, envelope.roleID) else {
                        self.outbound(.reply(envelope.id, .init(status: .cancelled)))
                        return
                    }
                }
                self.outbound(.reply(envelope.id, result))
            }
        case .review(let id): waiting[id]?.review()
        case .reply(let id, let result): resolve(id, reply: result.valid ? result : .init(status: .failed))
        case .cancel(let id): desk.cancel(id)
        case .ping: outbound(.pong)
        default: break
        }
    }

    func resolve(_ id: String, reply: TeamResponse) {
        guard let operation = waiting.removeValue(forKey: id) else { return }
        operation.timeout?.cancel()
        operation.continuation.resume(returning: reply)
    }

    private func cancelRequest(_ id: String) {
        guard waiting[id] != nil else { return }
        resolve(id, reply: .init(status: .cancelled))
        outbound(.cancel(id))
    }

    func request(id: String, project: String, role: AgentProfile, question: String,
                 automatic: Bool, review: @escaping () -> Void) async throws -> TeamResponse {
        guard connected, active, project == settings?.project,
              let member = members.first(where: { "lan." + $0.id == role.personID && $0.id != settings?.memberID }),
              member.online, !member.paused,
              let target = member.roles.first(where: { Self.remoteID(member.id, $0.id) == role.id && $0.revision == role.revision })
        else { throw BroError.message("团队未连接、项目不匹配或角色不可用。请刷新团队成员。") }
        guard !automatic || autoConsult else { throw BroError.message("当前项目未开启自动咨询团队，请先点名同事。") }
        guard !automatic || canConsultAutomatically(role) else { throw BroError.message("对方需要明确点名后才能接收问题。") }
        guard TeamCheck.question(question), UUID(uuidString: id) != nil, waiting[id] == nil else {
            throw BroError.message("请单独提交一条不超过 4000 字的子问题。")
        }
        try Task.checkCancellation()
        let message = TeamFrame.ask(id: id, project: project, memberID: member.id, roleID: target.id,
                                    revision: role.revision, question: question)
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(151)) } catch { return }
                    self?.cancelRequest(id)
                }
                waiting[id] = Outgoing(continuation: continuation, review: review, timeout: task)
                guard outbound(message) else { return resolve(id, reply: .init(status: .unavailable)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelRequest(id) }
        }
        try Task.checkCancellation()
        switch result.status {
        case .answered: return result
        case .denied: throw BroError.message("对方没有授权该问题或已拒绝答复。")
        case .unavailable: throw BroError.message("对方已离线、暂停接收或请求过多。")
        case .cancelled: throw BroError.message("咨询已取消、超时或授权已变更。")
        case .failed: throw BroError.message("对方未能生成答复。")
        }
    }
}
