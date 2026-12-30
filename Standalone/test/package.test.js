import test from "node:test";
import assert from "node:assert/strict";
import { spawn, execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { createInterface } from "node:readline";
import { temp } from "./helpers.js";
import { Store, sidebarMarker } from "../store.js";
const entry = path.resolve("dist/bro.cjs");
function fixture(t) {
  let cleanup;
  const cwd = temp({ after: (fn) => (cleanup = fn) }),
    env = { ...process.env, BRO_HOME: cwd };
  const run = (...args) =>
    execFileSync(process.execPath, [entry, ...args], {
      env,
      cwd,
      encoding: "utf8",
      timeout: 30000,
    });
  const children = [];
  const launch = (...args) => {
    const child = spawn(...args);
    const closed = new Promise((resolve) => child.once("close", resolve));
    children.push({ child, closed });
    return child;
  };
  t.after(async () => {
    // Windows 不允许删除仍被侧栏进程用作工作目录的文件夹。
    for (const { child } of children) child.kill();
    await Promise.all(children.map(({ closed }) => closed));
    run("stop");
    cleanup();
  });
  const client = (host) => {
    const child = launch(process.execPath, [entry, "mcp", host], {
      env,
      stdio: ["pipe", "pipe", "inherit"],
    });
    const lines = createInterface({ input: child.stdout })[
      Symbol.asyncIterator
    ]();
    let id = 0;
    const events = [];
    const rpc = async (method, params = {}) => {
      child.stdin.write(
        JSON.stringify({ jsonrpc: "2.0", id: ++id, method, params }) + "\n",
      );
      let row;
      do {
        row = JSON.parse((await lines.next()).value);
        if (row.method) events.push(row);
      } while (row.method);
      assert.equal(row.id, id);
      assert.ok(!row.error);
      return row.result;
    };
    return {
      rpc,
      notify: (method) =>
        child.stdin.write(JSON.stringify({ jsonrpc: "2.0", method }) + "\n"),
      event: async () =>
        events.shift() ?? JSON.parse((await lines.next()).value),
      call: (name, args) => rpc("tools/call", { name, arguments: args }),
    };
  };
  return { cwd, run, client, launch };
}
test(
  "成品包独立启动、三宿主工具、管理隔离和重启恢复",
  { timeout: 45000 },
  async (t) => {
    const { client, cwd, run } = fixture(t),
      { rpc, call } = client("codex");
    assert.equal((await rpc("tools/list")).tools.length, 12);
    for (const host of ["claude", "antigravity"]) {
      const c = client(host);
      assert.equal((await c.rpc("tools/list")).tools.length, 6);
      assert.ok((await c.call("bro_manage", { op: "connect" })).isError);
    }
    const pages = (await rpc("resources/list")).resources;
    assert.equal(pages.length, 3);
    for (const { uri } of pages) {
      const {
        contents: [{ text }],
      } = await rpc("resources/read", { uri });
      assert.ok(!text.includes("%%"));
      new Function(text.split("<script>")[1].split("</script>")[0]);
    }
    const state = await call("bro_manage", { op: "connect" });
    assert.ok(state._meta.bro.managed);
    assert.ok(!state.structuredContent);
    const context = state._meta.bro.context;
    assert.equal(state._meta.bro.shortInvite.digits, "");
    assert.equal(state._meta.bro.update.supported, true);
    for (const enabled of ["true", "false"]) {
      const changed = await call("bro_manage", {
        op: "update",
        context,
        fields: { kind: "automatic", enabled },
      });
      assert.equal(changed._meta.bro.update.automatic, enabled === "true");
      assert.equal(changed.structuredContent, undefined);
    }
    const created = await call("bro_manage", {
      op: "project",
      context,
      fields: { project: "测试项目" },
    });
    assert.equal(created._meta.bro.projects[0].name, "测试项目");
    const panel = await call("bro_panel", {
      view: "workspace",
      workspace: "personal",
    });
    const url = new URL(panel.structuredContent.url);
    const api = (name, args, origin = url.origin) =>
      fetch(url.origin + "/api", {
        method: "POST",
        headers: {
          Origin: origin,
          Authorization: "Bearer " + url.hash.slice(1),
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ name, arguments: args }),
      });
    assert.equal(
      (await api("bro_manage", { op: "disconnect", context })).status,
      400,
    );
    assert.equal(
      (await api("bro_ui", { view: "workspace" }, "https://example.org"))
        .status,
      400,
    );
    const view = await (await api("bro_ui", { view: "workspace" })).json();
    assert.equal(view.context, undefined);
    assert.deepEqual(view.roles, []);
    const { pid } = JSON.parse(fs.readFileSync(path.join(cwd, "bridge.json")));
    assert.ok(run("start").includes(String(pid)));
    run("stop");
    const result = await call("bro_workspace", {});
    assert.equal(result._meta.bro.projects[0].name, "测试项目");
    assert.notEqual(result._meta.bro.context, context);
  },
);

test("Antigravity 左栏只向持有宿主令牌的管理页开放工作区", async (t) => {
  const { run, launch } = fixture(t);
  const dest = run("prepare", "antigravity").trim();
  const folder = path.join(dest, "sidecars/workspace");
  const config = JSON.parse(fs.readFileSync(path.join(folder, "sidecar.json")));
  assert.equal(
    config.ui_config.views[0].entrypoint,
    "SIDECAR_UI_ENTRYPOINT_SIDEBAR",
  );
  assert.equal(config.ui_config.views[0].title, "布洛");
  const { createServer } = await import("node:net");
  const probe = createServer();
  await new Promise((resolve) => probe.listen(0, "127.0.0.1", resolve));
  const port = probe.address().port;
  await new Promise((resolve) => probe.close(resolve));
  const url = "http://127.0.0.1:" + port;
  const token = crypto.randomUUID();
  launch(config.command, config.args, {
    cwd: folder,
    env: {
      ...process.env,
      ANTIGRAVITY_SIDECAR_WEB_PORT: String(port),
      ANTIGRAVITY_SIDECAR_UI_TOKEN: token,
    },
  });
  let page;
  for (let i = 0; i < 80 && !page; i++) {
    page = await fetch(url).catch(() => null);
    if (!page) await new Promise((resolve) => setTimeout(resolve, 50));
  }
  assert.ok(page?.ok);
  const markup = await page.text();
  assert.match(markup, /从 Antigravity 导入/);
  assert.ok(!markup.includes(token));
  new Function(markup.split("<script>")[1].split("</script>")[0]);
  const post = (name, args, key = token) =>
    fetch(url + "/api", {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Sidecar-Token": key },
      body: JSON.stringify({
        name,
        arguments: args,
        host: "codex",
        command: "stop",
      }),
    });
  assert.equal(
    (await post("bro_manage", { op: "connect" }, "wrong")).status,
    403,
  );
  assert.equal((await post("bro_status", {})).status, 400);
  const state = await (await post("bro_ui", { view: "workspace" })).json();
  assert.equal(state.hostName, "antigravity");
  assert.equal(state.managed, false);
  assert.equal(state.context, undefined);
  const connected = await (await post("bro_manage", { op: "connect" })).json();
  assert.ok(connected.managed && connected.context);
});

test(
  "Codex 全局入口提示未读，关闭系统通知仍保留，读完或断开工作区后清除",
  { timeout: 25000 },
  async (t) => {
    const { cwd, client, run } = fixture(t);
    const store = new Store(cwd);
    const unread = crypto.randomUUID();
    store.s.logs.push({
      id: crypto.randomUUID(),
      unread,
      direction: "in",
      question: "私有问题",
      status: "已答复",
    });
    store.s.notifications = false;
    store.save();
    assert.equal(fs.existsSync(sidebarMarker(cwd)), false);
    run("start", "codex");
    const c = client("codex");
    const init = await c.rpc("initialize", { protocolVersion: "2025-11-25" });
    assert.equal(init.capabilities.tools.listChanged, true);
    c.notify("notifications/initialized");
    const list = async () => (await c.rpc("tools/list")).tools;
    const tool = (rows) => rows.find((x) => x.name === "bro_workspace");
    const before = await list();
    assert.equal(tool(before).title, "布洛");
    const changed = async () =>
      assert.deepEqual(await c.event(), {
        jsonrpc: "2.0",
        method: "notifications/tools/list_changed",
      });
    const connect = async () =>
      (await c.call("bro_manage", { op: "connect", workspace: "personal" }))
        ._meta.bro.context;
    const context = await connect();
    await changed();
    const active = await list();
    assert.equal(tool(active).title, "布洛 · 1");
    assert.equal(tool(active).annotations.title, "布洛 · 1");
    assert.deepEqual(tool(active)._meta, tool(before)._meta);
    assert.deepEqual(
      active.filter((x) => x.name !== "bro_workspace"),
      before.filter((x) => x.name !== "bro_workspace"),
    );
    assert.equal(fs.readFileSync(sidebarMarker(cwd), "utf8"), "1");
    assert.ok(!JSON.stringify(active).includes("私有问题"));
    await c.call("bro_manage", { op: "disconnect", context });
    await changed();
    assert.deepEqual(await list(), before);
    const fresh = await connect();
    await changed();
    assert.equal(tool(await list()).title, "布洛 · 1");
    await c.call("bro_manage", {
      op: "update",
      context: fresh,
      fields: { kind: "readMessages", value: unread },
    });
    await changed();
    assert.deepEqual(await list(), before);
  },
);
