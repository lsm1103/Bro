import Foundation

/// 一个请求只有提问者和回答者。成员身份、设备和项目授权在收发两端各自核对。
struct PeerRoute {
    let id: String
    let from: String
    let to: String
    let projectID: String?
    let fromMembership: String
    let toMembership: String
    let automatic: Bool
    let sealed: Bool
    let expires: Date

    init(_ question: PeerQuestion, sealed: Bool) {
        id = question.id
        from = question.from
        to = question.to
        projectID = question.projectID
        fromMembership = question.fromMembership
        toMembership = question.toMembership
        automatic = question.automatic
        self.sealed = sealed
        expires = Date().addingTimeInterval(155)
    }
}

struct PeerPending {
    let route: PeerRoute
    let review: () -> Void
    let continuation: CheckedContinuation<TeamResponse, Never>
}

extension PeerNetwork {
    private func authority(_ route: PeerRoute) -> Bool {
        guard running, route.from != route.to, route.expires > Date(),
              route.from == me.id || route.to == me.id else { return false }
        let other = route.from == me.id ? route.to : route.from
        guard isOnline(other, projectID: route.projectID) else { return false }
        if let id = route.projectID {
            guard let project = projects.first(where: { $0.id == id }),
                  route.sealed == (direct[other]?.scopes != nil) else { return false }
            return project.memberships[route.from] == route.fromMembership &&
                project.memberships[route.to] == route.toMembership
        }
        guard let token = bindingID(other) else { return false }
        return route.fromMembership == token && route.toMembership == token
    }

    private func unused(_ id: String) -> Bool {
        UUID(uuidString: id) != nil && outgoing[id] == nil && incoming[id] == nil &&
        ledger?.recentInquiries.contains(id) == false
    }

    func request(id: String, memberID: String, projectID: String?, question: String,
                 automatic: Bool = false, review: @escaping () -> Void = {}) async throws -> TeamResponse {
        guard unused(id), outgoing.count < 12, memberID != me.id, TeamCheck.question(question) else {
            throw Issue.message("请单独提交一条不超过 4000 字的子问题，重复请求不会重发。")
        }
        let fromKey: String, toKey: String
        if let projectID {
            guard let project = projects.first(where: { $0.id == projectID }),
                  let a = project.memberships[me.id], let b = project.memberships[memberID] else {
                throw Issue.message("只能向同一项目的成员提出项目问题。")
            }
            fromKey = a
            toKey = b
        } else {
            guard let token = bindingID(memberID) else { throw Issue.message("私人提问需要先互相绑定。") }
            fromKey = token
            toKey = token
        }
        guard isOnline(memberID, projectID: projectID), let link = direct[memberID], link.synchronized else {
            throw Issue.message("暂时连不上对方的布洛，请确认双方都在线且网络互通。")
        }
        var message = PeerQuestion(id: id, from: me.id, to: memberID, projectID: projectID,
                                   fromMembership: fromKey, toMembership: toKey, text: question, automatic: automatic)
        let route = PeerRoute(message, sealed: projectID != nil && link.scopes != nil)
        guard authority(route) else { throw Issue.message("本次提问的授权范围已变化。") }
        if route.sealed {
            guard let key = link.publicKey, let cipher,
                  let sealed = try? cipher.seal(Data(question.utf8), route: route, key: key, reply: false)
            else { throw Issue.message("无法核验项目成员的设备，请重新连接后再试。") }
            message.text = ""
            message.encrypted = sealed
        }
        try Task.checkCancellation()
        let result: TeamResponse = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                outgoing[id] = .init(route: route, review: review, continuation: continuation)
                if !link.send(.ask(message)) { resolveQuery(id, .init(status: .unavailable)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelOutgoing(id) }
        }
        try Task.checkCancellation()
        switch result.status {
        case .answered: return result
        case .denied: throw Issue.message("对方尚未开放这部分信息，或暂时不便答复。")
        case .cancelled: throw Issue.message("咨询已取消、授权已变更或等待超时。")
        case .unavailable: throw Issue.message("对方暂时无法接收问题，请稍后再试。")
        case .failed: throw Issue.message("暂时没有收到有效的答复。")
        }
    }

    func receiveQuestion(_ q: PeerQuestion, from source: String) {
        let route = PeerRoute(q, sealed: q.encrypted != nil)
        guard q.from == source, q.to == me.id, authority(route), UUID(uuidString: q.id) != nil else {
            if UUID(uuidString: q.id) != nil { direct[source]?.send(.reply(q.id, .init(status: .denied))) }
            return
        }
        guard unused(q.id), incoming.count < 24, incoming.values.filter({ $0.from == source }).count < 4 else {
            direct[source]?.send(.reply(q.id, .init(status: .unavailable)))
            return
        }
        guard let onInquiry else {
            direct[source]?.send(.reply(q.id, .init(status: .unavailable)))
            return
        }
        let text: String
        if route.sealed {
            guard q.text.isEmpty, let bytes = q.encrypted, (29...24_028).contains(bytes.count),
                  let key = direct[source]?.publicKey, let cipher,
                  let plain = try? cipher.open(bytes, route: route, key: key, reply: false),
                  let value = String(data: plain, encoding: .utf8), TeamCheck.question(value) else {
                direct[source]?.send(.reply(q.id, .init(status: .denied)))
                return
            }
            text = value
        } else {
            guard q.encrypted == nil, TeamCheck.question(q.text) else {
                direct[source]?.send(.reply(q.id, .init(status: .denied)))
                return
            }
            text = q.text
        }
        let project = projects.first { $0.id == q.projectID }
        let sender = project?.members.first { $0.id == q.from } ?? ledger?.links[q.from]?.card.person
        guard let sender else { direct[source]?.send(.reply(q.id, .init(status: .denied))); return }
        do {
            try commit(announce: false) { state in
                if state.recentInquiries.count >= 512 { state.recentInquiries.removeFirst() }
                state.recentInquiries.append(q.id)
            }
        } catch {
            direct[source]?.send(.reply(q.id, .init(status: .failed)))
            return
        }
        incoming[q.id] = route
        let request = TeamInquiry(id: q.id, teamID: q.projectID ?? "", project: project?.name ?? "",
                                  requesterID: sender.id, requesterName: sender.name,
                                  roleID: TeamRole.contactID, question: text)
        onInquiry(request, q.automatic)
    }

    func review(_ id: String) {
        guard let route = incoming[id], authority(route) else { return }
        direct[route.from]?.send(.review(id))
    }

    func respond(_ id: String, _ result: TeamResponse) {
        guard let route = incoming.removeValue(forKey: id) else { return }
        let answer: TeamResponse = authority(route) && result.valid ? result : .init(status: .cancelled)
        if route.sealed {
            guard let key = direct[route.from]?.publicKey, let cipher,
                  let body = try? JSONEncoder().encode(answer),
                  let sealed = try? cipher.seal(body, route: route, key: key, reply: true) else {
                direct[route.from]?.send(.reply(id, .init(status: .cancelled)))
                return
            }
            direct[route.from]?.send(.sealedReply(id, sealed))
            return
        }
        direct[route.from]?.send(.reply(id, answer))
    }

    func receiveReview(_ id: String, from source: String) {
        if let waiting = outgoing[id], waiting.route.to == source, authority(waiting.route) {
            waiting.review()
        }
    }

    func receiveReply(_ id: String, response: TeamResponse, from source: String) {
        guard let waiting = outgoing[id], waiting.route.to == source else { return }
        // 使用加密信封时只允许以普通帧拒绝或取消，不接受普通帧里的答复正文。
        guard authority(waiting.route), response.valid, !waiting.route.sealed || response.status != .answered else {
            resolveQuery(id, .init(status: .cancelled))
            return
        }
        resolveQuery(id, response)
    }

    func receiveSealedReply(_ id: String, encrypted: Data, from source: String) {
        guard let route = outgoing[id]?.route, route.to == source, route.sealed else { return }
        guard (29...150_000).contains(encrypted.count), authority(route),
              let key = direct[source]?.publicKey, let cipher,
              let data = try? cipher.open(encrypted, route: route, key: key, reply: true),
              let answer = try? JSONDecoder().decode(TeamResponse.self, from: data), answer.valid else {
            resolveQuery(id, .init(status: .cancelled))
            return
        }
        resolveQuery(id, answer)
    }

    func receiveCancel(_ id: String, from source: String) {
        if incoming[id]?.from == source { cancelIncoming(id) }
    }

    private func resolveQuery(_ id: String, _ result: TeamResponse) {
        outgoing.removeValue(forKey: id)?.continuation.resume(returning: result)
    }

    private func cancelOutgoing(_ id: String) {
        guard let pending = outgoing.removeValue(forKey: id) else { return }
        direct[pending.route.to]?.send(.cancel(id))
        pending.continuation.resume(returning: .init(status: .cancelled))
    }

    private func cancelIncoming(_ id: String) {
        guard let route = incoming.removeValue(forKey: id) else { return }
        onCancel?(id)
        direct[route.from]?.send(.reply(id, .init(status: .cancelled)))
    }

    private func cancelQueries(where shouldCancel: (PeerRoute) -> Bool) {
        for (id, item) in outgoing where shouldCancel(item.route) { cancelOutgoing(id) }
        for (id, item) in incoming where shouldCancel(item) { cancelIncoming(id) }
    }

    func cancelQueries(via peerID: String) {
        cancelQueries { $0.from == peerID || $0.to == peerID }
    }
    func cancelAllQueries() { cancelQueries { _ in true } }
    func expireQueries(at now: Date) { cancelQueries { $0.expires <= now } }
    func revalidate() { cancelQueries { !authority($0) } }
}
