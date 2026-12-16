import Foundation

extension PeerNetwork {
    func publishDirectories() {
        for link in Array(direct.values) { sendDirectory(to: link) }
    }

    func sendDirectory(to link: PeerConnection) {
        guard let ledger, let id = link.personID, direct[id] === link, let cipher else { return }
        // 每条连接只带对方已加入、且我本人创建的项目。由别人托管的项目绝不继续向外传。
        let owned = projects.filter { $0.ownerID == me.id && $0.includes(id) && ledger.trusted(id, in: $0.id) }
        let participants = Set(owned.flatMap { $0.members.map(\.id) })
        let online = participants.filter { $0 == me.id || (direct[$0]?.synchronized == true && !ledger.reserved($0)) }
        var keys = [me.id: cipher.publicKey]
        for member in online where member != id && member != me.id {
            keys[member] = direct[member]?.publicKey
        }
        let local = ledger.invitations.filter { $0.person.id == id }
        let decisions = ledger.decisions.filter { item in local.contains { $0.incoming && $0.id == item.key } }
        let offers = local.filter { !$0.incoming }.map { PeerOffer(id: $0.id, projectID: $0.projectID, name: $0.project) }
        let departures = ledger.departures.filter { $0.ownerID == id }
        let receipt = UUID().uuidString
        link.receipt = receipt
        link.send(.directory(.init(receipt: receipt, person: me, bindingID: ledger.links[id]?.bindingID,
                                  projects: owned, online: online, offers: offers, decisions: decisions,
                                  departures: departures, keys: keys)))
    }

    func apply(_ update: PeerDirectory, from id: String, on link: PeerConnection) throws {
        let denied = Issue.message("成员同步信息已失效，请重新连接。")
        guard update.person.id == id, update.person.valid, UUID(uuidString: update.receipt) != nil,
              let peerKey = update.keys[id], peerKey.pin == link.remote?.pin,
              link.publicKey.map({ $0 == peerKey }) ?? peerKey.valid(for: id),
              update.keys.count <= 49,
              Set(update.keys.keys).subtracting([id]).isSubset(of: update.online),
              update.projects.count <= Store.projectLimit,
              Set(update.projects.map(\.id)).count == update.projects.count,
              update.projects.allSatisfy({ $0.valid && $0.ownerID == id && $0.includes(me.id) }),
              update.online.isSubset(of: Set(update.projects.flatMap(\.memberIDs))),
              update.offers.count <= Store.invitationLimit,
              Set(update.offers.map(\.id)).count == update.offers.count,
              Set(update.offers.map(\.projectID)).count == update.offers.count,
              update.offers.allSatisfy({ offer in
                  UUID(uuidString: offer.id) != nil && UUID(uuidString: offer.projectID) != nil &&
                  TeamCheck.line(offer.name, max: 48)
              }),
              update.decisions.count <= Store.invitationLimit,
              update.decisions.allSatisfy({ UUID(uuidString: $0.key) != nil && ($0.value.isEmpty || UUID(uuidString: $0.value) != nil) }),
              update.departures.count <= Store.projectLimit else { throw denied }

        var trustedKeys = [String: PeerEnvelopeKey]()
        let modified = try commit(announce: false) { state in
            guard state.links[id] != nil else { throw denied }
            if let local = state.links[id]?.bindingID, local != update.bindingID {
                state.unbind(id)
            }
            let contact = state.links[id]?.bindingID != nil
            state.updatePerson(update.person)
            for departure in update.departures where departure.ownerID == me.id {
                guard state.trusted(id, in: departure.projectID),
                      let i = state.projects.firstIndex(where: { $0.id == departure.projectID && $0.ownerID == me.id }),
                      state.projects[i].memberships[id] == departure.membership else { continue }
                state.projects[i].remove(id)
            }
            if contact {
                for (token, consent) in update.decisions {
                    guard let invite = state.invitations.first(where: { !$0.incoming && $0.person.id == id && $0.id == token }),
                          let index = state.projects.firstIndex(where: { $0.id == invite.projectID && $0.ownerID == me.id }) else { continue }
                    state.invitations.removeAll { $0.id == token }
                    guard !consent.isEmpty, !state.projects[index].includes(id),
                          state.projects[index].members.count < Store.memberLimit else { continue }
                    state.projects[index].members.append(update.person)
                    state.projects[index].memberships[id] = Self.membership(for: invite, consent: consent, owner: me.id, member: id)
                    state.projects[index].revision = UUID().uuidString
                }
            }

            let received = Dictionary(uniqueKeysWithValues: update.projects.map { ($0.id, $0) })
            state.departures.removeAll { $0.ownerID == id && received[$0.projectID]?.memberships[me.id] != $0.membership }
            // 对于已退出或被移除的项目，旧目录和重复的确认都不能把人重新拉进来。
            for current in state.projects where current.ownerID == id && state.trusted(id, in: current.id) {
                guard let replacement = received[current.id], replacement.name == current.name,
                      replacement.memberships[me.id] == current.memberships[me.id] else {
                    state.retire(current.id)
                    continue
                }
            }
            for project in update.projects where state.trusted(id, in: project.id) {
                if let index = state.projects.firstIndex(where: { $0.id == project.id }) {
                    guard state.projects[index].ownerID == id, state.projects[index].name == project.name else { throw denied }
                    state.projects[index] = project
                } else if contact, state.projects.count < Store.projectLimit,
                          let invite = state.invitations.first(where: {
                              $0.incoming && $0.person.id == id && $0.projectID == project.id && $0.project == project.name
                          }), let accepted = state.decisions[invite.id], !accepted.isEmpty,
                          project.memberships[me.id] == Self.membership(for: invite, consent: accepted, owner: id, member: me.id) {
                    state.projects.append(project)
                    state.decisions[invite.id] = nil
                    state.invitations.removeAll { $0.id == invite.id }
                }
            }

            // 只接收自己已经加入的项目里的成员公钥。与已核验的私人联系人或历史指纹冲突时拒绝转发。
            let shared = Set(state.projects.filter { $0.ownerID == id && state.trusted(id, in: $0.id) }.flatMap(\.memberIDs))
            for (member, key) in update.keys where member != me.id && member != id && shared.contains(member) {
                let scope = id + "." + member
                let pin = key.pin
                guard (link.relayKeys[member] == key || key.valid(for: member)),
                      state.links[member].map({ $0.card.pin == pin }) ?? true,
                      state.relayPins?[scope].map({ $0 == pin }) ?? true else {
                    issue = "有项目成员的设备身份发生变化，已暂停与该成员的转发问答。"
                    continue
                }
                if state.relayPins == nil { state.relayPins = [:] }
                state.relayPins?[scope] = pin
                trustedKeys[member] = key
            }

            guard contact else { return }
            for old in state.invitations where old.incoming && old.person.id == id {
                if !update.offers.contains(where: { $0.id == old.id && $0.projectID == old.projectID && $0.name == old.project }) {
                    state.decisions[old.id] = nil
                    state.invitations.removeAll { $0.id == old.id }
                }
            }
            for offer in update.offers {
                guard state.invitations.count < Store.invitationLimit,
                      !state.invitations.contains(where: { $0.id == offer.id || $0.projectID == offer.projectID }),
                      !state.projects.contains(where: { $0.id == offer.projectID }) else { continue }
                state.invitations.append(PeerInvitation(id: offer.id, projectID: offer.projectID, project: offer.name,
                                                        person: update.person, incoming: true))
            }
        }

        let first = !link.synchronized
        link.publicKey = peerKey
        link.synchronized = true
        if first && link.incoming {
            // 双方同时重启，对端可能先反连成功。无需让连向旧端口、尚未完成挑战的请求继续等待超时。
            for stale in Array(sessions.values) where !stale.incoming && !stale.pairing &&
                stale.personID == id && stale.signature == nil {
                stale.channel.close()
            }
        }
        let presence = link.relayKeys != trustedKeys
        link.relayKeys = trustedKeys
        guard link.send(.delivered(update.receipt)) else { return }
        if modified || first || presence { revalidate() }
        if modified || first {
            updateNearby()
            publishDirectories()
        }
        if modified || first || presence { changed() }
    }
}
