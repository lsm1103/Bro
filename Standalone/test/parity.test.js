import test from "node:test";
import assert from "node:assert/strict";
import { generateKeyPairSync, sign } from "node:crypto";
import fs from "node:fs";
import { manifest, checkFile, active } from "../updates.js";
import { pin } from "../identity.js";

test("独立更新只信任发布者签名，拒绝篡改、重复和降级", () => {
  const { publicKey, privateKey } = generateKeyPairSync("ed25519");
  const data = Buffer.from("测试"),
    hash = pin(data);
  const line = "bro-plugin-v1 version=0.8.10 sha256=" + hash;
  const sig = sign(
    null,
    Buffer.from("lsm1103/Bro\n" + line + "\n"),
    privateKey,
  ).toString("base64");
  const doc = "<!-- " + line + " ed25519=" + sig + " -->";
  assert.ok(manifest(doc, "0.8.9", publicKey).newer);
  assert.equal(manifest(doc, "0.8.10", publicKey).newer, false);
  assert.throws(() => manifest(doc, "0.8.11", publicKey));
  assert.throws(() => manifest(doc, "0.8.9"));
  assert.throws(() => manifest(doc + "\n" + doc, "0.8.9", publicKey));
  assert.throws(() =>
    manifest(doc.replace("0.8.10", "0.9.0"), "0.8.9", publicKey),
  );
  checkFile(data, hash);
  assert.throws(() => checkFile(Buffer.from("篡改"), hash));
  const net = {
    out: new Map(),
    incoming: new Map(),
    links: new Set(),
    codes: {},
    requests: [],
  };
  const svc = { net, waiting: new Map() };
  assert.equal(active(svc), false);
  net.codes.offer = {};
  assert.equal(active(svc), true);
});

test("管理页面的操作在插件契约和后台都有处理入口", () => {
  const read = (p) => fs.readFileSync(new URL(p, import.meta.url), "utf8");
  const ui = read("../../Codex/plugins/bro/ui/manage.js");
  const tools = JSON.parse(read("../contract.json")).tools;
  const control = tools.find((x) => x.name === "bro_manage");
  const ops = control.inputSchema.properties.op.enum;
  const independent = read("../workspace.js");
  for (const op of new Set(
    [...ui.matchAll(/change\("([a-zA-Z]+)"/g)]
      .map((m) => m[1])
      .concat(["connect", "stopProject", "leaveProject", "revokeShare"]),
  )) {
    assert.ok(ops.includes(op), op);
    assert.ok(independent.includes('"' + op + '"'), op);
  }
  assert.ok(
    control.inputSchema.properties.fields.properties.code.maxLength >= 8,
  );
  for (const label of [
    "分享插件",
    "生成邀请码",
    "输入邀请码",
    "测试连接",
    "检查更新",
  ])
    assert.ok(ui.includes(label));
});

import { reviewTarget, focusReview } from "../notifications.js";
import { matchMemory } from "../history.js";
test("Codex 通知只打开布洛入口，目标咨询仅在本机传递，过期不再跳转", () => {
  const service = {
    s: { managed: { codex: true, claude: true } },
    waiting: new Map([["咨询甲", {}]]),
  };
  const url = reviewTarget(service, "codex", "咨询甲", () => assert.fail());
  assert.equal(
    url,
    "codex://mcp-app/bro@bro-local/bro_workspace?review=" +
      service.reviewFocus.nonce,
  );
  assert.notEqual(reviewTarget(service, "codex", "咨询甲"), url);
  assert.ok(!url.includes("咨询甲"));
  const state = () => ({ managed: true, audit: [] });
  assert.equal(focusReview(service, "codex", state()).focus, "咨询甲");
  assert.equal(focusReview(service, "claude", state()).focus, undefined);
  assert.equal(
    reviewTarget(service, "claude", "咨询甲", (p) => p.focus),
    "咨询甲",
  );
  service.waiting.clear();
  assert.equal(focusReview(service, "codex", state()).focus, undefined);
  assert.equal(reviewTarget(service, "codex", "咨询甲"), undefined);
});
test("已有项目按上下文优先匹配，多个项目不猜测", () => {
  const d = { project: "新版" },
    s = { local: ["新版", "旧版"], memories: { a: d } };
  assert.equal(matchMemory(s, "新版", "旧版"), d);
  assert.equal(matchMemory(s, "旧版", "新版"), undefined);
  assert.equal(matchMemory(s, "", "新版与旧版"), undefined);
  assert.equal(matchMemory(s, "", "新 版需求"), d);
});
