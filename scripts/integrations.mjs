// 「連携」: Claude Code・Codex・Cloudflare 以外の道具やサービスの状況も、1つの画面に集める。
// - AI のトークンは使わない。サーバーが自分で、読み取りだけの問い合わせをする（公開の障害情報・HTTP の API・手元のコマンド・ポート・ファイルの更新）。
// - 設定が無くても、プロジェクトのファイル（vercel.json、wrangler.toml、Dockerfile など）を見て、使っていそうな道具を自動で拾う。
// - 設定は .dev-status/config.json の "integrations": [...]。"integrations": false で自動の拾い上げも止める。
// - 秘密の値（トークン）は設定に書かず、環境変数の「名前」だけを書く（tokenEnv）。値は画面にも記録にも出さない。
//
// 種類（type）:
//   statuspage … Atlassian Statuspage 形式の公開の障害情報（GitHub・Cloudflare・Vercel・Netlify・npm・Supabase・Fly.io・Docker など）
//   http       … 任意の HTTPS の API。JSON の中の値を取り出して見せる
//   command    … 手元のコマンド（読み取り専用の許可リストにあるものだけ）。docker ps、vercel ls、gh run list など
//   port       … 手元のポートが待ち受けているか（開発サーバー、DB、Redis など）
//   activity   … ファイルやフォルダの最後の更新（ログを書き出す AI・道具の「最近動いたか」を見る）
import fs from "node:fs";
import net from "node:net";
import path from "node:path";
import os from "node:os";
import { execFile } from "node:child_process";

export const STATUS_PAGES = {
  github: { name: "GitHub", url: "https://www.githubstatus.com" },
  cloudflare: { name: "Cloudflare", url: "https://www.cloudflarestatus.com" },
  vercel: { name: "Vercel", url: "https://www.vercel-status.com" },
  netlify: { name: "Netlify", url: "https://www.netlifystatus.com" },
  npm: { name: "npm", url: "https://status.npmjs.org" },
  supabase: { name: "Supabase", url: "https://status.supabase.com" },
  fly: { name: "Fly.io", url: "https://status.flyio.net" },
  docker: { name: "Docker", url: "https://www.dockerstatus.com" },
};

// 手元で動かしてよいコマンド。「読むだけ」のものに限る。設定ファイルに書かれていても、ここに無いものは動かさない
// （他人のリポジトリの設定を開いたときに、勝手に何かを実行されないようにするため）。
// 1件 = サブコマンドの並び + 付けてよい引数。引数は「サブコマンドごと」に決める（同じ -n でも、git log では数字を取るが git tag では別の意味になるため）。
//   flags: 値を取らない引数 / values: 値を1つ取る引数（値は正規表現に合うものだけ。--x=値 の形も同じ） / positional: 位置引数の形（無ければ付けられない）
const NUM = /^\d{1,3}$/, WORD = /^[\w.-]{1,60}$/, FIELDS = /^[\w,]{1,200}$/, TEMPLATE = /^[\w{}.\s,:|\t-]{1,200}$/;
const sub = (...a) => (spec = {}) => ({ sub: a, ...spec });
const GH_LIST = { values: { "--json": FIELDS, "--limit": NUM, "-L": NUM, "--state": /^(open|closed|merged|all)$/, "--status": WORD, "--branch": /^[\w./-]{1,100}$/, "--workflow": WORD } };
const DOCKER_LS = { flags: ["-a", "--all", "--no-trunc", "-q", "--quiet"], values: { "--format": TEMPLATE } };
const NPM_LS = { flags: ["--json", "--long", "--all", "-a"], values: { "--depth": NUM } };
export const READ_ONLY = {
  docker: [sub("ps")(DOCKER_LS), sub("images")(DOCKER_LS), sub("compose", "ps")(DOCKER_LS), sub("container", "ls")(DOCKER_LS), sub("version")({ values: { "--format": TEMPLATE } }), sub("info")({ values: { "--format": TEMPLATE } })],
  gh: [sub("run", "list")(GH_LIST), sub("pr", "list")(GH_LIST), sub("pr", "status")(), sub("issue", "list")(GH_LIST), sub("release", "list")(GH_LIST), sub("workflow", "list")(GH_LIST)],
  git: [sub("status")({ flags: ["--short", "-s", "-b", "--porcelain"] }), sub("branch")({ flags: ["-a", "-r", "-v", "--list"] }), sub("log")({ flags: ["--oneline"], values: { "-n": NUM } }), sub("stash", "list")(), sub("tag")({ flags: ["--list", "-l"] }), sub("remote")({ flags: ["-v"] })],
  vercel: [sub("ls")(), sub("list")(), sub("whoami")(), sub("project", "ls")(), sub("env", "ls")()],
  flyctl: [sub("status")(), sub("apps", "list")(), sub("releases")()],
  fly: [sub("status")(), sub("apps", "list")(), sub("releases")()],
  wrangler: [sub("whoami")(), sub("deployments", "list")(), sub("deployments", "status")()],
  supabase: [sub("status")(), sub("projects", "list")(), sub("migration", "list")()],
  kubectl: [sub("get")({ flags: ["-A", "--all-namespaces"], values: { "-n": WORD, "-o": /^(json|wide|name)$/ }, positional: /^[a-z][a-z./-]{0,40}$/ }), sub("top")({ values: { "-n": WORD }, positional: /^(pods?|nodes?)$/ }), sub("version")()],
  npm: [sub("outdated")({ flags: ["--json", "--long", "--all"] }), sub("ls")(NPM_LS)],
  pnpm: [sub("outdated")({ flags: ["--long"] }), sub("ls")(NPM_LS)],
  netlify: [sub("status")(), sub("sites:list")()],
  heroku: [sub("apps")(), sub("ps")(), sub("releases")()],
  railway: [sub("status")()],
  terraform: [sub("version")(), sub("state", "list")()],
  aws: [sub("sts", "get-caller-identity")(), sub("ec2", "describe-instances")()],
  gcloud: [sub("config", "list")(), sub("run", "services", "list")()],
};
// サブコマンドのあとの引数を、そのサブコマンドの仕様で1つずつ調べる。通らない引数があれば、それを返す
function badArgs(args, spec) {
  const flags = new Set(spec.flags || []), values = spec.values || {};
  for (let i = 0; i < args.length; i++) {
    const a = args[i], eq = a.startsWith("--") ? a.indexOf("=") : -1, name = eq > 0 ? a.slice(0, eq) : a;
    if (name in values) {
      const v = eq > 0 ? a.slice(eq + 1) : args[++i];
      if (v == null || v.startsWith("-") || !values[name].test(v)) return a; // 値は必ず形が合うもの。次の引数が「-」で始まるなら値とは見なさない（引数の読み違いで素通りさせない）
    } else if (eq > 0 || !flags.has(a)) {
      if (!a.startsWith("-") && spec.positional && spec.positional.test(a)) continue;
      return a;
    }
  }
  return "";
}
const STATUS_ORDER = { bad: 3, warn: 2, ok: 1, info: 0, unknown: 0 };
const short = (s, n = 120) => { s = String(s ?? "").replace(/\s+/g, " ").trim(); return s.length > n ? s.slice(0, n - 1) + "…" : s; };
const tick = () => performance.now();
const safeLink = u => { try { const x = new URL(String(u)); return x.protocol === "https:" || x.protocol === "http:" ? x.href : undefined; } catch { return undefined; } };
const isHttps = u => { try { const x = new URL(u); return x.protocol === "https:" || (x.protocol === "http:" && /^(127\.0\.0\.1|localhost|\[::1\])$/.test(x.hostname)); } catch { return false; } };

// "a.b[0].c" のような道を JSON の中でたどる
export function pick(obj, p) {
  let cur = obj;
  for (const k of String(p || "").replace(/\[(\d+)\]/g, ".$1").split(".").filter(Boolean)) {
    if (cur == null || typeof cur !== "object") return undefined;
    cur = cur[k];
  }
  return cur;
}
const show = v => v == null ? "—" : typeof v === "object" ? short(JSON.stringify(v), 80) : short(v, 80);

// ---- 各種類の確かめ方。どれも { status, summary, rows, url?, error? } を返す ----
async function checkStatuspage(d) {
  const base = String(d.url).replace(/\/+$/, "");
  const res = await fetch(base + "/api/v2/summary.json", { signal: AbortSignal.timeout(10000), headers: { accept: "application/json" } });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const j = await res.json();
  const ind = j.status?.indicator, desc = j.status?.description || "";
  const status = ind === "none" ? "ok" : ind === "minor" || ind === "maintenance" ? "warn" : ind ? "bad" : /operational/i.test(desc) ? "ok" : "unknown";
  const rows = (j.components || []).filter(c => c.status && c.status !== "operational")
    .slice(0, 6).map(c => ({ k: c.name, v: String(c.status).replace(/_/g, " ") }));
  for (const i of (j.incidents || []).slice(0, 3)) rows.push({ k: "障害", v: short(i.name, 70), url: safeLink(i.shortlink) });
  return { status, summary: desc || "—", rows, url: safeLink(j.page?.url) || base };
}

// トークンを送ってよい宛先は、プロジェクトの設定ではなく、自分のパソコンの ~/.dev-status/trusted-hosts.json で決める
//   例: { "DEV_STATUS_MY_API": ["api.example.com"] }（プロジェクトの設定を書き換えられても、ここに無い宛先にはトークンを送らない）
function trustedHosts(name) {
  try {
    const home = process.env.DEV_STATUS_HOME ? path.resolve(process.env.DEV_STATUS_HOME) : path.join(os.homedir(), ".dev-status");
    const j = JSON.parse(fs.readFileSync(path.join(home, "trusted-hosts.json"), "utf8"));
    return Array.isArray(j[name]) ? j[name].map(String) : [];
  } catch { return []; }
}
async function checkHttp(d) {
  const headers = { accept: "application/json", ...(d.headers && typeof d.headers === "object" ? d.headers : {}) };
  if (d.tokenEnv) {
    const t = process.env[d.tokenEnv];
    if (!t) return { status: "unknown", summary: `環境変数 ${d.tokenEnv} がありません`, rows: [] };
    let host = ""; try { host = new URL(d.url).host; } catch {}
    if (!trustedHosts(d.tokenEnv).includes(host)) return { status: "unknown", summary: `${host} にトークンを送ってよいか、まだ許可されていません（~/.dev-status/trusted-hosts.json に ${d.tokenEnv} の宛先として書いてください）`, rows: [], blocked: true };
    headers.authorization = `Bearer ${t}`;
  }
  const t0 = tick();
  const res = await fetch(d.url, { signal: AbortSignal.timeout(10000), headers, redirect: "manual" });
  const ms = Math.round(tick() - t0);
  const want = d.expectStatus || 200;
  let status = (Array.isArray(want) ? want.includes(res.status) : res.status === want || (!d.expectStatus && res.ok)) ? "ok" : "bad";
  const rows = [{ k: "応答", v: `${res.status}（${ms} ms）` }];
  let j = null;
  if (d.rows || d.okWhen || d.summaryPath) {
    try { j = await res.json(); } catch { status = "bad"; rows.push({ k: "JSON", v: "読み取れません" }); }
  }
  if (j) {
    for (const r of d.rows || []) if (r && r.path) rows.push({ k: r.label || r.path, v: show(pick(j, r.path)) });
    if (d.okWhen && d.okWhen.path) {
      const v = pick(j, d.okWhen.path);
      const good = "equals" in d.okWhen ? String(v) === String(d.okWhen.equals) : "notEquals" in d.okWhen ? String(v) !== String(d.okWhen.notEquals) : !!v;
      if (!good) status = d.okWhen.level === "warn" ? "warn" : "bad";
    }
  }
  const sum = j && d.summaryPath ? show(pick(j, d.summaryPath)) : status === "ok" ? "応答あり" : `応答が想定と違います（${res.status}）`;
  return { status, summary: sum, rows, url: safeLink(d.link) };
}

export function allowedCommand(cmd) {
  if (!Array.isArray(cmd) || !cmd.length || cmd.some(x => typeof x !== "string")) return "コマンドは文字列の配列で書いてください";
  const [bin, ...args] = cmd;
  if (bin.includes("/") || bin.includes("\\")) return "コマンド名にパスは使えません（PATH にあるものだけ）";
  const specs = READ_ONLY[bin];
  if (!specs) return `${bin} は読み取り専用の許可リストにありません`;
  const spec = specs.find(sp => sp.sub.every((x, i) => args[i] === x));
  if (!spec) return `${bin} ${args[0] || ""} は許可リストにありません（読み取りだけ許しています）`;
  const bad = badArgs(args.slice(spec.sub.length), spec);
  if (bad) return `引数「${short(bad, 30)}」は許可リストにありません（読み取りの引数だけ許しています）`;
  return "";
}
// 実行ファイルは、PATH のうちプロジェクトの外にあるものだけから探す（プロジェクトの中に置かれた同名の実行ファイルを動かさないため）
function findBin(bin, ROOT) {
  const exts = process.platform === "win32" ? (process.env.PATHEXT || ".EXE;.CMD;.BAT").split(";") : [""];
  for (const dir of String(process.env.PATH || "").split(path.delimiter)) {
    if (!dir || !path.isAbsolute(dir)) continue;
    const d = path.resolve(dir); let real = d; try { real = fs.realpathSync(d); } catch {}
    if (d === ROOT || d.startsWith(ROOT + path.sep) || real === ROOT || real.startsWith(ROOT + path.sep)) continue;
    for (const e of exts) { const f = path.join(d, bin + e); try { if (fs.statSync(f).isFile()) return f; } catch {} }
  }
  return "";
}
function checkCommand(d, ROOT) {
  const why = allowedCommand(d.cmd);
  if (why) return Promise.resolve({ status: "unknown", summary: why, rows: [], blocked: true });
  const cwd = d.cwd ? path.resolve(ROOT, d.cwd) : ROOT;
  if (cwd !== ROOT && !cwd.startsWith(ROOT + path.sep)) return Promise.resolve({ status: "unknown", summary: "cwd はプロジェクトの中だけです", rows: [], blocked: true });
  return new Promise(resolve => {
    const exe = findBin(d.cmd[0], ROOT);
    if (!exe) return resolve({ status: "unknown", summary: `${d.cmd[0]} が入っていません`, rows: [], missing: true });
    // git は、リポジトリの設定（.git/config）に書かれたコマンド（core.fsmonitor など）を動かすことがある。許可リストを通ったあとで、それを打ち消す引数を付ける
    const hard = d.cmd[0] === "git" ? ["-c", "core.fsmonitor=false", "-c", "core.hooksPath=" + os.devNull, "-c", "core.pager=cat", "-c", "diff.external=", "-c", "core.sshCommand=false"] : [];
    execFile(exe, [...hard, ...d.cmd.slice(1)], { cwd, timeout: 20000, maxBuffer: 2 << 20, env: { ...process.env, NO_COLOR: "1", CI: "1", GIT_OPTIONAL_LOCKS: "0", GIT_TERMINAL_PROMPT: "0", GIT_CONFIG_NOSYSTEM: "1" } }, (e, out, err) => {
      if (e && e.code === "ENOENT") return resolve({ status: "unknown", summary: `${d.cmd[0]} が入っていません`, rows: [], missing: true });
      const lines = String(out || "").split("\n").map(s => s.trimEnd()).filter(Boolean);
      const body = d.skipHeader ? lines.slice(1) : lines;
      if (e) return resolve({ status: "bad", summary: short(String(err || e.message).trim().split("\n")[0] || "失敗しました"), rows: [] });
      const n = body.length;
      const summary = d.parse === "count" ? `${n}件` : d.parse === "first" ? short(body[0] || "（出力なし）") : `${n}行`;
      const rows = body.slice(0, d.maxRows || 6).map((l, i) => ({ k: String(i + 1), v: short(l, 110) }));
      const status = d.warnWhenEmpty && !n ? "warn" : d.okWhenAny && n ? "ok" : "info";
      resolve({ status, summary: d.parse === "count" || d.parse === "first" ? summary : n ? summary : "出力なし", rows });
    });
  });
}

function checkPort(d) {
  const host = d.host === "localhost" || !d.host ? "127.0.0.1" : d.host;
  if (!/^(127\.0\.0\.1|::1)$/.test(host)) return Promise.resolve({ status: "unknown", summary: "手元のポートだけ確かめられます", rows: [], blocked: true });
  return new Promise(resolve => {
    const s = net.connect({ host, port: Number(d.port) });
    const done = open => { s.destroy(); const want = d.expect === "closed" ? !open : open; resolve({ status: want ? "ok" : "bad", summary: open ? `${d.port} 番で待ち受け中` : `${d.port} 番は空いています（動いていません）`, rows: [] }); };
    s.setTimeout(1500); s.once("connect", () => done(true)); s.once("error", () => done(false)); s.once("timeout", () => done(false));
  });
}

function newest(root, targets) {
  let best = null, seen = 0;
  const visit = (p, depth) => {
    if (++seen > 800) return;
    let st; try { st = fs.statSync(p); } catch { return; }
    if (st.isFile()) { if (!best || st.mtimeMs > best.at) best = { at: st.mtimeMs, file: path.relative(root, p) || path.basename(p) }; return; }
    if (!st.isDirectory() || depth > 2) return;
    let ents = []; try { ents = fs.readdirSync(p); } catch { return; }
    for (const n of ents) if (n !== "node_modules" && n !== ".git") visit(path.join(p, n), depth + 1);
  };
  for (const t of targets) visit(t, 0);
  return best;
}
function checkActivity(d, ROOT) {
  const targets = (d.paths || []).map(p => path.resolve(ROOT, String(p)));
  // プロジェクトの中だけを見る（ほかの場所のログは、AI の欄で別に読む）
  const inside = targets.filter(t => t === ROOT || t.startsWith(ROOT + path.sep));
  if (!inside.length) return { status: "unknown", summary: "paths はプロジェクトの中だけです", rows: [], blocked: true };
  const b = newest(ROOT, inside);
  if (!b) return { status: "info", summary: "まだ動きがありません", rows: [] };
  const min = Math.round((Date.now() - b.at) / 60000);
  const ago = min < 1 ? "いま" : min < 60 ? `${min}分前` : min < 1440 ? `${Math.round(min / 60)}時間前` : `${Math.round(min / 1440)}日前`;
  return { status: "info", summary: `最後の動き: ${ago}`, rows: [{ k: "ファイル", v: b.file }], at: new Date(b.at).toISOString() };
}

// ---- 自動で拾う ----
function exists(root, rel) { try { fs.statSync(path.join(root, rel)); return true; } catch { return false; } }
function findIn(root, re, depth = 2) {
  let seen = 0, hit = false;
  const visit = (dir, dp) => {
    if (hit || ++seen > 400) return;
    let ents = []; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      if (re.test(e.name)) { hit = true; return; }
      if (e.isDirectory() && dp < depth && !e.name.startsWith(".") && !/^(node_modules|dist|build|vendor|\.next)$/.test(e.name)) visit(path.join(dir, e.name), dp + 1);
    }
  };
  visit(root, 0);
  return hit;
}
export function autoDetect(root, cfg) {
  const out = [], add = d => out.push({ ...d, auto: true });
  const urls = (cfg.sites || []).map(s => String(s?.url || "")).join(" ");
  const sp = id => add({ type: "statuspage", id: "sp-" + id, name: STATUS_PAGES[id].name + " の障害情報", url: STATUS_PAGES[id].url });
  if ((cfg.repos || []).some(r => r?.repo)) sp("github");
  if (findIn(root, /^wrangler\.(toml|jsonc?)$/) || /workers\.dev|pages\.dev/.test(urls)) sp("cloudflare");
  if (exists(root, "vercel.json") || exists(root, ".vercel") || /vercel\.app/.test(urls)) sp("vercel");
  if (exists(root, "netlify.toml") || /netlify\.app/.test(urls)) sp("netlify");
  if (exists(root, "supabase/config.toml") || exists(root, "supabase")) sp("supabase");
  if (exists(root, "fly.toml") || /fly\.dev/.test(urls)) sp("fly");
  if (exists(root, "package.json") && (exists(root, "package-lock.json") || exists(root, "pnpm-lock.yaml") || exists(root, "yarn.lock"))) sp("npm");
  if (findIn(root, /^(Dockerfile|docker-compose\.ya?ml|compose\.ya?ml)$/i, 1)) {
    add({ type: "command", id: "docker-ps", name: "Docker のコンテナ", cmd: ["docker", "ps", "--format", "{{.Names}}  {{.Status}}"], parse: "count", okWhenAny: true, hideWhenMissing: true });
  }
  // AI・道具が、プロジェクトの中に残す作業記録
  if (findIn(root, /^\.aider/, 0)) add({ type: "activity", id: "aider", name: "Aider", paths: [".aider.chat.history.md", ".aider.input.history"] });
  if (exists(root, ".cursor")) add({ type: "activity", id: "cursor", name: "Cursor（.cursor の更新）", paths: [".cursor"] });
  if (exists(root, ".windsurf")) add({ type: "activity", id: "windsurf", name: "Windsurf（.windsurf の更新）", paths: [".windsurf"] });
  if (exists(root, ".gemini")) add({ type: "activity", id: "gemini", name: "Gemini CLI（.gemini の更新）", paths: [".gemini"] });
  return out;
}

// 設定の1件を整える。使えないものは理由つきで返す（画面に出す）
function normalize(d, i) {
  if (!d || typeof d !== "object") return null;
  const type = String(d.type || "");
  const id = String(d.id || d.key || `${type}-${i}`).replace(/[^\w.-]/g, "_").slice(0, 40);
  const name = String(d.name || d.preset || d.url || d.cmd?.[0] || d.paths?.[0] || type).slice(0, 60);
  const base = { ...d, id, name, type, interval: Math.max(10, Number(d.interval) || 0) || 0 };
  if (type === "statuspage") {
    const p = STATUS_PAGES[d.preset];
    const url = d.url || p?.url;
    if (!url || !isHttps(url)) return { ...base, invalid: "preset か https の url を書いてください" };
    return { ...base, url, name: d.name || (p ? p.name + " の障害情報" : url) };
  }
  if (type === "http") { if (!d.url || !isHttps(d.url)) return { ...base, invalid: "https の url を書いてください" }; if (d.tokenEnv && !/^DEV_STATUS_[A-Z0-9_]+$/.test(d.tokenEnv)) return { ...base, invalid: "tokenEnv は DEV_STATUS_ で始まる環境変数の名前にしてください（ほかの秘密を、設定の書き換えで外に送らせないため）" }; return base; }
  if (type === "command" || type === "port" || type === "activity") return base;
  return { ...base, invalid: `type「${type}」は使えません（statuspage / http / command / port / activity）` };
}

export function createIntegrations({ ROOT, cfg, log, onChange }) {
  const userDefs = cfg.integrations === false ? [] : Array.isArray(cfg.integrations) ? cfg.integrations : [];
  const autoDefs = cfg.integrations === false || cfg.autoIntegrations === false ? [] : autoDetect(ROOT, cfg);
  const seenIds = new Set();
  const defs = [...userDefs.map((d, i) => normalize(d, i)).filter(Boolean), ...autoDefs.map((d, i) => ({ ...normalize(d, 100 + i), auto: true }))]
    .filter(d => !seenIds.has(d.id) && seenIds.add(d.id));
  const items = new Map(); // id → 結果
  const lastRun = new Map();

  async function runOne(d) {
    const t0 = tick();
    let r;
    if (d.invalid) r = { status: "unknown", summary: d.invalid, rows: [], blocked: true };
    else {
      try {
        r = d.type === "statuspage" ? await checkStatuspage(d) : d.type === "http" ? await checkHttp(d) : d.type === "command" ? await checkCommand(d, ROOT) : d.type === "port" ? await checkPort(d) : checkActivity(d, ROOT);
      } catch (e) { r = { status: "bad", summary: e.name === "TimeoutError" ? "10秒で応答なし" : short(e.message || e), rows: [] }; }
    }
    r.ms = Math.round(tick() - t0);
    r.checkedAt = new Date().toISOString();
    if (d.type === "command" && r.missing && d.hideWhenMissing) r.hidden = true;
    // 取得に失敗したのは「悪い」ではなく「確かめられない」。障害情報や API が一時的に落ちても、赤にしない
    if ((d.type === "statuspage") && r.status === "bad" && !r.rows.length && /HTTP|応答なし|fetch/.test(r.summary)) r.status = "unknown";
    const prev = items.get(d.id);
    if (prev && !prev.hidden && !r.hidden && prev.status !== r.status && STATUS_ORDER[r.status] !== STATUS_ORDER[prev.status]) {
      log(`連携: ${d.name}が${r.status === "ok" ? "正常に戻りました" : r.status === "bad" ? "異常になりました" : r.status === "warn" ? "注意になりました" : "変わりました"}（${r.summary}）。`);
    }
    items.set(d.id, r);
  }
  async function loop(force) {
    const due = defs.filter(d => force || !lastRun.has(d.id) || Date.now() - lastRun.get(d.id) >= (d.interval || cfg.intervals?.tools || 60) * 1000 - 500);
    if (!due.length) return;
    for (const d of due) lastRun.set(d.id, Date.now());
    await Promise.all(due.map(runOne));
    onChange();
  }
  return {
    count: defs.length,
    start() { if (!defs.length) return; loop(true); setInterval(() => loop(false), 10000).unref?.(); },
    refresh: () => loop(true),
    view() {
      return defs.map(d => {
        const r = items.get(d.id);
        if (r?.hidden) return null;
        return { id: d.id, name: d.name, type: d.type, auto: !!d.auto, status: r?.status || "unknown", summary: r?.summary || "確かめています", rows: r?.rows || [], url: r?.url || safeLink(d.link) || "", checkedAt: r?.checkedAt || "", ms: r?.ms || 0, pending: !r, blocked: !!r?.blocked };
      }).filter(Boolean);
    },
  };
}
