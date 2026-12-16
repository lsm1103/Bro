import Foundation

extension BroDirectory {
    static func alias(_ raw: String?, _ name: String) -> String {
        let suggested = String(name.prefix(20)) + "的布洛"
        guard let raw, TeamCheck.line(raw, max: 24) else { return suggested }
        return raw
    }

    static func person(_ row: TeamMember) -> PeerPerson {
        PeerPerson(id: row.id, name: row.name, broName: alias(row.broName, row.name))
    }

    /// 0.7 的管理员存有完整的离线名册。成员端必须等待通过原公钥验证的主机发送名册，
    /// 不能从同名项目、本机角色或附近的显示名猜联系人身份。
    func migrate() throws {
        guard !migrating, ready, let model, let old = model.team.local, !settings.migrationDone else { return }
        let me = old.identity
        let members = model.team.members
        guard let host = members.first(where: \.isHost), me.isHost || (model.team.connected && host.transfer != nil) else { return }
        guard host.id == (settings.importedOwner ?? host.id), myID == me.memberID else {
            throw BroError.message("原有项目的设备身份不匹配，已保留本机数据。")
        }
        migrating = true
        defer { migrating = false }
        var next = settings
        next.importedOwner = host.id
        for previous in model.team.projects where !next.imported.contains(previous.id) {
            let rows = members.filter { previous.includes($0.id) }.map(Self.person)
            let p = PeerProject(id: previous.id, name: previous.name, ownerID: host.id, members: rows,
                                revision: previous.revision, memberships: previous.memberships)
            guard p.valid, previous.includes(myID), next.links[previous.id] == nil else {
                throw BroError.message("原项目的成员清单不完整，请连接已升级的创建者后再试。")
            }
            let existing = old.preferences(for: previous)
            // 先记录新旧权限范围的对应关系。重复运行时只补齐尚未导入的条目。
            try network.importProject(p)
            next.links[previous.id] = BroProjectLink(name: previous.name, owner: host.id, authority: me.teamID,
                memberships: previous.memberships, policy: existing.policy, autoConsult: existing.autoConsult)
            next.imported.insert(previous.id)
        }
        try edit { $0 = next }
        // 旧主机仅与当年逐台核对过的设备建立私人连接。两个普通项目成员之间仍然只有项目关系。
        for member in members where member.online && member.id != myID && (member.isHost || me.isHost) {
            guard !settings.migratedContacts.contains(member.id), var card = member.transfer,
                  card.person.id == member.id, card.valid else { continue }
            if member.isHost, let address = model.team.channel?.peerAddress?.0 { card.address = address }
            try network.importContact(card)
        }
        try synchronize()
        try closeBridgeIfReady()
    }

    func migratedRoster() {
        guard enabled else { return }
        do { try migrate() }
        catch { self.error = error.localizedDescription }
        objectWillChange.send()
    }

    /// 成功建立新版连接后永久停用旧通道，保留原设置用于恢复。迁移期间旧通道不接受咨询或新配对。
    func closeBridgeIfReady() throws {
        guard let model, let old = model.team.local, let host = settings.importedOwner, !settings.migrationDone else { return }
        let expected = old.identity.isHost ? Set(old.accounts.map(\.id)) : Set([host])
        let finished = expected.filter {
            network.isOnline($0) || network.ledger?.retiredContacts.contains($0) == true
        }
        try edit {
            $0.migratedContacts.formUnion(finished)
            $0.migrationDone = expected.isSubset(of: $0.migratedContacts)
        }
        guard settings.migrationDone else { return }
        closingBridge?.cancel()
        closingBridge = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, self.settings.migrationDone else { return }
            self.model?.team.resetNetwork()
        }
    }

    func protects(_ name: String) -> Bool {
        if project(named: name) != nil { return true }
        if !ready, let model, model.team.storageFailed || !error.isEmpty { return true }
        guard let group = model?.team.project(name) else { return false }
        return !settings.imported.contains(group.id)
    }
}
