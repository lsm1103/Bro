import { gzipSync } from "node:zlib";
import fs from "node:fs";
import { build } from "esbuild";
const root = "../Codex/plugins/bro/";
const read = (file) => fs.readFileSync(root + file, "utf8");
const files = Object.fromEntries(
  [
    "plugin.json",
    "skills/bro/SKILL.md",
    "ui/app.js",
    "ui/index.html",
    "ui/manage.css",
    "ui/manage.js",
    "ui/style.css",
  ].map((f) => [f, read(f)]),
);
for (const f of ["assets/glyph.png", "assets/logo.png"])
  files[f] = fs.readFileSync(root + f).toString("base64");
files.history = fs.readFileSync("../Resources/history.cjs", "utf8");
files.local = fs.readFileSync("local.js", "utf8");
files.lock = JSON.parse(fs.readFileSync("../Adapters/package-lock.json"));
const acp = "node_modules/@agentclientprotocol/codex-acp/";
files.acp = gzipSync(fs.readFileSync(acp + "dist/index.js")).toString("base64");
files.license = fs.readFileSync(acp + "LICENSE", "utf8");
files.market = JSON.parse(read("../../.agents/plugins/marketplace.json"));
const notices = [];
for (const [key, meta] of Object.entries(
  JSON.parse(fs.readFileSync("package-lock.json")).packages,
)) {
  if (!key || meta.dev) continue;
  const name = fs
    .readdirSync(key)
    .find((f) => /^license(\.txt|\.md)?$/i.test(f));
  if (!name) throw Error("未找到许可文件 " + key);
  notices.push(
    key.slice(13) +
      " " +
      meta.version +
      "\n" +
      fs.readFileSync(key + "/" + name, "utf8"),
  );
}
files.notices = notices.join("\n\n");
const result = await build({
  entryPoints: ["main.js"],
  platform: "node",
  target: "node22",
  bundle: true,
  minify: true,
  write: false,
  format: "cjs",
  legalComments: "inline",
  define: { ASSETS: JSON.stringify(files), "import.meta.url": "undefined" },
});
fs.mkdirSync("dist", { recursive: true });
fs.writeFileSync("dist/bro.cjs", result.outputFiles[0].contents);
