import Foundation

/// 非创建者之间的项目问题经项目创建人校验和转发。每轮只保存参与方与授权轮次，
/// 转发人不解密问答正文，不写入提问历史。
struct PeerRoute {
    let id: String
    let from: String
    let to: String
    let projectID: String?
    let fromMembership: String
    let toMembership: String
    let automatic: Bool
    let upstream: String
    let downstream: String
    let expires: Date

    init(_ question: PeerQuestion, upstream: String, downstream: String) {
        id = question.id
        from = question.from
        to = question.to
        projectID = question.projectID
        fromMembership = question.fromMembership
        toMembership = question.toMembership
        automatic = question.automatic
        self.upstream = upstream
        self.downstream = downstream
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
        guard running, route.from != route.to, route.expires > Date() else { return false }
        if let id = route.projectID {
            guard let project = projects.first(where: { $0.id == id }),
                  ledger?.trusted(project.ownerID, in: id) == true,
                  ledger?.trusted(route.from, in: id) == true, ledger?.trusted(route.to, in: id) == true,
                  project.memberships[route.from] == route.fromMembership,
                  project.memberships[route.to] == route.toMembership,
                  project.includes(me.id) else { return false }
            if project.ownerID == me.id {
                return route.upstream == route.from && route.downstream == route.to
            }
            if route.to == me.id && route.downstream == me.id && route.upstream == project.ownerID {
                return route.from == route.upstream || relayKey(route.from, via: project.ownerID) != nil
            }
            if route.from == me.id && route.upstream == me.id && route.downstream == project.ownerID {
                return route.to == route.downstream || relayKey(route.to, via: project.ownerID) != nil
            }
            return false
        }
        guard (route.from == me.id || route.to == me.id),
              route.upstream == route.from, route.downstream == route.to,
              let token = bindingID(route.from == me.id ? route.to : route.from) else { return false }
        return route.fromMembership == token && route.toMembership == token
    }

    private func unused(_ id: String) -> Bool {
        UUID(uuidString: id) != nil && outgoing[id] == nil && incoming[id] == nil &&
        forwarded[id] == nil && ledger?.recentInquiries.contains(id) == false
    }

    func request(id: String, memberID: String, projectID: String?, question: String,
                 automatic: Bool = false, review: @escaping () -> Void = {}) async throws -> TeamResponse {
        guard unused(id), outgoing.count < 12, memberID != me.id, TeamCheck.question(question) else {
            throw Issue.message("请单独提交一条不超过 4000 字的子问题，重复请求不会重发。")
        }
        let fromKey: String, toKey: String, next: String
        if let projectID {
            guard let project = projects.first(where: { $0.id == projectID }),
                  let a = project.memberships[me.id], let b = project.memberships[memberID] else {
                throw Issue.message("只能向同一项目的成员提出项目问题。")
            }
            fromKey = a
            toKey = b
            next = project.ownerID == me.id ? memberID : project.ownerID
        } else {
            guard let token = bindingID(memberID) else { throw Issue.message("私人提问需要先互相绑定。") }
            fromKey = token
            toKey = token
            next = memberID
        }
        guard isOnline(memberID, projectID: projectID), let link = direct[next], link.synchronized else {
            throw Issue.message("对方或项目创建者暂时不在线，请稍后重试。")
        }
        var message = PeerQuestion(id: id, from: me.id, to: memberID, projectID: projectID,
                                   fromMembership: fromKey, toMembership: toKey, text: question, automatic: automatic)
        let route = PeerRoute(message, upstream: me.id, downstream: next)
        guard authority(route) else { throw Issue.message("本次提问的授权范围已变化。") }
        if next != memberID {
            guard let key = relayKey(memberID, via: next), let cipher,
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
        let route = PeerRoute(q, upstream: source, downstream: q.to)
        guard authority(route), UUID(uuidString: q.id) != nil else {
            if UUID(uuidString: q.id) != nil { direct[source]?.send(.reply(q.id, .init(status: .denied))) }
            return
        }
        guard unused(q.id), incoming.count + forwarded.count < 24,
              incoming.values.filter({ $0.from == q.from }).count + forwarded.values.filter({ $0.from == q.from }).count < 4 else {
            direct[source]?.send(.reply(q.id, .init(status: .unavailable)))
            return
        }
        if q.to != me.id {
            guard q.text.isEmpty, let bytes = q.encrypted, (29...24_028).contains(bytes.count) else {
                direct[source]?.send(.reply(q.id, .init(status: .denied)))
                return
            }
            guard let target = direct[q.to], target.synchronized else {
                direct[source]?.send(.reply(q.id, .init(status: .unavailable)))
                return
            }
            forwarded[q.id] = route
            if !target.send(.ask(q)) { cancelForwarded(q.id) }
            return
        }
        guard let onInquiry else {
            direct[source]?.send(.reply(q.id, .init(status: .unavailable)))
            return
        }
        let text: String
        if source != q.from {
            guard q.text.isEmpty, let bytes = q.encrypted, (29...24_028).contains(bytes.count),
                  let key = relayKey(q.from, via: source), let cipher,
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
        direct[route.upstream]?.send(.review(id))
    }

    func respond(_ id: String, _ result: TeamResponse) {
        guard let route = incoming.removeValue(forKey: id) else { return }
        let answer: TeamResponse = authority(route) && result.valid ? result : .init(status: .cancelled)
        if route.upstream != route.from {
            guard let key = relayKey(route.from, via: route.upstream), let cipher,
                  let body = try? JSONEncoder().encode(answer),
                  let sealed = try? cipher.seal(body, route: route, key: key, reply: true) else {
                direct[route.upstream]?.send(.reply(id, .init(status: .cancelled)))
                return
            }
            direct[route.upstream]?.send(.sealedReply(id, sealed))
            return
        }
        direct[route.upstream]?.send(.reply(id, answer))
    }

    func receiveReview(_ id: String, from source: String) {
        if let waiting = outgoing[id], waiting.route.downstream == source, authority(waiting.route) {
            waiting.review()
        } else if let route = forwarded[id], route.downstream == source, authority(route) {
            direct[route.upstream]?.send(.review(id))
        }
    }

    func receiveReply(_ id: String, response: TeamResponse, from source: String) {
        // 转发链路只允许明文的断开、拒绝等状态信号，绝不接受创建者代写的答案。
        let signal: TeamResponse = response.status == .answered ? .init(status: .cancelled) : .init(status: response.status)
        if let waiting = outgoing[id], waiting.route.downstream == source {
            let result = waiting.route.to == source ? response : signal
            resolveQuery(id, authority(waiting.route) && result.valid ? result : .init(status: .cancelled))
        } else if let route = forwarded[id], route.downstream == source {
            forwarded[id] = nil
            direct[route.upstream]?.send(.reply(id, authority(route) ? signal : .init(status: .cancelled)))
        }
    }

    func receiveSealedReply(_ id: String, encrypted: Data, from source: String) {
        let validSize = (29...150_000).contains(encrypted.count)
        if let waiting = outgoing[id], waiting.route.downstream == source, waiting.route.to != source {
            let route = waiting.route
            guard validSize, authority(route), let key = relayKey(route.to, via: source), let cipher,
                  let data = try? cipher.open(encrypted, route: route, key: key, reply: true),
                  let answer = try? JSONDecoder().decode(TeamResponse.self, from: data), answer.valid else {
                resolveQuery(id, .init(status: .cancelled))
                return
            }
            resolveQuery(id, answer)
        } else if let route = forwarded[id], route.downstream == source {
            forwarded[id] = nil
            if validSize && authority(route) {
                direct[route.upstream]?.send(.sealedReply(id, encrypted))
            } else {
                direct[route.upstream]?.send(.reply(id, .init(status: .cancelled)))
            }
        }
    }

    func receiveCancel(_ id: String, from source: String) {
        if incoming[id]?.upstream == source { cancelIncoming(id) }
        if forwarded[id]?.upstream == source { cancelForwarded(id) }
    }

    private func resolveQuery(_ id: String, _ result: TeamResponse) {
        outgoing.removeValue(forKey: id)?.continuation.resume(returning: result)
    }

    private func cancelOutgoing(_ id: String) {
        guard let pending = outgoing.removeValue(forKey: id) else { return }
        direct[pending.route.downstream]?.send(.cancel(id))
        pending.continuation.resume(returning: .init(status: .cancelled))
    }

    private func cancelIncoming(_ id: String) {
        guard let route = incoming.removeValue(forKey: id) else { return }
        onCancel?(id)
        direct[route.upstream]?.send(.reply(id, .init(status: .cancelled)))
    }

    private func cancelForwarded(_ id: String) {
        guard let route = forwarded.removeValue(forKey: id) else { return }
        direct[route.downstream]?.send(.cancel(id))
        direct[route.upstream]?.send(.reply(id, .init(status: .cancelled)))
    }

    private func cancelQueries(where shouldCancel: (PeerRoute) -> Bool) {
        for (id, item) in outgoing where shouldCancel(item.route) { cancelOutgoing(id) }
        for (id, item) in incoming where shouldCancel(item) { cancelIncoming(id) }
        for (id, item) in forwarded where shouldCancel(item) { cancelForwarded(id) }
    }

    func cancelQueries(via peerID: String) {
        cancelQueries { $0.upstream == peerID || $0.downstream == peerID }
    }
    func cancelAllQueries() { cancelQueries { _ in true } }
    func expireQueries(at now: Date) { cancelQueries { $0.expires <= now } }
    func revalidate() { cancelQueries { !authority($0) } }
}
