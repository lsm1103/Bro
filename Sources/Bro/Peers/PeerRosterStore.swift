import Foundation

extension PeerLedger {
    /// 0.8.0 已见过的设备指纹可以继续使用。仅有名字、附近通告或旧团队编号都不够。
    func acceptsLegacyPeer(_ id: String, pin: String) -> Bool {
        guard me.id != id, self.pin != pin, links[id].map({ $0.card.pin == pin }) ?? true else { return false }
        return projects.contains { project in
            project.includes(id) && project.includes(me.id) && project.ownerID != id && project.ownerID != me.id &&
            rosters?[project.id] == nil && trusted(project.ownerID, in: project.id) && trusted(id, in: project.id) &&
            relayPins?[project.ownerID + "." + id] == pin
        }
    }

    func canTalk(to id: String, in project: PeerProject) -> Bool {
        guard id != me.id, project.includes(me.id), project.includes(id), let link = links[id],
              trusted(project.ownerID, in: project.id), trusted(id, in: project.id) else { return false }
        if project.ownerID == me.id || project.ownerID == id { return true }
        guard let record = rosters?[project.id]?.body else {
            return relayPins?[project.ownerID + "." + id] == link.card.pin
        }
        return record.project.memberships[id] == project.memberships[id] &&
            record.project.memberships[me.id] == project.memberships[me.id] &&
            record.cards[me.id]?.pin == pin && record.cards[id]?.pin == link.card.pin &&
            relayPins?[project.ownerID + "." + id] == link.card.pin
    }

    /// 名单和本机修改在同一次写入中提交。代数只随内容变化，不随重启、时间或在线状态变化。
    mutating func sealChanges(since previous: Self, identity: LANIdentity) throws {
        for old in previous.projects where old.ownerID == me.id {
            if let updated = projects.first(where: { $0.id == old.id }) {
                for (member, token) in old.memberships where updated.memberships[member] != token {
                    try signNotice(.remove, member: member, in: old, identity: identity)
                }
            } else {
                try signNotice(.stop, member: me.id, in: old, identity: identity)
            }
        }
        for project in projects where project.ownerID == me.id {
            let prior = rosters?[project.id]?.body
            var cards = [String: PeerCard]()
            for person in project.members where person.id != me.id && trusted(person.id, in: project.id) {
                guard var card = links[person.id]?.card else { continue }
                card.person = person
                cards[person.id] = card
            }
            if prior?.project == project && prior?.cards == cards { continue }
            let number = prior?.generation ?? 0
            guard number < UInt64.max else { throw BroError.message("项目名单版本异常，已暂停修改。") }
            let record = PeerRoster(project: project, generation: number + 1, cards: cards)
            guard record.valid else { throw BroError.message("请重新核对项目成员的设备身份。") }
            if rosters == nil { rosters = [:] }
            rosters?[project.id] = try PeerSigned(record, by: identity)
        }
        // 退出事件在名单仍含原轮次时保留，防止离线创建者的较新名单复活这份授权。
        for (id, item) in revocations ?? [:] where item.pending.isEmpty {
            let body = item.notice.body
            if rosters?[body.projectID].map({ body.applies(to: $0.body.project) }) != true {
                revocations?[id] = nil
            }
        }
    }

    mutating func signNotice(_ kind: PeerRevocation.Kind, member: String, in project: PeerProject,
                             identity: LANIdentity) throws {
        guard let token = project.memberships[member] else { throw BroError.message("成员资料已经变更。") }
        let notice = PeerRevocation(kind: kind, projectID: project.id, ownerID: project.ownerID,
                                    memberID: member, membership: token)
        guard notice.signer == me.id, notice.applies(to: project) else { throw BroError.message("无权更改项目名单。") }
        distribute(try PeerSigned(notice, by: identity), among: project, except: me.id)
    }

    private mutating func distribute(_ note: PeerSigned<PeerRevocation>, among project: PeerProject, except source: String) {
        let people = project.memberIDs.subtracting([me.id, source, note.body.signer]).filter {
            links[$0] != nil && trusted($0, in: project.id)
        }
        if revocations == nil { revocations = [:] }
        revocations?[note.body.id] = PeerDelivery(notice: note, pending: people)
    }

    mutating func acceptNotice(_ signed: PeerSigned<PeerRevocation>, from source: String) {
        let note = signed.body
        guard let index = projects.firstIndex(where: { $0.id == note.projectID }),
              note.applies(to: projects[index]), note.signer != me.id,
              let signingPin = links[note.signer]?.card.pin,
              canTalk(to: note.signer, in: projects[index]), signed.verified(by: signingPin) else { return }
        let old = projects[index]
        distribute(signed, among: old, except: source)
        if note.memberID == me.id || note.kind == .stop {
            retire(old.id)
        } else {
            projects[index].remove(note.memberID)
            awaitingMigration[old.id]?.remove(note.memberID)
        }
    }

    /// 只合并自己已经加入的项目。新项目必须由创建者发出邀请并经过本机确认。
    /// 新成员若先于创建者遇见离线同事，可在已核验的连接上出示同一份签名。
    @discardableResult
    mutating func merge(_ signed: PeerSigned<PeerRoster>, from source: String, sourcePin: String) -> Bool {
        let record = signed.body, project = record.project
        let owner = project.ownerID
        guard owner != me.id, project.includes(me.id), project.includes(source),
              let ownerPin = links[owner]?.card.pin, trusted(owner, in: project.id),
              source == owner ? ownerPin == sourcePin : record.cards[source]?.pin == sourcePin,
              record.cards[me.id]?.pin == pin, record.valid else { return false }
        let localIndex = projects.firstIndex { $0.id == project.id }
        var consent: PeerInvitation?
        if let localIndex {
            let old = projects[localIndex]
            guard old.ownerID == owner, old.name == project.name, old.memberships[me.id] == project.memberships[me.id],
                  old.memberships[owner] == project.memberships[owner] else { return false }
            if let existing = rosters?[project.id] {
                guard record.generation > existing.body.generation else { return signed == existing }
            }
        } else {
            guard source == owner, links[owner]?.bindingID != nil, projects.count < Self.projectLimit,
                  let offer = invitations.first(where: { $0.incoming && $0.person.id == owner &&
                      $0.projectID == project.id && $0.project == project.name }),
                  let token = decisions[offer.id], !token.isEmpty,
                  project.memberships[me.id] == PeerNetwork.membership(for: offer, consent: token, owner: owner, member: me.id)
            else { return false }
            consent = offer
        }
        guard signed.verified(by: ownerPin) else { return false }
        var effective = project
        for (id, delivery) in revocations ?? [:] where delivery.notice.body.applies(to: project) {
            let note = delivery.notice.body
            guard note.memberID != me.id, note.kind != .stop else { return false }
            effective.remove(note.memberID)
            let others = project.memberIDs.subtracting([me.id, note.memberID, note.signer])
            revocations?[id]?.pending.formUnion(others)
        }
        var matches = true
        for (id, card) in record.cards where id != me.id && effective.includes(id) {
            let scope = owner + "." + id
            guard card.pin != pin, card.pin != ownerPin,
                  links[id].map({ $0.card.pin == card.pin }) ?? true,
                  relayPins?[scope].map({ $0 == card.pin }) ?? true else {
                // 对姓名或编号相同但密钥变更的成员，继续同步其他人的撤销，单独禁止向其发问。
                matches = false
                continue
            }
            if relayPins == nil { relayPins = [:] }
            relayPins?[scope] = card.pin
            if links[id] == nil { links[id] = PeerLink(card: card, bindingID: nil) }
        }
        if let localIndex { projects[localIndex] = effective }
        else if let consent {
            projects.append(effective)
            decisions[consent.id] = nil
            invitations.removeAll { $0.id == consent.id }
        }
        if rosters == nil { rosters = [:] }
        rosters?[project.id] = signed
        return matches
    }

    func introduction(to peer: String, pin: String) -> PeerSigned<PeerRoster>? {
        guard links[peer]?.bindingID == nil, links[peer]?.card.pin == pin else { return nil }
        for project in projects where project.ownerID != me.id && project.ownerID != peer && canTalk(to: peer, in: project) {
            if let record = rosters?[project.id] { return record }
        }
        return nil
    }

    func mesh(for peer: String, known: [String: UInt64]) -> PeerMesh {
        var result = PeerMesh()
        for project in projects where canTalk(to: peer, in: project) {
            result.scopes[project.id] = PeerScope(project, sender: me.id, recipient: peer)
            if result.rosters.count < PeerMesh.rosterBatch, project.ownerID != peer, let signed = rosters?[project.id],
               signed.body.generation > known[project.id, default: 0] {
                result.rosters.append(signed)
            }
        }
        // 名单可能分批送达。仍列有退出者的旧名单必须随附该次退出，即使对端已确认先前一批。
        var ids = Set<String>()
        for delivery in (revocations ?? [:]).values where delivery.pending.contains(peer) {
            result.notices.append(delivery.notice)
            ids.insert(delivery.notice.body.id)
            if result.notices.count == PeerMesh.batch { break }
        }
        for delivery in (revocations ?? [:]).values where !ids.contains(delivery.notice.body.id) {
            if result.rosters.contains(where: { delivery.notice.body.applies(to: $0.body.project) }) {
                result.notices.append(delivery.notice)
            }
        }
        return result
    }
}
