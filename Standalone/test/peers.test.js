import test from "node:test";
import assert from "node:assert/strict";
import { peer, bind, invite, wait } from "./helpers.js";
test("双方确认、签名校验、创建者离线直连与撤销", async (t) => {
  const a = await peer(t, "甲"),
    b = await peer(t, "乙"),
    c = await peer(t, "丙");
  await bind(a, b);
  await bind(a, c);
  assert.equal((await b.ask(a.me.id, null, "你好")).text, "答复你好");
  const p = a.create("测试/中文");
  await invite(a, b, p);
  await invite(a, c, p);
  await wait(() => b.ready(c.me.id, p.id) && c.ready(b.me.id, p.id));
  assert.equal(c.ready(b.me.id), false);
  const bad = structuredClone(a.s.rosters[p.id]);
  bad.body.generation++;
  assert.throws(() => b.merge(bad, a.me.id, a.card.pin));
  a.stop();
  await wait(() => !b.ready(a.me.id));
  assert.equal((await b.ask(c.me.id, p.id, "问题")).text, "答复问题");
  c.remove(p.id, c.me.id);
  await wait(() => !b.common(c.me.id).length);
  await assert.rejects(b.ask(c.me.id, p.id, "问题"));
});
