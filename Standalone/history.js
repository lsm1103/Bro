import { matches, permitted } from "./sources.js";
import { execFile } from "node:child_process";
import fs from "node:fs";
import { check } from "./identity.js";
import { line } from "./ledger.js";

export function history(dir, fields) {
  const source =
    typeof ASSETS !== "undefined"
      ? ASSETS.history
      : fs.readFileSync(
          new URL("../Resources/history.cjs", import.meta.url),
          "utf8",
        );
  return new Promise((resolve, reject) => {
    const child = execFile(
      process.execPath,
      ["--no-warnings", "-e", source],
      { windowsHide: true, maxBuffer: 1900000, timeout: 145000 },
      (error, out) => {
        try {
          check(!error, "读取超时，请按项目分批导入。");
          const data = JSON.parse(out);
          check(!data.error, data.error);
          resolve(data);
        } catch (e) {
          reject(e);
        }
      },
    );
    child.stdin.on("error", () => {});
    child.stdin.end(JSON.stringify({ ...fields, dir }));
  });
}

export function matchMemory(s, project, question) {
  const docs = Object.values(s.memories || {});
  const candidates = project ? [project] : matches(s, question);
  if (candidates.length !== 1) return;
  const matched = docs.filter((d) => d.project === candidates[0]);
  return matched.length === 1 ? matched[0] : undefined;
}
export async function manageHistory(service, host, f) {
  const { s, store } = service,
    { kind, id, project } = f;
  const docs = (s.memories ||= {});
  const doc = Object.hasOwn(docs, id) ? docs[id] : null;
  const group = doc && service.group(doc.project);
  const active = (d, p) =>
    !!p?.members.some(
      (x) =>
        x.id !== service.net.me.id && permitted(d, p, x.id, service.net.me.id),
    );
  if (kind === "historySaved")
    return {
      projects: Object.values(docs).map((d) => ({
        id: d.id,
        version: d.version,
        project: d.project,
        provider: d.id.startsWith("a") ? "Antigravity" : "Codex",
        count: d.count,
        skipped: d.skipped,
        enabled: d.contacts === true || active(d, service.group(d.project)),
      })),
    };
  check(
    [
      "historyList",
      "historyImport",
      "historyThread",
      "historyView",
      "historyForget",
      "historyAuto",
      "historyFind",
      "historyPreview",
      "historyQuote",
    ].includes(kind),
  );
  const write = ["historyImport", "historyForget", "historyAuto"].includes(
    kind,
  );
  if (write) check(f.confirmed === "true", "请先确认");
  if (!["historyList", "historyThread", "historyImport"].includes(kind))
    check(doc, "记忆已移除");
  if (kind === "historyPreview") {
    check(doc && doc.version === f.version, "项目记忆已变化，请刷新");
    const result = await history(store.dir, {
      kind,
      id,
      version: doc.version,
      question: f.answer || "",
    });
    check(s.managed[host] && docs[id] === doc, "项目记忆已变化，请刷新");
    return result;
  }
  if (kind === "historyAuto") {
    check(!doc.access, "请在项目中按成员设置授权");
    if (f.enabled === "true") {
      check(
        group && group.revision === f.revision && doc.version === f.version,
        "请核对项目成员和记忆版本",
      );
      doc.group = group.id;
      doc.revision = group.revision;
    } else {
      delete doc.group;
      delete doc.revision;
    }
    store.save();
    return {};
  }
  if (kind === "historyImport") {
    check(
      line(project, 48) &&
        (!doc ||
          (!doc.contacts &&
            !doc.access &&
            f.audience !== "all" &&
            doc.project === project)) &&
        !Object.values(docs).some(
          (d) => d.id !== id && d.id[0] === id?.[0] && d.project === project,
        ),
      "项目名称已关联其他记忆，请换个名字。",
    );
  }
  if (write)
    check(
      !service.jobs?.size && !service.importing,
      "正在处理其他项目，请稍后再试",
    );
  if (write) service.importing = true;
  try {
    const result = await history(store.dir, {
      kind,
      id,
      project,
      display: f.display,
      version: kind === "historyQuote" ? f.version : undefined,
      question: f.answer || "",
    });
    check(s.managed[host], "工作区已关闭");
    if (kind === "historyImport") {
      if (!s.local.includes(project)) s.local.push(project);
      const { count, version, skipped } = result;
      docs[id] = { id, project, count, version, skipped };
      if (f.audience === "all") {
        docs[id].contacts = true;
      }
      if (id.startsWith("a")) docs[id].title = "Antigravity · " + result.title;
      store.save();
    }
    if (kind === "historyForget") {
      delete docs[id];
      store.save();
    }
    return result;
  } finally {
    if (write) service.importing = false;
  }
}
