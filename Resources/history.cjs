// 只在本人打开选择器、明确导入或使用已授权记忆时启动。参数和结果只走本机管道。
const fs = require("node:fs"),
  path = require("node:path"),
  os = require("node:os"),
  crypto = require("node:crypto");
const hash = (s) => crypto.createHash("sha256").update(s).digest("hex");
const home = path.resolve(
  process.env.CODEX_HOME || path.join(os.homedir(), ".codex"),
);
const fail = (message) => {
  throw Object.assign(new Error(message), { public: true });
};
const clean = (s) =>
  String(s || "")
    .replace(/[\x00-\x1f]+/g, " ")
    .trim();
const safe = (s) =>
  !/(?:BEGIN .*PRIVATE KEY|(?:api[_-]?key|password|token|secret|密码|密钥)\s*[:=：]|sk-[\w-]{16,}|Bearer\s+[\w.-]{12,})/i.test(
    s,
  );
const terms = (s) => {
  const set = new Set();
  for (const m of s.toLowerCase().matchAll(/[a-z0-9_]{2,}|(?=([一-鿿]{2}))/g))
    set.add(m[1] || m[0]);
  return set;
};
const gemini = path.resolve(
  process.env.BRO_GEMINI_HOME || path.join(os.homedir(), ".gemini"),
);
const agyRoot = path.join(gemini, "antigravity");
const agyProject = (id) => /^a[0-9a-f]{64}$/.test(id);
function antigravityCatalog() {
  const configs = path.join(gemini, "config", "projects");
  const projects = new Map(),
    all = [];
  if (!fs.existsSync(configs))
    fail("没有找到 Antigravity 项目，请先在桌面端创建项目。");
  for (const entry of fs.readdirSync(configs, { withFileTypes: true })) {
    if (!entry.isFile() || !entry.name.endsWith(".json")) continue;
    try {
      const file = path.join(configs, entry.name);
      if (fs.statSync(file).size > 2 * 1024 * 1024) continue;
      const p = JSON.parse(fs.readFileSync(file, "utf8"));
      if (
        !p.id ||
        p.id + ".json" !== entry.name ||
        p.sidecar ||
        p.id === "default-cli-project" ||
        !clean(p.name)
      )
        continue;
      projects.set(p.id, {
        id: "a" + hash(p.id),
        name: clean(p.name).slice(0, 96),
        threads: [],
      });
    } catch {
      /* 跳过未写完的配置 */
    }
  }
  const database = path.join(agyRoot, "conversation_summaries.db");
  if (fs.existsSync(database)) {
    let db;
    try {
      const { DatabaseSync } = require("node:sqlite");
      db = new DatabaseSync(database, { readOnly: true });
      // 只使用明确的项目归属和未归档标记，不按目录推测，也不读搜索库正文。
      for (const row of db
        .prepare(
          "SELECT conversation_id, project_id, title FROM conversation_summaries " +
            "WHERE parent_conversation_id='' AND source='' AND conversation_id IN " +
            "(SELECT conversation_id FROM conversations_fts WHERE archived=0) ORDER BY last_modified_time DESC",
        )
        .iterate()) {
        const project = projects.get(row.project_id),
          id = row.conversation_id;
        if (!project || !/^[\w-]{1,120}$/.test(id)) continue;
        const file = path.join(
          agyRoot,
          "brain",
          id,
          ".system_generated",
          "logs",
          "transcript.jsonl",
        );
        if (!fs.existsSync(file)) continue;
        const title = clean(row.title).slice(0, 100) || "未命名对话";
        const t = {
          id: "agy:" + id,
          agy: true,
          file,
          project: project.name,
          title: safe(title) ? title : "已隐藏敏感标题",
        };
        project.threads.push(t);
        all.push(t);
      }
    } catch {
      fail(
        "无法读取 Antigravity 对话索引，请检查桌面端数据格式和 Node.js 版本（需 22.13 或更高）。",
      );
    } finally {
      db?.close();
    }
  }
  return { all, projects: [...projects.values()] };
}
function catalog(agy = false) {
  if (agy) return antigravityCatalog();
  const { DatabaseSync } = require("node:sqlite");
  const dbFile = fs
    .readdirSync(home)
    .filter((n) => /^state_\d+\.sqlite$/.test(n))
    .sort((a, b) => b.localeCompare(a, "en", { numeric: true }))[0];
  if (!dbFile) fail("没有找到本机 Codex 项目，请先打开 Codex。");
  const db = new DatabaseSync(path.join(home, dbFile), { readOnly: true });
  try {
    let state = {};
    try {
      state = JSON.parse(
        fs.readFileSync(path.join(home, ".codex-global-state.json"), "utf8"),
      );
    } catch {}
    const projects = new Map(),
      roots = new Map();
    for (const { id, name } of db
      .prepare("select id,name from projects order by position")
      .all())
      projects.set(id, {
        id: "p" + hash(id),
        name: clean(name).slice(0, 96),
        threads: [],
      });
    for (const r of db
      .prepare("select project_id,path from project_roots")
      .all()) {
      const root = path.resolve(r.path);
      roots.set(root, roots.has(root) ? null : r.project_id);
    }
    const mapping =
      Object.values(
        state["app-server-project-id-by-legacy-project-id-by-host"] || {},
      ).find((m) => Object.values(m).some((id) => projects.has(id))) || {};
    const loose = new Set(state["projectless-thread-ids"] || []);
    const all = [];
    for (const r of db
      .prepare(
        "select id,rollout_path,cwd,title,project_id from threads where archived=0 and source in ('cli','vscode','app','desktop') order by updated_at desc",
      )
      .iterate()) {
      if (!/^[\w-]{1,120}$/.test(r.id)) continue;
      const legacy = state["thread-project-assignments"]?.[r.id]?.projectId;
      const pid =
        r.project_id ||
        (!loose.has(r.id) &&
          (legacy
            ? mapping[legacy] || legacy
            : roots.get(path.resolve(r.cwd))));
      const p = projects.get(pid);
      const t = {
        id: r.id,
        title: clean(r.title).slice(0, 100) || "未命名对话",
        project: p?.name || "",
        file:
          typeof r.rollout_path === "string" &&
          r.rollout_path.endsWith(".jsonl") &&
          !fs.existsSync(r.rollout_path) &&
          fs.existsSync(r.rollout_path + ".zst")
            ? r.rollout_path + ".zst"
            : r.rollout_path,
      };
      if (!safe(t.title)) t.title = "已隐藏敏感标题";
      p?.threads.push(t);
      all.push(t);
    }
    return { all, projects: [...projects.values()] };
  } finally {
    db.close();
  }
}
// Windows 用同一个系统接口解析目录与文件，兼容扩展路径和目录联接。
// 先解析实际位置再校验范围，避免用去掉前缀后的另一个路径打开文件。
const sessionPath =
  process.platform === "win32" ? fs.realpathSync.native : fs.realpathSync;
function openThread(t) {
  if (t.agy) {
    const expected = path.join(
      fs.realpathSync(agyRoot),
      "brain",
      t.id.slice(4),
      ".system_generated",
      "logs",
      "transcript.jsonl",
    );
    if (fs.realpathSync(t.file) !== expected || !fs.lstatSync(t.file).isFile())
      fail("Antigravity 对话文件不可用。");
    return fs.openSync(
      t.file,
      fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0),
    );
  }
  const root = sessionPath(path.join(home, "sessions"));
  const file = sessionPath(t.file);
  if (
    !file.startsWith(root + path.sep) ||
    !file.endsWith(
      t.id + (t.file.endsWith(".zst") ? ".jsonl.zst" : ".jsonl"),
    ) ||
    !fs.statSync(file).isFile()
  )
    fail("对话文件不可用。");
  return fs.openSync(file, "r");
}
// 行号、字节位置及摘要始终对应解压后的内容。只在本次子进程内缓存最近一条。
let cached;
function expanded(t, fd) {
  if (!t.file.endsWith(".zst")) return null;
  if (cached?.file !== t.file) {
    const z = require("node:zlib");
    if (!z.zstdDecompressSync)
      fail("读取压缩对话需要 Node.js 22.15 或更高版本。");
    if (fs.fstatSync(fd).size > 96 * 1024 * 1024) fail("压缩对话过大");
    cached = null;
    cached = {
      file: t.file,
      data: z.zstdDecompressSync(fs.readFileSync(fd), {
        maxOutputLength: 256 * 1024 * 1024,
      }),
    };
  }
  return cached.data;
}
function readRow(t, fd, r) {
  const data = expanded(t, fd);
  if (data) return data.subarray(r.pos, r.pos + r.len);
  const buf = Buffer.alloc(r.len);
  fs.readSync(fd, buf, 0, r.len, r.pos);
  return buf;
}
function message(line, t, rewind) {
  let row;
  try {
    row = JSON.parse(line);
  } catch {
    return;
  }
  if (t.agy) {
    if (Number.isSafeInteger(row?.step_index)) rewind?.(row.step_index);
    const user = row?.type === "USER_INPUT";
    if (
      (!user && row?.type !== "PLANNER_RESPONSE") ||
      row.tool_calls?.length ||
      typeof row.content !== "string"
    )
      return;
    const raw = row.content.trim();
    const text = user
      ? (
          raw.match(/<USER_REQUEST>([\s\S]*?)<\/USER_REQUEST>/)?.[1] ?? raw
        ).trim()
      : raw;
    if (
      !text ||
      /^(?:<|# AGENTS\.md|Error: The stream was interrupted)/i.test(text) ||
      !safe(text)
    )
      return;
    return {
      text,
      date:
        typeof row.created_at === "string" ? row.created_at.slice(0, 16) : "",
      who: user ? "提问" : "答复",
      step: row.step_index,
    };
  }
  const m = row.payload;
  if (
    row.type !== "response_item" ||
    m?.type !== "message" ||
    !["user", "assistant"].includes(m.role) ||
    m.phase === "commentary" ||
    !Array.isArray(m.content)
  )
    return;
  const text = m.content
    .filter((x) => ["input_text", "output_text"].includes(x.type))
    .map((x) => x.text)
    .join("\n")
    .trim();
  if (
    !text ||
    /^(?:<|# AGENTS\.md|# IDE context|\[Request interrupted)/i.test(text) ||
    !safe(text)
  )
    return;
  return {
    text,
    date: typeof row.timestamp === "string" ? row.timestamp.slice(0, 16) : "",
    who: m.role === "user" ? "提问" : "答复",
  };
}
async function* blocks(fd, t) {
  const data = expanded(t, fd);
  if (data) yield data;
  else
    for await (const block of fs.createReadStream(null, {
      fd,
      autoClose: false,
    }))
      yield block;
  yield Buffer.from("\n");
}
async function scan(t) {
  const fd = openThread(t),
    rows = [];
  // Antigravity 回退重写时，复用的步骤编号会替代旧分支。
  const checkpoints = [];
  function rewind(step) {
    while (checkpoints.length && checkpoints.at(-1).step >= step) {
      const prior = checkpoints.pop();
      rows.pop();
      ({ first, last, decision } = prior);
    }
  }
  let pos = 0,
    tail = Buffer.alloc(0),
    first = "",
    last = "",
    decision = "";
  try {
    for await (const block of blocks(fd, t)) {
      const buf = Buffer.concat([tail, block]);
      let start = 0,
        end;
      while ((end = buf.indexOf(10, start)) !== -1) {
        const line = buf.subarray(start, end),
          m = line.length < 2097152 && message(line, t, rewind);
        if (m) {
          if (t.agy) checkpoints.push({ step: m.step, first, last, decision });
          const brief = clean(m.text).slice(0, 260);
          if (m.who === "提问" && !first) first = brief;
          if (m.who === "答复") last = brief;
          const key = m.text
            .split(/[。！？\n]/)
            .find((s) =>
              /决定|采用|已完成|结论|确认|上线|验收|修复|待办|下一步|约定|截止/.test(
                s,
              ),
            );
          if (key) decision = clean(key).slice(0, 180);
          const tokens = [...terms(m.text.slice(0, 16000))].map((x) =>
            hash(x).slice(0, 8),
          );
          rows.push({
            date: m.date,
            pos,
            len: line.length,
            digest: hash(line),
            keys: tokens.join(" "),
          });
        }
        pos += line.length + 1;
        start = end + 1;
      }
      tail = Buffer.from(buf.subarray(start));
    }
  } finally {
    fs.closeSync(fd);
  }
  return {
    id: t.id,
    title: t.title,
    summary: [
      first && "需求 · " + first,
      decision && "要点 · " + decision,
      last && "最近答复 · " + last,
    ]
      .filter(Boolean)
      .join("\n"),
    rows,
  };
}
const brief = (t) => ({
  id: t.id,
  title: t.title,
  project: t.project || "",
  count: t.rows?.length || 0,
});
function search(threads, available, question, quotes) {
  const keys = [...terms(question.slice(0, 500))],
    tokens = keys.map((x) => hash(x).slice(0, 8));
  const results = [];
  for (const t of threads) {
    if (!available.has(t.id)) continue;
    const source = available.get(t.id);
    if (!fs.existsSync(source.file)) continue;
    if (source.agy && t.mark && stamp(source) !== t.mark) continue;
    if (!quotes) {
      const text = t.title + "\n" + t.summary;
      results.push({
        score: keys.filter((k) => text.toLowerCase().includes(k)).length,
        text,
      });
    } else
      for (const row of t.rows) {
        const set = new Set(row.keys.split(" "));
        results.push({
          score: tokens.filter((k) => set.has(k)).length,
          t,
          row,
        });
      }
  }
  let body = "";
  for (const hit of results
    .sort((a, b) => b.score - a.score)
    .slice(0, quotes ? 8 : 12)) {
    if (!hit.score && question) continue;
    if (!quotes) body += hit.text + "\n\n";
    else {
      const { t, row } = hit,
        fd = openThread(available.get(t.id));
      try {
        const buf = readRow(available.get(t.id), fd, row);
        if (hash(buf) !== row.digest) continue;
        const m = message(buf, available.get(t.id));
        if (!m) continue;
        const at =
          keys
            .map((k) => m.text.toLowerCase().indexOf(k))
            .find((i) => i >= 0) || 0;
        body +=
          "【" +
          t.title +
          " · " +
          m.who +
          "】\n" +
          m.text.slice(Math.max(0, at - 350), at + 1600) +
          "\n\n";
      } finally {
        fs.closeSync(fd);
      }
    }
  }
  return body.trim().slice(0, 11500);
}
// 持续来源只在用户选择的根内查找普通文本。索引保留摘要和行指纹，原文按需读取。
function directory(folder) {
  const root = fs.realpathSync(folder),
    files = [];
  if (
    root !== folder ||
    root === path.parse(root).root ||
    root === os.homedir() ||
    root === home
  )
    fail("请选择具体项目目录。");
  let skipped = 0,
    visited = 0,
    total = 0;
  function visit(base, depth) {
    for (const e of fs.readdirSync(base, { withFileTypes: true })) {
      if (
        ++visited > 50000 ||
        files.length >= 3000 ||
        total > 96 * 1024 * 1024
      ) {
        skipped++;
        break;
      }
      if (
        /^(?:\.|node_modules$|vendor$|build$|dist$|coverage$|target$)|secret|credential|password|private[_-]?key|密钥|密码|\.min\./i.test(
          e.name,
        )
      )
        continue;
      const file = path.join(base, e.name);
      try {
        if (e.isSymbolicLink() || fs.realpathSync(file) !== file) continue;
        if (e.isDirectory()) {
          if (depth < 15) visit(file, depth + 1);
          else skipped++;
          continue;
        }
        if (
          !e.isFile() ||
          !/[.](mdx?|txt|rst|js|ts|tsx|jsx|py|swift|kt|java|go|rs|vue|html|css|c|cpp|h|cs|rb|sql|dart)$/i.test(
            e.name,
          )
        )
          continue;
        const st = fs.lstatSync(file);
        if (st.nlink !== 1 || st.size > 1048576 || !st.size) {
          skipped++;
          continue;
        }
        total += st.size;
        const title = path.relative(root, file);
        if (safe(title))
          files.push({ file, title, id: hash(title), folder: root });
      } catch {
        skipped++;
      }
    }
  }
  visit(root, 0);
  return { files, skipped };
}
function fileText(t) {
  if (
    fs.realpathSync(t.file) !== t.file ||
    !t.file.startsWith(t.folder + path.sep)
  )
    fail("文件位置已改变");
  const fd = fs.openSync(
    t.file,
    fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0),
  );
  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile() || st.nlink !== 1 || st.size > 1048576) return "";
    const text = fs.readFileSync(fd, "utf8");
    return text.includes("\0") || !safe(text) ? "" : text;
  } finally {
    fs.closeSync(fd);
  }
}
function stamp(t) {
  if (!t.folder) fs.closeSync(openThread(t));
  const st = fs.statSync(t.file);
  return [st.size, st.mtimeMs, st.ctimeMs, t.title].join("/");
}
function extract(rows, keywords) {
  const words = [...terms(keywords)],
    ranked = [];
  for (const [i, r] of rows.entries()) {
    const text = r.text.toLowerCase(),
      score = words.reduce((n, w) => n + Number(text.includes(w)), 0);
    ranked.push({ ...r, score, i });
  }
  return ranked.sort((a, b) => b.score - a.score || b.i - a.i);
}
function sourceRows(t, entry, start = 0) {
  if (t.folder) {
    const text = fileText(t);
    if (!text || hash(text) !== entry.digest) return [];
    return text
      .match(/[\s\S]{1,1400}/g)
      .map((text, i) => ({ text, at: "段" + (i + 1) }));
  }
  const fd = openThread(t),
    out = [];
  try {
    for (const [i, r] of entry.rows.entries()) {
      if (i < start) continue;
      const buf = readRow(t, fd, r);
      if (hash(buf) !== r.digest) return [];
      const m = message(buf, t);
      if (!m) return [];
      out.push({
        text: m.text,
        at: [r.date, m.who, i + 1].filter(Boolean).join(" "),
      });
    }
  } finally {
    fs.closeSync(fd);
  }
  return out;
}
async function collect(
  { dir, id, kind, folder, thread, project, version, question, previous, live },
  file,
) {
  const prior = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file)) : null;
  if (version && prior?.version !== version) fail("资料已更新，请刷新。");
  let files,
    skipped = 0;
  if (folder) ({ files, skipped } = directory(folder));
  else {
    const { all, projects } = catalog(agyProject(id));
    files = thread
      ? all.filter((t) => t.id === thread)
      : projects.find((p) => p.id === id)?.threads;
    if (!files) fail("项目已移除或无法读取。");
  }
  const map = new Map(files.map((t) => [t.id, t])),
    old = new Map(prior?.threads.map((t) => [t.id, t]));
  if (kind === "historySync") {
    const threads = [];
    for (const t of files) {
      try {
        const mark = stamp(t),
          o = old.get(t.id);
        if (o?.mark === mark) {
          threads.push(o);
          continue;
        }
        let item;
        if (t.folder) {
          const text = fileText(t);
          if (text)
            item = {
              id: t.id,
              title: t.title,
              summary: clean(text).slice(0, 360),
              digest: hash(text),
              rows: [],
            };
        } else {
          item = await scan(t);
          if (!item.rows.length) item = null;
        }
        if (!item || stamp(t) !== mark) {
          skipped++;
          continue;
        }
        threads.push({ ...item, mark });
      } catch {
        skipped++;
      }
    }
    if (!threads.length && !prior)
      fail("没有可读取的资料，请检查来源和本机文件。");
    const changed =
      !prior ||
      prior.skipped !== skipped ||
      threads.length !== old.size ||
      threads.some((t) => old.get(t.id)?.mark !== t.mark);
    const doc = changed
      ? {
          id,
          project,
          threads,
          skipped,
          version: crypto.randomUUID(),
          updated: Date.now(),
          body: threads
            .map((t) => "## " + t.title + "\n" + t.summary)
            .join("\n\n")
            .slice(0, 115000),
        }
      : prior;
    if (changed) {
      const tmp = file + "." + crypto.randomUUID();
      fs.writeFileSync(tmp, JSON.stringify(doc), { flag: "wx", mode: 0o600 });
      fs.renameSync(tmp, file);
    }
    return {
      version: doc.version,
      count: threads.length,
      skipped,
      updated: doc.updated,
      changed,
    };
  }
  const parts = [],
    current = {},
    offsets = {},
    overview =
      /哪些|进度|进展|最近|近期|汇总|概况|现状|总结|在做|待办|风险/.test(
        question.split("\n")[0],
      );
  let missing = 0;
  for (const t of prior.threads) {
    const f = map.get(t.id);
    try {
      if (!f || !fs.existsSync(f.file) || (t.mark && stamp(f) !== t.mark)) {
        missing++;
        continue;
      }
      current[t.id] = hash(t.mark || stamp(f));
      if (kind === "historyDigest" && !folder && previous?.[t.id]) {
        const prev = previous[t.id];
        if (
          prev.count <= t.rows.length &&
          prev.digest ===
            hash(
              JSON.stringify(t.rows.slice(0, prev.count).map((r) => r.digest)),
            )
        )
          offsets[t.id] = prev.count;
      }
      if (
        kind === "historyValidate" ||
        (kind === "historyDigest" && previous?.[t.id]?.mark === current[t.id])
      )
        continue;
      parts.push({
        t,
        f,
        score: extract([{ text: t.title + " " + t.summary }], question)[0]
          .score,
      });
    } catch {
      missing++;
    }
  }
  const signature = hash(JSON.stringify(current));
  if (kind === "historyValidate") return { missing, signature };
  const digest = kind === "historyDigest",
    limit = digest ? 24000 : 13500;
  const fingerprints = {},
    reset = Object.keys(previous || {}).some(
      (k) => current[k] !== previous[k].mark && offsets[k] === undefined,
    );
  if (digest && reset) return { reset: true };
  if (digest)
    for (const t of prior.threads)
      fingerprints[t.id] = {
        mark: current[t.id],
        count: t.rows.length,
        digest: hash(JSON.stringify(t.rows.map((r) => r.digest))),
      };

  let body = "",
    used = 0,
    omitted = 0;
  const snippets = [];
  for (const { t, f, score } of parts.sort((a, b) => b.score - a.score)) {
    if (digest && body.length >= limit) {
      omitted++;
      continue;
    }
    try {
      if (digest && offsets[t.id] === t.rows.length) continue;
      const rows = sourceRows(f, t, offsets[t.id]);
      if (!rows.length) {
        missing++;
        continue;
      }
      const head = "【" + t.title + "】";
      if (digest) {
        if (rows.some((r) => r.text.length > 2800)) omitted++;
        const block =
          head +
          "\n" +
          rows.map((r) => r.at + " " + r.text.slice(0, 2800)).join("\n");
        const quota = Math.min(
          9000,
          Math.max(900, Math.floor(limit / Math.max(1, parts.length)) - 8),
        );
        if (block.length > quota) omitted++;
        body +=
          (block.length > quota
            ? block.slice(0, Math.floor(quota / 5)) +
              "\n…\n" +
              block.slice(-Math.floor(quota * 0.8))
            : block) + "\n";
      } else {
        // 当前问题决定排序，前一轮仅辅助解析指代。优先提供含定位和验证结果的答复。
        const [focus, context = ""] = question.split("\n");
        const cause = /为什么|原因|怎么解决|如何解决|根因|误[一-鿿]/.test(
          focus,
        );
        const expandedQuery = focus.replace(/误([一-鿿]{2})/g, "误$1 错误$1");
        const ranked = extract(rows, expandedQuery);
        const phrases = [...expandedQuery.matchAll(/(?=([一-鿿]{3,4}))/g)].map(
          (m) => m[1],
        );
        const specific = [...focus.matchAll(/误([一-鿿]{2})/g)].flatMap((m) => [
          m[0],
          "错误" + m[1],
        ]);
        const hints = [...terms(context)];
        for (const r of ranked) {
          const related = r.score;
          r.score =
            (specific.some((k) => r.text.includes(k)) ? 120 : 0) +
            10 * phrases.filter((k) => r.text.includes(k)).length +
            related * 5 +
            Math.min(4, hints.filter((k) => r.text.includes(k)).length);
          if (cause && related && r.at.includes("答复")) {
            if (/定位|根因|原因|错误|导致/.test(r.text)) r.score += 12;
            if (/回归|验证|复现|修正|修复/.test(r.text)) r.score += 9;
          }
        }
        ranked.sort((a, b) => b.score - a.score || b.i - a.i);
        const picks = overview
          ? [...rows.slice(-2).reverse(), ...ranked.slice(0, 2)]
          : ranked.slice(0, 5);
        for (const r of picks) {
          const words = [...terms(focus)].filter((k) =>
            r.text.toLowerCase().includes(k),
          );
          const at = Math.max(
            0,
            r.text
              .toLowerCase()
              .indexOf(
                specific.find((k) => r.text.includes(k)) || words[0] || "",
              ) - 350,
          );
          snippets.push({
            score: Math.min(score, 5) + (r.score || 0) + 4 * words.length,
            id: t.id,
            text: head + r.at + " " + r.text.slice(at, at + 2300),
          });
        }
      }
    } catch {
      missing++;
    }
  }
  if (!digest) {
    const seen = new Set(),
      ids = new Set();
    const sorted = snippets.sort((a, b) => b.score - a.score);
    for (const r of [
      ...(overview ? sorted : []).filter(
        (r) => !ids.has(r.id) && ids.add(r.id),
      ),
      ...sorted,
    ]) {
      if (body.length >= limit) break;
      if (!seen.has(r.text)) {
        body += r.text + "\n";
        seen.add(r.text);
        used++;
      }
    }
  }
  return {
    body: body.slice(0, limit),
    signature,
    missing,
    current: digest ? fingerprints : undefined,
    used,
    omitted: omitted + Number(body.length > limit),
  };
}

async function run({
  dir,
  kind,
  id,
  project,
  question = "",
  version,
  display,
}) {
  const root = path.join(dir, "CodexMemory");
  fs.mkdirSync(root, { recursive: true, mode: 0o700 });
  const file = (key) => path.join(root, key + ".json");
  const valid = (key) => /^[pa][0-9a-f]{64}$/.test(key);
  const read = (key) => JSON.parse(fs.readFileSync(file(key), "utf8"));
  if (
    [
      "historySync",
      "historyDigest",
      "historyEvidence",
      "historyValidate",
    ].includes(kind) &&
    valid(id)
  )
    return collect(arguments[0], file(id));
  if (kind === "historyForget" && valid(id)) {
    fs.rmSync(file(id), { force: true });
    return {};
  }
  if (kind === "historyView" && valid(id)) {
    const doc = read(id);
    return {
      body: doc.body.slice(0, 120000),
      threads: doc.threads.map(brief),
      project: doc.project,
    };
  }
  const agy =
    kind === "historyList"
      ? display === "antigravity"
      : agyProject(id) || id?.startsWith("agy:");
  const { all, projects } = catalog(agy);
  if (kind === "historyList")
    return {
      projects: projects.map((p) => ({
        id: p.id,
        name: p.name,
        count: p.threads.length,
      })),
      provider: agy ? "antigravity" : "codex",
      threads: agy ? [] : all.map(brief),
    };
  const available = new Map(all.map((t) => [t.id, t]));
  if (kind === "historyThread") {
    const t = available.get(id);
    if (!t) fail("对话已归档或不存在。");
    const thread = await scan(t);
    return {
      body:
        search([thread], available, question, true) ||
        search([thread], available, "", true),
    };
  }
  if (!valid(id)) fail("请选择项目。");
  const p = projects.find((p) => p.id === id);
  if (!p) fail("项目已移除或无法读取。");
  const members = new Map(p.threads.map((t) => [t.id, t]));
  let doc;
  if (kind === "historyImport") {
    if (!agy && !p.threads.length) fail("项目没有可读取的对话。");
    const threads = [];
    let skipped = 0;
    for (const t of p.threads) {
      try {
        const mark = agy ? stamp(t) : undefined;
        const x = await scan(t);
        if (agy) {
          if (stamp(t) !== mark) {
            skipped++;
            continue;
          }
          x.mark = mark;
        }
        if (x.rows.length) threads.push(x);
        else skipped++;
      } catch {
        skipped++;
      }
    }
    if (!threads.length && (!agy || skipped))
      fail("没有可读取的对话正文。请检查本地记录。");
    const body =
      "# " +
      project +
      " · 项目记忆\n\n" +
      threads
        .map((t, i) => "## " + (i + 1) + " · " + t.title + "\n" + t.summary)
        .join("\n\n") +
      "\n\n## 对话索引\n" +
      threads
        .map(
          (t, i) =>
            i + 1 + ". " + t.title + " · " + t.rows.length + " 条 · " + t.id,
        )
        .join("\n");
    doc = {
      id,
      project,
      threads,
      body,
      skipped,
      updated: Date.now(),
      version: crypto.randomUUID(),
    };
    const tmp = file(id) + "." + crypto.randomUUID();
    fs.writeFileSync(tmp, JSON.stringify(doc), { flag: "wx", mode: 0o600 });
    fs.renameSync(tmp, file(id));
  } else if (["historyFind", "historyQuote", "historyPreview"].includes(kind))
    doc = read(id);
  else fail("操作不可用。");
  if (version && doc.version !== version) fail("记忆已更新，请重新授权。");
  return {
    id,
    version: doc.version,
    project: doc.project,
    title: p.name,
    count: doc.threads.length,
    skipped: doc.skipped,
    body:
      kind === "historyPreview"
        ? search(doc.threads, members, question, false) ||
          search(doc.threads, members, question, true)
        : search(doc.threads, members, question, kind === "historyQuote"),
  };
}
let data = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (s) => (data += s));
process.stdin.on("end", async () => {
  try {
    process.stdout.write(JSON.stringify(await run(JSON.parse(data))));
  } catch (e) {
    process.stdout.write(
      JSON.stringify({
        error: e.public
          ? e.message
          : "无法读取本机对话记录，请检查数据格式和 Node.js 版本（需 22.13 或更高）。",
      }),
    );
  }
});
