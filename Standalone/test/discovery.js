import test from "node:test";
import assert from "node:assert/strict";
import { temp, wait } from "./helpers.js";
import { openService } from "../service.js";
test("本机真实局域网发现、中文名片、隐藏与主动绑定", async (t) => {
  const a = await openService(temp(t)),
    b = await openService(temp(t));
  for (const service of [a, b]) {
    t.after(() => service.net.stop());
    await service.control("codex", { op: "connect" });
    await service.control("codex", {
      op: "profile",
      context: service.context,
      fields: {
        name: service === a ? "测试甲" : "测试乙",
        broName: "布洛",
        visible: String(service === b),
      },
    });
  }
  const m = b.net.me.id;
  await wait(() => a.net.near.has(m));
  assert.equal(a.net.near.get(m).person.name, "测试乙");
  a.net.connect(a.net.near.get(m));
  await wait(() => a.net.requests.length && b.net.requests.length);
  for (const n of [a.net, b.net])
    n.confirm(n.requests[0].id, n.requests[0].code);
  await wait(() => a.net.ready(m));
  b.net.s.visible = false;
  b.net.advertise();
  await wait(() => !a.net.near.has(m));
  assert.ok(a.net.ready(m));
});
