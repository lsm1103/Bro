import test from "node:test";
import assert from "node:assert/strict";
import { peer, bind, invite, wait } from "./helpers.js";
import { peerAddress } from "../peers.js";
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
test("旧版未核验名额保留在项目，不能取得项目权限", async (t) => {
  const a = await peer(t, "甲"),
    b = await peer(t, "乙");
  const p = a.create("迁移");
  p.members.push(b.me);
  p.memberships[b.me.id] = p.revision;
  a.s.awaitingMigration = { [p.id]: [b.me.id] };
  a.seal();
  assert.equal(a.s.rosters[p.id].body.cards[b.me.id], undefined);
  const signed = a.s.rosters[p.id];
  signed.body.project = Object.fromEntries(Object.entries(p).reverse());
  a.seal();
  assert.equal(a.s.rosters[p.id], signed);
  assert.equal(a.reserved(b.me.id), true);
  a.online.set(b.me.id, {
    remote: true,
    socket: {},
    scopes: {
      [p.id]: { sender: p.revision, recipient: p.memberships[a.me.id] },
    },
  });
  assert.equal(a.ready(b.me.id, p.id), false);
  a.online.delete(b.me.id);
  a.remove(p.id, b.me.id);
  assert.equal(a.reserved(b.me.id), false);
});

test("附近发现优先使用收到广播的 IPv4 来源地址", () => {
  assert.equal(
    peerAddress({
      referer: { address: "192.0.2.10" },
      addresses: ["198.51.100.20", "192.0.2.10"],
    }),
    "192.0.2.10",
  );
  assert.equal(
    peerAddress({
      referer: { address: "fe80::1" },
      addresses: ["198.51.100.20", "fe80::1"],
    }),
    "198.51.100.20",
  );
});
