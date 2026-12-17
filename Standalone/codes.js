import { createSocket } from "node:dgram";
import {
  randomInt,
  randomBytes,
  pbkdf2,
  createHmac,
  timingSafeEqual,
} from "node:crypto";
import { promisify } from "node:util";
import { check, uuid, id, b64, bytes } from "./identity.js";
import { person } from "./ledger.js";

const derive = promisify(pbkdf2),
  port = 49673;
const privateIP = (ip) =>
  /^(10\.|172\.(1[6-9]|2\d|3[01])\.|192\.168\.|169\.254\.)/.test(ip);
const validPin = (x) => typeof x === "string" && /^[0-9a-f]{64}$/.test(x);
const tag = (key, p) =>
  createHmac("sha256", key)
    .update(p ? ["issuer", p.id, p.name, p.broName].join("\n") : "applicant")
    .digest();
const matches = (key, proof, p) =>
  typeof proof === "string" &&
  proof.length === 44 &&
  bytes(proof).length === 32 &&
  timingSafeEqual(tag(key, p), bytes(proof));
function key(code, ticket, host, client, nonce, random) {
  const salt = Buffer.concat([
    Buffer.from(["bro-code-1", ticket, host, client, ""].join("\n")),
    nonce,
    random,
  ]);
  return derive(code, salt, 600000, 32, "sha256");
}

// 与 Mac 的临时邀请共用报文。只在有效期内监听，口令和个人名片不进入广播。
export class Codes {
  constructor(net) {
    this.net = net;
  }
  state() {
    return {
      digits: this.offer?.digits || "",
      expires: (this.offer?.expires || 0) / 1000,
      searching: !!this.search,
    };
  }
  finish(s, reason = "") {
    if (!s || (s !== this.offer && s !== this.search)) return;
    if (s === this.offer) this.offer = null;
    else this.search = null;
    clearInterval(s.timer);
    clearTimeout(s.timeout);
    try {
      s.socket.close();
    } catch {}
    s.link?.socket.destroy();
    if (reason) this.net.issue = reason;
  }
  cancel() {
    this.finish(this.offer);
    this.finish(this.search);
  }
  async open(host, digits) {
    const n = this.net;
    check(
      n.server &&
        !this.search &&
        !this.offer &&
        !n.requests.some((r) => r.codePin),
      "请先连接布洛并完成已有申请。",
    );
    const socket = createSocket("udp4"),
      s = {
        socket,
        token: id(),
        digits,
        expires: Date.now() + (host ? 600000 : 12000),
        remaining: 5,
      };
    if (host) this.offer = s;
    else this.search = s;
    n.issue = "";
    try {
      await new Promise((yes, no) => {
        socket.once("error", no);
        socket.bind(host ? port : 0, n.local ? "127.0.0.1" : "0.0.0.0", () => {
          socket.off("error", no);
          yes();
        });
      });
      socket.on("error", () =>
        this.finish(s, "邀请码连接中断，请检查本地网络。"),
      );
      check(s === this.offer || s === this.search);
      if (!host && !n.local) socket.setBroadcast(true);
    } catch {
      this.finish(s);
      throw Error("无法启动邀请，请检查本地网络权限和端口。");
    }
    socket.on("message", (packet, r) => {
      if (
        packet.length > 255 ||
        Date.now() >= s.expires ||
        !(n.local ? r.address === "127.0.0.1" : privateIP(r.address))
      )
        return;
      const [type, nonce, ticket, pin, tcp, ...extra] = packet
        .toString()
        .split(" ");
      if (host) {
        if (
          s !== this.offer ||
          type !== "BRO-CODE-1" ||
          !uuid(nonce) ||
          ticket !== undefined ||
          Date.now() - s.last < 200
        )
          return;
        s.last = Date.now();
        socket.send(
          ["BRO-OFFER-1", nonce, s.token, n.identity.pin, n.s.port].join(" "),
          r.port,
          r.address,
        );
      } else {
        if (
          s !== this.search ||
          type !== "BRO-OFFER-1" ||
          r.port !== port ||
          nonce !== s.token ||
          !uuid(ticket) ||
          !validPin(pin) ||
          pin === n.identity.pin ||
          !/^\d{1,5}$/.test(tcp) ||
          +tcp < 1 ||
          +tcp > 65535 ||
          extra.length ||
          s.seen.has(pin) ||
          s.seen.size >= 6
        )
          return;
        s.seen.add(pin);
        s.queue.push({
          person: { id: ticket, name: "邀请", broName: "邀请" },
          pin,
          address: r.address,
          port: +tcp,
        });
        this.next(s);
      }
    });
    const fail = () =>
      this.finish(
        s,
        host
          ? "邀请码已过期，请重新生成。"
          : "没有匹配的邀请，请核对八位码及局域网广播设置。",
      );
    s.timeout = setTimeout(fail, s.expires - Date.now());
    if (!host) {
      s.seen = new Set();
      s.queue = [];
      let count = 0;
      const probe = () => {
        if (count++ < 3)
          socket.send(
            "BRO-CODE-1 " + s.token,
            port,
            n.local ? "127.0.0.1" : "255.255.255.255",
          );
        else if (!s.link && !s.queue.length) fail();
      };
      probe();
      s.timer = setInterval(probe, 1000);
    }
  }
  make() {
    return this.open(true, String(randomInt(100000000)).padStart(8, "0"));
  }
  use(raw) {
    const digits = String(raw || "").replace(/[ -]/g, "");
    check(/^\d{8}$/.test(digits), "请输入八位数字邀请码。");
    return this.open(false, digits);
  }
  next(s) {
    if (s !== this.search || s.link || !s.queue.length) return;
    const card = s.queue.shift();
    try {
      const l = this.net.connect(card);
      s.link = l;
      l.ticket = card.person.id;
      l.socket.setTimeout(3000);
      l.socket.once("close", () => {
        if (s.link === l) {
          s.link = null;
          this.next(s);
        }
      });
    } catch {
      this.next(s);
    }
  }
  async prove(l, nonce, commit) {
    const s = this.search,
      pin = this.net.identity.pin,
      random = randomBytes(32);
    check(s?.link === l && !l.auth);
    l.challenge = [nonce, commit];
    const auth = await key(
      s.digits,
      l.ticket,
      l.target.pin,
      pin,
      bytes(nonce),
      random,
    );
    check(this.search === s && s.expires > Date.now() && !l.socket.destroyed);
    l.auth = auth;
    l.checking = false;
    l.send("codeProof", l.ticket, pin, b64(random), b64(tag(auth)));
  }
  accept(l, p, proof) {
    const s = this.search;
    check(
      s?.link === l &&
        s.expires > Date.now() &&
        l.auth &&
        person(p) &&
        p.id !== this.net.me.id &&
        matches(l.auth, proof, p),
    );
    const old = this.net.s.links[p.id];
    check(!old || (!old.bindingID && old.card.pin === l.target.pin));
    s.link = null;
    this.finish(s);
    l.codePin = l.target.pin;
    l.member = p.id;
    l.target = { ...l.target, person: p };
    l.auth = null;
    l.socket.setTimeout(16000);
    l.sendProof(...l.challenge);
  }
  async verify(l, ticket, pin, random, proof) {
    const s = this.offer,
      n = this.net;
    check(
      !l.target &&
        !l.card &&
        !l.codePin &&
        s &&
        s.token === ticket &&
        s.expires > Date.now() &&
        !s.busy &&
        s.remaining > 0 &&
        validPin(pin) &&
        pin !== n.identity.pin &&
        typeof random === "string" &&
        random.length === 44 &&
        bytes(random).length === 32,
    );
    s.remaining--;
    s.busy = true;
    let auth;
    try {
      auth = await key(
        s.digits,
        ticket,
        n.identity.pin,
        pin,
        l.nonce,
        bytes(random),
      );
    } finally {
      s.busy = false;
    }
    check(s === this.offer && s.expires > Date.now());
    if (!matches(auth, proof)) {
      if (!s.remaining) this.finish(s, "验证失败次数过多，邀请码已作废。");
      throw Error("邀请无效");
    }
    this.finish(s);
    l.codePin = pin;
    l.checking = false;
    l.send("codeAccepted", n.me, b64(tag(auth, n.me)));
  }
}
