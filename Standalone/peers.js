import { Codes } from "./codes.js";
import tls from "node:tls";
import { randomBytes } from "node:crypto";
import { isIPv4 } from "node:net";
import { Bonjour } from "bonjour-service";
import { Ledger, person, validCard } from "./ledger.js";
import {
  id,
  b64,
  bytes,
  pin,
  hash,
  raw,
  token,
  uuid,
  check,
  verify,
  exchange,
} from "./identity.js";
const proofData = (target, sender, port, pair, nonce) =>
  Buffer.concat([
    Buffer.from(
      [
        "bro-pair-8",
        target.person.id,
        target.pin,
        sender.id,
        sender.name,
        sender.broName,
        port,
        pair ? "bind" : "reconnect",
        "",
      ].join("\n"),
    ),
    nonce,
  ]);
const validText = (t) =>
  typeof t === "string" &&
  t.trim() &&
  [...t].length <= 4000 &&
  !t.includes("\0");
// mDNS 响应的来源地址对应收到广播的网卡，多网卡时优先使用。
export const peerAddress = (row) =>
  [
    row.referer?.address,
    ...(Array.isArray(row.addresses) ? row.addresses : []),
  ].find(isIPv4);
class Link {
  constructor(net, socket, target, pair) {
    this.net = net;
    this.socket = socket;
    this.target = target;
    this.pair = pair;
    this.id = id();
    this.known = {};
    this.member = target?.person.id;
    let data = Buffer.alloc(0);
    socket
      .on("error", () => socket.destroy())
      .once("close", () => net.closed(this))
      .setTimeout(12000, () => socket.destroy());
    socket.on("data", (chunk) => {
      try {
        data = Buffer.concat([data, chunk]);
        while (data.length >= 4 && !socket.destroyed) {
          const n = data.readUInt32BE();
          check(n > 0 && n <= (this.active ? 1048576 : 32768));
          if (data.length < 4 + n) break;
          const frame = JSON.parse(data.subarray(4, 4 + n));
          data = data.subarray(4 + n);
          const kind = Object.keys(frame)[0],
            { _0: a, _1: b, _2: c } = frame[kind];
          if (this.active) net.receive(this, kind, a, b);
          else this.handshake(kind, a, b, c, frame[kind]._3);
        }
      } catch (e) {
        net.report(e);
        socket.destroy();
      }
    });
    if (!target) {
      this.nonce = randomBytes(32);
      this.salt = randomBytes(32);
      this.send("challenge", b64(this.nonce), b64(hash(this.salt)));
    }
  }
  send(kind, ...args) {
    if (this.socket.destroyed) return;
    const data = Buffer.from(
      JSON.stringify({
        [kind]: Object.fromEntries(args.map((a, i) => ["_" + i, a])),
      }),
    );
    if (data.length > 1048576 || this.socket.writableLength > 4194304)
      return this.socket.destroy();
    const header = Buffer.alloc(4);
    header.writeUInt32BE(data.length);
    this.socket.write(Buffer.concat([header, data]));
  }
  handshake(k, a, b, c, d) {
    const n = this.net,
      t = this.target,
      dev = n.identity;
    check(person(n.me) && !this.checking);
    if (k === "codeProof") {
      this.checking = true;
      n.codes.verify(this, a, b, c, d).catch(() => this.socket.destroy());
      return;
    }
    if (k === "codeAccepted") return n.codes.accept(this, a, b);
    if (k === "declined" && this.binding) {
      n.issue = "对方没有接受这次绑定。";
      return this.socket.destroy();
    }
    if (k === "challenge") {
      check(
        t && !this.proof && bytes(a).length === 32 && bytes(b).length === 32,
      );
      const cert = this.socket.getPeerX509Certificate();
      check(
        cert &&
          pin(raw(cert.publicKey)) === t.pin &&
          Date.parse(cert.validFrom) <= Date.now() &&
          Date.parse(cert.validTo) >= Date.now(),
      );
      if (this.ticket && !this.codePin) {
        this.checking = true;
        n.codes.prove(this, a, b).catch(() => this.socket.destroy());
        return;
      }
      this.sendProof(a, b);
      return;
    }
    if (k === "confirm") {
      check(this.binding && !this.remoteOK);
      this.remoteOK = true;
      if (this.confirmed) n.activate(this);
      return;
    }
    check(!this.card);
    if (k === "proof") {
      check(!t && typeof a.pairing === "boolean");
      this.pair = a.pairing;
      this.member = a.person.id;
      this.card = {
        person: a.person,
        pin: pin(bytes(a.key)),
        address: this.socket.remoteAddress,
        port: a.port,
      };
      check(
        validCard(this.card) &&
          this.member !== n.me.id &&
          this.card.pin !== dev.pin,
      );
      verify(
        a.key,
        a.signature,
        proofData(n.card, a.person, a.port, this.pair, this.nonce),
        this.card.pin,
      );
      if (!this.pair && !n.uses(this.member) && a.introduction) {
        check(n.project(a.introduction.body.project.id));
        n.merge(a.introduction, this.member, this.card.pin);
        n.changed();
      }
      this.proof = a.signature;
    } else {
      check(
        k === "verified" &&
          t &&
          this.proof &&
          this.member === a.id &&
          bytes(c).length === 32 &&
          this.commit === b64(hash(bytes(c))),
      );
      this.salt = bytes(c);
      this.card = { person: a, pin: t.pin, address: t.address, port: b };
      check(
        validCard(this.card) &&
          (!this.pair ||
            (t.person.name === a.name && t.person.broName === a.broName)),
      );
    }
    if (this.codePin) check(this.pair && this.card.pin === this.codePin);
    check(!n.reserved(this.member));
    const old = n.s.links[this.member];
    check(!old || old.card.pin === this.card.pin);
    if (this.pair) {
      check(
        (t || this.codePin || n.s.visible) &&
          !old?.bindingID &&
          n.requests.length < 10,
      );
      this.binding = token("bro-bind-8\n", this.salt, bytes(this.proof));
      this.code = this.codePin
        ? ""
        : String(
            hash(
              "bro-pair-6\n",
              this.salt,
              bytes(this.proof),
            ).readBigUInt64BE() % 1000000n,
          ).padStart(6, "0");
      this.socket.setTimeout(120000);
      this.pairDeadline = setTimeout(() => this.socket.destroy(), 120000);
      this.socket.once("close", () => clearTimeout(this.pairDeadline));
    } else check(old && n.uses(this.member));
    if (!t) this.send("verified", n.me, n.s.port, b64(this.salt));
    if (this.codePin && t) {
      this.confirmed = true;
      this.send("confirm");
    }
    if (!this.pair) n.activate(this);
  }
  sendProof(a, b) {
    const n = this.net,
      t = this.target,
      dev = n.identity;
    this.commit = b;
    this.proof = dev.sign(proofData(t, n.me, n.s.port, this.pair, bytes(a)));
    const intro = n
      .common(this.member)
      .map((p) => n.s.rosters[p.id])
      .find((r) => r?.body.cards[n.me.id] && r.body.cards[this.member]);
    this.send("proof", {
      person: n.me,
      port: n.s.port,
      key: dev.signing,
      signature: this.proof,
      pairing: this.pair,
      introduction: this.pair ? undefined : intro,
    });
  }
  directory() {
    this.last = this.net.directory(this);
    this.send("directory", this.last);
  }
}
export class Peers extends Ledger {
  codes = new Codes(this);
  links = new Set();
  online = new Map();
  near = new Map();
  out = new Map();
  incoming = new Map();
  report(e) {
    if (process.env.BRO_DEBUG)
      console.error(e.message, e.stack?.split("\n")[1]);
  }
  get card() {
    return {
      person: this.me,
      pin: this.identity.pin,
      port: this.s.port,
      address: "127.0.0.1",
    };
  }
  get requests() {
    return [...this.links].filter((l) => !l.active && l.binding);
  }
  async start(local = false) {
    this.local = local;
    if (!this.s.running || this.server || !person(this.me)) return;
    const listen = (port) =>
      new Promise((resolve, reject) => {
        const { key, cert } = this.identity;
        this.server = tls.createServer(
          { key, cert, minVersion: "TLSv1.3", handshakeTimeout: 8000 },
          (socket) => {
            if (this.links.size >= 48 || !this.server) return socket.destroy();
            this.links.add(new Link(this, socket));
          },
        );
        this.server.maxConnections = 64;
        this.server
          .once("error", reject)
          .listen(port, local ? "127.0.0.1" : "0.0.0.0", resolve);
      });
    try {
      await listen(this.s.port || 0);
    } catch (e) {
      if (e.code !== "EADDRINUSE") throw e;
      await listen(0);
    }
    this.s.port = this.server.address().port;
    this.save();
    if (!local) {
      const b = (this.bonjour = new Bonjour({}, (e) => this.report(e)));
      this.browser = b.find({ type: "bro-peer" }, (row) => {
        const { v, id: m, n: name, b: broName, pin } = row.txt || {};
        const card = {
          person: { id: m, name, broName },
          address: peerAddress(row),
          port: row.port,
          pin,
        };
        if (String(v) === "8" && validCard(card) && m !== this.me.id) {
          this.near.set(m, card);
          this.reconnect();
        }
      });
      this.browser.on("down", (row) => this.near.delete(row.txt?.id));
      this.advertise();
    }
    this.reconnect();
    this.timer = setInterval(() => {
      this.reconnect();
      for (const l of this.online.values()) l.send("ping");
    }, 8000);
  }
  advertise() {
    if (!this.bonjour) return;
    this.ad?.stop();
    this.ad = null;
    if (this.s.visible)
      this.ad = this.bonjour
        .publish({
          type: "bro-peer",
          name: "Bro-" + this.me.id,
          port: this.s.port,
          txt: {
            v: "8",
            id: this.me.id,
            n: this.me.name,
            b: this.me.broName,
            pin: this.identity.pin,
          },
        })
        .on("error", (e) => this.report(e));
  }
  stop() {
    this.codes.cancel();
    clearInterval(this.timer);
    this.server?.close();
    this.server = null;
    for (const l of this.links) l.socket.destroy();
    this.browser?.stop();
    this.bonjour?.destroy();
    this.bonjour = null;
    this.ad = null;
    this.near.clear();
  }
  reconnect() {
    if (!this.server) return;
    for (const [m, l] of Object.entries(this.s.links)) {
      if (
        !this.uses(m) ||
        this.links.size >= 48 ||
        [...this.links].some((a) => a.member === m)
      )
        continue;
      const c = this.near.get(m);
      this.connect(c?.pin === l.card.pin ? c : l.card, false);
    }
  }
  connect(card, pair = true) {
    check(
      this.server &&
        card &&
        validCard(card) &&
        this.links.size < 48 &&
        (!this.local || card.address === "127.0.0.1"),
      "对方不在附近",
    );
    // 自签名证书在第一帧按保存的公钥指纹核验，核验前不发送身份。
    const socket = tls.connect({
      host: card.address,
      port: card.port,
      servername: "bro-team.local",
      minVersion: "TLSv1.3",
      rejectUnauthorized: false,
    });
    const link = new Link(this, socket, card, pair);
    this.links.add(link);
    return link;
  }
  approveCode(rid) {
    const link = this.requests.find((l) => l.id === rid);
    check(link?.codePin && !link.target, "邀请码申请不存在或已过期。");
    this.confirm(rid, "", true);
  }
  confirm(rid, code, viaCode = false) {
    const l = this.requests.find((l) => l.id === rid);
    check(
      l &&
        !!l.codePin === viaCode &&
        !l.socket.destroyed &&
        !l.confirmed &&
        code === l.code,
      "号码不匹配",
    );
    l.confirmed = true;
    l.send("confirm");
    if (l.remoteOK) this.activate(l);
  }
  activate(l) {
    const m = l.member,
      prev = this.online.get(m);
    if (
      prev &&
      !l.pair &&
      (!!l.target !== this.me.id < m || !!prev.target === !!l.target)
    )
      return l.socket.destroy();
    const old = this.s.links[m];
    check(!old || old.card.pin === l.card.pin);
    this.s.links[m] = { card: l.card, bindingID: l.binding || old?.bindingID };
    prev?.socket.destroy();
    clearTimeout(l.pairDeadline);
    l.active = true;
    l.socket.setTimeout(35000);
    this.online.set(m, l);
    this.changed();
  }
  closed(l) {
    this.links.delete(l);
    if (this.online.get(l.member) === l) this.online.delete(l.member);
    this.revalidate();
  }
  changed() {
    this.seal();
    this.save();
    this.revalidate();
    for (const l of this.online.values()) l.directory();
    this.reconnect();
  }
  ready(m, pid) {
    const l = this.online.get(m);
    if (this.reserved(m, pid) || !l?.remote || l.socket.destroyed) return false;
    if (!pid) return !!this.s.links[m]?.bindingID;
    const p = this.project(pid),
      scope = l.scopes?.[pid];
    return !!(
      p &&
      scope &&
      scope.recipient === p.memberships[this.me.id] &&
      scope.sender &&
      scope.sender === p.memberships[m] &&
      (p.ownerID === m ||
        p.ownerID === this.me.id ||
        this.s.rosters[pid]?.body.cards[m]?.pin === l.card.pin)
    );
  }
  authorized(l, q) {
    const m = l.member,
      p = this.project(q.projectID),
      binding = this.s.links[m]?.bindingID;
    return (
      this.online.get(m) === l &&
      this.ready(m, q.projectID) &&
      q.fromMembership === (p ? p.memberships[q.from] : binding) &&
      q.toMembership === (p ? p.memberships[q.to] : binding)
    );
  }
  revalidate() {
    for (const r of [...this.out.values(), ...this.incoming.values()])
      if (!this.authorized(r.l, r.q)) r.cancel();
  }
  receive(l, k, a, b) {
    const m = l.member;
    check(l === this.online.get(m));
    if (k === "ping") return l.send("pong");
    if (k === "pong") return;
    if (k === "directory") {
      const key = a.keys[m];
      check(bytes(key.agreement).length === 32);
      verify(
        key.signing,
        key.signature,
        exchange(m, key.agreement),
        l.card.pin,
      );
      check(!l.remote || l.remote.agreement === key.agreement);
      const prior = JSON.stringify(this.s);
      try {
        this.apply(a, m);
      } catch (e) {
        Object.assign(this.s, JSON.parse(prior));
        throw e;
      }
      l.delayed = a.delayed === true;
      l.acceptsDocuments = a.acceptsDocuments === true;
      l.remote = key;
      l.scopes = a.mesh.scopes;
      l.send("delivered", a.receipt);
      if (JSON.stringify(this.s) !== prior) this.changed();
      else this.revalidate();
      return;
    }
    if (k === "delivered") {
      if (a !== l.last.receipt) return;
      const { rosters, notices } = l.last.mesh;
      for (const r of rosters) l.known[r.body.project.id] = r.body.generation;
      for (const n of this.s.notices)
        if (notices.includes(n.notice))
          n.pending = n.pending.filter((x) => x !== m);
      if (notices.length) this.save();
      if (
        rosters.length === 8 ||
        this.s.notices.some((n) => n.pending.includes(m))
      )
        l.directory();
      if (!this.uses(m)) l.socket.end();
      return;
    }
    check(l.remote);
    if (k === "ask")
      return this.answer(l, a).catch((e) => {
        this.report(e);
        l.socket.destroy();
      });
    if (k === "cancel") {
      const r = this.incoming.get(a);
      if (r?.l === l) r.cancel();
      return;
    }
    const r = this.out.get(a);
    if (r?.l !== l) return;
    check(this.authorized(l, r.q));
    if (k === "review") return r.review();
    if (k === "sealedReply") {
      check(r.q.projectID);
      b = JSON.parse(this.identity.crypt(r.q, l.remote, b, true, true));
    } else check(k === "reply" && (!r.q.projectID || b.status !== "answered"));
    check(
      typeof b.source === "string" &&
        b.source.length <= 80 &&
        (b.status !== "answered" || validText(b.text)),
    );
    r.finish({
      status: b.status,
      text: b.status === "answered" ? b.text : "",
      source: b.source,
    });
  }
  async answer(l, q) {
    check(
      uuid(q.id) &&
        q.from === l.member &&
        q.to === this.me.id &&
        typeof q.automatic === "boolean" &&
        (q.projectID === undefined || uuid(q.projectID)),
    );
    if (
      !this.authorized(l, q) ||
      this.s.recent.includes(q.id) ||
      this.incoming.size >= 24 ||
      [...this.incoming.values()].filter((r) => r.l === l).length >= 4
    )
      return l.send("reply", q.id, { status: "denied", text: "", source: "" });
    const text = q.projectID
      ? this.identity.crypt(q, l.remote, q.encrypted, false, true)
      : q.text;
    check(validText(text));
    this.s.recent = [...this.s.recent.slice(-511), q.id];
    this.save();
    const controller = new AbortController();
    const cancel = () => {
      controller.abort();
      this.incoming.delete(q.id);
      clearTimeout(timer);
    };
    q.delayed = !!l.delayed && q.delayed === true;
    const timer = setTimeout(cancel, q.delayed ? 3610000 : 155000);
    this.incoming.set(q.id, { l, q, cancel });
    let result = { status: "failed", text: "", source: "" };
    try {
      Object.assign(
        result,
        await this.onAsk(
          { ...q, text },
          () => l.send("review", q.id),
          controller.signal,
        ),
      );
    } catch (e) {
      this.report(e);
    }
    if (!controller.signal.aborted && this.authorized(l, q)) {
      if (q.projectID)
        l.send(
          "sealedReply",
          q.id,
          this.identity.crypt(q, l.remote, JSON.stringify(result), true),
        );
      else l.send("reply", q.id, result);
    }
    cancel();
  }
  async ask(m, pid, text, automatic = false, review = () => {}, options = {}) {
    check(
      validText(text) && this.ready(m, pid) && this.out.size < 12,
      "对方离线或不在授权范围",
    );
    const l = this.online.get(m),
      p = this.project(pid),
      binding = this.s.links[m].bindingID;
    const q = {
      id: options.id || id(),
      previous: options.previous,
      documentTitle: options.documentTitle,
      delayed: !!l.delayed && !!options.delayed,
      from: this.me.id,
      to: m,
      projectID: pid || undefined,
      fromMembership: p ? p.memberships[this.me.id] : binding,
      toMembership: p ? p.memberships[m] : binding,
      text,
      automatic,
    };
    if (p) {
      q.encrypted = this.identity.crypt(q, l.remote, text);
      q.text = "";
    }
    return new Promise((resolve) => {
      const finish = (r) => {
        clearTimeout(timer);
        this.out.delete(q.id);
        resolve(r);
      };
      const cancel = () => {
        l.send("cancel", q.id);
        finish({ status: "cancelled" });
      };
      const timer = setTimeout(cancel, q.delayed ? 3610000 : 155000);
      this.out.set(q.id, { q, l, review, finish, cancel });
      l.send("ask", q);
    });
  }
}
