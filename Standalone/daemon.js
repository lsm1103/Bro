import { background } from "./sources.js";
import { notifyReview, reviewTarget, focusReview } from "./notifications.js";
import fs from "node:fs";
import http from "node:http";
import net from "node:net";
import path from "node:path";
import os from "node:os";
import { spawn } from "node:child_process";
import { randomBytes } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import { atomic } from "./store.js";
import { check, pin } from "./identity.js";
import { html, invoke, validate, version } from "./protocol.js";
import { Updates, active } from "./updates.js";
import { openService } from "./service.js";
export const win = process.platform === "win32";
// 宿主可能过滤环境变量，测试和自定义工作区通过插件参数传递。
if (
  ["mcp", "sidecar"].includes(process.argv[2]) &&
  process.argv[4] &&
  path.isAbsolute(process.argv[4])
)
  process.env.BRO_HOME = process.argv[4];
export const dir = path.resolve(
  process.env.BRO_HOME ||
    path.join(
      win
        ? process.env.LOCALAPPDATA
        : process.platform === "darwin"
          ? path.join(os.homedir(), "Library/Application Support")
          : path.join(os.homedir(), ".local/share"),
      "Bro",
      "Standalone",
    ),
);
const descriptor = path.join(dir, "bridge.json");
const secret = () => randomBytes(32).toString("base64url");
const listen = (server, port) =>
  new Promise((yes, no) =>
    server.once("error", no).listen(port, "127.0.0.1", yes),
  );
const origin = (port) => "http://127.0.0.1:" + port;
async function launch(url) {
  const [app, ...args] = win
    ? ["rundll32.exe", "url.dll,FileProtocolHandler"]
    : process.platform === "darwin"
      ? ["open"]
      : ["xdg-open"];
  const child = spawn(app, [...args, url], {
    detached: true,
    windowsHide: true,
    stdio: "ignore",
  });
  await new Promise((yes, no) => child.once("error", no).once("spawn", yes));
  child.unref();
}
export async function daemon(host) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  // 只用监听锁保证同一工作区单写，实际接口另选随机端口。
  const lock = net.createServer((s) => s.destroy());
  try {
    await listen(lock, 20000 + (parseInt(pin(dir).slice(0, 8), 16) % 23000));
  } catch (e) {
    if (e.code === "EADDRINUSE") return;
    throw e;
  }
  const service = await openService(dir, host),
    token = secret(),
    pages = new Map();
  background(service);
  service.updates = new Updates(service, version, host);
  function page(data, kind) {
    for (const [k, p] of pages) if (Date.now() > p.expires) pages.delete(k);
    check(pages.size < 128);
    const key = secret();
    pages.set(key, { ...data, kind, expires: Date.now() + 2700000 });
    return origin(port) + "/" + kind + "#" + key;
  }
  let lastNotice = 0;
  service.notify = (id, kind = "review") => {
    if (
      service.s.notifications === false ||
      !Object.values(service.s.managed).some(Boolean)
    )
      return;
    if (kind !== "review") {
      if (Date.now() - lastNotice < 5000) return;
      lastNotice = Date.now();
    }
    notifyReview(async () => {
      const url = reviewTarget(service, host, id, page);
      if (url) await launch(url);
    }, kind);
  };
  let codexWorkspaceLoads = 0;
  async function run(data) {
    if (data.command === "status")
      return {
        version,
        pid: process.pid,
        busy: active(service),
        codexWorkspaceLoads,
      };
    if (data.command === "stop") {
      check(!active(service), "仍有咨询进行中");
      setTimeout(() => {
        service.net.stop();
        process.exit(0);
      }, 100);
      return { message: "后台即将退出" };
    }
    const { name, args, host, scope } = data;
    validate(name, args);
    if (name === "bro_open" || name === "bro_panel") {
      const panel = name === "bro_panel";
      const kind = panel
        ? args.view === "workspace"
          ? "directory"
          : "thread"
        : args.page === "chat"
          ? "thread"
          : "workspace";
      if (kind === "thread") await service.chat(host, scope, "thread", args);
      const url = page(data, kind);
      if (panel) return { url, expiresInMinutes: 45 };
      await launch(url);
      return { message: "已请求打开布洛" };
    }
    const result = await invoke(service, data);
    if (
      host === "codex" &&
      result?.managed &&
      result.audit &&
      ["bro_workspace", "bro_ui", "bro_inspect"].includes(name)
    )
      codexWorkspaceLoads++;
    return focusReview(service, host, result);
  }
  async function browser(key, { name, arguments: args }) {
    const p = pages.get(key);
    check(p && Date.now() < p.expires, "页面已过期，请重新打开");
    validate(name, args);
    if (p.kind === "workspace") {
      check(
        ["bro_manage", "bro_inspect", "bro_ui"].includes(name) &&
          (name !== "bro_ui" || args.view === "workspace"),
      );
      const result = await invoke(service, {
        host: p.host,
        scope: null,
        name,
        args,
      });
      if (p.focus && result.audit) {
        result.focus = p.focus;
        delete p.focus;
      }
      return result;
    }
    check(name === "bro_ui");
    const op = p.kind === "directory" ? "status" : "thread";
    return service.chat(p.host, p.scope, op, p.args);
  }
  const server = http.createServer(async (req, res) => {
    res.setHeader("Cache-Control", "no-store");
    res.setHeader("Referrer-Policy", "no-referrer");
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader(
      "Content-Security-Policy",
      "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
    );
    try {
      check(req.headers.host === "127.0.0.1:" + port);
      if (
        req.method === "GET" &&
        ["/workspace", "/thread", "/directory"].includes(req.url)
      ) {
        res.setHeader("Content-Type", "text/html; charset=utf-8");
        return res.end(
          html(
            req.url === "/thread" ? "thread" : "workspace",
            true,
            req.url === "/directory",
          ),
        );
      }
      check(
        req.method === "POST" &&
          req.headers["content-type"] === "application/json" &&
          req.headers.authorization?.startsWith("Bearer "),
      );
      const key = req.headers.authorization.slice(7),
        internal = req.url === "/rpc";
      check(
        internal
          ? key === token && !req.headers.origin
          : req.url === "/api" && req.headers.origin === origin(port),
      );
      let body = "";
      req.setEncoding("utf8");
      for await (const chunk of req) {
        body += chunk;
        check(body.length < 128000);
      }
      const data = JSON.parse(body);
      const result = internal ? await run(data) : await browser(key, data);
      res.setHeader("Content-Type", "application/json");
      res.end(JSON.stringify(result));
    } catch (e) {
      res.statusCode = 400;
      res.end(JSON.stringify({ error: e.message }));
    }
  });
  await listen(server, 0);
  const port = server.address().port;
  atomic(
    descriptor,
    JSON.stringify({ token, port, pid: process.pid, version }),
  );
}
async function rpc(data) {
  const { token, port, pid } = JSON.parse(fs.readFileSync(descriptor));
  check(Number.isInteger(port) && port > 0 && port < 65536 && pid > 0);
  process.kill(pid, 0);
  const res = await fetch(origin(port) + "/rpc", {
    method: "POST",
    redirect: "error",
    headers: {
      "Content-Type": "application/json",
      Authorization: "Bearer " + token,
    },
    body: JSON.stringify(data),
    signal: AbortSignal.timeout(data.command ? 2500 : 165000),
  });
  const result = await res.json();
  check(res.ok, result.error);
  return result;
}
export async function status() {
  try {
    return await rpc({ command: "status" });
  } catch {
    return null;
  }
}
export async function ensure(host) {
  const prior = await status();
  if (prior) return prior;
  // 长驻后台和索引子进程不需要宿主分配给侧栏的临时凭据。
  const env = { ...process.env };
  for (const key of Object.keys(env))
    if (key.startsWith("ANTIGRAVITY_")) delete env[key];
  const child = spawn(process.execPath, [__filename, "daemon", host], {
    env,
    detached: true,
    windowsHide: true,
    stdio: "ignore",
  });
  child.on("error", () => {});
  child.unref();
  for (let i = 0; i < 100; i++) {
    await sleep(100);
    const state = await status();
    if (state) return state;
  }
  throw Error("工作区未能启动，请检查本机端口和目录权限");
}
export async function call(data) {
  await ensure(data.host);
  return rpc(data);
}
export async function stop() {
  const state = await status();
  if (!state) return;
  await rpc({ command: "stop" });
  for (let i = 0; i < 50; i++) {
    await sleep(100);
    if (!(await status())) return;
  }
  throw Error("后台未退出");
}
