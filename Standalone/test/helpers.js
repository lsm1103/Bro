import { Peers } from "../peers.js";
import { fresh } from "../ledger.js";
import { identity } from "../identity.js";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import assert from "node:assert/strict";
export async function wait(f) {
  for (let n = 0; n < 200; n++) {
    if (f()) return;
    await sleep(25);
  }
  assert.fail(String(f));
}
export function temp(t) {
  const dir = mkdtempSync(join(tmpdir(), "布洛 测试-"));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}
export async function peer(t, name) {
  const dir = temp(t),
    s = fresh();
  s.visible = true;
  Object.assign(s.me, { name, broName: name + "的布洛" });
  const net = new Peers(s, await identity(dir, s.me.id), () => {});
  net.onAsk = ({ text }) => ({ status: "answered", text: "答复" + text });
  await net.start(true);
  t.after(() => net.stop());
  return net;
}
export async function bind(a, b) {
  a.connect(b.card);
  await wait(() => a.requests.length && b.requests.length);
  assert.equal(a.requests[0].code, b.requests[0].code);
  for (const p of [a, b]) p.confirm(p.requests[0].id, p.requests[0].code);
  await wait(() => a.ready(b.me.id) && b.ready(a.me.id));
}
export async function invite(a, b, p) {
  a.invite(p.id, b.me.id);
  await wait(() => b.s.invites.length);
  b.decide(b.s.invites[0].id, "accept");
  await wait(() => a.ready(b.me.id, p.id) && b.ready(a.me.id, p.id));
}
