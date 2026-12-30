import { isDeepStrictEqual } from "node:util";
import { check, id, uuid, token, statement, verify } from "./identity.js";
import { isIPv4 } from "node:net";
export const line = (s, n = 24) =>
  typeof s === "string" &&
  s.trim() === s &&
  s.length > 0 &&
  [...s].length <= n &&
  !/[\p{Cc}\u2028\u2029]/u.test(s);
export const person = (p) => uuid(p.id) && line(p.name) && line(p.broName);
export const validCard = (c) =>
  person(c.person) &&
  /^[a-f0-9]{64}$/.test(c.pin) &&
  isIPv4(c.address) &&
  Number.isInteger(c.port) &&
  c.port > 0 &&
  c.port <= 65535;
const join = (i, consent, owner, member) =>
  token(["bro-join-8", i.projectID, owner, member, i.id, consent].join("\n"));
const drop = (p, m) => {
  delete p.memberships[m];
  p.members = p.members.filter((v) => v.id !== m);
  p.revision = id();
};
export const fresh = () => ({
  me: { id: id(), name: "", broName: "" },
  links: {},
  projects: [],
  invites: [],
  notices: [],
  rosters: {},
  recent: [],
  visible: false,
  running: true,
});
export class Ledger {
  constructor(state, identity, save) {
    this.s = state;
    this.identity = identity;
    this.save = save;
  }
  get me() {
    return this.s.me;
  }
  project(pid) {
    return this.s.projects.find((p) => p.id === pid);
  }
  common(m) {
    return this.s.projects.filter((p) => uuid(m) && p.memberships[m]);
  }
  reserved(m, pid) {
    return this.common(m).some(
      (p) =>
        (!pid || pid === p.id) && this.s.awaitingMigration?.[p.id]?.includes(m),
    );
  }
  uses(m) {
    return !!(
      this.s.links[m]?.bindingID ||
      this.common(m).length ||
      this.s.notices.some((n) => n.pending.includes(m))
    );
  }
  create(name) {
    check(
      line(name, 48) &&
        this.s.projects.length < 64 &&
        !this.s.projects.some((p) => (p.alias || p.name) === name),
      "项目名重复或无效",
    );
    const p = {
      id: id(),
      name,
      ownerID: this.me.id,
      members: [this.me],
      revision: id(),
      memberships: { [this.me.id]: id() },
    };
    this.s.projects.push(p);
    this.changed();
    return p;
  }
  invite(pid, m) {
    const p = this.project(pid);
    check(
      p?.ownerID === this.me.id &&
        this.s.links[m]?.bindingID &&
        !p.memberships[m] &&
        p.members.length < 16 &&
        this.s.invites.length < 128 &&
        !this.s.invites.some((i) => i.member === m && i.projectID === pid),
      "无法邀请该成员",
    );
    this.s.invites.push({
      member: m,
      id: id(),
      projectID: pid,
      name: p.name,
      incoming: false,
    });
    this.changed();
  }
  decide(iid, op) {
    const i = this.s.invites.find((i) => i.id === iid);
    check(i && i.incoming === (op !== "withdraw") && i.consent === undefined);
    if (op === "withdraw") this.s.invites.splice(this.s.invites.indexOf(i), 1);
    else if (op === "accept") {
      i.consent = id();
      i.acceptedAt = Date.now() / 1000;
    } else i.consent = "";
    this.changed();
  }
  unbind(m) {
    delete this.s.links[m].bindingID;
    this.s.invites = this.s.invites.filter((i) => i.member !== m);
  }
  retire(pid) {
    this.s.projects = this.s.projects.filter((p) => p.id !== pid);
    delete this.s.rosters[pid];
    if (this.s.joinedAt) delete this.s.joinedAt[pid];
    if (this.s.awaitingMigration) delete this.s.awaitingMigration[pid];
    this.s.invites = this.s.invites.filter((i) => i.projectID !== pid);
  }
  remove(pid, m) {
    const p = this.project(pid),
      me = this.me.id;
    check(p && uuid(m) && p.memberships[m] && (m === me || me === p.ownerID));
    const body = {
      kind: m === p.ownerID ? "stop" : m === me ? "leave" : "remove",
      projectID: pid,
      ownerID: p.ownerID,
      memberID: m,
      membership: p.memberships[m],
    };
    this.notice(this.identity.signed(body), me);
    this.changed();
  }
  notice(n, source) {
    const b = n.body,
      p = this.project(b.projectID),
      m = b.memberID;
    if (
      !p ||
      !uuid(m) ||
      !uuid(b.membership) ||
      p.ownerID !== b.ownerID ||
      p.memberships[m] !== b.membership
    )
      return;
    check(
      !b.project &&
        ["leave", "remove", "stop"].includes(b.kind) &&
        (b.kind === "stop") === (m === b.ownerID),
    );
    const signer = b.kind === "leave" ? m : p.ownerID;
    verify(
      n.key,
      n.signature,
      statement(b),
      signer === this.me.id ? this.identity.pin : this.s.links[signer].card.pin,
    );
    this.s.notices.push({
      notice: n,
      pending: p.members
        .map((a) => a.id)
        .filter((a) => a !== source && a !== this.me.id),
    });
    if (m === this.me.id || b.kind === "stop") this.retire(p.id);
    else {
      drop(p, m);
      const waiting = this.s.awaitingMigration?.[p.id];
      if (waiting)
        this.s.awaitingMigration[p.id] = waiting.filter((id) => id !== m);
    }
  }
  seal() {
    for (const project of this.s.projects.filter(
      (p) => p.ownerID === this.me.id,
    )) {
      const cards = {};
      for (const member of project.members)
        if (member.id !== this.me.id && !this.reserved(member.id, project.id))
          cards[member.id] = {
            ...this.s.links[member.id].card,
            person: member,
          };
      const prev = this.s.rosters[project.id]?.body;
      if (
        prev &&
        isDeepStrictEqual(prev.project, project) &&
        isDeepStrictEqual(prev.cards, cards)
      )
        continue;
      this.s.rosters[project.id] = this.identity.signed({
        project,
        cards,
        generation: (prev?.generation || 0) + 1,
      });
    }
  }
  merge(n, source, sourcePin) {
    const { project: p, cards, generation: g } = n.body,
      me = this.me.id,
      old = this.project(p.id);
    // 离线退出后，创建者首次重连时仍可能发来旧名单。只忽略已签名退出的那次成员资格，
    // 让当前连接继续投递退出通知，下一次邀请仍须重新确认。
    if (
      !old &&
      this.s.notices.some(
        ({ notice: { body: b } }) =>
          b.kind === "leave" &&
          b.memberID === me &&
          b.projectID === p.id &&
          b.ownerID === p.ownerID &&
          b.membership === p.memberships?.[me],
      )
    )
      return;
    let acceptedAt;
    if (old && this.s.rosters[p.id]?.body.generation >= g) return;
    check(
      uuid(p.id) &&
        uuid(p.revision) &&
        uuid(p.ownerID) &&
        line(p.name, 48) &&
        Number.isSafeInteger(g) &&
        g > 0 &&
        p.members.length <= 16 &&
        p.members.length === Object.keys(p.memberships).length &&
        new Set(p.members.map((a) => a.id)).size === p.members.length &&
        p.members.every((a) => person(a) && uuid(p.memberships[a.id])) &&
        p.memberships[p.ownerID] &&
        p.memberships[me] &&
        p.ownerID !== me,
    );
    const owner = this.s.links[p.ownerID];
    check(
      owner &&
        cards[me]?.pin === this.identity.pin &&
        p.memberships[source] &&
        (source === p.ownerID ? owner.card.pin : cards[source]?.pin) ===
          sourcePin,
    );
    verify(n.key, n.signature, statement(n.body), owner.card.pin);
    if (old)
      check(
        old.ownerID === p.ownerID &&
          old.name === p.name &&
          p.memberships[me] === old.memberships[me] &&
          p.memberships[p.ownerID] === old.memberships[p.ownerID],
      );
    else {
      const i = this.s.invites.find(
        (i) =>
          i.incoming &&
          i.member === source &&
          i.projectID === p.id &&
          i.name === p.name,
      );
      check(
        owner.bindingID &&
          source === p.ownerID &&
          i?.consent &&
          join(i, i.consent, source, me) === p.memberships[me] &&
          this.s.projects.length < 64,
      );
      acceptedAt = i.acceptedAt;
    }
    const pins = new Set([owner.card.pin]);
    for (const [m, c] of Object.entries(cards)) {
      check(
        validCard(c) &&
          !this.reserved(m) &&
          m === c.person.id &&
          p.memberships[m] &&
          !pins.has(c.pin) &&
          (!this.s.links[m] || this.s.links[m].card.pin === c.pin),
      );
      pins.add(c.pin);
    }
    const copy = structuredClone(p);
    delete copy.alias;
    if (old?.alias) copy.alias = old.alias;
    else if (
      (!old && this.reservedNames?.().includes(p.name)) ||
      this.s.projects.some(
        (a) => a.id !== p.id && (a.alias || a.name) === p.name,
      )
    ) {
      const taken = new Set([
        ...(this.reservedNames?.() || []),
        ...this.s.projects.map((a) => a.alias || a.name),
      ]);
      let counter = 1;
      do {
        copy.alias =
          [...p.name].slice(0, 32).join("") +
          " · " +
          p.id.slice(0, 8) +
          (counter === 1 ? "" : "-" + counter);
        counter++;
      } while (taken.has(copy.alias));
    }
    for (const [m, c] of Object.entries(cards))
      if (m !== me) this.s.links[m] ??= { card: structuredClone(c) };
    for (const {
      notice: { body: b },
    } of this.s.notices)
      if (b.projectID === p.id && copy.memberships[b.memberID] === b.membership)
        drop(copy, b.memberID);
    this.s.rosters[p.id] = n;
    if (old) this.s.projects[this.s.projects.indexOf(old)] = copy;
    else {
      if (acceptedAt) (this.s.joinedAt ??= {})[p.id] = acceptedAt;
      this.s.projects.push(copy);
      this.s.invites = this.s.invites.filter((i) => i.projectID !== p.id);
    }
  }
  directory(link) {
    const m = link.member,
      me = this.me.id,
      offers = [],
      decisions = {},
      scopes = {},
      rosters = [],
      notices = [];
    for (const i of this.s.invites.filter((i) => i.member === m)) {
      if (!i.incoming)
        offers.push({ id: i.id, name: i.name, projectID: i.projectID });
      else if (i.consent !== undefined) decisions[i.id] = i.consent;
    }
    for (const p of this.common(m)) {
      if (this.reserved(m, p.id)) continue;
      scopes[p.id] = { sender: p.memberships[me], recipient: p.memberships[m] };
      const n = this.s.rosters[p.id];
      if (
        n &&
        p.ownerID !== m &&
        n.body.generation > (link.known[p.id] || 0) &&
        rosters.length < 8
      )
        rosters.push(n);
    }
    for (const item of this.s.notices)
      if (item.pending.includes(m) && notices.length < 64)
        notices.push(item.notice);
    // 转交仍包含退出成员的旧名单时，必须随附对应轮次的签名撤销。
    for (const { notice } of this.s.notices) {
      const b = notice.body;
      if (
        !notices.includes(notice) &&
        rosters.some(
          (r) =>
            r.body.project.id === b.projectID &&
            r.body.project.memberships[b.memberID] === b.membership,
        )
      )
        notices.push(notice);
    }
    return {
      delayed: true,
      acceptsDocuments:
        !!this.s.links[m].bindingID && !!this.acceptsDocuments?.(),
      receipt: id(),
      person: this.me,
      bindingID: this.s.links[m].bindingID,
      projects: [],
      online: [],
      offers,
      decisions,
      departures: [],
      keys: { [me]: this.identity.envelope },
      mesh: { scopes, rosters, notices },
    };
  }
  apply(d, m) {
    const me = this.me.id,
      l = this.s.links[m];
    check(
      uuid(d.receipt) &&
        person(d.person) &&
        d.person.id === m &&
        d.mesh &&
        d.mesh.rosters.length <= 64 &&
        d.mesh.notices.length <= 192 &&
        d.offers.length <= 128,
    );
    if (l.bindingID !== d.bindingID) this.unbind(m);
    l.card.person = d.person;
    for (const p of this.common(m)) {
      const index = p.members.findIndex((a) => a.id === m);
      if (index >= 0) p.members[index] = d.person;
    }
    for (const n of d.mesh.notices) this.notice(n, m);
    for (const p of this.common(m))
      if (
        p.ownerID === m &&
        (d.mesh.scopes[p.id]?.recipient !== p.memberships[me] ||
          d.mesh.scopes[p.id]?.sender !== p.memberships[m])
      )
        this.retire(p.id);
    for (const n of d.mesh.rosters) this.merge(n, m, l.card.pin);
    for (const n of d.mesh.notices)
      if (n.body.kind === "leave") this.notice(n, m);
    if (!l.bindingID) return;
    for (const i of this.s.invites.filter((i) => i.member === m)) {
      const p = this.project(i.projectID),
        consent = d.decisions[i.id];
      if (i.incoming) {
        if (
          i.consent &&
          d.mesh.scopes[i.projectID]?.recipient === join(i, i.consent, m, me)
        )
          continue;
        if (
          d.offers.some(
            (a) =>
              a.id === i.id && a.name === i.name && a.projectID === i.projectID,
          )
        )
          continue;
      } else {
        if (consent === undefined) continue;
        check(consent === "" || uuid(consent));
        if (
          consent &&
          p?.ownerID === me &&
          !p.memberships[m] &&
          p.members.length < 16
        ) {
          p.members.push(d.person);
          p.memberships[m] = join(i, consent, me, m);
          p.revision = id();
        }
      }
      this.s.invites.splice(this.s.invites.indexOf(i), 1);
    }
    for (const a of d.offers) {
      check(uuid(a.id) && uuid(a.projectID) && line(a.name, 48));
      if (
        !this.project(a.projectID) &&
        this.s.invites.length < 128 &&
        !this.s.invites.some(
          (i) => i.id === a.id || i.projectID === a.projectID,
        )
      )
        this.s.invites.push({
          id: a.id,
          name: a.name,
          projectID: a.projectID,
          member: m,
          incoming: true,
        });
    }
  }
}
