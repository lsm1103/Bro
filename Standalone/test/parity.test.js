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

test("共用管理页面的操作在独立插件和 Mac 都有处理入口", () => {
  const read = (p) => fs.readFileSync(new URL(p, import.meta.url), "utf8");
  const ui = read("../../Codex/plugins/bro/ui/manage.js");
  const tools = JSON.parse(read("../contract.json")).tools;
  const control = tools.find((x) => x.name === "bro_manage");
  const ops = control.inputSchema.properties.op.enum;
  const mac = read("../../Codex/plugins/bro/server.py")
    .split('tool("bro_manage"')[1]
    .split('tool("bro_status"')[0];
  const macHandlers = [
    "Contacts/BroActions",
    "Domain/CodexService",
    "Domain/CodexConsole",
  ]
    .map((f) => read("../../Sources/Bro/" + f + ".swift"))
    .join("\n");
  const independent = read("../workspace.js");
  for (const op of new Set(
    [...ui.matchAll(/change\("([a-zA-Z]+)"/g)]
      .map((m) => m[1])
      .concat(["connect", "stopProject", "leaveProject", "revokeShare"]),
  )) {
    assert.ok(ops.includes(op), op);
    assert.ok(mac.includes('"' + op + '"'), op);
    assert.ok(macHandlers.includes('"' + op + '"'), op);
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
