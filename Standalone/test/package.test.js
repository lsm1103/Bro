import test from "node:test";
import assert from "node:assert/strict";
import { spawn, execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { createInterface } from "node:readline";
import { temp } from "./helpers.js";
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
  t.after(() => {
    run("stop");
    cleanup();
  });
  const client = (host) => {
    const child = spawn(process.execPath, [entry, "mcp", host], {
      env,
      stdio: ["pipe", "pipe", "inherit"],
    });
    t.after(() => child.kill());
    const lines = createInterface({ input: child.stdout })[
      Symbol.asyncIterator
    ]();
    let id = 0;
    const rpc = async (method, params = {}) => {
      child.stdin.write(
        JSON.stringify({ jsonrpc: "2.0", id: ++id, method, params }) + "\n",
      );
      const row = JSON.parse((await lines.next()).value);
      assert.equal(row.id, id);
      assert.ok(!row.error);
      return row.result;
    };
    return {
      rpc,
      call: (name, args) => rpc("tools/call", { name, arguments: args }),
    };
  };
  return { cwd, run, client };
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
