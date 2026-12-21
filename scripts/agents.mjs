// AI（Claude Code・Codex・GitHub Copilot CLI・Cursor）がこのプロジェクトで今なにをしているかを、それぞれの作業記録（.jsonl）から読み取る。
// - 読むだけで、書き込みはしない。指示の文面や AI の返答の中身は取り出さない（「指示を受けた」「◯◯を編集」のような要約だけ）。
// - コマンドは Claude Code が付けた説明文だけを出し、説明が無いときは先頭の語（git、npm など）だけを出す（引数に秘密が入ることがあるため）。
// - Claude Code: <設定フォルダ>/projects/<作業フォルダを符号化した名前>/*.jsonl（サブエージェントは <セッション>/subagents/*.jsonl）
// - Codex: <CODEX_HOME>/sessions/年/月/日/rollout-*.jsonl
// - GitHub Copilot CLI: <COPILOT_HOME か ~/.copilot>/session-state/<セッション>/events.jsonl（作業フォルダは session.start に書かれる）
// - Cursor: ~/.cursor/projects/<作業フォルダを符号化した名前>/agent-transcripts/<会話>/<会話>.jsonl（サブエージェントは <会話>/subagents/*.jsonl）。
//   時刻が書かれていないので、ファイルが更新された時刻を使う。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const DAY = 24 * 3600e3;
const FIRST_READ = 1 << 20; // 初めて読むファイルは末尾 1MB だけ読む

export function createAgentWatcher(ROOT) {
  const HOME = os.homedir();
  const enc = p => p.replace(/[^a-zA-Z0-9]/g, "-");
  const ENC_ROOT = enc(ROOT);
  // Cursor のフォルダ名は、英数字以外の続きを1つの「-」にして、前後の「-」を落とした形
  const cenc = p => p.replace(/[^a-zA-Z0-9]+/g, "-").replace(/^-+|-+$/g, "");
  const CENC_ROOT = cenc(ROOT);
  const inside = p => !!p && (p === ROOT || p.startsWith(ROOT + path.sep));
  const rel = p => { const r = path.relative(ROOT, p); return r.split(path.sep).join("/") || "."; };
  const files = new Map();    // jsonl のパス → { offset, rest, agent, session, cwd, sub }
  const sessions = new Map(); // セッションの鍵 → { agent, id, cwd, related, lastAt, lastText, state, startedAt, count }
  const actions = [];         // 新しい順
  const seen = new Set();     // 同じ操作を二度数えない（tool_use の id）
  let version = 0;

  // Claude Code の設定フォルダ: CLAUDE_CONFIG_DIR と、ホーム直下の .claude / .claude-* のうち projects/ を持つもの
  function claudeDirs() {
    const out = new Set();
    if (process.env.CLAUDE_CONFIG_DIR) out.add(path.resolve(process.env.CLAUDE_CONFIG_DIR));
    try { for (const e of fs.readdirSync(HOME, { withFileTypes: true })) if (e.isDirectory() && /^\.claude(-|$)/.test(e.name)) out.add(path.join(HOME, e.name)); } catch {}
    return [...out].map(d => path.join(d, "projects")).filter(d => { try { return fs.statSync(d).isDirectory(); } catch { return false; } });
  }
  const COPILOT = () => path.join(process.env.COPILOT_HOME ? path.resolve(process.env.COPILOT_HOME) : path.join(HOME, ".copilot"), "session-state");
  const CURSOR = () => path.join(HOME, ".cursor", "projects");
  // Cursor のプロジェクトのフォルダのうち、このプロジェクトか、その親のフォルダに当たるもの（ROOT そのものなら cwd を ROOT とみなせる）
  const cursorMatch = name => { const n = cenc(name); return n === CENC_ROOT ? "self" : n && CENC_ROOT.startsWith(n + "-") ? "parent" : ""; };
  const recent = (f, since) => { try { const s = fs.statSync(f); return s.isFile() && s.mtimeMs > since ? s : null; } catch { return null; } };

  function listFiles() {
    const since = Date.now() - DAY, out = [];
    for (const base of claudeDirs()) {
      let dirs = []; try { dirs = fs.readdirSync(base, { withFileTypes: true }); } catch { continue; }
      for (const d of dirs) {
        // このプロジェクトの中か、その親のフォルダで開いたセッションだけを候補にする（名前が似ているだけのものは、あとで cwd で外す）
        if (!d.isDirectory() || !(d.name.startsWith(ENC_ROOT) || ENC_ROOT.startsWith(d.name))) continue;
        const dir = path.join(base, d.name);
        let ents = []; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { continue; }
        for (const e of ents) {
          if (e.isFile() && e.name.endsWith(".jsonl")) { if (recent(path.join(dir, e.name), since)) out.push({ f: path.join(dir, e.name), agent: "claude" }); }
          else if (e.isDirectory()) {
            const sd = path.join(dir, e.name, "subagents"); let subs = []; try { subs = fs.readdirSync(sd); } catch {}
            for (const s of subs) if (s.endsWith(".jsonl") && recent(path.join(sd, s), since)) out.push({ f: path.join(sd, s), agent: "claude", sub: true, parent: e.name });
          }
        }
      }
    }
    const codex = path.join(process.env.CODEX_HOME ? path.resolve(process.env.CODEX_HOME) : path.join(HOME, ".codex"), "sessions");
    for (const t of [Date.now(), Date.now() - DAY]) {
      const d = new Date(t), z = n => String(n).padStart(2, "0");
      const dir = path.join(codex, String(d.getFullYear()), z(d.getMonth() + 1), z(d.getDate()));
      let ents = []; try { ents = fs.readdirSync(dir); } catch { continue; }
      for (const n of ents) if (n.endsWith(".jsonl") && recent(path.join(dir, n), since)) out.push({ f: path.join(dir, n), agent: "codex" });
    }
    const cp = COPILOT(); let cps = []; try { cps = fs.readdirSync(cp, { withFileTypes: true }); } catch {}
    for (const d of cps) { const f = path.join(cp, d.name, "events.jsonl"); if (d.isDirectory() && recent(f, since)) out.push({ f, agent: "copilot" }); }
    out.push(...cursorFiles(since));
    return out;
  }
  function cursorFiles(since, only) {
    const out = [], base = CURSOR();
    let dirs = []; try { dirs = fs.readdirSync(base, { withFileTypes: true }); } catch { return out; }
    for (const d of dirs) {
      const m = d.isDirectory() && cursorMatch(d.name); if (!m) continue;
      const td = path.join(base, d.name, "agent-transcripts"); if (only && only !== td) continue;
      let convs = []; try { convs = fs.readdirSync(td, { withFileTypes: true }); } catch { continue; }
      for (const c of convs) {
        if (!c.isDirectory()) continue;
        const f = path.join(td, c.name, c.name + ".jsonl"), cwd = m === "self" ? ROOT : "";
        if (recent(f, since)) out.push({ f, agent: "cursor", cwd });
        const sd = path.join(td, c.name, "subagents"); let subs = []; try { subs = fs.readdirSync(sd); } catch {}
        for (const s of subs) if (s.endsWith(".jsonl") && recent(path.join(sd, s), since)) out.push({ f: path.join(sd, s), agent: "cursor", cwd, sub: true, parent: c.name });
      }
    }
    return out;
  }

  // 操作を短い日本語にする。プロジェクトに関係する操作かどうかも返す。
  const short = (s, n = 60) => { s = String(s || "").replace(/\s+/g, " ").trim(); return s.length > n ? s.slice(0, n - 1) + "…" : s; };
  function claudeTool(name, input = {}, cwd) {
    const fp = input.file_path || input.notebook_path || "";
    const abs = fp ? path.resolve(cwd || ROOT, fp) : "";
    const where = abs ? (inside(abs) ? rel(abs) : "プロジェクトの外のファイル") : "";
    const hit = inside(abs);
    switch (name) {
      case "Edit": case "MultiEdit": case "Write": case "NotebookEdit": return { text: `編集: ${where}`, file: hit ? rel(abs) : "", files: hit ? [rel(abs)] : [], hit, kind: "edit" };
      case "Read": return { text: `読む: ${where}`, file: hit ? rel(abs) : "", hit, kind: "read" };
      case "Bash": {
        const cmd = String(input.command || "");
        return { text: `実行: ${short(input.description) || cmd.trim().split(/\s+/)[0] || "コマンド"}`, hit: cmd.includes(ROOT), kind: "run" };
      }
      case "Grep": case "Glob": return { text: "ファイルを検索", hit: inside(path.resolve(cwd || ROOT, input.path || ".")) && !!input.path, kind: "read" };
      case "WebFetch": case "WebSearch": return { text: "Web を調べる", hit: false, kind: "web" };
      case "Agent": case "Task": return { text: `サブエージェントに依頼: ${short(input.description, 40) || "作業"}`, hit: false, kind: "agent" };
      case "Skill": return { text: `スキルを使う: ${short(input.skill, 40)}`, hit: false, kind: "agent" };
      case "TodoWrite": case "TaskCreate": case "TaskUpdate": return { text: "作業の段取りを更新", hit: false, kind: "plan" };
      default: return { text: name.startsWith("mcp__") ? `外部ツール: ${name.split("__")[1] || name}` : `ツール: ${name}`, hit: false, kind: "other" };
    }
  }
  // apply_patch の形（*** Update File: …）の編集。Codex と Copilot が使う。
  function patchTool(raw, cwd) {
    const fs_ = [...raw.matchAll(/\*\*\* (?:Update|Add|Delete) File: (.+)/g)].map(m => path.resolve(cwd || ROOT, m[1].trim()));
    const mine = fs_.filter(inside);
    return { text: `編集: ${mine.length ? mine.map(rel).slice(0, 3).join("、") + (mine.length > 3 ? ` ほか${mine.length - 3}件` : "") : "プロジェクトの外のファイル"}`, file: mine[0] ? rel(mine[0]) : "", files: mine.map(rel), hit: mine.length > 0, kind: "edit" };
  }
  // 1つのファイルを編集・読む操作
  function fileTool(kind, fp, cwd) {
    const abs = fp ? path.resolve(cwd || ROOT, String(fp)) : "", hit = inside(abs);
    const where = abs ? (hit ? rel(abs) : "プロジェクトの外のファイル") : "";
    return { text: `${kind === "edit" ? "編集" : "読む"}: ${where}`, file: hit ? rel(abs) : "", files: hit ? [rel(abs)] : [], hit, kind };
  }
  const runTool = (desc, cmd) => { cmd = String(cmd || ""); return { text: `実行: ${short(desc) || cmd.trim().split(/\s+/)[0] || "コマンド"}`, hit: cmd.includes(ROOT), kind: "run" }; };
  function codexTool(name, raw, cwd) {
    raw = String(raw || "");
    if (name === "apply_patch" || /\*\*\* (Update|Add|Delete) File: /.test(raw)) return patchTool(raw, cwd);
    if (/^(shell|exec|exec_command|local_shell|container\.exec)$/.test(name)) return { text: "コマンドを実行", hit: raw.includes(ROOT), kind: "run" };
    if (name === "spawn_agent") return { text: "サブエージェントに依頼", hit: false, kind: "agent" };
    if (/web|search/i.test(name)) return { text: "Web を調べる", hit: false, kind: "web" };
    return { text: `ツール: ${name}`, hit: false, kind: "other" };
  }

  // GitHub Copilot CLI の道具。名前は版で変わることがあるので、引数の形でも見分ける。
  function copilotTool(name, a, cwd) {
    name = String(name || "");
    if (typeof a === "string") return /\*\*\* (Update|Add|Delete) File: /.test(a) ? patchTool(a, cwd) : { text: `ツール: ${name}`, hit: false, kind: "other" };
    a = a || {};
    const fp = a.path || a.file_path || a.filePath || "";
    if (/^(edit|create|str_replace|str_replace_editor|write|write_file|insert|delete)$/i.test(name) && fp) return fileTool("edit", fp, cwd);
    if (/^(view|read|read_file)$/i.test(name) && fp) return fileTool("read", fp, cwd);
    if (/^(bash|powershell|shell)$/i.test(name)) return runTool(a.description, a.command);
    if (/^(glob|grep|rg|search)$/i.test(name)) return { text: "ファイルを検索", hit: false, kind: "read" };
    if (/web|fetch|browser/i.test(name)) return { text: "Web を調べる", hit: false, kind: "web" };
    if (/^(task|agent|delegate)/i.test(name)) return { text: "サブエージェントに依頼", hit: false, kind: "agent" };
    if (/todo|plan/i.test(name)) return { text: "作業の段取りを更新", hit: false, kind: "plan" };
    return { text: `ツール: ${name}`, hit: false, kind: "other" };
  }
  // Cursor の道具（Write・StrReplace・Delete・Read・Shell・Glob・Grep・CallMcpTool など）
  function cursorTool(name, a = {}, cwd) {
    name = String(name || ""); a = a || {};
    const fp = a.path || a.target_file || a.file_path || "";
    if (/^(Write|StrReplace|Delete|EditNotebook|Edit|MultiEdit|ApplyPatch|SearchReplace)$/.test(name)) return typeof a.patch === "string" || typeof a.input === "string" ? patchTool(String(a.patch ?? a.input), cwd) : fileTool("edit", fp, cwd);
    if (name === "Read" && fp) return fileTool("read", fp, cwd);
    if (name === "Shell") return { ...runTool(a.description, a.command), hit: String(a.command || "").includes(ROOT) || inside(a.working_directory) };
    if (name === "Glob" || name === "Grep" || name === "SemanticSearch") return { text: "ファイルを検索", hit: false, kind: "read" };
    if (/^Web/.test(name)) return { text: "Web を調べる", hit: false, kind: "web" };
    if (name === "Task") return { text: `サブエージェントに依頼: ${short(a.description, 40) || "作業"}`, hit: false, kind: "agent" };
    if (/Todo|UpdateCurrentStep/.test(name)) return { text: "作業の段取りを更新", hit: false, kind: "plan" };
    if (name === "CallMcpTool") return { text: `外部ツール: ${short(a.server, 30) || "MCP"}`, hit: false, kind: "other" };
    return { text: `ツール: ${name}`, hit: false, kind: "other" };
  }

  function sess(key, agent, id, sub) {
    let s = sessions.get(key);
    if (!s) sessions.set(key, s = { key, agent, id, sub: !!sub, cwd: "", related: false, lastAt: "", lastText: "", state: "", startedAt: "", count: 0 });
    return s;
  }
  function act(s, at, info, id) {
    if (id) { if (seen.has(id)) return; seen.add(id); if (seen.size > 5000) seen.clear(); }
    const mine = inside(s.cwd) || info.hit;
    if (!mine) return;
    s.related = true; s.count++;
    if (!s.lastAt || at >= s.lastAt) { s.lastAt = at; s.lastText = info.text; s.state = "work"; }
    actions.push({ at, agent: s.agent, sub: s.sub, session: s.id, text: info.text, file: info.file || "", files: info.files || [], kind: info.kind });
  }
  function mark(s, at, state, text) {
    if (!(inside(s.cwd) || s.related)) return;
    if (!s.lastAt || at >= s.lastAt) { s.lastAt = at; s.state = state; if (text) s.lastText = text; }
    if (inside(s.cwd) && text) actions.push({ at, agent: s.agent, sub: s.sub, session: s.id, text, file: "", kind: state === "idle" ? "done" : "prompt" });
  }

  function claudeLine(F, o) {
    const id = o.sessionId || path.basename(F.f, ".jsonl");
    const s = sess("c:" + (F.sub ? F.f : id), "claude", (F.sub ? F.parent : id).slice(0, 8), F.sub);
    if (o.cwd) s.cwd = o.cwd;
    const at = o.timestamp; if (!at) return;
    if (!s.startedAt) s.startedAt = at;
    const c = o.message?.content;
    if (o.type === "user" && !o.isSidechain && !o.isMeta && (typeof c === "string" || (Array.isArray(c) && c.some(x => x.type === "text"))) && o.origin?.kind === "human") mark(s, at, "work", "指示を受けた");
    if (o.type === "assistant" && Array.isArray(c)) {
      for (const b of c) if (b.type === "tool_use") act(s, at, claudeTool(b.name, b.input, s.cwd), b.id);
      if (o.message.stop_reason === "end_turn") mark(s, at, "idle", F.sub ? "" : "返答して、次の指示を待っている");
    }
  }
  function codexLine(F, o) {
    const s = sess("x:" + F.f, "codex", path.basename(F.f, ".jsonl").slice(-8));
    const p = o.payload || {}, at = o.timestamp; if (!at) return;
    if (o.type === "session_meta" || o.type === "turn_context") { if (p.cwd || o.cwd) s.cwd = p.cwd || o.cwd; if (!s.startedAt) s.startedAt = at; return; }
    if (o.type === "event_msg" && p.type === "task_started") return mark(s, at, "work", "指示を受けた");
    if (o.type === "event_msg" && p.type === "task_complete") return mark(s, at, "idle", "返答して、次の指示を待っている");
    if (o.type === "response_item" && (p.type === "function_call" || p.type === "custom_tool_call" || p.type === "local_shell_call")) {
      act(s, at, codexTool(p.name || p.type, p.arguments ?? p.input ?? JSON.stringify(p.action || {}), s.cwd), p.call_id || p.id);
    }
  }

  function copilotLine(F, o) {
    const s = sess("p:" + F.f, "copilot", path.basename(path.dirname(F.f)).slice(0, 8));
    const d = o.data || {}, at = o.timestamp; if (!at) return;
    if (o.type === "session.start" || o.type === "session.resume") { const c = d.context?.cwd || d.cwd; if (c) s.cwd = c; if (!s.startedAt) s.startedAt = at; return; }
    if (o.type === "user.message" && !d.parentAgentTaskId) { s.idleNext = false; return mark(s, at, "work", "指示を受けた"); }
    if (o.type === "tool.execution_start") return act(s, at, copilotTool(d.toolName, d.arguments, s.cwd), d.toolCallId ? "p:" + d.toolCallId : "");
    if (o.type === "assistant.message") { s.idleNext = !(Array.isArray(d.toolRequests) && d.toolRequests.length); return; }
    if (o.type === "assistant.turn_end" && s.idleNext) { s.idleNext = false; return mark(s, at, "idle", "返答して、次の指示を待っている"); }
    if (o.type === "session.shutdown") return mark(s, at, "idle", "セッションを終えた");
  }
  // Cursor: 1行が1つのメッセージ（{ role, message: { content: [...] } }）。時刻は読んだときのファイルの更新時刻。
  function cursorLine(F, o, at) {
    const s = sess("u:" + F.f, "cursor", (F.sub ? F.parent : path.basename(F.f, ".jsonl")).slice(0, 8), F.sub);
    if (F.cwd) s.cwd = F.cwd;
    if (!s.startedAt) s.startedAt = at;
    const c = o.message?.content;
    if (o.role === "user" && !F.sub) return mark(s, at, "work", "指示を受けた");
    if (o.role === "assistant" && Array.isArray(c)) for (const b of c) if (b?.type === "tool_use") act(s, at, cursorTool(b.name, b.input, s.cwd), b.id ? "u:" + b.id : "");
  }

  function readNew(F) {
    let st; try { st = fs.statSync(F.f); } catch { return false; }
    let r = files.get(F.f);
    if (!r) {
      files.set(F.f, r = { offset: Math.max(0, st.size - FIRST_READ), rest: "", skipFirst: st.size > FIRST_READ });
      // Codex の cwd は1行目にしかないので、途中から読むときも1行目だけは読む
      // Copilot も、作業フォルダは最初の行（session.start）にしかない
      if ((F.agent === "codex" || F.agent === "copilot") && r.skipFirst) { try { const fd = fs.openSync(F.f, "r"), b = Buffer.alloc(65536), n = fs.readSync(fd, b, 0, b.length, 0); fs.closeSync(fd); const l = b.subarray(0, n).toString("utf8").split("\n")[0]; (F.agent === "codex" ? codexLine : copilotLine)(F, JSON.parse(l)); } catch {} }
    }
    if (st.size < r.offset) { r.offset = 0; r.rest = ""; }
    if (st.size === r.offset) return false;
    const fd = fs.openSync(F.f, "r");
    const len = Math.min(st.size - r.offset, 8 << 20), b = Buffer.alloc(len);
    fs.readSync(fd, b, 0, len, r.offset); fs.closeSync(fd);
    r.offset += len;
    const lines = (r.rest + b.toString("utf8")).split("\n"); r.rest = lines.pop();
    if (r.skipFirst) { lines.shift(); r.skipFirst = false; }
    const before = actions.length, mt = new Date(st.mtimeMs).toISOString();
    for (const l of lines) {
      if (!l || l.length > 4 << 20) continue;
      let o; try { o = JSON.parse(l); } catch { continue; }
      if (F.agent === "claude") claudeLine(F, o); else if (F.agent === "codex") codexLine(F, o); else if (F.agent === "copilot") copilotLine(F, o); else cursorLine(F, o, mt);
    }
    return actions.length !== before || lines.length > 0;
  }

  function settle(changed) {
    if (changed) {
      actions.sort((a, b) => (a.at < b.at ? 1 : -1)); actions.splice(300);
      version++;
    }
    return changed;
  }
  function poll() {
    let changed = false;
    for (const F of listFiles()) { try { if (readNew(F)) changed = true; } catch {} }
    if (watching) ensureWatches();
    return settle(changed);
  }

  // ---- 見張り（書き足されたらすぐ読む）----
  // Claude Code: 設定フォルダの projects/（新しいフォルダができたのを知るため、直下だけ）と、このプロジェクトに当たるフォルダ（サブエージェントも入るよう、中まで）
  // Codex: 今日と昨日の sessions/年/月/日/（日をまたいだセッションは、始めた日のフォルダに書き続けるため）と、今月のフォルダ（新しい日のフォルダができたのを知るため）
  // 見張れないものは、呼び出し側の予備の poll() が拾う。日付が変わったときも poll() が見張り直す。
  const CODEX = () => path.join(process.env.CODEX_HOME ? path.resolve(process.env.CODEX_HOME) : path.join(HOME, ".codex"), "sessions");
  const ymd = t => { const d = new Date(t), z = n => String(n).padStart(2, "0"); return [String(d.getFullYear()), z(d.getMonth() + 1), z(d.getDate())]; };
  const watchers = new Map(); // フォルダ → FSWatcher
  let watching = null, queue = new Set(), qTimer = null, bases = [];
  const matchDir = name => name.startsWith(ENC_ROOT) || ENC_ROOT.startsWith(name);
  // 書き足されたファイルが、どの AI のどのセッションの記録かを、場所から決める（listFiles と同じ決まり）
  function classify(f) {
    if (!f.endsWith(".jsonl")) return null;
    const cx = CODEX();
    if (f.startsWith(cx + path.sep)) return { f, agent: "codex" };
    const cp = COPILOT();
    if (f.startsWith(cp + path.sep)) { const parts = path.relative(cp, f).split(path.sep); return parts.length === 2 && parts[1] === "events.jsonl" ? { f, agent: "copilot" } : null; }
    const cu = CURSOR();
    if (f.startsWith(cu + path.sep)) { const td = path.join(cu, path.relative(cu, f).split(path.sep)[0], "agent-transcripts"); return cursorFiles(0, td).find(F => F.f === f) || null; }
    for (const base of bases) {
      if (!f.startsWith(base + path.sep)) continue;
      const parts = path.relative(base, f).split(path.sep);
      if (!matchDir(parts[0])) return null;
      if (parts.length === 2) return { f, agent: "claude" };
      if (parts.length === 4 && parts[2] === "subagents") return { f, agent: "claude", sub: true, parent: parts[1] };
      return null;
    }
    return null;
  }
  function flushQueue() {
    qTimer = null; const list = [...queue]; queue.clear();
    let changed = false;
    for (const f of list) { const F = classify(f); if (!F) continue; try { if (readNew(F)) changed = true; } catch {} }
    if (settle(changed)) watching?.();
  }
  function watch(dir, recursive, onEvent) {
    if (watchers.has(dir)) return;
    try {
      const w = fs.watch(dir, { recursive }, (ev, name) => onEvent(name ? String(name) : ""));
      w.on("error", () => { try { w.close(); } catch {} watchers.delete(dir); });
      watchers.set(dir, w);
    } catch {}
  }
  const onJsonl = dir => name => {
    if (!name.endsWith(".jsonl")) return;
    queue.add(path.join(dir, name));
    if (!qTimer) qTimer = setTimeout(flushQueue, 30); // 1回の書き込みで何度も知らせが来るので、少しだけまとめる
  };
  let rescanTimer = null;
  const rescan = () => { if (!rescanTimer) rescanTimer = setTimeout(() => { rescanTimer = null; if (poll()) watching?.(); }, 200); };
  function ensureWatches() {
    bases = claudeDirs();
    const want = new Set();
    for (const base of bases) {
      want.add(base); watch(base, false, name => { if (name && matchDir(name)) rescan(); });
      let dirs = []; try { dirs = fs.readdirSync(base, { withFileTypes: true }); } catch {}
      for (const d of dirs) if (d.isDirectory() && matchDir(d.name)) { const dir = path.join(base, d.name); want.add(dir); watch(dir, true, onJsonl(dir)); }
    }
    const cx = CODEX(), t = Date.now();
    const month = path.join(cx, ...ymd(t).slice(0, 2));
    if (fs.existsSync(month)) { want.add(month); watch(month, false, () => rescan()); }
    for (const day of [t, t - DAY]) { const dir = path.join(cx, ...ymd(day)); if (fs.existsSync(dir)) { want.add(dir); watch(dir, false, onJsonl(dir)); } }
    // Copilot: session-state/ の中まで（セッションごとのフォルダに events.jsonl がある）
    const cp = COPILOT(); if (fs.existsSync(cp)) { want.add(cp); watch(cp, true, onJsonl(cp)); }
    // Cursor: このプロジェクトに当たるフォルダの agent-transcripts/ の中まで
    const cu = CURSOR(); let cds = []; try { cds = fs.readdirSync(cu, { withFileTypes: true }); } catch {}
    for (const d of cds) if (d.isDirectory() && cursorMatch(d.name)) { const dir = path.join(cu, d.name, "agent-transcripts"); if (fs.existsSync(dir)) { want.add(dir); watch(dir, true, onJsonl(dir)); } }
    for (const [dir, w] of watchers) if (!want.has(dir)) { try { w.close(); } catch {} watchers.delete(dir); }
  }
  // onChange: 新しい記録を読んだときに呼ぶ。見張りを1つも始められなかったら false を返す（呼び出し側は短い間隔の poll に戻す）。
  function startWatch(onChange) {
    watching = onChange; ensureWatches();
    return watchers.size > 0;
  }

  // 画面に出す形。6時間以内に動いたセッションだけを出す。
  function view() {
    const cut = new Date(Date.now() - 6 * 3600e3).toISOString(), t = Date.now();
    const list = [...sessions.values()].filter(s => s.related || inside(s.cwd)).filter(s => s.lastAt && s.lastAt > cut).map(s => {
      const idleSec = (t - new Date(s.lastAt)) / 1000;
      const state = s.state === "idle" ? "idle" : idleSec < 90 ? "work" : "quiet";
      return { agent: s.agent, sub: s.sub, id: s.id, lastAt: s.lastAt, lastText: s.lastText, state, count: s.count, startedAt: s.startedAt, where: s.cwd ? (inside(s.cwd) ? rel(s.cwd) : "親のフォルダ") : "" };
    }).sort((a, b) => (a.lastAt < b.lastAt ? 1 : -1)).slice(0, 12);
    return { sessions: list, actions: actions.slice(0, 60) };
  }

  // そのファイルを、その時刻の前後に編集した AI（作業記録から分かるもの）。分からなければ null。
  function editorOf(file, t, win = 60e3) {
    let best = null, bd = Infinity;
    for (const a of actions) {
      if (a.kind !== "edit" || !(a.files || []).includes(file)) continue;
      const d = Math.abs(new Date(a.at).getTime() - t);
      if (d <= win && d < bd) { best = a; bd = d; }
    }
    return best && { agent: best.agent, sub: best.sub, session: best.session };
  }

  return { poll, view, startWatch, editorOf, get version() { return version; } };
}

// 最近 Claude Code・Codex で作業したフォルダ（プロジェクトの切り替えの候補に使う）。30日以内、新しい順。
export function recentWorkDirs(days = 30) {
  const HOME = os.homedir(), since = Date.now() - days * DAY, out = new Map();
  const add = (cwd, t) => { if (cwd && (!out.has(cwd) || out.get(cwd) < t)) out.set(cwd, t); };
  const head = f => { try { const fd = fs.openSync(f, "r"), b = Buffer.alloc(262144), n = fs.readSync(fd, b, 0, b.length, 0); fs.closeSync(fd); return b.subarray(0, n).toString("utf8"); } catch { return ""; } };
  const bases = new Set(); if (process.env.CLAUDE_CONFIG_DIR) bases.add(path.resolve(process.env.CLAUDE_CONFIG_DIR));
  try { for (const e of fs.readdirSync(HOME, { withFileTypes: true })) if (e.isDirectory() && /^\.claude(-|$)/.test(e.name)) bases.add(path.join(HOME, e.name)); } catch {}
  for (const b of bases) {
    const pd = path.join(b, "projects"); let dirs = []; try { dirs = fs.readdirSync(pd); } catch { continue; }
    for (const d of dirs) {
      let latest = null; try { for (const f of fs.readdirSync(path.join(pd, d))) if (f.endsWith(".jsonl")) { const st = fs.statSync(path.join(pd, d, f)); if (st.mtimeMs > since && (!latest || st.mtimeMs > latest.t)) latest = { f: path.join(pd, d, f), t: st.mtimeMs }; } } catch { continue; }
      if (!latest) continue;
      const m = head(latest.f).match(/"cwd":"((?:[^"\\]|\\.)*)"/); if (m) { try { add(JSON.parse(`"${m[1]}"`), latest.t); } catch {} }
    }
  }
  const codex = path.join(process.env.CODEX_HOME ? path.resolve(process.env.CODEX_HOME) : path.join(HOME, ".codex"), "sessions");
  for (let i = 0; i < days; i++) {
    const d = new Date(Date.now() - i * DAY), z = n => String(n).padStart(2, "0"), dir = path.join(codex, String(d.getFullYear()), z(d.getMonth() + 1), z(d.getDate()));
    let ents = []; try { ents = fs.readdirSync(dir); } catch { continue; }
    for (const n of ents) { if (!n.endsWith(".jsonl")) continue; const f = path.join(dir, n); const l = head(f).split("\n")[0]; try { const o = JSON.parse(l); add(o.payload?.cwd, fs.statSync(f).mtimeMs); } catch {} }
  }
  return [...out.entries()].sort((a, b) => b[1] - a[1]).map(([cwd, t]) => ({ cwd, at: new Date(t).toISOString() }));
}
