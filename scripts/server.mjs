// 開発の現状を、ローカルのサイトとして見せる。表示は自動で更新される。
// 使い方: node server.mjs --project <プロジェクトのフォルダ> [--port 8160]
// - 設定は <プロジェクト>/.dev-status/config.json。無ければ detect.mjs で中身を見て作る。
// - メモ・記録もすべて <プロジェクト>/.dev-status/ に置く（.git/info/exclude に足すので commit されない）。
// - 手元の git は保存・commit のたびにすぐ（予備に10秒ごと）、本番のサイトを30秒ごと、GitHub の PR と既定ブランチを60秒ごと
//   （先頭だけは15秒ごとに git ls-remote で軽く確かめ、変わったら・push したらすぐ）に、読み取りだけで確かめる。
// - 資料のフォルダ（.md / .html）を直すと、開いている画面がすぐに読み直す。
// - このパソコンの中からだけ開ける（127.0.0.1 で待ち受け）。依存パッケージはなく、AI のトークンも使わない。
import "./english.js";
import http from "node:http";
import zlib from "node:zlib";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFile, execFileSync, spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import { detect, projectRoot } from "./detect.mjs";
import { createAgentWatcher, recentWorkDirs } from "./agents.mjs";
import { createProcWatcher, AI_CLIS } from "./procs.mjs";
import { createIcons } from "./icons.mjs";
import { createUpdater, readVersion } from "./update.mjs";
import { createIntegrations } from "./integrations.mjs";
import { fillCommonPath, fillShellPath } from "./env-path.mjs";

// アプリから起動すると PATH が短く、gh（GitHub の欄）や docker などが見つからない。先によく使われる場所を足し、
// 裏でログインシェルの PATH も聞いて足す（足せたら、GitHub と連携をすぐ読み直す。下の pathReady）。
fillCommonPath();
const pathReady = fillShellPath();

const here = path.dirname(fileURLToPath(import.meta.url));
// 自分で起動するサーバーは、メモリを小さく使う設定で動かす（若い世代の領域を1MBに、古い世代は128MBまで。実測で1つあたり約11MB減る）
const LEAN = ["--max-old-space-size=128", "--max-semi-space-size=1"];
const argv = process.argv.slice(2);
const arg = (k) => { const i = argv.indexOf(k); return i >= 0 ? argv[i + 1] : undefined; };
const ROOT = projectRoot(arg("--project") || process.env.DEV_STATUS_PROJECT || process.cwd());
const DATA = path.join(ROOT, ".dev-status");
fs.mkdirSync(DATA, { recursive: true });
const CONFIG_FILE = path.join(DATA, "config.json");
if (!fs.existsSync(CONFIG_FILE)) fs.writeFileSync(CONFIG_FILE, JSON.stringify(detect(ROOT), null, 2) + "\n");
let cfg;
try { cfg = JSON.parse(fs.readFileSync(CONFIG_FILE, "utf8")); }
catch (e) { console.error(`設定ファイルを読めませんでした: ${CONFIG_FILE}\n${e.message}\nJSON の書き方（カンマ・引用符）を確かめてください。`); process.exit(1); }
const validUrl = u => { try { return /^https?:$/.test(new URL(u).protocol); } catch { return false; } };
for (const s of cfg.sites || []) if (s && s.url && !validUrl(s.url)) console.error(`本番の URL として使えないので飛ばします: ${s.url}`);

// .dev-status/ を git の対象から外す（このパソコンの中だけの設定。.gitignore は書き換えない）
try {
  const ex = path.join(ROOT, ".git", "info", "exclude");
  if (fs.statSync(path.join(ROOT, ".git")).isDirectory()) {
    const cur = fs.existsSync(ex) ? fs.readFileSync(ex, "utf8") : "";
    if (!/^\/?\.dev-status\/?$/m.test(cur)) fs.appendFileSync(ex, (cur && !cur.endsWith("\n") ? "\n" : "") + ".dev-status/\n");
  }
} catch {}

const HOST = "127.0.0.1";
let PORT = Number(arg("--port") || process.env.PORT || cfg.port || 8160);
const IV = { sites: 30, github: 60, local: 10, ...(cfg.intervals || {}) };
const SITES = (cfg.sites || []).filter(s => s && s.url && validUrl(s.url)).map((s, i) => ({ key: s.key || "s" + i, name: s.name || new URL(s.url).host, url: s.url, kind: s.kind === "health" ? "health" : "page", expectAccess: !!s.expectAccess }));
const REPOS = (cfg.repos || []).filter(r => r && (r.repo || r.path)).map((r, i) => ({ key: r.key || "r" + i, name: r.name || r.repo || r.path || "repo", repo: r.repo || "", path: r.path ? path.resolve(ROOT, r.path) : "", branch: r.branch || "main" }));
const DOCS_DIR = path.resolve(ROOT, cfg.docs?.dir || ".");
let DOCS_REAL = DOCS_DIR; try { DOCS_REAL = fs.realpathSync(DOCS_DIR); } catch {}
const TITLE = cfg.title || path.basename(ROOT);

// ---- 状態 ----
const SAVE = path.join(DATA, "state.json");
let saved = {}; try { saved = JSON.parse(fs.readFileSync(SAVE, "utf8")); } catch {}
const state = { sites: {}, repos: {}, local: {}, events: saved.events || [], firstSeen: saved.firstSeen || {}, knownPRs: saved.knownPRs || {}, checked: {} };
const persist = () => fs.writeFile(SAVE, JSON.stringify({ events: state.events.slice(0, 200), firstSeen: state.firstSeen, knownPRs: state.knownPRs }, null, 1), () => {});
const now = () => new Date().toISOString();
function log(text) { state.events.unshift({ at: now(), text }); state.events = state.events.slice(0, 200); persist(); macNotify(eventKind(text), TITLE, text); }

// ---- お知らせ（Mac の通知）----
// ブラウザの通知は、タブを開いていて、そのページで許可したときにしか出ない。
// Mac ではサーバーが自分で通知センターに出す（タブを閉じていても届く）。どれを出すかは prefs.json の notify で決める。
const BOOT = Date.now(), noteSeen = new Map(), focused = new Map();
const eventKind = t => /^連携:/.test(t) ? "" : /応答|Access|の版が変わりました/.test(t) ? "sites" : /PR #|が進みました|をリリースしました|Actions が失敗/.test(t) ? "github" : /コミット|作業ブランチ/.test(t) ? "local" : "";
function macNotify(kind, title, body, key) {
  if (!kind || !(process.platform === "darwin" || (process.platform === "win32" && retrieverBin()))) return false;
  const test = kind === "test";
  if (!test) {
    if (Date.now() - BOOT < 20000) return false; // 起動した直後の、最初の確かめ直しでは出さない
    const n = readPrefs().notify || {};
    if (!n.on || (kind !== "update" && !n[kind])) return false;
    if ([...focused.values()].some(Boolean)) return false; // この画面を見ているときは出さない
    const k = key || kind + body, t = Date.now();
    if (noteSeen.get(k) > t - 60000) return false; // 同じ知らせを1分のうちに二度出さない
    noteSeen.set(k, t); if (noteSeen.size > 500) noteSeen.clear();
  }
  if (readPrefs().language === "en") {
    if (title !== TITLE) title = retrieverTranslate(title);
    if (kind !== "docs") body = retrieverTranslate(body || "");
  }
  console.log(`[${new Date().toLocaleTimeString("ja-JP")}] 通知: ${title} ／ ${body}`);
  const t = String(title).slice(0, 120), b = String(body || " ").slice(0, 300);
  // Retriever アプリが入っていれば、アプリ自身が通知を出す（通知センターで「Retriever」の通知になる）。
  // 無い・出せなかったときだけ osascript に戻す（この場合は「スクリプトエディタ」の通知になる）。
  // 通知が許可されていない（終わりの番号 2）ときは、ユーザーが切ったものとして、別の方法では出さない。
  // アプリが出せなかったら（署名などで通知を断られたとき）、6時間はアプリを使わずに osascript で出す（毎回アプリを起こさない）。
  const bin = Date.now() - appNoteFailAt > 6 * 3600e3 ? retrieverBin() : "";
  if (bin) {
    // Windows のアプリ（Electron）は、引数の中の --… を Chromium の設定として読んでしまう。PR の題などをそのまま渡さず、
    // base64 にして渡す（base64 は - で始まらない）
    const args = process.platform === "win32" ? ["--notify-b64", Buffer.from(t).toString("base64"), Buffer.from(b).toString("base64")] : ["--notify", t, b];
    execFile(bin, args, { timeout: 12000 }, e => {
      if (!e || e.code === 2) return;
      appNoteFailAt = Date.now();
      console.error("アプリから通知を出せませんでした。しばらく別の方法で出します: " + String(e.stderr || e.message).trim().split("\n").pop());
      if (process.platform === "darwin") osaNotify(t, b);
    });
    return true;
  }
  if (process.platform === "darwin") osaNotify(t, b);
  return true;
}
// アプリの場所を探す。動かしているスキルがアプリの中に入っていれば、そのアプリ。
// 「--notify」に対応した版（Info.plist に RetrieverNotify がある）のアプリだけを使う。古いアプリをこの指定で呼ぶと、
// 通知を出さずに、アプリがもう1つ普通に起動してしまうため。スキルとアプリは別々に更新されるので、毎回確かめる（Info.plist を読むだけ）。
let appNoteFailAt = 0;
function retrieverBin() {
  // Windows: アプリ（Retriever.exe）が起動するたびに ~/.dev-status/app.json に自分の場所を書く。そのアプリが --notify で通知を出す
  if (process.platform === "win32") {
    try { const a = JSON.parse(fs.readFileSync(path.join(REG_DIR, "app.json"), "utf8")); if (a.notify && a.exe && fs.existsSync(a.exe)) return a.exe; } catch {}
    return "";
  }
  if (process.platform !== "darwin") return "";
  const inside = SKILL_DIR.match(/^(.*?\.app)\/Contents\/Resources\/skill$/);
  const dirs = [inside && inside[1], "/Applications/Retriever.app", path.join(os.homedir(), "Applications", "Retriever.app")].filter(Boolean);
  for (const d of dirs) {
    const bin = path.join(d, "Contents", "MacOS", "DevStatus");
    let plist = ""; try { plist = fs.readFileSync(path.join(d, "Contents", "Info.plist"), "utf8"); } catch {}
    if (/<key>RetrieverNotify<\/key>\s*<true\s*\/>/.test(plist) && fs.existsSync(bin)) return bin;
  }
  return "";
}
function osaNotify(t, b) {
  // 文字はスクリプトに埋め込まず、引数で渡す（中身に " などがあっても壊れないように）
  execFile("osascript", ["-e", "on run argv", "-e", 'display notification (item 2 of argv) with title (item 1 of argv) sound name "Glass"', "-e", "end run", t, b],
    { timeout: 10000 }, e => { if (e) console.error("通知を出せませんでした: " + e.message); });
}

// 応答時間の記録（グラフ用）。7日分を history.json に残す。
const HIST = path.join(DATA, "history.json");
let history = {}; try { history = JSON.parse(fs.readFileSync(HIST, "utf8")); } catch {}
const KEEP_MS = 7 * 24 * 3600 * 1000;
let histDirty = false;
function record(key, ms, ok) { const a = history[key] || (history[key] = []); const t = Date.now(); a.push([t, ms, ok ? 1 : 0]); while (a.length && a[0][0] < t - KEEP_MS) a.shift(); histDirty = true; }
setInterval(() => { if (histDirty) { histDirty = false; fs.writeFile(HIST, JSON.stringify(history), () => {}); } }, 60000);
function series(rangeMs) {
  const end = Date.now(), start = end - rangeMs, n = 120, w = rangeMs / n, out = {};
  for (const s of SITES) {
    const b = Array.from({ length: n }, () => [0, 0, 0]); let ok = 0, all = 0, sum = 0;
    for (const [t, ms, k] of history[s.key] || []) {
      if (t < start) continue; const i = Math.min(n - 1, Math.floor((t - start) / w));
      b[i][2]++; all++; if (k) { b[i][0] += ms; b[i][1]++; ok++; sum += ms; }
    }
    out[s.key] = { points: b.map((x, i) => ({ t: start + (i + 0.5) * w, ms: x[1] ? Math.round(x[0] / x[1]) : null, n: x[2], ok: x[1] })), uptime: all ? ok / all : null, avg: ok ? Math.round(sum / ok) : null, samples: all };
  }
  return { start, end, sites: out };
}

// ---- 本番サイト ----
async function checkSite(s) {
  const r = { ok: false, code: 0, version: "", access: null, error: "" };
  const t0 = performance.now();
  try {
    // 長く動いていると、相手に閉じられた接続を使い回して「fetch failed」になることがある。そのときは1回だけやり直す
    const get = () => fetch(s.url, { redirect: "manual", signal: AbortSignal.timeout(10000), headers: { "cache-control": "no-cache" } });
    const res = await get().catch(e => { if (e.name === "TimeoutError") throw e; return get(); });
    r.code = res.status;
    const loc = res.headers.get("location") || "";
    if (s.expectAccess) r.access = res.status >= 300 && res.status < 400 && /cloudflareaccess\.com/.test(loc);
    if (r.access) { r.ok = true; r.version = "（Access の内側）"; }
    else if (s.kind === "health") { const j = await res.json(); r.ok = res.ok && (j.status === "ok" || j.ok === true); r.version = String(j.version || j.commit || ""); }
    else {
      const html = await res.text(); r.ok = res.ok;
      const m = html.match(/(?:src|href)="([^"]+(?:index|entry|main|app)[-.][^"]+\.js)"/);
      r.version = m ? m[1].split("/").pop().replace(/\.js$/, "") : "";
    }
  } catch (e) { r.error = e.name === "TimeoutError" ? "10秒で応答なし" : String(e.message || e) + (e.cause?.code ? `（${e.cause.code}）` : ""); }
  r.ms = Math.round(performance.now() - t0);
  record(s.key, r.ms, r.ok);
  const prev = state.sites[s.key];
  if (r.version) {
    const fk = s.key + ":" + r.version;
    if (!state.firstSeen[fk]) { state.firstSeen[fk] = now(); if (prev?.version) log(`${s.name}の版が変わりました（${prev.version} → ${r.version}）。`); persist(); }
    r.since = state.firstSeen[fk];
  }
  if (prev && prev.ok !== r.ok) log(r.ok ? `${s.name}が応答するようになりました。` : `${s.name}が応答しません（${r.error || r.code}）。`);
  if (s.expectAccess && prev && prev.access !== r.access && r.access !== null) log(r.access ? `${s.name}の前に Cloudflare Access が入りました。` : `${s.name}が Access なしで開ける状態になりました。`);
  state.sites[s.key] = r;
}

// ---- GitHub（gh で読み取りだけ）----
const run = (cmd, args, opts = {}) => new Promise((ok, ng) => execFile(cmd, args, { timeout: 30000, maxBuffer: 8 << 20, ...opts }, (e, out, err) => e ? ng(new Error(String(err || e.message).trim().split("\n")[0])) : ok(out)));
const gh = async (args) => JSON.parse(await run("gh", args));
// gh が無い・ログインしていないときは、直し方が分かる言葉にする
const ghError = m => /ENOENT/.test(m) ? "gh（GitHub のコマンド）が見つかりません。https://cli.github.com/ から入れて、ターミナルで gh auth login を実行してください"
  : /gh auth login|not logged|authentication/i.test(m) ? "gh にログインしていません。ターミナルで gh auth login を実行してください" : m;
function ciOf(rollup = []) {
  if (!rollup.length) return "なし";
  const v = rollup.map(c => (c.conclusion || c.state || c.status || "").toUpperCase());
  if (v.some(x => ["FAILURE", "ERROR", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED"].includes(x))) return "失敗あり";
  if (v.some(x => ["", "PENDING", "QUEUED", "IN_PROGRESS", "EXPECTED"].includes(x))) return "実行中";
  return "成功";
}
// 直接 push の運用（PR を使わない）でも様子が分かるよう、コミット・Actions・リリースも読む。
// 回数を抑えるため、コミット一覧（先頭の確認も兼ねる）は毎回、Actions は3分、リリースと30日の本数は10分おきに読む。
// 読めなかった部分だけ前の値を残し、ほかの部分は新しくする。
const EXTRA_TTL = { runs: 180e3, releases: 600e3, pushes: 600e3 }, fetched = {};
const runResult = x => x.status !== "completed" ? "実行中" : x.conclusion === "success" ? "成功" : x.conclusion === "cancelled" ? "取り消し" : x.conclusion === "skipped" || x.conclusion === "neutral" ? "スキップ" : "失敗あり";
async function ghExtra(R, name, force, load) {
  const k = R.key + ":" + name, t = Date.now();
  if (!force && fetched[k] && t - fetched[k] < EXTRA_TTL[name]) return undefined;   // まだ新しい。前の値のまま
  const v = await load(); fetched[k] = t; return v;
}
const loadOpen = R => gh(["pr", "list", "-R", R.repo, "--state", "open", "--limit", "30", "--json", "number,title,isDraft,headRefName,updatedAt,statusCheckRollup,url"]);
const mapOpen = open => open.map(p => ({ n: p.number, title: p.title, draft: p.isDraft, branch: p.headRefName, at: p.updatedAt, ci: ciOf(p.statusCheckRollup), url: p.url }));
const loadRuns = async R => (await gh(["run", "list", "-R", R.repo, "--branch", R.branch, "--limit", "5", "--json", "workflowName,displayTitle,status,conclusion,createdAt,url"]))
  .map(x => ({ name: x.workflowName || x.displayTitle || "", title: x.displayTitle || "", result: runResult(x), at: x.createdAt, url: x.url }));
function noteRuns(R, before, after) {
  if (!before || !after?.length) return;
  const done = a => a.find(x => x.result !== "実行中"), now_ = done(after), was = done(before);
  if (now_?.result === "失敗あり" && now_.url !== was?.url) log(`${R.name}の Actions が失敗しました（${now_.name}）。`);
}
const ciBusy = r => !!(r && ((r.runs || []).some(x => x.result === "実行中") || (r.open || []).some(p => p.ci === "実行中")));
async function checkRepo(R) {
  const r = { error: "" }, prev = state.repos[R.key], br = encodeURIComponent(R.branch);
  const keep = k => prev?.[k];
  try {
    const [open, merged, commits] = await Promise.all([
      loadOpen(R),
      gh(["pr", "list", "-R", R.repo, "--state", "merged", "--limit", "300", "--json", "number,title,mergedAt,url"]),
      gh(["api", `repos/${R.repo}/commits?sha=${br}&per_page=10`, "--jq", "[.[] | {sha: .sha[0:7], msg: (.commit.message|split(\"\n\")[0]), author: (.commit.author.name // .author.login // \"\"), at: .commit.committer.date, url: .html_url}]"]),
    ]);
    const head = commits[0] ? { sha: commits[0].sha, msg: commits[0].msg, at: commits[0].at } : undefined;
    if (!head) throw new Error("コミットがまだありません");
    const moved = !prev?.head || prev.head.sha !== head.sha;
    r.open = mapOpen(open);
    r.merged = merged.slice(0, 6).map(p => ({ n: p.number, title: p.title, at: p.mergedAt, url: p.url }));
    r.mergedAll = merged.map(p => p.mergedAt);
    r.head = head; r.commits = commits;
    // 追加で読むもの（Actions・リリース・30日のコミット数）。どれかが読めなくても、ほかは進める。
    const since = new Date(Date.now() - 30 * 864e5).toISOString();
    const [runs, rels, pushes] = await Promise.allSettled([
      ghExtra(R, "runs", moved || !!prev?.runs?.some(x => x.result === "実行中"), () => loadRuns(R)),
      ghExtra(R, "releases", false, async () => (await gh(["api", `repos/${R.repo}/releases?per_page=5`, "--jq", "[.[] | select(.draft|not) | {tag: .tag_name, name: (.name // \"\"), at: (.published_at // .created_at), url: .html_url}]"])).slice(0, 3)),
      ghExtra(R, "pushes", moved, async () => {
        const all = [];
        for (let pg = 1; pg <= 3; pg++) { const a = await gh(["api", `repos/${R.repo}/commits?sha=${br}&since=${since}&per_page=100&page=${pg}`, "--jq", "[.[].commit.committer.date]"]); all.push(...a); if (a.length < 100) break; }
        return all;
      }),
    ]);
    for (const [key, res] of [["runs", runs], ["releases", rels], ["commitsAll", pushes]]) r[key] = res.status === "fulfilled" && res.value !== undefined ? res.value : keep(key);
    // 変化の記録（初回の読み込みでは記録しない）
    if (prev?.head && prev.head.sha !== head.sha) log(`${R.name}の ${R.branch} が進みました（${head.sha}: ${head.msg}）。`);
    if (prev?.releases && r.releases?.length) { const seen = new Set(prev.releases.map(x => x.tag)), nw = r.releases[0]; if (!seen.has(nw.tag) && (!prev.releases[0] || nw.at >= prev.releases[0].at)) log(`${R.name} で ${nw.tag} をリリースしました。`); }
    noteRuns(R, prev?.runs, r.runs);
    if (moved && prev?.head) heat(R.key, true); else if (ciBusy(r)) heat(R.key); // push の直後と、Actions・CI が動いている間は、短い間隔で追う
    for (const p of r.open) { const k = R.key + "#" + p.n; if (!state.knownPRs[k]) { state.knownPRs[k] = "open"; if (prev) log(`${R.name}に PR #${p.n} が出ました（${p.title}）。`); } }
    for (const p of merged.slice(0, 30)) { const k = R.key + "#" + p.number; if (state.knownPRs[k] === "open") log(`${R.name}の PR #${p.number} がマージされました（${p.title}）。`); state.knownPRs[k] = "merged"; }
    persist();
  } catch (e) { const o = prev || {}; Object.assign(r, { error: ghError(e.message), open: o.open || [], merged: o.merged || [], mergedAll: o.mergedAll || [], head: o.head, commits: o.commits, runs: o.runs, releases: o.releases, commitsAll: o.commitsAll }); }
  state.repos[R.key] = r;
}

// ---- GitHub を早く映す ----
// 1) 先頭を軽く確かめる: 15秒ごとに git ls-remote でブランチとタグの先頭だけを読み、変わったときだけ gh で全部読む。
//    ls-remote は GitHub の API の回数を使わない。公開のリポジトリは認証なしで読め、非公開は git の認証情報を使う。
//    聞き返しが要る（認証情報が無い）ときは止めずに失敗させ、10分は試さない（ふだんの60秒ごとの読み取りは続く）。
// 2) push の直後（3分）と Actions・PR の CI が動いている間（最長30分）は、Actions の一覧（と CI が動いている PR）だけを15秒ごとに読み直す。
const PEEK_MS = Math.max(5, +(cfg.intervals?.githubPeek ?? 15)) * 1000, FOLLOW_MS = 15e3, HOT_MS = 3 * 60e3, FOLLOW_MAX = 30 * 60e3;
const peeks = {}, hot = {};
const GIT_QUIET = { ...process.env, GIT_TERMINAL_PROMPT: "0", GCM_INTERACTIVE: "never" };
const PEEK_BASE = process.env.DEV_STATUS_PEEK_BASE || "https://github.com/"; // 試すとき用に差し替えられる（ふだんは GitHub）
async function peekRepo(R) {
  const p = peeks[R.key] ||= { sig: "", off: 0 };
  if (Date.now() < p.off || reposRunning) return false;
  try {
    const out = await run("git", ["-c", "credential.interactive=false", "ls-remote", "--heads", "--tags", `${PEEK_BASE}${R.repo}.git`], { timeout: 15000, env: GIT_QUIET, cwd: os.tmpdir() });
    const changed = !!p.sig && p.sig !== out; p.sig = out; return changed;
  } catch { p.off = Date.now() + 10 * 60e3; return false; }
}
// 30分追っても終わらない（止まったままの Actions など）ときは、次の push までは追わない（ふだんの60秒ごとの読み取りに任せる）
const cool = {};
function heat(key, pushed) {
  const t = Date.now(); if (!pushed && cool[key] > t) return; if (pushed) delete cool[key];
  const h = hot[key] ||= { start: t, last: t }; h.until = Math.max(h.until || 0, t + HOT_MS);
}
async function followRepo(R) {
  const h = hot[R.key], t = Date.now(); if (!h) return;
  if (t > h.until || t - h.start > FOLLOW_MAX) { if (t - h.start > FOLLOW_MAX) cool[R.key] = t + FOLLOW_MAX; delete hot[R.key]; return; }
  if (reposRunning || t - Math.max(h.last, lastRepos) < FOLLOW_MS) return;
  const cur = state.repos[R.key]; if (!cur || cur.error) return;
  h.last = t;
  const needPR = (cur.open || []).some(p => p.ci === "実行中");
  const [runs, open] = await Promise.allSettled([loadRuns(R), needPR ? loadOpen(R) : Promise.resolve(null)]);
  const c = state.repos[R.key]; if (!c || reposRunning) return;
  if (runs.status === "fulfilled") { noteRuns(R, c.runs, runs.value); c.runs = runs.value; fetched[R.key + ":runs"] = Date.now(); }
  if (open.status === "fulfilled" && open.value) c.open = mapOpen(open.value);
  if (ciBusy(c)) h.until = Math.max(h.until, Date.now() + 2 * FOLLOW_MS);
  pushSoon();
}

// ---- 手元の git（読み取りだけ）----
const unq = p => /^".*"$/.test(p) ? p.slice(1, -1).replace(/\\(.)/g, "$1") : p;
const stLabel = xy => xy === "??" ? "新しいファイル" : /D/.test(xy) ? "削除" : /R/.test(xy) ? "名前を変更" : /A/.test(xy) ? "追加" : /U/.test(xy) ? "衝突" : "変更";
async function checkLocal(R) {
  const r = { error: "" };
  try {
    const st = await run("git", ["--no-optional-locks", "-C", R.path, "-c", "core.quotePath=false", "status", "--porcelain=v1", "-b"], { timeout: 10000 });
    const lines = st.split("\n").filter(Boolean); const head = lines.shift() || "";
    const m = head.match(/^## (?:No commits yet on )?([^.\s]+)(?:\.\.\.(\S+))?(?: \[(.+)\])?/);
    r.branch = m ? m[1] : "（不明）"; r.upstream = m?.[2] || "";
    r.ahead = +(m?.[3]?.match(/ahead (\d+)/)?.[1] || 0); r.behind = +(m?.[3]?.match(/behind (\d+)/)?.[1] || 0);
    r.changed = lines.length; r.untracked = lines.filter(l => l.startsWith("??")).length;
    // 変更中のファイルごとの行数（+/−）と、最後に保存した時刻
    const ns = await run("git", ["--no-optional-locks", "-C", R.path, "-c", "core.quotePath=false", "diff", "--numstat", "--no-renames", "HEAD"], { timeout: 10000 }).catch(() => "");
    const num = {}; for (const l of ns.split("\n").filter(Boolean)) { const [a, d, ...p] = l.split("\t"); num[p.join("\t")] = [a === "-" ? null : +a, d === "-" ? null : +d]; }
    r.files = lines.map(l => {
      const xy = l.slice(0, 2), p = unq(l.slice(3).split(" -> ").pop()); let mt = 0;
      try { mt = fs.statSync(path.join(R.path, p)).mtimeMs; } catch {}
      return { path: p, st: stLabel(xy), add: num[p]?.[0] ?? null, del: num[p]?.[1] ?? null, at: mt ? new Date(mt).toISOString() : "" };
    }).sort((a, b) => (a.at < b.at ? 1 : -1));
    r.added = r.files.reduce((s, f) => s + (f.add || 0), 0); r.deleted = r.files.reduce((s, f) => s + (f.del || 0), 0);
    r.files = r.files.slice(0, 25);
    const lg = await run("git", ["--no-optional-locks", "-C", R.path, "log", "-8", "--format=%h%x09%cI%x09%s"], { timeout: 10000 }).catch(() => "");
    r.commits = lg.split("\n").filter(Boolean).map(l => { const [sha, at, ...s] = l.split("\t"); return { sha, at, msg: s.join("\t") }; });
    const prev = state.local[R.key];
    if (prev && !prev.error && r.upstream && prev.upstream === r.upstream && r.ahead < prev.ahead) kickRepos(); // push した
    if (prev && !prev.error) {
      if (prev.branch !== r.branch) log(`${R.name}の作業ブランチが ${prev.branch} から ${r.branch} に変わりました。`);
      else if (r.commits[0] && prev.commits?.[0]?.sha !== r.commits[0].sha) log(`${R.name}で新しいコミットができました（${r.commits[0].sha}: ${r.commits[0].msg}）。`);
    }
  } catch (e) { r.error = e.message; }
  state.local[R.key] = r;
}

// ---- いま作業していること（ファイルの保存と AI の動き）----
// ファイルは名前と保存した時刻だけを見る（中身は読まない）。. で始まるものと、node_modules などの生成物、git が無視するファイルは数えない。
const ACT = { files: true, agents: true, ...(cfg.activity || {}) };
const ACT_FILE = path.join(DATA, "activity.json");
let act = { touches: [], bins: {} }; try { act = { touches: [], bins: {}, ...JSON.parse(fs.readFileSync(ACT_FILE, "utf8")) }; } catch {}
const BIN = 10 * 60e3; // 10分ごとに数える
const bump = (i, at = Date.now()) => { const k = Math.floor(at / BIN) * BIN; (act.bins[k] ||= [0, 0])[i]++; };
let actDirty = false;
setInterval(() => {
  if (!actDirty) return; actDirty = false;
  const cut = Date.now() - KEEP_MS; for (const k of Object.keys(act.bins)) if (+k < cut) delete act.bins[k];
  fs.writeFile(ACT_FILE, JSON.stringify({ touches: act.touches.slice(0, 100), bins: act.bins, lastAi: act.lastAi || "" }), () => {});
}, 30000);

const IGNORE_DIRS = new Set(["node_modules", "dist", "build", "out", "coverage", "target", "vendor", "__pycache__", "venv", "Pods", "DerivedData", "bower_components"]);
const skipPath = rel => rel.split(/[\\/]/).some(x => !x || x.startsWith(".") || IGNORE_DIRS.has(x));
const mtimes = new Map();
const pending = new Set(); let pendTimer = null;
// git が無視するファイル（.gitignore に書かれたもの）を外す
const ROOT_IS_REPO = fs.existsSync(path.join(ROOT, ".git"));
const gitIgnored = list => new Promise(ok => {
  if (!list.length || !ROOT_IS_REPO) return ok(new Set()); // git を使っていないフォルダでは、上のフォルダの .gitignore を当てはめない
  let out = ""; const p = spawn("git", ["-C", ROOT, "check-ignore", "--stdin", "-z"], { stdio: ["pipe", "pipe", "ignore"] });
  p.stdout.on("data", d => out += d); p.on("error", () => ok(new Set()));
  p.on("close", () => ok(new Set(out.split("\0").filter(Boolean))));
  p.stdin.end(list.join("\0") + "\0");
});
// 手元の git が「変更中」と言っているファイル（プロジェクトからの相対パス）
const knownChanged = () => new Set(LOCAL_REPOS.flatMap(R => (state.local[R.key]?.files || []).map(f => path.relative(ROOT, path.join(R.path, f.path)).split(path.sep).join("/"))));
async function flushTouches() {
  const list = [...pending]; pending.clear();
  const ign = await gitIgnored(list); const at = now(); let n = 0;
  const running = procs ? await procs.get(1000) : []; let probes = 0;
  for (const rel of list) {
    if (ign.has(rel)) continue;
    let st = null; try { st = fs.statSync(path.join(ROOT, rel)); } catch {}
    if (st && !st.isFile()) continue;
    const prev = mtimes.get(rel);
    if (st && prev === st.mtimeMs) continue; // 中身が変わっていない（属性だけの変化など）
    if (!st && prev === undefined && !act.touches.some(t => t.path === rel) && !knownChanged().has(rel)) continue; // 知らないファイルが消えた（一時ファイルなど）
    if (st) mtimes.set(rel, st.mtimeMs); else mtimes.delete(rel);
    const kind = st ? "保存" : "削除";
    // 書いているプロセスを直接見るのは、1回にまとめた保存のうち最初の5件まで（lsof を呼びすぎない）
    const who = await whoTouched(rel, Date.parse(at), running, st && probes++ < 5);
    act.touches = act.touches.filter(t => t.path !== rel); act.touches.unshift({ path: rel, at, kind, ...who }); n++;
  }
  if (!n) return;
  act.touches.splice(100); bump(0); actDirty = true;
  state.lastSave = at;
  kickLocal(); pushSoon();
}
function onFile(rel) {
  if (!rel || skipPath(rel)) return;
  pending.add(rel.split(path.sep).join("/"));
  // 最初の保存から 120ms の間に来たものをまとめる（書き続けられても待たされ続けないよう、延ばさない）
  if (!pendTimer) pendTimer = setTimeout(() => { pendTimer = null; flushTouches(); }, 120);
}
// 最上位のフォルダごとに見張る（node_modules などは最初から見張らない）
const watchers = new Map();
function watchTop(name) {
  if (watchers.has(name) || skipPath(name)) return;
  const p = path.join(ROOT, name);
  try { if (!fs.statSync(p).isDirectory()) return; watchers.set(name, fs.watch(p, { recursive: true }, (ev, f) => f && onFile(path.join(name, String(f))))); } catch {}
}
if (ACT.files) {
  try {
    watchers.set(".", fs.watch(ROOT, (ev, f) => {
      if (!f) return; f = String(f);
      try { if (fs.statSync(path.join(ROOT, f)).isDirectory()) return watchTop(f); } catch {}
      onFile(f);
    }));
    for (const e of fs.readdirSync(ROOT, { withFileTypes: true })) if (e.isDirectory()) watchTop(e.name);
  } catch (e) { console.error("ファイルの見張りを始められませんでした: " + e.message); }
}
// 保存・commit・ブランチの切り替えがあったら、手元の git をすぐ確かめ直す（200ms まとめる。走っている間に来た分は、終わってからもう1回だけ）
let kickTimer = null; const kickLocal = () => { if (!kickTimer) kickTimer = setTimeout(() => { kickTimer = null; loopLocal(); }, 200); };
// 手元の .git を見張る。commit・checkout・push（リモートの印が動く）・add は作業ファイルを変えないことがあるので、
// HEAD・index・refs の変化でも確かめ直す。objects や logs の中の変化は見ない。
function watchGitDir(R) {
  execFile("git", ["-C", R.path, "rev-parse", "--absolute-git-dir", "--git-common-dir"], { timeout: 10000 }, (e, out) => {
    if (e) return;
    const [gd, cdRaw] = String(out).trim().split("\n"), cd = path.resolve(R.path, cdRaw || gd);
    const hit = (name, f) => {
      f = String(f || "").split(path.sep).join("/");
      if (!f || f.endsWith(".lock")) return;
      if (name === "refs") { kickLocal(); if (f.startsWith("remotes/")) kickRepos("remote"); return; }
      if (/^(HEAD|index|packed-refs|ORIG_HEAD|MERGE_HEAD)$/.test(f)) { kickLocal(); if (f === "packed-refs") kickRepos("remote"); }
    };
    const w = (dir, name, recursive) => { try { const x = fs.watch(dir, { recursive }, (ev, f) => hit(name, f)); x.on("error", () => x.close()); } catch {} };
    w(cd, "top", false); w(path.join(cd, "refs"), "refs", true);
    if (gd && gd !== cd) w(gd, "top", false);
  });
}

const agents = ACT.agents ? createAgentWatcher(ROOT) : null;
// このフォルダで動いている AI の CLI（作業記録を読めないものも含む）。ファイルを書き換えた AI の候補を出すのにも使う。
const procs = ACT.agents ? createProcWatcher(ROOT) : null;
const AI_NAME = { ...Object.fromEntries(AI_CLIS.map(([id, name]) => [id, name])), grokbot: "Grok Bot" };
let aiIcons = null;
// ファイルを書き換えたのが誰か。次の順に決める。
// 1. 作業記録に「そのファイルを編集した」とある → 確か（how: "log"）
// 2. 保存の直後にそのファイルを開いているプロセスが、AI か AI の子孫 → 確か（how: "proc"）
// 3. その時このフォルダで AI（か、その子孫）が動いていた → 候補（1種類なら「たぶん」）。何も動いていなければ人かエディタ。
async function whoTouched(rel, t, running, probe) {
  const e = agents?.editorOf(rel, t);
  if (e) return { by: e.agent, bySub: !!e.sub, sure: true, how: "log" };
  if (probe && procs) { const w = await procs.writerOf(path.join(ROOT, rel)).catch(() => null); if (w) return { by: w.id, sure: true, how: "proc" }; }
  const ids = [...new Set((running || []).map(p => p.id))];
  return ids.length ? { by: ids.join(","), sure: false } : {};
}
// 作業記録が後から届いたら、さかのぼって「確か」に直す
function attributeLate(fresh) {
  let hit = false;
  for (const a of fresh) {
    if (a.kind !== "edit" || !a.files?.length) continue;
    for (const t of act.touches) {
      if (t.sure || !a.files.includes(t.path) || Math.abs(Date.parse(t.at) - Date.parse(a.at)) > 60e3) continue;
      t.by = a.agent; t.bySub = !!a.sub; t.sure = true; t.how = "log"; hit = true;
    }
  }
  return hit;
}
let procsSeen = "";
// 動いている AI の一覧が変わったら画面を更新する（作業記録を読めない AI も「動いている」と出すため）
async function pollProcs() {
  if (!procs) return;
  const k = JSON.stringify(await procs.get(0));
  if (k !== procsSeen) { procsSeen = k; pushSoon(); }
}
// 記録の .jsonl は見張っていて、書き足されたらすぐ読む（onAgents）。見張れないときや日付が変わったときのために、予備で20秒ごとにも読む。
function pollAgents() {
  if (!agents) return;
  try { if (agents.poll()) onAgents(); } catch (e) { console.error("AI の記録を読めませんでした: " + e.message); }
}
function onAgents() {
  try {
    const fresh = agents.view().actions.filter(a => !act.lastAi || a.at > act.lastAi);
    if (fresh.length) { act.lastAi = fresh[0].at; for (const a of fresh) bump(1, new Date(a.at).getTime()); attributeLate(fresh); actDirty = true; }
    noteAgents();
    pushSoon();
  } catch (e) { console.error("AI の記録を読めませんでした: " + e.message); }
}
// セッションが「作業中」から「指示待ち」に変わったら知らせる（サブエージェントは数が多いので知らせない）
const aiPrev = new Map(); let aiFirst = true;
function noteAgents() {
  for (const s of agents.view().sessions) {
    if (s.sub) continue;
    const k = s.agent + "|" + s.id, prev = aiPrev.get(k);
    if (!aiFirst && prev && prev.state !== "idle" && s.state === "idle")
      macNotify("ai", `${TITLE}：${AI_NAME[s.agent] || s.agent} の作業が終わりました`, prev.text ? "最後にしていたこと：" + prev.text : "返答して、次の指示を待っています", "ai|" + k + "|" + s.lastAt);
    aiPrev.set(k, { state: s.state, text: s.state === "idle" ? prev?.text || "" : s.lastText });
  }
  aiFirst = false;
}
function activityView() {
  const end = Date.now(), n = 72, start = Math.floor(end / BIN) * BIN - (n - 1) * BIN;
  const bins = Array.from({ length: n }, (_, i) => { const k = start + i * BIN; return [k, ...(act.bins[k] || [0, 0])]; });
  return { on: ACT, touches: act.touches.slice(0, 20), lastSave: state.lastSave || act.touches[0]?.at || "", bins, binMs: BIN, ...(agents ? agents.view() : { sessions: [], actions: [] }), procs: procs ? procs.latest : [] };
}

// ---- 配信（SSE）----
const clients = new Set();
// 状態は、まとまり（sites・repos・local・events・checked・activity・siteDefs・repoDefs）ごとに、その画面へ前に送ったものと比べ、
// 変わったまとまりだけを「patch」で送る（つないだ直後は全部を「state」で送る）。
// patch を知らない古い画面（/events?p=1 を付けずにつないだもの）には、どこかが変わったら今まで通り全部を「state」で送る。
const STATE_KEYS = ["sites", "repos", "local", "events", "checked", "activity", "siteDefs", "repoDefs", "tools"];
function sendState() {
  if (!clients.size) return;
  const st = publicState(), part = {}; for (const k of STATE_KEYS) part[k] = JSON.stringify(st[k]);
  let full = null;
  for (const c of clients) {
    const ch = STATE_KEYS.filter(k => c.sent[k] !== part[k]); if (!ch.length) continue;
    for (const k of ch) c.sent[k] = part[k];
    if (c.patch) c.write(`event: patch\ndata: {${ch.map(k => `"${k}":${part[k]}`).join(",")}}\n\n`);
    else c.write(full ||= `event: state\ndata: {${STATE_KEYS.map(k => `"${k}":${part[k]}`).join(",")}}\n\n`);
  }
}
const send = (type, data) => { if (type === "state") return sendState(); const msg = `event: ${type}\ndata: ${JSON.stringify(data)}\n\n`; for (const c of clients) c.write(msg); };
// 変化はすぐ送る。続けて起きたときは 150ms に1回にまとめる（最初の1回はすぐ、続きは間をあけて最後の状態を1回）
const PUSH_GAP = 150; let pushTimer = null, lastPush = 0;
const pushSoon = () => { if (pushTimer) return; pushTimer = setTimeout(() => { pushTimer = null; lastPush = Date.now(); sendState(); }, Math.max(0, lastPush + PUSH_GAP - Date.now())); };
const publicState = () => ({ sites: state.sites, repos: state.repos, local: state.local, events: state.events.slice(0, 30), checked: state.checked, activity: activityView(),
  tools: integ.view(),
  siteDefs: SITES.map(({ key, name, url, expectAccess }) => ({ key, name, url, expectAccess })),
  repoDefs: REPOS.map(({ key, name, repo, branch, path: p }) => ({ key, name, repo, branch, local: !!p })) });

// ---- 連携（Claude Code・Codex・Cloudflare 以外の道具やサービス）----
const integ = createIntegrations({ ROOT, cfg, log, onChange: () => pushSoon() });

const GH_REPOS = REPOS.filter(r => r.repo), LOCAL_REPOS = REPOS.filter(r => r.path);
// 同じ確かめを重ねて走らせない。走っている間に頼まれたら、終わってからもう1回だけ走らせる（返す約束はその分も含めて終わったとき）
function single(fn) {
  let busy = null, again = false;
  return () => {
    if (busy) { again = true; return busy; }
    busy = (async () => { do { again = false; try { await fn(); } catch (e) { console.error(e.message); } } while (again); })().finally(() => { busy = null; });
    return busy;
  };
}
const loopSites = single(async () => { if (!SITES.length) return; await Promise.all(SITES.map(checkSite)); state.checked.sites = now(); pushSoon(); });
let reposRunning = false;
const loopRepos = single(async () => {
  if (!GH_REPOS.length) return; lastRepos = Date.now(); reposRunning = true;
  try { await Promise.all(GH_REPOS.map(checkRepo)); } finally { reposRunning = false; }
  state.checked.repos = now(); pushSoon();
});
const loopLocal = single(async () => {
  if (!LOCAL_REPOS.length) return;
  const before = JSON.stringify(state.local); await Promise.all(LOCAL_REPOS.map(checkLocal)); state.checked.local = now();
  if (JSON.stringify(state.local) !== before) pushSoon();
});
// push を見つけたら GitHub をすぐ読み直す（続けて見つけても、5秒に1回まで）
let lastRepos = 0, reposTimer = null;
function kickRepos() {
  if (!GH_REPOS.length || reposTimer) return;
  reposTimer = setTimeout(() => { reposTimer = null; loopRepos(); }, Math.max(300, lastRepos + 5000 - Date.now()));
}
integ.start();
loopSites(); loopRepos(); loopLocal(); pollAgents();
pathReady.then(added => { if (added.length) { loopRepos(); integ.refresh(); } });
for (const R of LOCAL_REPOS) watchGitDir(R);
setInterval(pollAgents, agents && agents.startWatch(onAgents) ? 20000 : 3000);
if (procs) { pollProcs(); setInterval(pollProcs, 15000); }
// GitHub は、最後に全部読んでから IV.github 秒たったら読む（push を見つけて読んだ直後に、また読まない）
setInterval(loopSites, IV.sites * 1000); setInterval(() => Date.now() - lastRepos >= IV.github * 1000 - 500 && loopRepos(), 5000); setInterval(loopLocal, IV.local * 1000);
if (GH_REPOS.length) {
  setInterval(async () => { for (const R of GH_REPOS) if (await peekRepo(R)) kickRepos(); }, PEEK_MS);
  setInterval(() => { for (const R of GH_REPOS) followRepo(R).catch(() => {}); }, 5000);
}

// ---- 資料 ----
const DOC_RE = /\.(md|markdown|html?)$/i;
function listDocs() {
  const out = [];
  const visit = (dir, depth) => {
    let ents = []; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      if (e.name.startsWith(".") || ["node_modules", "dist", "build", "旧版", "vendor"].includes(e.name)) continue;
      const p = path.join(dir, e.name);
      if (e.isDirectory()) { if (depth < 2 && out.length < 200) visit(p, depth + 1); }
      else if (DOC_RE.test(e.name) && out.length < 200) out.push(p);
    }
  };
  visit(DOCS_DIR, 0);
  const docs = out.map(p => {
    let s = "";
    try { const fd = fs.openSync(p, "r"); const b = Buffer.alloc(4096); const n = fs.readSync(fd, b, 0, 4096, 0); fs.closeSync(fd); s = b.subarray(0, n).toString("utf8"); } catch {}
    const t = /\.html?$/i.test(p) ? s.match(/<title>([^<]+)<\/title>/i)?.[1] : s.match(/^#\s+(.+)$/m)?.[1];
    const rel = path.relative(DOCS_DIR, p).split(path.sep).join("/");
    let at = ""; try { at = new Date(fs.statSync(p).mtimeMs).toISOString(); } catch {}
    return { f: rel, title: (t || path.basename(p)).trim().replace(/\*\*/g, ""), cat: docCategory(rel), at, old: false };
  });
  // 番号違いの同じ資料（requirements.md / requirements_v0.2.md / requirements_v0.3.md など）は、いちばん新しい番号以外に「古い版」と付ける
  const fam = {};
  for (const d of docs) {
    const dir = path.posix.dirname(d.f), base = path.posix.basename(d.f).replace(/\.[^.]+$/, "");
    const m = base.match(/^(.*?)[_-]?v?(\d+(?:\.\d+)*)$/i), key = dir + "/" + (m ? m[1] : base).toLowerCase();
    d.ver = m && m[1] ? m[2].split(".").map(Number) : [0];
    (fam[key] ||= []).push(d);
  }
  const cmpVer = (a, b) => { for (let i = 0; i < Math.max(a.length, b.length); i++) { const x = (a[i] || 0) - (b[i] || 0); if (x) return x; } return 0; };
  for (const list of Object.values(fam)) if (list.length > 1) { list.sort((a, b) => cmpVer(b.ver, a.ver)); for (const d of list.slice(1)) d.old = true; }
  for (const d of docs) delete d.ver;
  return docs.sort((a, b) => (a.old - b.old) || a.title.localeCompare(b.title, "ja"));
}
// 必須の資料（設定の docs.pinned）。資料のフォルダの外にあってもよい。図や CSS も読めるよう、その資料のフォルダの中を /pin/<番号>/ で配る。
let PINS = [];
const pinDirsWatched = new Set();
let pinTimer = null;
const pushPins = (file = "") => { clearTimeout(pinTimer); pinTimer = setTimeout(() => {
  const pins = listPins(); send("doc", { file, at: now(), docs: listDocs(), pins });
  const p = pins.find(x => x.f === file); if (p) macNotify("docs", `${TITLE}：必須の資料が直されました`, p.title, "doc|" + file);
}, 300); };
function loadPins(list) {
  PINS = (Array.isArray(list) ? list : []).map((x, i) => {
    const file = path.resolve(ROOT, String(typeof x === "string" ? x : x?.file || ""));
    return { i, file, dir: path.dirname(file), name: path.basename(file), title: typeof x === "string" ? "" : String(x?.title || "") };
  }).filter(p => p.name);
  // 資料のフォルダの外にある必須の資料は、そのフォルダも見張る
  for (const d of new Set(PINS.map(p => p.dir))) {
    if (pinDirsWatched.has(d)) continue; pinDirsWatched.add(d);
    try { fs.watch(d, (ev, f) => { if (!f || String(f).startsWith(".")) return; const P = PINS.find(p => p.dir === d && p.name === String(f)); if (P) pushPins("pin:" + P.i); }); } catch {}
  }
}
loadPins(cfg.docs?.pinned);
// 設定ファイルの docs.pinned を書き換える（画面の「★ 必須にする」と pin.mjs が使う）。ほかの設定はそのまま残す。
function savePinned(list) {
  const c = JSON.parse(fs.readFileSync(CONFIG_FILE, "utf8"));
  c.docs = { ...(c.docs || {}), pinned: list };
  writeAtomic(CONFIG_FILE, JSON.stringify(c, null, 2) + "\n");
  cfg.docs = c.docs; loadPins(list); pushPins();
}
const pinnedRaw = () => (Array.isArray(cfg.docs?.pinned) ? cfg.docs.pinned : []).map(x => typeof x === "string" ? { file: x } : x);
// pin.mjs などで設定ファイルが直接書き換えられたら、必須の資料だけ読み直す
fs.watchFile(CONFIG_FILE, { interval: 2000 }, () => {
  try { const c = JSON.parse(fs.readFileSync(CONFIG_FILE, "utf8")); if (JSON.stringify(c.docs?.pinned || []) !== JSON.stringify(cfg.docs?.pinned || [])) { cfg.docs = c.docs || {}; loadPins(cfg.docs.pinned); pushPins(); } } catch {}
});
function listPins() {
  return PINS.map(p => {
    let at = "", title = p.title, ok = true;
    try { at = new Date(fs.statSync(p.file).mtimeMs).toISOString(); } catch { ok = false; }
    if (!title && ok) { try { const s = fs.readFileSync(p.file, "utf8").slice(0, 4096); title = (/\.html?$/i.test(p.name) ? s.match(/<title>([^<]+)<\/title>/i)?.[1] : s.match(/^#\s+(.+)$/m)?.[1]) || ""; } catch {} }
    return { pin: p.i, f: "pin:" + p.i, name: p.name, path: path.relative(ROOT, p.file).split(path.sep).join("/"), title: (title || p.name).trim(), at, ok };
  });
}

// 資料のカテゴリ。設定の docs.categories（{"フォルダ名": "カテゴリ名"}）があればそれを先に使う。
const CAT_ORDER = ["状況・引き継ぎ", "要件", "設計", "意思決定の記録", "開発メモ", "手順", "運用", "会議・確認事項", "その他"];
const FOLDER_CAT = { adr: "意思決定の記録", decisions: "意思決定の記録", design: "設計", architecture: "設計", spec: "要件", specs: "要件", requirements: "要件", development: "開発メモ", dev: "開発メモ", notes: "開発メモ", guide: "手順", guides: "手順", howto: "手順", setup: "手順", ops: "運用", runbook: "運用", runbooks: "運用", operations: "運用", meeting: "会議・確認事項", meetings: "会議・確認事項", minutes: "会議・確認事項" };
const NAME_CAT = [[/status|handoff|引き継|todo|roadmap|progress|changelog|進捗/i, "状況・引き継ぎ"], [/requirement|要件|spec/i, "要件"], [/design|architecture|er[-_]|model|schema|flow|設計|構成/i, "設計"], [/question|meeting|会議|議事|確認/i, "会議・確認事項"], [/setup|guide|手順|install|how/i, "手順"], [/adr/i, "意思決定の記録"]];
function docCategory(rel) {
  const parts = rel.split("/"), user = cfg.docs?.categories || {};
  for (let i = parts.length - 1; i >= 1; i--) { const k = parts.slice(0, i).join("/"); if (user[k]) return user[k]; }
  if (user[rel]) return user[rel];
  if (parts.length > 1) return FOLDER_CAT[parts[0].toLowerCase()] || parts[0];
  if (/^readme\./i.test(rel)) return "状況・引き継ぎ";
  for (const [re, c] of NAME_CAT) if (re.test(rel)) return c;
  return "その他";
}
let docTimer = null;
try {
  fs.watch(DOCS_DIR, { recursive: true }, (ev, file) => {
    if (!file || !/\.(md|markdown|html?|css|js)$/i.test(file) || file.split(path.sep).some(x => x.startsWith(".") || x === "node_modules")) return;
    clearTimeout(docTimer); docTimer = setTimeout(() => {
      const f = String(file).split(path.sep).join("/"), docs = listDocs();
      send("doc", { file: f, at: now(), docs, pins: listPins() });
      const isPin = PINS.some(p => p.file === path.join(DOCS_DIR, f)); // 必須の資料は、そちらの見張りが知らせる
      const d = !isPin && docs.find(x => x.f === f); if (d) macNotify("docs", `${TITLE}：資料が直されました`, d.title, "doc|" + f);
    }, 300);
  });
} catch {}

// Markdown を最低限の HTML にする（見出し・段落・箇条書き・表・コード・リンク・強調）
const escH = s => String(s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
function inline(s) {
  return escH(s).replace(/`([^`]+)`/g, "<code>$1</code>").replace(/\*\*([^*]+)\*\*/g, "<b>$1</b>")
    .replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+|[^)\s:]+)\)/g, (m, t, u) => `<a href="${u}" target="_blank" rel="noopener">${t}</a>`);
}
function md2html(src, title) {
  const L = src.replace(/\r/g, "").split("\n"); let h = "", i = 0;
  while (i < L.length) {
    const l = L[i];
    if (/^```/.test(l)) { const b = []; i++; while (i < L.length && !/^```/.test(L[i])) b.push(L[i++]); i++; h += `<pre><code>${escH(b.join("\n"))}</code></pre>`; continue; }
    const hm = l.match(/^(#{1,6})\s+(.*)$/); if (hm) { h += `<h${hm[1].length}>${inline(hm[2])}</h${hm[1].length}>`; i++; continue; }
    if (/^\s*\|.*\|\s*$/.test(l) && /^\s*\|?\s*:?-{2,}/.test(L[i + 1] || "")) {
      const row = x => x.trim().replace(/^\||\|$/g, "").split("|").map(c => c.trim());
      h += `<table><thead><tr>${row(l).map(c => `<th>${inline(c)}</th>`).join("")}</tr></thead><tbody>`; i += 2;
      while (i < L.length && /^\s*\|.*\|\s*$/.test(L[i])) h += `<tr>${row(L[i++]).map(c => `<td>${inline(c)}</td>`).join("")}</tr>`;
      h += "</tbody></table>"; continue;
    }
    if (/^\s*([-*+]|\d+\.)\s+/.test(l)) {
      const ol = /^\s*\d+\./.test(l); h += ol ? "<ol>" : "<ul>";
      while (i < L.length && /^\s*([-*+]|\d+\.)\s+/.test(L[i])) h += `<li>${inline(L[i++].replace(/^\s*([-*+]|\d+\.)\s+(\[[ x]\]\s+)?/, (m, a, c) => c ? (c.includes("x") ? "☑ " : "☐ ") : ""))}</li>`;
      h += ol ? "</ol>" : "</ul>"; continue;
    }
    if (/^>\s?/.test(l)) { const b = []; while (i < L.length && /^>\s?/.test(L[i])) b.push(L[i++].replace(/^>\s?/, "")); h += `<blockquote>${inline(b.join(" "))}</blockquote>`; continue; }
    if (/^(-{3,}|\*{3,})\s*$/.test(l)) { h += "<hr>"; i++; continue; }
    if (!l.trim()) { i++; continue; }
    const b = []; while (i < L.length && L[i].trim() && !/^(#{1,6}\s|```|\s*([-*+]|\d+\.)\s|>|\s*\|)/.test(L[i])) b.push(L[i++]);
    if (!b.length) b.push(L[i++]);
    h += `<p>${b.map(inline).join("<br>")}</p>`;
  }
  return `<!doctype html><html lang="ja"><head><meta charset="utf-8"><title>${escH(title)}</title><style>
body{margin:0;padding:24px 28px;font-family:"Hiragino Sans","Noto Sans JP","Yu Gothic",sans-serif;font-size:14px;line-height:1.75;color:#1b1b1b}
p,ul,ol,blockquote,pre{max-width:1100px}
h1{font-size:21px;border-bottom:1px solid #1b1b1b;padding-bottom:4px}h2{font-size:17px;border-bottom:1px solid #d4d4d0;padding-bottom:3px;margin-top:28px}h3{font-size:15px}
table{border-collapse:collapse;width:100%;font-size:13.5px;margin:8px 0}th,td{text-align:left;vertical-align:top;padding:5px 8px;border-bottom:1px solid #d4d4d0}thead th{background:#f1f1ee;border-top:1.5px solid #1b1b1b;border-bottom:1px solid #1b1b1b}
code{font-family:Menlo,monospace;font-size:12.5px;background:#f1f1ee;padding:0 3px}pre{background:#f6f6f3;padding:10px 12px;overflow:auto}pre code{background:none;padding:0}
blockquote{margin:8px 0;padding-left:12px;border-left:1px solid #9a9a96;color:#5a5a5a}a{color:#1e3a64}</style></head><body>${h}</body></html>`;
}

// ---- メモ ----
// 本文は .dev-status/memo/memo.md。保存は「一時ファイルに書いて fsync してから置き換える」ので、途中で止まっても壊れない。
// 前の版は memo/history/ に残す（5分に1つまで、最大500個）。
const MEMO_DIR = path.join(DATA, "memo"), MEMO = path.join(MEMO_DIR, "memo.md"), MEMO_HIST = path.join(MEMO_DIR, "history"), MEMO_META = path.join(MEMO_DIR, "meta.json");
fs.mkdirSync(MEMO_HIST, { recursive: true });
let memo = { text: "", rev: 0, savedAt: null, lastSnap: 0 };
try { memo.text = fs.readFileSync(MEMO, "utf8"); } catch {}
try { Object.assign(memo, JSON.parse(fs.readFileSync(MEMO_META, "utf8"))); } catch {}
function writeAtomic(file, data) {
  const tmp = file + ".tmp-" + process.pid;
  const fd = fs.openSync(tmp, "w"); try { fs.writeSync(fd, data); fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
  fs.renameSync(tmp, file);
}
const stamp = (d = new Date()) => { const z = n => String(n).padStart(2, "0"); return `${d.getFullYear()}-${z(d.getMonth() + 1)}-${z(d.getDate())}_${z(d.getHours())}-${z(d.getMinutes())}-${z(d.getSeconds())}`; };
function saveMemo(text, forceSnap) {
  const t = Date.now();
  if (memo.text.trim() && memo.text !== text && (forceSnap || t - (memo.lastSnap || 0) > 5 * 60e3)) {
    writeAtomic(path.join(MEMO_HIST, stamp() + ".md"), memo.text); memo.lastSnap = t;
    const all = fs.readdirSync(MEMO_HIST).filter(f => f.endsWith(".md")).sort();
    for (const f of all.slice(0, Math.max(0, all.length - 500))) fs.unlinkSync(path.join(MEMO_HIST, f));
  }
  writeAtomic(MEMO, text);
  memo.text = text; memo.rev++; memo.savedAt = new Date(t).toISOString();
  writeAtomic(MEMO_META, JSON.stringify({ rev: memo.rev, savedAt: memo.savedAt, lastSnap: memo.lastSnap }));
}
// 別のサイトからの書き込みを断る（Host と Origin が自分のときだけ受け付ける）
const sameSite = req => { const h = req.headers.host || "", o = req.headers.origin; const ok = h === `${HOST}:${PORT}` || h === `localhost:${PORT}`; return ok && (!o || o === `http://${h}`) && req.headers["x-memo"] === "1"; };
const readBody = (req, max) => new Promise((ok, ng) => { let n = 0; const c = []; req.on("data", d => { n += d.length; if (n > max) { ng(new Error("too large")); req.destroy(); } else c.push(d); }); req.on("end", () => ok(Buffer.concat(c).toString("utf8"))); req.on("error", ng); });
async function memoRoute(req, res, u) {
  const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
  if (u.pathname === "/memo" && req.method === "GET") return json(200, { text: memo.text, rev: memo.rev, savedAt: memo.savedAt });
  if (u.pathname === "/memo" && req.method === "PUT") {
    if (!sameSite(req)) return json(403, { error: "forbidden" });
    let body; try { body = JSON.parse(await readBody(req, 2 << 20)); } catch { return json(400, { error: "bad body" }); }
    if (typeof body.text !== "string") return json(400, { error: "bad body" });
    if (body.baseRev !== memo.rev) return json(409, { text: memo.text, rev: memo.rev, savedAt: memo.savedAt });
    try { saveMemo(body.text, body.restore === true); } catch (e) { return json(500, { error: String(e.message || e) }); }
    send("memo", { rev: memo.rev, savedAt: memo.savedAt, from: body.client || "" });
    return json(200, { rev: memo.rev, savedAt: memo.savedAt });
  }
  if (u.pathname === "/memo/history" && req.method === "GET") {
    const list = fs.readdirSync(MEMO_HIST).filter(f => f.endsWith(".md")).sort().reverse().slice(0, 100).map(f => ({ name: f, size: fs.statSync(path.join(MEMO_HIST, f)).size }));
    return json(200, list);
  }
  const m = u.pathname.match(/^\/memo\/history\/(\d{4}-\d\d-\d\d_\d\d-\d\d-\d\d\.md)$/);
  if (m && req.method === "GET") { try { return json(200, { name: m[1], text: fs.readFileSync(path.join(MEMO_HIST, m[1]), "utf8") }); } catch { return json(404, { error: "not found" }); } }
  return false;
}

// ---- プロジェクトの切り替え ----
// 起動したことのあるプロジェクトを ~/.dev-status/projects.json に残す（フォルダの場所と名前だけ）。
// 動いているかどうかは、それぞれのプロジェクトの .dev-status/server.json とプロセス番号で確かめる。
const REG_DIR = process.env.DEV_STATUS_HOME ? path.resolve(process.env.DEV_STATUS_HOME) : path.join(os.homedir(), ".dev-status");
const REG = path.join(REG_DIR, "projects.json");
// その人の好み（見た目・色・お知らせ・はじめの案内を見たか）。プロジェクトごとにポートが違ってもそろうように、ホームの .dev-status に置く。
const PREFS = path.join(REG_DIR, "prefs.json");
const NOTE_KINDS = ["on", "ai", "sites", "github", "local", "docs"];
const isHex = v => typeof v === "string" && /^#[0-9a-f]{6}$/i.test(v);
// 決まった形の値だけを通す。ファイルを手で書き換えて変な値が入っていても、ページが壊れないように読むときにも使う。
function cleanPrefs(src, base = {}) {
  const p = { ...base };
  if (!src || typeof src !== "object" || Array.isArray(src)) return p;
  if (["ja", "en"].includes(src.language)) p.language = src.language;
  if (["light", "dark", "system"].includes(src.theme)) p.theme = src.theme;
  if (src.accent === "" || isHex(src.accent)) p.accent = src.accent.toLowerCase();
  if (["", "paper", "sky", "leaf", "fuji", "sakura"].includes(src.bg) || isHex(src.bg)) p.bg = src.bg.toLowerCase();
  if (typeof src.autoUpdate === "boolean") p.autoUpdate = src.autoUpdate;
  if (typeof src.welcomedAt === "string" && src.welcomedAt.length < 40) p.welcomedAt = src.welcomedAt;
  // お知らせは、送られてきた項目だけを書き換える（古いタブが、ほかのタブで変えた項目を戻さないように）
  if (src.notify && typeof src.notify === "object") { p.notify = { ...(p.notify || {}) }; for (const k of NOTE_KINDS) if (typeof src.notify[k] === "boolean") p.notify[k] = src.notify[k]; }
  if (TERM_APPS.some(a => a[0] === src.terminal)) p.terminal = src.terminal;
  if (["", "mono", "sans", "maru", "mincho"].includes(src.font)) p.font = src.font;
  if (["", "s", "l", "xl"].includes(src.size)) p.size = src.size;
  return p;
}
// ターミナルで開く（Mac）。決まった一覧のうち、このパソコンに入っているアプリで、このプロジェクトのフォルダを開く。
// 開く場所はいつもこのプロジェクトの一番上で、画面からは場所もアプリの場所も受け取らない（選べるのは一覧の名前だけ）。
const TERM_APPS = [["terminal", "ターミナル", "Terminal.app"], ["iterm", "iTerm", "iTerm.app"], ["ghostty", "Ghostty", "Ghostty.app"], ["warp", "Warp", "Warp.app"], ["rex", "Rex", "Rex.app"]];
function termApps() {
  if (process.platform !== "darwin") return [];
  const dirs = ["/Applications", path.join(os.homedir(), "Applications"), "/System/Applications/Utilities", "/Applications/Utilities"];
  return TERM_APPS.map(([id, name, app]) => { const p = dirs.map(d => path.join(d, app)).find(f => fs.existsSync(f)); return p ? { id, name, path: p } : null; }).filter(Boolean);
}
// 好み（prefs.json）は、どのプロジェクトのサーバーからも書き換わる。ほかのサーバーやアプリの設定の窓が書いたときも、
// 開いている画面に知らせて、文字・色・大きさをその場で当て直してもらう。
let prefsSeen = "";
setInterval(() => { let t = ""; try { t = fs.readFileSync(PREFS, "utf8"); } catch {} if (t !== prefsSeen) { const first = !prefsSeen; prefsSeen = t; if (!first) send("prefs", readPrefs()); } }, 1500);
function readPrefs() { try { return cleanPrefs(JSON.parse(fs.readFileSync(PREFS, "utf8"))); } catch { return {}; } }
function savePrefs(patch) {
  const p = cleanPrefs({ ...patch, welcomedAt: undefined }, readPrefs());
  if (patch.welcomed === true) p.welcomedAt = now();
  if (patch.welcomed === false) delete p.welcomedAt;
  fs.mkdirSync(REG_DIR, { recursive: true }); writeAtomic(PREFS, JSON.stringify(p, null, 1)); return p;
}
const readReg = () => { try { const r = JSON.parse(fs.readFileSync(REG, "utf8")); return r && typeof r === "object" && !Array.isArray(r) ? r : {}; } catch { return {}; } };
function register() {
  try {
    fs.mkdirSync(REG_DIR, { recursive: true });
    const r = readReg(); r[ROOT] = { title: TITLE, lastOpenedAt: now() };
    writeAtomic(REG, JSON.stringify(r, null, 1));
  } catch (e) { console.error("プロジェクトの一覧に書けませんでした: " + e.message); }
}
function running(root) {
  try {
    const i = JSON.parse(fs.readFileSync(path.join(root, ".dev-status", "server.json"), "utf8"));
    process.kill(i.pid, 0); return i.project === root ? i : null;
  } catch { return null; }
}
function listProjects() {
  return Object.entries(readReg()).filter(([root]) => { try { return fs.statSync(root).isDirectory(); } catch { return false; } })
    .map(([root, v]) => { const i = root === ROOT ? { url: `http://${HOST}:${PORT}/` } : running(root); return { root, title: String(v.title || path.basename(root)), lastOpenedAt: v.lastOpenedAt || "", url: i?.url || "", current: root === ROOT }; })
    .sort((a, b) => a.title.localeCompare(b.title, "ja"));
}
// 止まっているプロジェクトを起動する。一覧に載っているフォルダだけを受け付ける（画面から好きな場所は指定できない）。
// 候補: 最近 Claude Code・Codex で作業したフォルダのうち、git のリポジトリになっているもの（ホームそのものと、一覧にあるプロジェクトの中は除く）
const badRoot = r => !r || r === "/" || r === os.homedir() || path.dirname(r) === r;
let candCache = { at: 0, list: [] };
function candidates() {
  if (Date.now() - candCache.at < 60e3) return candCache.list;
  const reg = Object.keys(readReg()), seen = new Set(), list = [];
  for (const { cwd, at } of recentWorkDirs()) {
    let st; try { st = fs.statSync(cwd); } catch { continue; } if (!st.isDirectory()) continue;
    const top = projectRoot(cwd);
    if (badRoot(top) || top === os.homedir() || seen.has(top) || reg.some(r => top === r || top.startsWith(r + path.sep))) continue;
    // 一時フォルダ、隠しフォルダの中、名前が識別子だけのフォルダ（作業用に自動で作られたもの）は候補にしない
    if (/^\/(private\/)?(tmp|var)\//.test(top) || top.split(path.sep).some(x => x.startsWith(".")) || /^[0-9a-f-]{20,}$/i.test(path.basename(top))) continue;
    seen.add(top); list.push({ root: top, title: path.basename(top), at });
    if (list.length >= 15) break;
  }
  return (candCache = { at: Date.now(), list }).list;
}
// 一覧にないフォルダを足す。git のリポジトリの一番上のフォルダにそろえ、ホームそのものや / は断る。
function addProject(dir) {
  const abs = path.resolve(String(dir || "").replace(/^~(?=$|\/)/, os.homedir()));
  let st; try { st = fs.statSync(abs); } catch { throw new Error("そのフォルダはありません"); }
  if (!st.isDirectory()) throw new Error("フォルダを指定してください");
  // git のリポジトリならその一番上、そうでなければ選んだフォルダそのもの（サーバーの起動と同じ決め方）
  const top = projectRoot(abs);
  let home = os.homedir(); try { home = fs.realpathSync(home); } catch {}
  if (badRoot(top) || top === home || home.startsWith(top + path.sep)) throw new Error("ホームのフォルダそのものや、その上のフォルダは追加できません。プロジェクトのフォルダを選んでください");
  fs.mkdirSync(REG_DIR, { recursive: true });
  const r = readReg(); if (!r[top]) { r[top] = { title: path.basename(top), lastOpenedAt: now() }; writeAtomic(REG, JSON.stringify(r, null, 1)); }
  candCache.at = 0;
  return top;
}
async function startProject(root) {
  if (!Object.prototype.hasOwnProperty.call(readReg(), root)) throw new Error("一覧にないプロジェクトです");
  // 同じ版が動いていればそのまま開く。古い版が動いていれば、新しく起動したサーバーが古いほうを止めて入れ替わる。
  const cur = running(root); if (cur && cur.build === BUILD) return cur.url;
  const dir = path.join(root, ".dev-status"); fs.mkdirSync(dir, { recursive: true });
  const log = fs.openSync(path.join(dir, "server.log"), "w");
  spawn(process.execPath, [...LEAN, path.join(here, "server.mjs"), "--project", root], { detached: true, stdio: ["ignore", log, log] }).unref();
  fs.closeSync(log);
  for (let i = 0; i < 50; i++) { await new Promise(r => setTimeout(r, 200)); const s = running(root); if (s && s.build === BUILD) return s.url; }
  throw new Error(`起動できませんでした。${path.join(dir, "server.log")} を見てください。`);
}

// 資料（プロジェクトの中の .md / .html）は、サイトとは別の扱い（sandbox）で配る。
// 資料の中のスクリプトは図を描くなどには使えるが、このサイトのメモ・フォルダ一覧・プロジェクトの起動などは呼び出せない。
const DOC_HEADERS = { "content-security-policy": "sandbox allow-scripts allow-popups allow-popups-to-escape-sandbox", "x-content-type-options": "nosniff", "cache-control": "no-store" };
// 中身そのものの高さを測る（枠の高さを含む documentElement.scrollHeight を使うと、枠を高くするたびに高さが増え続ける）
// 印刷用に余白をゼロにしている資料は、画面の枠に文字や図が貼り付いてはみ出すので、そのときだけ画面用の余白を足す。
// 横に長い表や図は、枠からはみ出さずに横に動かして見られるようにする。
const HEIGHT_JS = '<script>(function(){try{var b=document.body,cs=b&&getComputedStyle(b);if(cs&&parseFloat(cs.paddingLeft)+parseFloat(cs.marginLeft)<8){b.style.padding="20px 26px";b.style.boxSizing="border-box"}document.documentElement.style.overflowX="auto";var st=document.createElement("style");st.textContent="img,svg,video,canvas{max-width:100%;height:auto}pre{overflow-x:auto}";document.head&&document.head.appendChild(st)}catch(e){}var last=0;function h(){var b=document.body,d=document.documentElement;if(!b)return 0;var r=b.getBoundingClientRect(),cs=getComputedStyle(b);return Math.ceil(r.bottom+(window.scrollY||0)+parseFloat(cs.marginBottom||0)+parseFloat(getComputedStyle(d).paddingBottom||0))}function s(){var v=h();if(v&&Math.abs(v-last)>2){last=v;try{parent.postMessage({docHeight:v},"*")}catch(e){}}}addEventListener("load",s);if(window.ResizeObserver&&document.body)new ResizeObserver(s).observe(document.body);setTimeout(s,0)})();</script>';
function sendDoc(res, ext, buf, isMd, rel) {
  if (isMd) { res.writeHead(200, { ...DOC_HEADERS, "content-type": TYPES[".html"] }); return res.end(md2html(buf.toString("utf8"), rel) + HEIGHT_JS); }
  if (ext === ".html" || ext === ".htm") { res.writeHead(200, { ...DOC_HEADERS, "content-type": TYPES[ext] }); return res.end(Buffer.concat([buf, Buffer.from(HEIGHT_JS)])); }
  res.writeHead(200, { ...DOC_HEADERS, "content-type": TYPES[ext] }); res.end(buf);
}

// ---- HTTP ----
const TYPES = { ".html": "text/html; charset=utf-8", ".htm": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".png": "image/png", ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".webp": "image/webp", ".svg": "image/svg+xml", ".gif": "image/gif" };
const page = fs.readFileSync(path.join(here, "index.html"), "utf8");
// 版の印。サーバーを新しい版に入れ替えたら、開いたままの画面が自動で読み直す（古い画面と新しいサーバーが食い違わないように）
// index.html・server.mjs・VERSION から作る（start.sh も同じ計算をする）
function buildOf(dir) {
  let src = fs.readFileSync(path.join(dir, "index.html"), "utf8") + fs.readFileSync(path.join(dir, "server.mjs"), "utf8");
  try { src += fs.readFileSync(path.join(dir, "..", "VERSION"), "utf8"); } catch {}
  let h = 0; for (let i = 0; i < src.length; i++) h = (h * 31 + src.charCodeAt(i)) | 0; return (h >>> 0).toString(36);
}
const BUILD = buildOf(here), SKILL_DIR = path.dirname(here);

// ---- 新しい版への入れ替わり ----
// このスキルのファイルが入れ直された（自動の更新・手で install.sh・git pull など）ら、同じポートで新しい版のサーバーを起こす。
// 新しいサーバーは、古い版（このプロセス）を止めてから動き出す。入れ直しの途中で起こさないよう、2回続けて同じ違いを見てから動く。
let diskSeen = "";
function watchSelf() {
  let b = ""; try { b = buildOf(here); } catch { return; }
  if (b === BUILD) { diskSeen = ""; return; }
  if (diskSeen !== b) { diskSeen = b; return; }
  console.log("このスキルが新しい版に入れ直されたので、サーバーを入れ替えます。");
  const args = []; const a = process.argv.slice(2);
  for (let i = 0; i < a.length; i++) { if (a[i] === "--port") { i++; continue; } args.push(a[i]); }
  const out = fs.openSync(path.join(DATA, "server.log"), "a");
  spawn(process.execPath, [...LEAN, path.join(here, "server.mjs"), ...args, "--port", String(PORT)], { detached: true, stdio: ["ignore", out, out], env: process.env }).unref();
  fs.closeSync(out);
  clearInterval(selfTimer);
}
const selfTimer = setInterval(watchSelf, 15000);

// ---- 自動の更新 ----
const updater = createUpdater({
  skillDir: SKILL_DIR, regDir: REG_DIR, autoOn: () => readPrefs().autoUpdate !== false,
  log: text => { log(text); macNotify("update", TITLE, text, "update|" + text); },
});
setTimeout(() => updater.check(), 60e3); setInterval(() => updater.check(), 6 * 3600e3);
// 大きい応答は gzip で小さくして送る（遅い回線や古い Mac でも軽く開くように）。受け側が対応していなければそのまま送る。
function sendBody(req, res, code, headers, body) {
  const buf = Buffer.from(body);
  if (buf.length > 1024 && /\bgzip\b/.test(req.headers["accept-encoding"] || "")) {
    res.writeHead(code, { ...headers, "content-encoding": "gzip", vary: "accept-encoding" });
    return res.end(zlib.gzipSync(buf, { level: 6 }));
  }
  res.writeHead(code, headers); return res.end(buf);
}
const pageConfig = () => JSON.stringify({ build: BUILD, version: readVersion(SKILL_DIR), macNotify: process.platform === "darwin" || (process.platform === "win32" && !!retrieverBin()), term: termApps().map(({ id, name }) => ({ id, name })), title: TITLE, root: ROOT, dataDir: path.relative(ROOT, DATA), docsDir: path.relative(ROOT, DOCS_DIR) || ".", docs: listDocs(), pins: listPins(), catOrder: CAT_ORDER, iv: IV }).replace(/</g, "\\u003c");
const server = http.createServer(async (req, res) => {
  // DNS rebinding 対策: Host が自分（127.0.0.1 か localhost の、このポート）でなければ何も返さない
  const host = req.headers.host || "";
  if (host !== `${HOST}:${PORT}` && host !== `localhost:${PORT}`) { res.writeHead(421); return res.end(); }
  let u; try { u = new URL(req.url, "http://x"); } catch { res.writeHead(400); return res.end(); }
  if (u.pathname === "/projects" && req.method === "GET") { res.writeHead(200, { "content-type": "application/json", "cache-control": "no-store" }); return res.end(JSON.stringify({ list: listProjects(), candidates: candidates() })); }
  if (u.pathname === "/projects/start" && req.method === "POST") {
    const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
    if (!sameSite(req)) return json(403, { error: "forbidden" });
    let body; try { body = JSON.parse(await readBody(req, 8192)); } catch { return json(400, { error: "bad body" }); }
    try { const root = body.add ? addProject(body.root) : String(body.root || ""); return json(200, { url: await startProject(root) }); } catch (e) { return json(400, { error: e.message }); }
  }
  if ((u.pathname === "/focus" || u.pathname === "/notify-test") && req.method === "POST") {
    const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
    if (!sameSite(req)) return json(403, { error: "forbidden" });
    let body; try { body = JSON.parse(await readBody(req, 1024)); } catch { return json(400, { error: "bad body" }); }
    if (u.pathname === "/focus") { const c = String(body?.c || "").slice(0, 40); if (c) focused.set(c, !!body.on); return json(200, { ok: true }); }
    return json(200, { ok: macNotify("test", `${TITLE}：お知らせの試し`, "このように Mac の通知センターに出ます。") });
  }
  if (u.pathname === "/update") {
    const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
    const view = () => ({ ...updater.status, auto: readPrefs().autoUpdate !== false });
    if (req.method === "GET") return json(200, view());
    if (req.method !== "POST" || !sameSite(req)) return json(403, { error: "forbidden" });
    await updater.check(true); return json(200, view());
  }
  // AI のアイコン（このパソコンのアプリや拡張機能から取り出す。無ければ頭文字）
  if (u.pathname.startsWith("/ai-icon/")) {
    const ic = (aiIcons ||= createIcons(REG_DIR)).get(u.pathname.slice(9));
    res.writeHead(200, { "content-type": ic.type, "cache-control": "max-age=86400", "x-content-type-options": "nosniff" });
    return res.end(ic.body);
  }
  if (u.pathname === "/english.js" || u.pathname === "/language.js") {
    res.writeHead(200, { "content-type": TYPES[".js"], "cache-control": "no-store" });
    return res.end(fs.readFileSync(path.join(here, u.pathname.slice(1))));
  }
  if (u.pathname === "/prefs" && req.method === "POST") {
    const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
    if (!sameSite(req)) return json(403, { error: "forbidden" });
    let body; try { body = JSON.parse(await readBody(req, 4096)); } catch { return json(400, { error: "bad body" }); }
    try { const p = savePrefs(body || {}); send("prefs", p); return json(200, p); } catch (e) { return json(500, { error: e.message }); }
  }
  if (u.pathname === "/memo" || u.pathname.startsWith("/memo/")) { if ((await memoRoute(req, res, u)) !== false) return; }
  if (u.pathname === "/") { return sendBody(req, res, 200, { "content-type": TYPES[".html"], "cache-control": "no-store" }, page.replace("/*CONFIG*/{}", () => pageConfig()).replace("/*PREFS*/{}", () => JSON.stringify(readPrefs()).replace(/</g, "\\u003c"))); }
  if (u.pathname === "/series") {
    const R = { "1h": 3600e3, "6h": 6 * 3600e3, "24h": 24 * 3600e3, "7d": 7 * 24 * 3600e3 }[u.searchParams.get("range")] || 3600e3;
    return sendBody(req, res, 200, { "content-type": "application/json", "cache-control": "no-store" }, JSON.stringify(series(R)));
  }
  if (u.pathname === "/state") return sendBody(req, res, 200, { "content-type": "application/json", "cache-control": "no-store" }, JSON.stringify(publicState()));
  if (u.pathname === "/refresh" && req.method === "POST") { if (!sameSite({ headers: { ...req.headers, "x-memo": "1" } })) { res.writeHead(403); return res.end(); } await Promise.race([Promise.all([loopSites(), loopRepos(), loopLocal(), integ.refresh()]), new Promise(r => setTimeout(r, 15000))]); res.writeHead(204); return res.end(); }
  if (u.pathname === "/events") {
    res.writeHead(200, { "content-type": "text/event-stream", "cache-control": "no-store", connection: "keep-alive" });
    res.write(`event: build\ndata: ${JSON.stringify(BUILD)}\n\n`);
    const st = publicState(); res.sent = {}; for (const k of STATE_KEYS) res.sent[k] = JSON.stringify(st[k]);
    res.patch = u.searchParams.get("p") === "1";
    res.write(`event: state\ndata: {${STATE_KEYS.map(k => `"${k}":${res.sent[k]}`).join(",")}}\n\n`);
    const cid = (u.searchParams.get("c") || "").slice(0, 40);
    clients.add(res); const ka = setInterval(() => res.write(": ka\n\n"), 25000);
    req.on("close", () => { clients.delete(res); clearInterval(ka); if (cid) focused.delete(cid); });
    return;
  }
  // フォルダを選ぶ: macOS はいつものフォルダ選択の画面を出す。ほかは画面の中の一覧（/dirs）を使う。
  if (u.pathname === "/terminal" && req.method === "POST") {
    const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
    if (!sameSite(req)) return json(403, { error: "forbidden" });
    let body; try { body = JSON.parse((await readBody(req, 1024)) || "{}"); } catch { return json(400, { error: "bad body" }); }
    const apps = termApps(); if (!apps.length) return json(200, { unsupported: true });
    const want = String(body?.app || ""), pick = apps.find(a => a.id === want) || apps.find(a => a.id === readPrefs().terminal) || apps[0];
    if (want && pick.id === want) savePrefs({ terminal: want });
    return execFile("open", ["-a", pick.path, ROOT], { timeout: 15000 }, e => json(200, e ? { error: `${pick.name} で開けませんでした` } : { ok: true, app: pick.id, name: pick.name }));
  }
  if (u.pathname === "/pick-folder" && req.method === "POST") {
    const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
    if (!sameSite(req)) return json(403, { error: "forbidden" });
    if (process.platform !== "darwin") return json(200, { unsupported: true });
    const script = 'tell application (path to frontmost application as text) to POSIX path of (choose folder with prompt "状況サイトに追加するプロジェクトのフォルダを選んでください")';
    return execFile("osascript", ["-e", script], { timeout: 300000 }, (e, out, err) => {
      if (e) return json(200, /-128/.test(String(err)) ? { cancelled: true } : { unsupported: true, error: String(err || e.message).trim() });
      json(200, { path: out.trim().replace(/\/$/, "") || "/" });
    });
  }
  if (u.pathname === "/dirs" && req.method === "GET") {
    const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
    if (!sameSite(req)) return json(403, { error: "forbidden" });
    const dir = path.resolve(u.searchParams.get("path") || os.homedir());
    let ents; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return json(404, { error: "開けませんでした" }); }
    const isDir = e => { if (e.isDirectory()) return true; if (!e.isSymbolicLink()) return false; try { return fs.statSync(path.join(dir, e.name)).isDirectory(); } catch { return false; } };
    const dirs = ents.filter(e => !e.name.startsWith(".") && isDir(e) && !["node_modules", "Library"].includes(e.name))
      .map(e => ({ name: e.name, git: fs.existsSync(path.join(dir, e.name, ".git")) })).sort((a, b) => (b.git - a.git) || a.name.localeCompare(b.name, "ja")).slice(0, 500);
    return json(200, { path: dir, parent: path.dirname(dir) === dir ? "" : path.dirname(dir), home: os.homedir(), git: fs.existsSync(path.join(dir, ".git")), dirs });
  }
  if (u.pathname === "/pins" && req.method === "POST") {
    const json = (code, obj) => { res.writeHead(code, { "content-type": "application/json", "cache-control": "no-store" }); res.end(JSON.stringify(obj)); };
    if (!sameSite(req)) return json(403, { error: "forbidden" });
    let body; try { body = JSON.parse(await readBody(req, 8192)); } catch { return json(400, { error: "bad body" }); }
    try {
      const list = pinnedRaw();
      if (body.action === "remove") {
        const m = String(body.f || "").match(/^pin:(\d+)$/); if (!m || !list[+m[1]]) throw new Error("見つかりません");
        list.splice(+m[1], 1);
      } else if (body.action === "add") {
        // 画面から足せるのは、資料のフォルダの中にある資料だけ（外のファイルは pin.mjs で足す）
        const d = listDocs().find(x => x.f === body.f); if (!d) throw new Error("資料のフォルダの中の資料だけを追加できます");
        const rel = path.relative(ROOT, path.join(DOCS_DIR, d.f)).split(path.sep).join("/");
        if (!PINS.some(p => p.file === path.resolve(ROOT, rel))) list.push({ file: rel, title: d.title });
      } else throw new Error("bad action");
      savePinned(list);
      return json(200, { pins: listPins() });
    } catch (e) { return json(400, { error: e.message }); }
  }
  const pm = u.pathname.match(/^\/pin\/(\d+)\/(.+)$/);
  if (pm) {
    const P = PINS[+pm[1]]; if (!P) { res.writeHead(404); return res.end(); }
    let rel; try { rel = decodeURIComponent(pm[2]); } catch { res.writeHead(400); return res.end(); }
    const f = path.resolve(P.dir, rel), ext = path.extname(f).toLowerCase(), isMd = ext === ".md" || ext === ".markdown";
    const ok = f.startsWith(P.dir + path.sep) && !path.relative(P.dir, f).split(path.sep).some(x => x.startsWith(".") || x === "node_modules") && (TYPES[ext] || isMd);
    if (!ok) { res.writeHead(404); return res.end(); }
    let real, base; try { real = fs.realpathSync(f); base = fs.realpathSync(P.dir); } catch { res.writeHead(404); return res.end(); }
    if (!real.startsWith(base + path.sep)) { res.writeHead(404); return res.end(); }
    return fs.readFile(real, (e, buf) => {
      if (e) { res.writeHead(404); return res.end(); }
      sendDoc(res, ext, buf, isMd, rel);
    });
  }
  // 使い方（スキルのフォルダの GUIDE.md）。資料と同じ形で出す。
  if (u.pathname === "/guide") {
    return fs.readFile(path.join(SKILL_DIR, "GUIDE.md"), (e, buf) => {
      if (e) { res.writeHead(404); return res.end(); }
      // 章（## の見出し）ごとに折りたたむ。初めはすべて閉じておき、見たい章だけ開く
      let h = md2html(buf.toString("utf8"), "使い方");
      const at = h.indexOf("<h2>");
      if (at >= 0) {
        const end = h.lastIndexOf("</body>");
        const secs = h.slice(at, end).split(/(?=<h2>)/).map(s => s.replace(/^<h2>([\s\S]*?)<\/h2>/, "<details><summary>$1</summary>") + "</details>");
        const css = "<style>details{border-bottom:1px solid #e2e2de}details>summary{cursor:pointer;list-style:none;padding:13px 4px;font-size:16px;font-weight:600}details>summary::-webkit-details-marker{display:none}details>summary::before{content:\"›\";display:inline-block;width:18px;color:#8a8a86;transition:transform .15s}details[open]>summary::before{transform:rotate(90deg)}details[open]{padding-bottom:10px}</style>";
        h = h.slice(0, at).replace("</head>", css + "</head>") + secs.join("") + h.slice(end);
      }
      res.writeHead(200, { ...DOC_HEADERS, "content-type": TYPES[".html"] });
      res.end(h + HEIGHT_JS);
    });
  }
  if (u.pathname.startsWith("/doc/")) {
    let rel; try { rel = decodeURIComponent(u.pathname.slice(5)); } catch { res.writeHead(400); return res.end(); }
    const f = path.resolve(DOCS_DIR, rel), ext = path.extname(f).toLowerCase();
    const inside = f.startsWith(DOCS_DIR + path.sep) && !path.relative(DOCS_DIR, f).split(path.sep).some(x => x.startsWith(".") || x === "node_modules" || x === "旧版");
    const isMd = ext === ".md" || ext === ".markdown";
    if (!inside || (!TYPES[ext] && !isMd)) { res.writeHead(404); return res.end(); }
    let real; try { real = fs.realpathSync(f); } catch { res.writeHead(404); return res.end(); }
    if (!real.startsWith(DOCS_REAL + path.sep)) { res.writeHead(404); return res.end(); }
    return fs.readFile(real, (e, buf) => {
      if (e) { res.writeHead(404); return res.end(); }
      sendDoc(res, ext, buf, isMd, rel);
    });
  }
  res.writeHead(404); res.end();
});

// 同じプロジェクトですでに動いていれば、そのURLを出して終わる。ポートが埋まっていれば次の番号を試す。
const INFO = path.join(DATA, "server.json");
try {
  const info = JSON.parse(fs.readFileSync(INFO, "utf8"));
  process.kill(info.pid, 0);
  const ok = await fetch(info.url + "state", { signal: AbortSignal.timeout(2000) }).then(r => r.ok).catch(() => false);
  if (ok && info.pid !== process.pid) {
    if (info.build === BUILD) { console.log(`すでに動いています: ${info.url}（プロセス番号 ${info.pid}）`); process.exit(0); }
    // 古い版のサーバーが動いている。このスキルのサーバーだと確かめてから止め、新しい版に入れ替える。
    // そのプロセスの本当のコマンドを見て、このスキルのサーバーか確かめる（server.json は書き換えられるので信じない）。Windows には ps が無いので CIM で聞く
    const pid = Number(info.pid);
    let cmd = ""; try { cmd = !Number.isInteger(pid) || pid <= 0 ? "" : process.platform === "win32"
      ? execFileSync("powershell.exe", ["-NoProfile", "-NonInteractive", "-Command", `(Get-CimInstance Win32_Process -Filter "ProcessId=${pid}").CommandLine`], { encoding: "utf8", windowsHide: true, timeout: 15000 })
      : execFileSync("ps", ["-p", String(pid), "-o", "command="], { encoding: "utf8" }); } catch {}
    if (!/dev-status-site[\/\\]scripts[\/\\]server\.mjs/.test(cmd) || !cmd.includes(ROOT)) { console.log(`すでに別のプロセスが動いています: ${info.url}（プロセス番号 ${info.pid}）`); process.exit(0); }
    console.log(`古い版のサーバー（プロセス番号 ${info.pid}）を止めて、新しい版に入れ替えます。`);
    try { process.kill(info.pid, "SIGTERM"); } catch {}
    for (let i = 0; i < 30; i++) { try { process.kill(info.pid, 0); await new Promise(r => setTimeout(r, 100)); } catch { break; } }
  }
} catch {}
let tries = 0;
server.on("error", e => {
  if (e.code === "EADDRINUSE" && !arg("--port") && tries++ < 20) { PORT++; server.listen(PORT, HOST); return; }
  console.error(e.code === "EADDRINUSE" ? `ポート ${PORT} は使われています。--port で別の番号を指定してください。` : e.message); process.exit(1);
});
server.on("listening", () => {
  const url = `http://${HOST}:${PORT}/`;
  fs.writeFileSync(INFO, JSON.stringify({ pid: process.pid, port: PORT, url, project: ROOT, build: BUILD, startedAt: now() }, null, 1));
  register();
  console.log(`${url}  （${TITLE}・${ROOT}）`);
});
const cleanup = () => { try { const i = JSON.parse(fs.readFileSync(INFO, "utf8")); if (i.pid === process.pid) fs.unlinkSync(INFO); } catch {} process.exit(0); };
process.on("SIGINT", cleanup); process.on("SIGTERM", cleanup);
server.listen(PORT, HOST);
