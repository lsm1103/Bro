// 在发布者本机执行，输出经插件内置公钥验证的公开更新声明。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { createPrivateKey, sign } from "node:crypto";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { check, pin } from "./identity.js";
import { manifest } from "./updates.js";
import pkg from "./package.json" with { type: "json" };

const file = fileURLToPath(new URL("./dist/bro.cjs", import.meta.url));
const hash = pin(fs.readFileSync(file));
check(
  execFileSync(process.execPath, [file], { encoding: "utf8" }).trim() ===
    "布洛 " + pkg.version,
  "成品版本不符",
);
const folder = path.join(
  os.homedir(),
  "Library/Application Support/BroPublisher",
);
const secure = (s) => s.uid === process.getuid() && !(s.mode & 0o077);
const dir = fs.lstatSync(folder);
check(dir.isDirectory() && secure(dir), "请检查发布者目录权限");
const fd = fs.openSync(
  path.join(folder, "ed25519.key"),
  fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK,
);
try {
  const stat = fs.fstatSync(fd);
  check(
    stat.isFile() && secure(stat) && stat.nlink === 1 && stat.size === 32,
    "请检查发布密钥权限",
  );
  const key = createPrivateKey({
    format: "der",
    type: "pkcs8",
    key: Buffer.concat([
      Buffer.from("302e020100300506032b657004220420", "hex"),
      fs.readFileSync(fd),
    ]),
  });
  const line = "bro-plugin-v1 version=" + pkg.version + " sha256=" + hash;
  const sig = sign(
    null,
    Buffer.from("lsm1103/Bro\n" + line + "\n"),
    key,
  ).toString("base64");
  const doc = "<!-- " + line + " ed25519=" + sig + " -->";
  check(manifest(doc, pkg.version).sha === hash);
  console.log(doc);
} finally {
  fs.closeSync(fd);
}
