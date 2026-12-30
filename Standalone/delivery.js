import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { check, id } from "./identity.js";
import { line } from "./ledger.js";

// 只记住本人选择的目录及其文件系统身份。被移动或替换后需要重新选择。
export function deliveryFolder(folder) {
  check(
    typeof folder === "string" && path.isAbsolute(folder),
    "请选择收件文件夹",
  );
  const root = fs.realpathSync(folder),
    st = fs.statSync(root, { bigint: true });
  check(
    st.isDirectory() &&
      root !== path.parse(root).root &&
      root !== os.homedir() &&
      !root.split(path.sep).some((name) => name.startsWith(".")),
    "请选择一个专用的非隐藏子目录",
  );
  fs.accessSync(root, fs.constants.W_OK);
  return { root, device: String(st.dev), inode: String(st.ino) };
}

export function validateDocument(title, body) {
  check(
    line(title, 80) &&
      typeof body === "string" &&
      body.trim() &&
      body.length <= 2000 &&
      !body.includes("\0"),
    "请填写标题和正文，正文最多 2000 字",
  );
}

export function deliver(folder, sender, title, body) {
  validateDocument(title, body);
  const current = deliveryFolder(folder.root);
  check(
    current.root === folder.root &&
      current.device === folder.device &&
      current.inode === folder.inode,
  );
  const date = new Date().toISOString();
  // 文件名和扩展名均由接收端生成，标题只作为纯文本保存。
  const file = "Bro-" + date.slice(0, 10) + "-" + id() + ".txt";
  fs.writeFileSync(
    path.join(current.root, file),
    [title, "来自 " + sender, "收件时间 " + date, "", body].join("\n"),
    { flag: "wx", mode: 0o600, flush: true },
  );
  return file;
}
