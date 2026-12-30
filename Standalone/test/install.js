import fs from "node:fs";
import { Store } from "../store.js";
import path from "node:path";
import os from "node:os";
import { createInterface } from "node:readline";
import { execFileSync } from "node:child_process";
import cross from "cross-spawn";
import assert from "node:assert/strict";
import { setTimeout as sleep } from "node:timers/promises";
const temp = fs.mkdtempSync(path.join(os.tmpdir(), "布洛 安装-"));
const env = {
  ...process.env,
  BRO_DEBUG: "1",
  CODEX_HOME: path.join(temp, "codex"),
  BRO_HOME: path.join(temp, "插件"),
};
fs.mkdirSync(env.CODEX_HOME);
const run = (...args) =>
  execFileSync(process.execPath, ["dist/bro.cjs", ...args], {
    env,
    stdio: "inherit",
    timeout: 60000,
  });
try {
  run("install", "codex");
  console.log(
    cross.sync("codex", ["plugin", "marketplace", "list", "--json"], {
      env,
      encoding: "utf8",
    }).stdout,
  );
  run("install", "codex");
  // 仅对临时空工作区注入测试消息，验证真实宿主重新发现入口时的标题。
  run("stop");
  const store = new Store(env.BRO_HOME);
  store.s.managed.codex = true;
  store.s.logs.push({
    unread: crypto.randomUUID(),
    id: crypto.randomUUID(),
    direction: "in",
    question: "测试消息",
    status: "已答复",
  });
  store.save();
  run("start", "codex");
  const child = cross("codex", ["app-server"], {
    env,
    cwd: temp,
    stdio: ["pipe", "pipe", "inherit"],
  });
  const closed = new Promise((resolve) => child.once("close", resolve));
  const timer = setTimeout(() => child.kill(), 45000);
  try {
    const lines = createInterface({ input: child.stdout })[
      Symbol.asyncIterator
    ]();
    let seq = 0;
    async function rpc(method, params = {}, notify = false) {
      const id = notify ? undefined : ++seq;
      child.stdin.write(JSON.stringify({ method, params, id }) + "\n");
      if (notify) return;
      for (;;) {
        const { value, done } = await lines.next();
        assert.ok(!done, "宿主已退出");
        const row = JSON.parse(value);
        if (row.id === id) {
          assert.ok(!row.error, row.error?.message);
          return row.result;
        }
      }
    }
    await rpc("initialize", {
      clientInfo: { name: "bro_verify", title: "布洛联调", version: "0.9.0" },
      capabilities: { experimentalApi: true },
    });
    await rpc("initialized", {}, true);
    const inventory = await rpc("mcpServerStatus/list", {
      serverName: "bro",
      detail: "full",
    });
    const tools = inventory.data.find((t) => t.name === "bro")?.tools;
    assert.equal(Object.keys(tools || {}).length, 12);
    assert.equal(tools.bro_workspace.title, "布洛 · 1");
    const { port, token } = JSON.parse(
      fs.readFileSync(path.join(env.BRO_HOME, "bridge.json")),
    );
    async function manage(args) {
      const r = await fetch("http://127.0.0.1:" + port + "/rpc", {
        method: "POST",
        headers: {
          Authorization: "Bearer " + token,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ host: "codex", name: "bro_manage", args }),
      });
      assert.equal(r.status, 200);
      return r.json();
    }
    const state = await manage({ op: "connect", workspace: "personal" });
    const seen = await manage({
      op: "update",
      workspace: "personal",
      context: state.context,
      fields: { kind: "readMessages", value: state.inbox[0].unread },
    });
    assert.equal(seen.unread, 0);
    const next = await rpc("mcpServerStatus/list", {
      serverName: "bro",
      detail: "toolsAndAuthOnly",
    });
    assert.equal(
      next.data.find((t) => t.name === "bro").tools.bro_workspace.title,
      "布洛",
    );
    console.log("真实 Codex 已验证未读及已读后的入口标题。");
    for (const tool of ["bro_manage", "bro_ui", "bro_inspect"])
      assert.deepEqual(tools[tool]._meta.ui.visibility, ["app"]);
    for (const tool of ["bro_workspace", "bro_thread", "bro_ask"]) {
      const uri = tools[tool]._meta.ui.resourceUri;
      const {
        contents: [page],
      } = await rpc("mcpServer/resource/read", { server: "bro", uri });
      assert.equal(page.text.includes("bro_manage"), tool === "bro_workspace");
      assert.ok(
        page.text.includes("ui/initialize") && !page.text.includes("%%"),
      );
    }
    const { data } = await rpc("skills/list", {
      cwds: [temp],
      forceReload: true,
    });
    assert.ok(
      data.some((d) => d.skills.some((s) => s.name === "bro:bro" && s.enabled)),
    );
    console.log("真实 Codex 已加载 12 个工具、3 个页面和布洛技能。");
  } finally {
    child.stdin.end();
    clearTimeout(timer);
    await Promise.race([closed, sleep(2000)]);
    child.kill();
  }
} finally {
  run("stop");
  await fs.promises.rm(temp, { recursive: true, force: true, maxRetries: 8 });
}
