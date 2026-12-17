import { verify, createPublicKey } from "node:crypto";
import { spawn } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { check, pin } from "./identity.js";

const origin = "https://raw.githubusercontent.com/lsm1103/Bro/";
const publicKey = createPublicKey({
  format: "der",
  type: "spki",
  key: Buffer.concat([
    Buffer.from("302a300506032b6570032100", "hex"),
    Buffer.from("9QYmE60PLP4BJLXZsG9L85dmYTcPBdl4F48PsLmIV98=", "base64"),
  ]),
});
const number = (v) =>
  v.split(".").reduce((a, x) => a * 1000000n + BigInt(x), 0n);
export function manifest(doc, current, key = publicKey) {
  const lines = doc
    .split(/\r?\n/)
    .filter((s) => s.startsWith("<!-- bro-plugin-v1 "));
  check(lines.length === 1, "更新声明缺失或重复");
  const m =
    /^<!-- (bro-plugin-v1 version=([0-9]{1,6}\.[0-9]{1,6}\.[0-9]{1,6}) sha256=([a-f0-9]{64})) ed25519=([A-Za-z0-9+/]{86}==) -->$/.exec(
      lines[0],
    );
  check(
    m &&
      verify(
        null,
        Buffer.from("lsm1103/Bro\n" + m[1] + "\n"),
        key,
        Buffer.from(m[4], "base64"),
      ),
    "无法确认插件发布者",
  );
  check(number(m[2]) >= number(current), "已阻止降级");
  return { version: m[2], newer: number(m[2]) > number(current), sha: m[3] };
}
async function download(file, limit) {
  const r = await fetch(origin + file, {
    redirect: "error",
    signal: AbortSignal.timeout(25000),
    cache: "no-store",
  });
  check(r.ok && r.body, "下载失败");
  const chunks = [];
  let size = 0;
  for await (const b of r.body) {
    size += b.length;
    check(size <= limit, "文件过大");
    chunks.push(b);
  }
  return Buffer.concat(chunks);
}
export function checkFile(data, expected) {
  check(pin(data) === expected, "插件摘要不符");
}
export function active(service) {
  const n = service.net;
  return !!(
    service.jobs?.size ||
    service.importing ||
    service.waiting.size ||
    n.out.size ||
    n.incoming.size ||
    n.requests.length ||
    n.codes.search ||
    n.codes.offer ||
    [...n.links].some((l) => l.pair && !l.active)
  );
}
export class Updates {
  constructor(service, current, host) {
    this.service = service;
    this.host = service.s.autoHost || host;
    this.last = Date.now();
    this.info = {
      current,
      supported: true,
      ready: false,
      busy: false,
      checked: 0,
      status: "可检查独立插件更新。",
      automatic: service.s.autoUpdate === true,
    };
    setInterval(() => this.tick(), 30000).unref();
  }
  idle() {
    return !active(this.service) && Date.now() - this.last > 120000;
  }
  tick() {
    if (
      !this.info.automatic ||
      this.info.busy ||
      !this.service.s.managed[this.host] ||
      !this.idle()
    )
      return;
    if (Date.now() / 1000 - this.info.checked >= 21600) this.check();
    else if (this.info.ready && !this.blocked)
      this.install(this.host, true).catch(() => {});
  }
  async check() {
    const u = this.info;
    check(!u.busy, "正在更新");
    u.busy = true;
    u.ready = false;
    u.status = "正在检查更新…";
    try {
      const data = await download("main/install.md", 256 * 1024);
      const next = manifest(data.toString(), u.current);
      this.pending = next;
      u.ready = next.newer;
      u.latest = next.version;
      u.status = u.ready
        ? "发现新版，安装时将重启独立后台。"
        : "已是最新版本。";
    } catch {
      u.status = "暂时无法获取已签名的更新，请稍后重试。";
    } finally {
      u.busy = false;
      u.checked = Date.now() / 1000;
    }
  }
  async install(host, auto = false) {
    const u = this.info,
      s = this.service,
      m = this.pending;
    check(
      !u.busy &&
        u.ready &&
        m?.newer &&
        s.s.managed[host] &&
        ["codex", "claude", "antigravity"].includes(host),
      "请先检查更新",
    );
    check(!active(s), "请等待咨询和邀请完成");
    u.busy = true;
    u.status = "正在核对插件…";
    try {
      const data = await download("main/Standalone/dist/bro.cjs", 16 << 20);
      checkFile(data, m.sha);
      check(
        s.s.managed[host] &&
          !active(s) &&
          (!auto || (u.automatic && this.idle())),
      );
      const dir = fs.mkdtempSync(path.join(s.store.dir, "update-"));
      const file = path.join(dir, "bro.cjs");
      fs.writeFileSync(file, data, { flag: "wx", mode: 0o600 });
      const child = spawn(
        process.execPath,
        [file, "install", host, "--manual", "--update-only"],
        { detached: true, stdio: "ignore", windowsHide: true },
      );
      await new Promise((resolve, reject) =>
        child.once("spawn", resolve).once("error", reject),
      );
      child.once("exit", () => {
        u.busy = false;
        this.blocked = true;
        u.status = "更新中断，请重新安装或稍后重试。";
      });
      child.unref();
      u.status = "正在更新，请稍后重新打开插件。";
    } catch {
      u.busy = false;
      this.blocked = true;
      u.status = "更新未完成，请稍后重试。";
      throw Error(u.status);
    }
  }
  async manage(host, f) {
    const u = this.info;
    this.last = Date.now();
    if (f.kind === "editing") return;
    if (f.kind === "check") return this.check();
    if (f.kind === "install") return this.install(host);
    check(f.kind === "automatic" && ["true", "false"].includes(f.enabled));
    check(
      f.enabled === "true" || this.host === host,
      "请在启用自动更新的宿主中关闭。",
    );
    u.automatic = this.service.s.autoUpdate = f.enabled === "true";
    this.host = this.service.s.autoHost = host;
    this.service.store.save();
  }
}
