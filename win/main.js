// Retriever の Windows アプリ（Electron のメインの処理）。
// 中身は Mac アプリと同じローカルのサイト（scripts/server.mjs）とターミナルの画面（app/term）で、このアプリはそれを起動して自分の窓に出す。
// 窓の見た目（タブ・面の分割・面の見出し）は host.html が描き、面の中身は <webview> に出す。
// このファイルの受け持ち:
// - サーバーの起動、プロジェクトの一覧、スキルが無ければ入れる
// - 面ごとのシェル（node-pty）と、ターミナルの画面とのやり取り
// - キーボードの操作（ターミナルの Ctrl+C などとぶつからないよう、アプリの操作は Ctrl+Shift が基本）
// - 設定の窓、自動の更新、通知（サーバーから Retriever.exe --notify で呼ばれる）
"use strict";
const { app, BrowserWindow, ipcMain, dialog, shell, Menu, Notification, clipboard, webContents } = require("electron");
const path = require("node:path");
const fs = require("node:fs");
const os = require("node:os");
const cp = require("node:child_process");
const { pathToFileURL, fileURLToPath } = require("node:url");

const IS_WIN = process.platform === "win32";
const IS_MAC = process.platform === "darwin";
const AUMID = "jp.retriever.app";
const REPO = process.env.RETRIEVER_REPO || "Shunny112/Retriever-terminal";
const HOME = os.homedir();
const REG_DIR = process.env.DEV_STATUS_HOME ? path.resolve(process.env.DEV_STATUS_HOME) : path.join(HOME, ".dev-status");
// 組み立てたアプリでは resources/ に term と skill を入れる。組み立てる前（npm start）は、リポジトリのものをそのまま使う
const REPO_ROOT = path.join(__dirname, "..");
const TERM_DIR = app.isPackaged ? path.join(process.resourcesPath, "term") : path.join(REPO_ROOT, "app", "term");
const TERM_PAGE = path.join(TERM_DIR, "index.html");
const BUNDLED_SKILL = app.isPackaged ? path.join(process.resourcesPath, "skill") : REPO_ROOT;
const UI = __dirname;
const LAUNCHER_PAGE = path.join(UI, "launcher.html");
const MESSAGE_PAGE = path.join(UI, "message.html");
const SETTINGS_PAGE = path.join(UI, "settings.html");
const APP_VERSION = readVersionFile(path.join(BUNDLED_SKILL, "VERSION")) || "0.0.0";
// 試すとき用: アプリの好みの置き場所を差し替える（ふだんは使わない）
if (process.env.RETRIEVER_USER_DATA) app.setPath("userData", path.resolve(process.env.RETRIEVER_USER_DATA));

function readVersionFile(f) { try { return fs.readFileSync(f, "utf8").trim().replace(/^v/, ""); } catch { return ""; } }
const newer = (a, b) => {
  const x = String(a).split(".").map(n => parseInt(n, 10) || 0), y = String(b).split(".").map(n => parseInt(n, 10) || 0);
  for (let i = 0; i < Math.max(x.length, y.length); i++) { const p = x[i] || 0, q = y[i] || 0; if (p !== q) return p > q; }
  return false;
};
const same = (a, b) => IS_WIN ? path.resolve(a).toLowerCase() === path.resolve(b).toLowerCase() : path.resolve(a) === path.resolve(b);
const inside = (f, dir) => { const r = path.relative(dir, f); return !!r && !r.startsWith("..") && !path.isAbsolute(r); };
const real = p => { try { return fs.realpathSync(p); } catch { return p; } };
const tildify = p => p.startsWith(HOME) ? "~" + p.slice(HOME.length) : p;

// ---- 好み（アプリだけのもの）。サイトの好みは ~/.dev-status/prefs.json でサーバーが持つ ----
const STATE_FILE = () => path.join(app.getPath("userData"), "state.json");
let store = {};
function loadStore() { try { store = JSON.parse(fs.readFileSync(STATE_FILE(), "utf8")) || {}; } catch { store = {}; } }
function saveStore() {
  try { fs.mkdirSync(path.dirname(STATE_FILE()), { recursive: true }); fs.writeFileSync(STATE_FILE() + ".tmp", JSON.stringify(store, null, 1)); fs.renameSync(STATE_FILE() + ".tmp", STATE_FILE()); }
  catch (e) { console.error("state.json に書けませんでした: " + e.message); }
}
const lang = () => store.language === "en" ? "en" : "ja";
const L = (ja, en) => lang() === "en" ? en : ja;
const sitePrefs = () => { try { return JSON.parse(fs.readFileSync(path.join(REG_DIR, "prefs.json"), "utf8")) || {}; } catch { return {}; } };

// ================================================================
// 通知だけ出して終わるモード（サーバーが呼ぶ）: Retriever.exe --notify <題> <本文>
// 終わりの番号: 0=出した ／ 2=通知が使えない ／ 1=出せなかった
// ================================================================
const argv = process.argv.slice(app.isPackaged ? 1 : 2);
const flag = name => argv.indexOf(name);
if (flag("--notify-b64") >= 0 || flag("--notify") >= 0) {
  // サーバーは --notify-b64 <base64の題> <base64の本文> で呼ぶ（文字が --… で始まっても Chromium の設定として読まれないように）
  const b64 = flag("--notify-b64") >= 0, i = b64 ? flag("--notify-b64") : flag("--notify");
  const dec = v => b64 ? Buffer.from(String(v || ""), "base64").toString("utf8") : String(v || "");
  const title = dec(argv[i + 1]) || "Retriever", body = dec(argv[i + 2]);
  if (IS_WIN) app.setAppUserModelId(AUMID);
  app.whenReady().then(() => {
    if (!Notification.isSupported()) return app.exit(2);
    const n = new Notification({ title, body });
    n.on("show", () => setTimeout(() => app.exit(0), 800));
    n.on("failed", () => app.exit(1));
    n.show();
    setTimeout(() => app.exit(1), 8000);
  });
} else if (flag("--install-shortcut") >= 0) {
  // 組み立てたあと（build.ps1）に呼ぶ。スタートメニューに置き、通知が「Retriever」の名前で出るようにする
  app.whenReady().then(() => { ensureShortcut(); app.exit(0); });
} else {
  main();
}

// スタートメニューの Retriever。通知はこのショートカットの AppUserModelID と結び付くので、場所が変わる（更新）たびに書き直す
function ensureShortcut() {
  if (!IS_WIN || !app.isPackaged) return;
  try {
    const lnk = path.join(app.getPath("appData"), "Microsoft", "Windows", "Start Menu", "Programs", "Retriever.lnk");
    shell.writeShortcutLink(lnk, fs.existsSync(lnk) ? "replace" : "create", { target: process.execPath, appUserModelId: AUMID, icon: process.execPath, iconIndex: 0, description: "Retriever" });
  } catch (e) { console.error("ショートカットを作れませんでした: " + e.message); }
}

// ================================================================
// サーバーの起動など（画面に関係しない処理）
// ================================================================
class Failure extends Error { constructor(title, detail) { super(title); this.title = title; this.detail = detail || ""; } }

// サーバーを動かす node。入っていなければ、このアプリ自身（Electron）を node として使う
let nodeCmd = null;
function findNode() {
  if (nodeCmd) return nodeCmd;
  try {
    const out = cp.execFileSync("node", ["-p", "process.versions.node"], { encoding: "utf8", windowsHide: true, timeout: 10000 }).trim();
    if (parseInt(out, 10) >= 20) return (nodeCmd = { file: "node", env: {} });
  } catch {}
  return (nodeCmd = { file: process.execPath, env: { ELECTRON_RUN_AS_NODE: "1" } });
}
const runNode = (args, opts = {}) => new Promise((ok, ng) => {
  const n = findNode();
  cp.execFile(n.file, args, { timeout: 120000, windowsHide: true, maxBuffer: 4 << 20, ...opts, env: { ...process.env, ...n.env, ...(opts.env || {}) } },
    (e, out, err) => e ? ng(new Failure(L("うまく動きませんでした。", "The command failed."), String(err || out || e.message))) : ok(String(out)));
});

const SKILL_CANDIDATES = () => [path.join(HOME, ".agents", "skills", "dev-status-site"), path.join(process.env.CLAUDE_CONFIG_DIR || path.join(HOME, ".claude"), "skills", "dev-status-site")];
const hasServer = d => fs.existsSync(path.join(d, "scripts", "server.mjs"));
// スキルの場所。無ければ、アプリに入れてあるスキルを入れる。アプリに入れてあるほうが新しければ入れ直す
async function ensureSkill() {
  if (process.env.RETRIEVER_SKILL) return process.env.RETRIEVER_SKILL; // 試すとき用（入れずにその場所を使う）
  let installed = SKILL_CANDIDATES().find(hasServer);
  const bundledOk = fs.existsSync(path.join(BUNDLED_SKILL, "install.mjs")) && hasServer(BUNDLED_SKILL);
  if (installed) {
    if (bundledOk && app.isPackaged && newer(readVersionFile(path.join(BUNDLED_SKILL, "VERSION")), readVersionFile(path.join(installed, "VERSION")))) {
      try { await runNode([path.join(BUNDLED_SKILL, "install.mjs")], { cwd: BUNDLED_SKILL }); } catch (e) { console.error(e.detail || e.message); }
      installed = SKILL_CANDIDATES().find(hasServer) || installed;
    }
    return installed;
  }
  if (!bundledOk) throw new Failure(L("スキルが見つかりません。", "Skill not found."), L("Retriever を入れ直してください。", "Reinstall Retriever."));
  if (!app.isPackaged) return BUNDLED_SKILL; // 組み立てる前は、リポジトリのものをそのまま使う
  await runNode([path.join(BUNDLED_SKILL, "install.mjs")], { cwd: BUNDLED_SKILL });
  installed = SKILL_CANDIDATES().find(hasServer);
  if (!installed) throw new Failure(L("スキルを入れられませんでした。", "Could not install the skill."));
  return installed;
}

// サーバーと同じ決め方で、プロジェクトの一番上を出す（スキルの detect.mjs をそのまま使う）
async function projectRoot(skill, dir) {
  try { const m = await import(pathToFileURL(path.join(skill, "scripts", "detect.mjs")).href); return m.projectRoot(dir); }
  catch { return real(path.resolve(dir)); }
}

// サーバーの版の印（server.mjs・start.sh と同じ計算）
function buildOf(scriptsDir) {
  let s = fs.readFileSync(path.join(scriptsDir, "index.html"), "utf8") + fs.readFileSync(path.join(scriptsDir, "server.mjs"), "utf8");
  try { s += fs.readFileSync(path.join(scriptsDir, "..", "VERSION"), "utf8"); } catch {}
  let h = 0; for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0; return (h >>> 0).toString(36);
}
const alive = pid => { try { process.kill(pid, 0); return true; } catch (e) { return e.code === "EPERM"; } };
function serverInfo(root) { try { return JSON.parse(fs.readFileSync(path.join(root, ".dev-status", "server.json"), "utf8")); } catch { return null; } }

// プロジェクトのサーバーを起動して（同じ版が動いていればそのまま）、その URL とプロジェクトの一番上を返す
async function startServer(dir) {
  const skill = await ensureSkill();
  const root = await projectRoot(skill, dir);
  const scripts = path.join(skill, "scripts"), build = buildOf(scripts);
  const cur = serverInfo(root);
  if (cur && cur.pid && alive(cur.pid) && cur.build === build && cur.url) return { url: cur.url, root };
  const data = path.join(root, ".dev-status"); fs.mkdirSync(data, { recursive: true });
  const log = fs.openSync(path.join(data, "server.log"), "w");
  const n = findNode();
  const child = cp.spawn(n.file, ["--max-old-space-size=128", "--max-semi-space-size=1", path.join(scripts, "server.mjs"), "--project", root],
    { detached: true, windowsHide: true, stdio: ["ignore", log, log], env: { ...process.env, ...n.env } });
  child.unref(); fs.closeSync(log);
  for (let i = 0; i < 75; i++) {
    await new Promise(r => setTimeout(r, 200));
    const s = serverInfo(root);
    if (s && s.build === build && s.url && alive(s.pid)) return { url: s.url, root };
  }
  let tail = ""; try { tail = fs.readFileSync(path.join(data, "server.log"), "utf8").slice(-1500); } catch {}
  throw new Failure(L("サイトを起動できませんでした。", "Could not start the dashboard."), tail || path.join(data, "server.log"));
}

// 一度起動したプロジェクト（~/.dev-status/projects.json）。新しく開いた順
function projects() {
  let reg = {}; try { reg = JSON.parse(fs.readFileSync(path.join(REG_DIR, "projects.json"), "utf8")) || {}; } catch {}
  return Object.entries(reg).filter(([root]) => { try { return fs.statSync(root).isDirectory(); } catch { return false; } })
    .map(([root, v]) => { const i = serverInfo(root); return { root, title: String(v.title || path.basename(root)), lastOpenedAt: v.lastOpenedAt || "", running: !!(i && i.pid && alive(i.pid)) }; })
    .sort((a, b) => String(b.lastOpenedAt).localeCompare(String(a.lastOpenedAt)));
}

// その URL が、そのプロジェクトで動いている Retriever のサーバーか（一覧にあるプロジェクトで、ポートが server.json と同じ）
function isDashboard(url, project) {
  if (!project) return false;
  let u; try { u = new URL(url); } catch { return false; }
  if (u.protocol !== "http:" || !["127.0.0.1", "localhost"].includes(u.hostname)) return false;
  const p = real(project);
  if (!projects().some(x => same(real(x.root), p))) return false;
  const i = serverInfo(p);
  return !!(i && String(i.port) === u.port);
}
const isLocalHttp = url => { try { const u = new URL(url); return u.protocol === "http:" && ["127.0.0.1", "localhost"].includes(u.hostname); } catch { return false; } };

// 動いているサーバーの1つ（設定の窓から、サイトの好みを読み書きするのに使う）
function localBase() {
  for (const p of projects().filter(x => x.running)) {
    const i = serverInfo(p.root);
    try {
      const u = new URL(i.url);
      if (u.protocol === "http:" && ["127.0.0.1", "localhost"].includes(u.hostname) && String(i.port) === u.port && i.port >= 1024 && i.port <= 65535 && i.project === p.root) return `http://${u.hostname}:${i.port}/`;
    } catch {}
  }
  return null;
}
async function localCall(p, body) {
  const b = localBase(); if (!b) return null;
  try {
    const r = await fetch(new URL(p, b), { method: body ? "POST" : "GET", headers: { "x-memo": "1", ...(body ? { "content-type": "application/json" } : {}) }, body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(20000) });
    return await r.json();
  } catch { return null; }
}

// ================================================================
// 面（ペイン）。窓（host.html）が作った <webview> 1つにつき1つ
// ================================================================
const panes = new Map();   // 面の番号 → 面
const byWc = new Map();    // webContents の番号 → 面
let win = null;            // いまの窓
let settingsWin = null;
const toHost = (ch, ...a) => { if (win && !win.isDestroyed()) win.webContents.send(ch, ...a); };

function paneState(p) {
  toHost("pane:state", p.id, { title: p.title, kind: p.kind, key: p.kind === "term" ? "term:" + p.termDir : p.kind === "site" ? p.project : null });
}
function setTitle(p, t) { p.title = t; paneState(p); }
const js = (p, code) => { if (p && p.wc && !p.wc.isDestroyed()) p.wc.executeJavaScript(code, true).catch(() => {}); };
const langJS = () => `window.retrieverLanguage = '${lang()}'; window.setRetrieverLanguage && window.setRetrieverLanguage('${lang()}');`;

function message(p, title, detail) {
  if (!p.wc || p.wc.isDestroyed()) return;
  p.wc.loadFile(MESSAGE_PAGE, { query: { t: title, d: detail || "" } }).catch(() => {});
}

// 面を開く。key は、プロジェクトの場所・"term:場所"・null（プロジェクトの一覧）
function openPane(p, key) {
  if (key && key.startsWith("term:")) return openTerminal(p, key.slice(5));
  stopShell(p);
  if (!key) {
    p.kind = "launcher"; p.project = null; p.baseURL = null;
    setTitle(p, L("新しいタブ", "New Tab"));
    p.wc.setZoomFactor(1);
    p.wc.loadFile(LAUNCHER_PAGE).catch(() => {});
    return;
  }
  p.kind = "site"; p.project = key; p.baseURL = null;
  setTitle(p, path.basename(key));
  message(p, L("起動しています…", "Starting…"), tildify(key));
  startServer(key).then(({ url, root }) => {
    if (p.closed || p.kind !== "site" || p.project !== key) return; // 待つ間に、この面で別のものを開いた
    if (root !== key) { p.project = root; setTitle(p, path.basename(root)); }
    p.baseURL = url;
    p.wc.loadURL(url).catch(() => {});
  }).catch(e => { if (!p.closed && p.project === key) message(p, e.title || L("起動できませんでした。", "Could not start the dashboard."), e.detail || e.message); });
}

// ---- ターミナル ----
function openTerminal(p, dir) {
  stopShell(p);
  let d = dir; try { if (!fs.statSync(d).isDirectory()) d = HOME; } catch { d = HOME; }
  p.kind = "term"; p.project = d; p.termDir = d; p.baseURL = null;
  p.termReady = false; p.termLoads = (p.termLoads || 0) + 1;
  setTitle(p, L("ターミナル — ", "Terminal — ") + path.basename(d));
  if (!fs.existsSync(TERM_PAGE)) return message(p, L("ターミナルの画面が見つかりません。", "Terminal resources are missing."), L("Retriever を入れ直してください。", "Reinstall Retriever."));
  p.wc.loadFile(TERM_PAGE).catch(() => {});
  const load = p.termLoads;
  setTimeout(() => { if (!p.closed && p.kind === "term" && !p.termReady && p.termLoads === load) { termLog("8 秒待っても、ターミナルの画面の準備ができませんでした"); termFailed(p); } }, 8000);
}
function termLog(s) {
  console.error("Retriever terminal: " + s);
  try {
    fs.mkdirSync(REG_DIR, { recursive: true });
    const f = path.join(REG_DIR, "terminal.log");
    let size = 0; try { size = fs.statSync(f).size; } catch {}
    const line = `${new Date().toISOString()} v${APP_VERSION} ${os.type()} ${os.release()}: ${s}\n`;
    if (size > 1e6) fs.writeFileSync(f, line); else fs.appendFileSync(f, line);
  } catch {}
}
function termFailed(p) {
  stopShell(p, true);
  message(p, L("ターミナルを開けませんでした。", "Could not open the terminal."),
    L("記録を ~/.dev-status/terminal.log に残しました。Ctrl+Shift+J でもう一度開けます。直らないときは、この記録を送ってください。",
      "Details were written to ~/.dev-status/terminal.log. Press Ctrl+Shift+J to try again. If it keeps failing, please send that file."));
}

// いつも使うシェル。Windows は PowerShell 7（pwsh）→ Windows PowerShell の順。設定で cmd・Git Bash も選べる
function whereExe(name) {
  try { return cp.execFileSync("where.exe", [name], { encoding: "utf8", windowsHide: true, timeout: 5000 }).split(/\r?\n/).find(Boolean) || ""; } catch { return ""; }
}
function gitBash() {
  const c = [path.join(process.env.ProgramFiles || "C:\\Program Files", "Git", "bin", "bash.exe"), path.join(process.env.LOCALAPPDATA || "", "Programs", "Git", "bin", "bash.exe")];
  return c.find(f => fs.existsSync(f)) || "";
}
function shellChoices() {
  if (!IS_WIN) return [{ id: "login", name: L("ログインシェル", "Login shell") + ` (${path.basename(process.env.SHELL || "/bin/zsh")})` }];
  const list = [];
  if (whereExe("pwsh.exe")) list.push({ id: "pwsh", name: "PowerShell 7" });
  list.push({ id: "powershell", name: "Windows PowerShell" }, { id: "cmd", name: L("コマンドプロンプト", "Command Prompt") });
  if (gitBash()) list.push({ id: "gitbash", name: "Git Bash" });
  return list;
}
function shellCommand() {
  if (!IS_WIN) {
    let s = process.env.SHELL || "/bin/zsh"; if (!fs.existsSync(s)) s = "/bin/zsh";
    return { file: s, args: ["-l"], kind: "posix" };
  }
  const want = store.shell || "";
  if (want === "cmd") return { file: process.env.ComSpec || "cmd.exe", args: [], kind: "cmd" };
  if (want === "gitbash" && gitBash()) return { file: gitBash(), args: ["--login", "-i"], kind: "posix" };
  const pwsh = want !== "powershell" && whereExe("pwsh.exe");
  if (pwsh) return { file: pwsh, args: ["-NoLogo"], kind: "pwsh" };
  return { file: path.join(process.env.SystemRoot || "C:\\Windows", "System32", "WindowsPowerShell", "v1.0", "powershell.exe"), args: ["-NoLogo"], kind: "pwsh" };
}

let ptyLib = null;
function startShell(p, cols, rows) {
  try { ptyLib = ptyLib || require("node-pty"); }
  catch (e) { termLog("node-pty を読み込めませんでした: " + e.message); queueOut(p, L("シェルを起動できませんでした（node-pty）。\r\n", "Could not start the shell (node-pty).\r\n")); return; }
  const sh = shellCommand();
  const env = { ...process.env, TERM: "xterm-256color", COLORTERM: "truecolor", TERM_PROGRAM: "Retriever" };
  for (const k of ["ELECTRON_RUN_AS_NODE", "TERM_SESSION_ID", "TERM_PROGRAM_VERSION", "ITERM_SESSION_ID", "OLDPWD"]) delete env[k];
  if (!IS_WIN && !env.LANG) env.LANG = "ja_JP.UTF-8";
  try {
    p.pty = ptyLib.spawn(sh.file, sh.args, { name: "xterm-256color", cols: clampSize(cols), rows: clampSize(rows), cwd: p.termDir, env, useConpty: true });
  } catch (e) {
    termLog("シェルを起動できませんでした: " + e.message);
    queueOut(p, L("シェルを起動できませんでした。\r\n", "Could not start the shell.\r\n") + e.message + "\r\n");
    return;
  }
  p.shellKind = sh.kind;
  const me = p.pty;
  me.onData(d => { if (p.pty === me) queueOut(p, d); });
  me.onExit(({ exitCode }) => { if (p.pty !== me) return; p.pty = null; flushOut(p, true); js(p, `T.exit(${Number(exitCode) || 0})`); });
}
const clampSize = n => Math.max(2, Math.min(1000, Number(n) || 80));
function stopShell(p, keepKind) {
  if (p.pty) { const t = p.pty; p.pty = null; try { t.kill(); } catch {} }
  p.outBuf = []; p.outSize = 0; p.outQueued = false; p.unacked = 0; p.readPaused = false;
  if (!keepKind) p.termDir = null;
}
// シェルの出力は少しためてから、まとめて画面に送る。画面が描き終えていない量が多いときは、シェルから読むのを止める（Ctrl+C がすぐ効くように）
const HIGH = 262144, LOW = 65536, CHUNK = 131072;
function queueOut(p, d) {
  const b = Buffer.isBuffer(d) ? d : Buffer.from(String(d), "utf8");
  p.outBuf.push(b); p.outSize += b.length;
  if (!p.readPaused && p.unacked + p.outSize > HIGH && p.pty) { p.readPaused = true; try { p.pty.pause(); } catch {} }
  if (p.outQueued) return;
  p.outQueued = true;
  setTimeout(() => flushOut(p), 8);
}
function flushOut(p, all) {
  p.outQueued = false;
  if (!p.outSize || !p.wc || p.wc.isDestroyed()) return;
  if (!all && p.unacked >= HIGH) return;
  const buf = Buffer.concat(p.outBuf), n = all ? buf.length : Math.min(buf.length, CHUNK);
  const chunk = buf.subarray(0, n), rest = buf.subarray(n);
  p.outBuf = rest.length ? [rest] : []; p.outSize = rest.length;
  p.unacked += n;
  js(p, `T.out('${chunk.toString("base64")}')`);
  if (p.outSize) { p.outQueued = true; setImmediate(() => flushOut(p)); }
}
function acked(p, n) {
  p.unacked = Math.max(0, p.unacked - n);
  if (p.readPaused && p.unacked + p.outSize < LOW && p.pty) { p.readPaused = false; try { p.pty.resume(); } catch {} }
  if (p.outSize && !p.outQueued) flushOut(p);
}

// シェルにそのまま渡せる書き方にする（ドロップしたファイルの場所など）
function quotePath(f, kind) {
  if (kind === "posix") {
    const s = IS_WIN ? f.replace(/^([A-Za-z]):\\/, (_, d) => `/${d.toLowerCase()}/`).replace(/\\/g, "/") : f; // Git Bash は /c/Users/... の形
    return /^[\w\-./,:@%+]+$/.test(s) ? s : "'" + s.replace(/'/g, "'\\''") + "'";
  }
  // コマンドプロンプトでは、引用符の中でも %…% と !…! が置き換わり、確実には守れない。そういう名前は入れない（main 側で外す）
  if (kind === "cmd") return /[\s&()^|<>"]/.test(f) ? `"${f}"` : f;
  // PowerShell は ' のほかに ‘ ’ ‚ ‛ も一重引用符として扱うので、どれも二つ重ねて守る
  return /^[\w\-.\\/:]+$/.test(f) ? f : "'" + f.replace(/['\u2018\u2019\u201A\u201B]/g, m => m + m) + "'";
}
function insertText(p, s) { if (p.kind === "term" && s) js(p, `T.paste('${Buffer.from(s, "utf8").toString("base64")}')`); }
function insertPaths(p, files) {
  const kind = p.shellKind || (IS_WIN ? "pwsh" : "posix");
  const ok = kind === "cmd" ? files.filter(f => !/[%!]/.test(f)) : files;
  if (ok.length < files.length) termLog("% か ! を含む場所は、コマンドプロンプトに入れませんでした");
  if (ok.length) insertText(p, ok.map(f => quotePath(f, kind)).join(" ") + " ");
}

// 画像（クリップボードの画像など）は一時フォルダに PNG で保存して、その場所を入れる
const IMG_DIR = path.join(os.tmpdir(), "retriever-images");
function saveImage(png) {
  try {
    fs.mkdirSync(IMG_DIR, { recursive: true, mode: 0o700 });
    const stamp = new Date().toISOString().replace(/[-:]/g, "").replace("T", "-").slice(0, 15);
    const f = path.join(IMG_DIR, `image-${stamp}-${Math.random().toString(16).slice(2, 8)}.png`);
    fs.writeFileSync(f, png, { mode: 0o600 }); return f;
  } catch { return ""; }
}
function cleanImages() {
  try { for (const n of fs.readdirSync(IMG_DIR)) { const f = path.join(IMG_DIR, n); if (n.startsWith("image-") && Date.now() - fs.statSync(f).mtimeMs > 86400e3) fs.rmSync(f, { force: true }); } } catch {}
}
// Ctrl+V で、文字が無くてファイルか画像があるときに場所を入れる
function pasteFiles(p) {
  if (IS_WIN) {
    // エクスプローラーでコピーしたファイル（CF_HDROP を Electron は FileNameW として読める。1つ目だけ）
    try {
      const raw = clipboard.readBuffer("FileNameW");
      if (raw && raw.length) { const f = raw.toString("ucs2").replace(/\0+$/, ""); if (f && fs.existsSync(f)) return insertPaths(p, [f]); }
    } catch {}
  }
  const img = clipboard.readImage();
  if (img && !img.isEmpty()) { const f = saveImage(img.toPNG()); if (f) insertPaths(p, [f]); }
}

// ================================================================
// webview（面の中身）の決まりごと
// ================================================================
function allowedInPane(p, url) {
  if (!url || url === "about:blank") return true;
  if (url.startsWith("file:")) {
    let f; try { f = fileURLToPath(url); } catch { return false; }
    if (p && p.kind === "term") return inside(f, TERM_DIR);
    return same(f, LAUNCHER_PAGE) || same(f, MESSAGE_PAGE) || inside(f, TERM_DIR);
  }
  return isLocalHttp(url);
}
function openExternal(url) { try { const u = new URL(url); if (["http:", "https:", "mailto:"].includes(u.protocol)) shell.openExternal(u.href); } catch {} }

function setupGuest(wc) {
  wc.setWindowOpenHandler(({ url }) => { openExternal(url); return { action: "deny" }; });
  wc.on("will-navigate", (e, url) => { const p = byWc.get(wc.id); if (!allowedInPane(p, url)) { e.preventDefault(); openExternal(url); } });
  wc.on("will-redirect", (e, url) => { const p = byWc.get(wc.id); if (!allowedInPane(p, url)) e.preventDefault(); });
  wc.on("before-input-event", (e, input) => onKey(e, input, byWc.get(wc.id)));
  wc.on("render-process-gone", () => {
    const p = byWc.get(wc.id); if (!p || p.kind !== "term" || p.closed) return;
    p.termCrashes = (p.termCrashes || 0) + 1;
    termLog(`ターミナルの画面の処理が止まりました（${p.termCrashes} 回目）。GPU を使わずに読み直します`);
    if (p.termCrashes > 2) return termFailed(p);
    p.termReady = false; p.termLoads++;
    wc.loadFile(TERM_PAGE, { query: { gpu: "0" } }).catch(() => {});
  });
  wc.on("did-fail-load", (e, code, desc, url, isMain) => {
    const p = byWc.get(wc.id); if (!p || !isMain || p.kind !== "site" || !p.baseURL || code === -3) return;
    const u = p.baseURL; setTimeout(() => { if (!p.closed && p.baseURL === u) wc.loadURL(u).catch(() => {}); }, 2000);
  });
  wc.on("did-finish-load", () => {
    const p = byWc.get(wc.id); if (!p) return;
    js(p, `if (window.retrieverLanguage !== '${lang()}') { ${langJS()} }`);
    const url = wc.getURL();
    if (p.kind === "site" && isLocalHttp(url)) {
      const u = new URL(url); p.baseURL = `http://${u.hostname}:${u.port}/`;
      wc.executeJavaScript("typeof CONFIG === 'object' ? [CONFIG.title || '', CONFIG.root || ''] : null", true).then(r => {
        if (!Array.isArray(r)) return;
        if (r[1]) p.project = r[1];
        if (r[0]) setTitle(p, r[0]); else paneState(p);
      }).catch(() => {});
      const z = { s: 0.9, l: 1.12, xl: 1.25 }[sitePrefs().size]; if (z) wc.setZoomFactor(z);
    }
  });
}

// 窓（host.html）が作った webview を、面としてつなぐ
ipcMain.on("pane:attach", (e, id, wcId, key) => {
  if (!win || e.sender !== win.webContents) return;
  const wc = webContents.fromId(wcId); if (!wc || wc.getType() !== "webview" || wc.hostWebContents !== win.webContents) return;
  const p = { id, wc, kind: "blank", title: "", outBuf: [], outSize: 0, unacked: 0 };
  panes.set(id, p); byWc.set(wc.id, p);
  wc.once("destroyed", () => { if (byWc.get(wc.id) === p) byWc.delete(wc.id); });
  openPane(p, key || null);
});
const hostPane = (e, id) => (win && e.sender === win.webContents) ? panes.get(id) : null;
ipcMain.on("pane:open", (e, id, key) => { const p = hostPane(e, id); if (p) openPane(p, key); });
ipcMain.on("pane:close", (e, id) => { const p = hostPane(e, id); if (!p) return; p.closed = true; stopShell(p); panes.delete(id); });
ipcMain.on("pane:reload", (e, id) => {
  const p = hostPane(e, id); if (!p || p.kind === "term") return;
  if (p.kind === "launcher") return openPane(p, null);
  if (p.baseURL) p.wc.loadURL(p.baseURL).catch(() => {}); else if (p.project) openPane(p, p.project);
});
ipcMain.on("pane:browser", (e, id) => { const p = hostPane(e, id); if (p && p.kind === "site") { const u = p.wc.getURL(); openExternal(isLocalHttp(u) ? u : p.baseURL || ""); } });
ipcMain.on("pane:pick", (e, id) => { const p = hostPane(e, id); if (p) pickFolder(p); });
ipcMain.on("pane:action", (e, id, what) => {
  const p = hostPane(e, id); if (!p) return;
  const term = p.kind === "term";
  if (what === "focus") { if (term) js(p, "window.T && T.focus()"); else p.wc.focus(); }
  if (what === "palette") js(p, term ? "window.T && T.clear()" : "document.getElementById('cmdk-open')?.click()");
  if (what === "find" && term) js(p, "window.T && T.find()");
  if (what === "side" && !term) js(p, "typeof setSide === 'function' && setSide(!document.body.classList.contains('side-off'))");
  if (what === "guide" && !term) js(p, "typeof openGuide === 'function' && openGuide()");
});
ipcMain.on("layout:save", (e, layout) => { if (!win || e.sender !== win.webContents) return; store.layout = layout; saveStore(); });
ipcMain.handle("host:init", e => {
  if (!win || e.sender !== win.webContents) return null;
  // 開いていたタブと面を戻す（もう無いフォルダは外す）
  return { layout: cleanLayout(store.layout), first: projects()[0]?.root || null, lang: lang(), platform: process.platform, version: APP_VERSION };
});
// 覚えていた並びから、もう無いフォルダの面を外す（中身が空になった入れ物・タブも外す）
function cleanLayout(layout) {
  if (!layout || !Array.isArray(layout.tabs)) return null;
  const exists = d => { try { return fs.statSync(d).isDirectory(); } catch { return false; } };
  const clean = n => {
    if (!n || typeof n !== "object") return null;
    if (Array.isArray(n.c)) { const c = n.c.map(clean).filter(Boolean); return c.length ? { ...n, c, s: c.length === n.c.length ? n.s : null } : null; }
    if (typeof n.k !== "string") return { k: null };
    return exists(n.k.startsWith("term:") ? n.k.slice(5) : n.k) ? { k: n.k } : null;
  };
  const tabs = layout.tabs.map(t => ({ ...t, root: clean(t.root) })).filter(t => t.root);
  return { cur: Math.min(Number(layout.cur) || 0, Math.max(0, tabs.length - 1)), tabs };
}
ipcMain.on("menu:popup", (e, x, y) => { if (win && e.sender === win.webContents) appMenu().popup({ window: win, x: Math.round(x), y: Math.round(y) }); });

function pickFolder(p) {
  if (!win) return;
  dialog.showOpenDialog(win, { properties: ["openDirectory"], title: L("開発の様子を見たいプロジェクトのフォルダを選んでください", "Choose a project folder to view its development status."), buttonLabel: L("このフォルダを開く", "Open Folder") })
    .then(r => { if (!r.canceled && r.filePaths[0] && !p.closed) openPane(p, r.filePaths[0]); });
}

// ---- 面の中の画面からの知らせ（preload.cjs を通る）----
const mainFrameOf = e => e.senderFrame && e.senderFrame === e.sender.mainFrame;
const frameFile = e => { try { return fileURLToPath(e.senderFrame.url.split(/[?#]/)[0]); } catch { return ""; } };

// ターミナルの画面から（アプリに入っているターミナルの画面からだけ受け取る）
ipcMain.on("guest:term", (e, m) => {
  const p = byWc.get(e.sender.id);
  if (!p || !mainFrameOf(e) || !m || typeof m !== "object") return;
  if (p.kind !== "term" || !same(frameFile(e), TERM_PAGE)) { if (p.kind === "term") termLog("受け取らなかった知らせ: " + m.t); return; }
  const cols = clampSize(m.cols), rows = clampSize(m.rows);
  switch (m.t) {
    case "error": termLog(String(m.m || "").slice(0, 800)); break;
    case "fatal": p.termReady = true; termLog("ターミナルの画面を読み込めませんでした: " + String(m.m || "").slice(0, 800)); break;
    case "ready":
      p.termReady = true;
      js(p, termPrefsJS()); sendActive(p);
      p.unacked = 0; if (p.readPaused && p.pty) { p.readPaused = false; try { p.pty.resume(); } catch {} }
      if (p.pty) { try { p.pty.resize(cols, rows); } catch {} } else startShell(p, cols, rows);
      break;
    case "in": if (p.pty && typeof m.d === "string") p.pty.write(m.d); break;
    case "bin": if (p.pty && typeof m.d === "string") p.pty.write(Buffer.from(m.d, "latin1")); break;
    case "size": if (p.pty) { try { p.pty.resize(cols, rows); } catch {} } break;
    case "ack": if (Number(m.n) > 0) acked(p, Number(m.n)); break;
    case "title": setTitle(p, String(m.s || "") || L("ターミナル — ", "Terminal — ") + path.basename(p.termDir || HOME)); break;
    case "link": openExternal(String(m.u || "")); break;
    case "paths": if (Array.isArray(m.paths)) insertPaths(p, m.paths.filter(f => typeof f === "string" && path.isAbsolute(f)).slice(0, 50)); break;
    case "text": if (typeof m.s === "string") insertText(p, m.s.replace(/[\r\n]+/g, " ").slice(0, 10000)); break;
    case "pasteFiles": pasteFiles(p); break;
  }
});

// 手元のサイト（127.0.0.1）から。そのプロジェクトの Retriever のサーバーの画面からだけ受け付ける
ipcMain.on("guest:retriever", (e, m) => {
  const p = byWc.get(e.sender.id);
  if (!p || !mainFrameOf(e) || !m || typeof m !== "object" || p.kind !== "site") return;
  if (!isDashboard(e.senderFrame.url, p.project)) return;
  const op = m.t || m.op;
  if (op === "terminal") toHost("cmd", "terminal", p.id);
  if (op === "zoom" && Number(m.z) > 0) p.wc.setZoomFactor(Math.min(1.5, Math.max(0.75, Number(m.z))));
  if (op === "language") setLanguage(String(m.language || ""));
  if (op === "settings") openSettings(["look", "notify", "general"].includes(m.section) ? m.section : "general");
});

// プロジェクトの一覧の画面から（アプリに入っている一覧の画面からだけ受け付ける）
ipcMain.handle("guest:launcher", (e, op, arg) => {
  const p = byWc.get(e.sender.id);
  if (!p || !mainFrameOf(e) || p.kind !== "launcher" || !same(frameFile(e), LAUNCHER_PAGE)) return null;
  if (op === "list") return projects().map(x => ({ ...x, short: tildify(x.root) }));
  if (op === "open") { const r = String(arg || ""); if (projects().some(x => x.root === r)) { openPane(p, r); toHost("pane:focus", p.id); } return null; }
  if (op === "pick") { pickFolder(p); return null; }
  if (op === "term") { openTerminal(p, HOME); toHost("pane:focus", p.id); return null; }
  return null;
});
// どの画面でも：言語と、どの OS か（preload が最初に聞く）
ipcMain.on("guest:hello", e => { e.returnValue = { lang: lang(), platform: process.platform }; });

// ---- ターミナルの好み ----
const FONT_SIZES = [11, 12, 12.5, 13, 14, 15, 16, 18];
const termFontSize = () => FONT_SIZES.includes(store.termFontSize) ? store.termFontSize : (IS_WIN ? 13 : 12);
function termPrefsJS() {
  const font = IS_WIN ? '"Cascadia Mono", Consolas, "BIZ UDGothic", "MS Gothic", monospace' : 'Menlo, "RetrieverCJK", "Hiragino Sans", monospace';
  return `window.T && T.prefs(${JSON.stringify({ fontSize: termFontSize(), optionMeta: !!store.termOptionMeta, fontFamily: font })})`;
}
function sendActive(p) { if (p.kind === "term") js(p, `window.T && T.active(${!!(win && win.isFocused())})`); }

function setLanguage(code) {
  if (!["ja", "en"].includes(code) || code === lang()) return;
  store.language = code; saveStore();
  for (const p of panes.values()) {
    js(p, langJS());
    if (p.kind === "launcher") setTitle(p, L("新しいタブ", "New Tab"));
    if (p.kind === "term" && /^(ターミナル|Terminal) — /.test(p.title)) setTitle(p, L("ターミナル — ", "Terminal — ") + path.basename(p.termDir || HOME));
  }
  toHost("lang", code);
  if (settingsWin && !settingsWin.isDestroyed()) settingsWin.webContents.send("settings:changed");
  if (IS_MAC) buildMacMenu();
}

// ================================================================
// キーボード。ターミナルでは Ctrl+C・Ctrl+D などをシェルに渡すので、アプリの操作は Ctrl+Shift（Mac で試すときは ⌘）にする。
// プロジェクトのサイトや一覧の面では、Ctrl だけでも同じ操作になる（Ctrl+T・Ctrl+W など）
// ================================================================
const KEYS = [
  // [キー, Shift が要るか, Alt が要るか, 操作]
  ["t", 1, 0, "newTab"], ["w", 1, 0, "closePane"], ["d", 1, 0, "splitRight"], ["d", 1, 1, "splitDown"],
  ["j", 1, 0, "terminal"], ["p", 1, 0, "launcher"], ["o", 1, 0, "openFolder"], ["b", 1, 0, "side"],
  ["k", 1, 0, "palette"], ["f", 1, 0, "find"], ["r", 1, 0, "reload"], ["enter", 1, 0, "zoom"],
  ["n", 1, 0, "newTab"], ["e", 1, 0, "splitDown"], [",", 0, 0, "settings"],
];
// サイトの面で Ctrl だけのとき（ターミナルではシェルに渡す）
const SITE_KEYS = { t: "newTab", w: "closePane", d: "splitRight", j: "terminal", p: "launcher", o: "openFolder", b: "side", r: "reload" };
function onKey(e, input, p) {
  if (input.type !== "keyDown") return;
  const key = String(input.key || "").toLowerCase();
  const mod = IS_MAC ? input.meta : input.control;
  let cmd = null, arg = null;
  if (key === "f1") cmd = "guide";
  else if (input.control && key === "tab") cmd = input.shift ? "prevTab" : "nextTab";
  else if (mod && input.alt && !input.shift && /^[1-9]$/.test(key)) { cmd = "selectTab"; arg = Number(key) - 1; }
  else if (input.alt && !mod && !input.shift && ["arrowleft", "arrowright", "arrowup", "arrowdown"].includes(key)) { cmd = "focusDir"; arg = key.slice(5); }
  else if (mod) {
    const hit = KEYS.find(([k, s, a]) => k === key && !!s === !!input.shift && !!a === !!input.alt);
    if (hit) cmd = hit[3];
    else if (!input.shift && !input.alt && (!p || p.kind !== "term") && SITE_KEYS[key]) cmd = SITE_KEYS[key];
  }
  if (!cmd) return;
  e.preventDefault();
  if (cmd === "settings") return openSettings("general");
  toHost("cmd", cmd, p ? p.id : null, arg);
}

// 窓の右上の「≡」から出すメニュー
function appMenu() {
  const c = (label, accel, cmd) => ({ label, accelerator: accel, registerAccelerator: false, click: () => cmd() });
  const host = name => () => toHost("cmd", name, null);
  const K = IS_MAC ? "Cmd" : "Ctrl";
  return Menu.buildFromTemplate([
    c(L("新しいタブ", "New Tab"), `${K}+Shift+T`, host("newTab")),
    c(L("右に分ける", "Split Right"), `${K}+Shift+D`, host("splitRight")),
    c(L("下に分ける", "Split Down"), `${K}+Shift+E`, host("splitDown")),
    c(L("ターミナルを右に開く", "Open Terminal on the Right"), `${K}+Shift+J`, host("terminal")),
    { type: "separator" },
    c(L("プロジェクトを選ぶ…", "Choose Project…"), `${K}+Shift+P`, host("launcher")),
    c(L("フォルダを選んで開く…", "Open Folder…"), `${K}+Shift+O`, host("openFolder")),
    c(L("ブラウザで開く", "Open in Browser"), null, host("browser")),
    { type: "separator" },
    c(L("読み直す", "Reload"), `${K}+Shift+R`, host("reload")),
    c(L("面を広げる／戻す", "Toggle Pane Zoom"), `${K}+Shift+Enter`, host("zoom")),
    c(L("面を閉じる", "Close Pane"), `${K}+Shift+W`, host("closePane")),
    { type: "separator" },
    c(L("設定…", "Settings…"), `${K}+,`, () => openSettings("general")),
    c(L("新しい版を確かめる…", "Check for Updates…"), null, () => updater.check(true)),
    c(L("Retriever の使い方", "Retriever Guide"), "F1", host("guide")),
    { type: "separator" },
    c(L("Retriever を終了", "Quit Retriever"), IS_MAC ? "Cmd+Q" : "Alt+F4", () => app.quit()),
  ]);
}
// Mac で試すときだけ、コピー・ペーストのためにメニューを置く（Windows はメニューの帯を出さない）
function buildMacMenu() {
  Menu.setApplicationMenu(Menu.buildFromTemplate([
    { label: "Retriever", submenu: [{ label: L("設定…", "Settings…"), accelerator: "Cmd+,", click: () => openSettings("general") }, { type: "separator" }, { role: "quit" }] },
    { role: "editMenu" },
    { label: L("表示", "View"), submenu: [{ role: "toggleDevTools" }] },
  ]));
}

// ================================================================
// 設定の窓
// ================================================================
function openSettings(section) {
  if (settingsWin && !settingsWin.isDestroyed()) { settingsWin.show(); settingsWin.focus(); settingsWin.webContents.send("settings:show", section); return; }
  settingsWin = new BrowserWindow({
    width: 880, height: 640, minWidth: 700, minHeight: 460, title: L("設定", "Settings"), backgroundColor: "#1d1a26", show: false,
    autoHideMenuBar: true, icon: path.join(UI, "icon.ico"),
    webPreferences: { preload: path.join(UI, "settings-preload.cjs"), contextIsolation: true, sandbox: true },
  });
  settingsWin.setMenuBarVisibility(false);
  settingsWin.loadFile(SETTINGS_PAGE, { query: { section } });
  settingsWin.once("ready-to-show", () => settingsWin.show());
  settingsWin.webContents.setWindowOpenHandler(({ url }) => { openExternal(url); return { action: "deny" }; });
  settingsWin.webContents.on("will-navigate", e => e.preventDefault());
  settingsWin.on("closed", () => { settingsWin = null; });
}
const fromSettings = e => settingsWin && !settingsWin.isDestroyed() && e.sender === settingsWin.webContents;
ipcMain.handle("settings:get", async e => {
  if (!fromSettings(e)) return null;
  const up = await localCall("/update");
  return {
    lang: lang(), platform: process.platform, version: APP_VERSION, canSite: !!localBase(),
    prefs: sitePrefs(), update: up, termFontSize: termFontSize(), fontSizes: FONT_SIZES, shell: store.shell || "", shells: shellChoices(),
    projects: projects().map(x => ({ ...x, short: tildify(x.root) })),
  };
});
ipcMain.handle("settings:set", async (e, key, value) => {
  if (!fromSettings(e)) return null;
  if (key === "language") setLanguage(String(value));
  if (key === "termFontSize" && FONT_SIZES.includes(value)) { store.termFontSize = value; saveStore(); for (const p of panes.values()) if (p.kind === "term") js(p, termPrefsJS()); }
  if (key === "shell" && shellChoices().some(s => s.id === value)) { store.shell = value; saveStore(); }
  if (key === "autoUpdate") return localCall("/prefs", { autoUpdate: !!value });
  if (key === "notify" && value && typeof value === "object") return localCall("/prefs", { notify: value });
  if (["accent", "bg", "font", "size"].includes(key)) {
    const v = String(value || "");
    const r = await localCall("/prefs", { [key]: v });
    const zoom = { s: 0.9, l: 1.12, xl: 1.25 };
    for (const p of panes.values()) {
      if (p.kind !== "site") continue;
      js(p, `typeof applyPrefs === 'function' ? applyPrefs(${JSON.stringify({ [key]: v })}) : location.reload()`);
      if (key === "size") p.wc.setZoomFactor(zoom[v] || 1);
    }
    return r;
  }
  return null;
});
ipcMain.handle("settings:do", async (e, what, arg) => {
  if (!fromSettings(e)) return null;
  if (what === "checkUpdate") return localCall("/update", {});
  if (what === "checkApp") { updater.check(true); return null; }
  if (what === "notifyTest") return localCall("/notify-test", {});
  if (what === "openProject") { const r = String(arg || ""); if (projects().some(x => x.root === r)) { toHost("cmd", "openInNewTab", null, r); win && win.focus(); } return null; }
  if (what === "openFolder") { toHost("cmd", "openFolderInNewTab", null); win && win.focus(); return null; }
  if (what === "guide") { toHost("cmd", "guide", null); win && win.focus(); return null; }
  return null;
});

// ================================================================
// アプリ本体の自動の更新。GitHub の最新のリリースを確かめ（起動して1分後と6時間ごと）、新しければ、その版の中身を取ってきて
// このパソコンで組み立て直す（win/build.ps1）。入れ替えたあとは、開き直すかを聞く
// ================================================================
const INSTALL_DIR = path.join(process.env.LOCALAPPDATA || path.join(HOME, "AppData", "Local"), "Programs", "Retriever");
const updater = {
  busy: false, installed: null,
  get canInstall() { return IS_WIN && app.isPackaged && inside(process.execPath, INSTALL_DIR); },
  get autoOn() { return sitePrefs().autoUpdate !== false; },
  start() { setTimeout(() => this.check(false), 60e3); setInterval(() => this.check(false), 6 * 3600e3); },
  async check(manual) {
    if (this.busy) { if (manual) say(L("いま新しい版を入れています。終わったらお知らせします。", "An update is being installed. You will be told when it is done.")); return; }
    if (this.installed) return this.askRelaunch(this.installed);
    if (!manual && !this.autoOn) return;
    let tag = "";
    try {
      const r = await fetch(`https://api.github.com/repos/${REPO}/releases/latest`, { headers: { accept: "application/vnd.github+json", "user-agent": "retriever-app" }, signal: AbortSignal.timeout(20000) });
      tag = String((await r.json()).tag_name || "");
    } catch (e) { if (manual) say(L("新しい版を確かめられませんでした。ネットにつながっているか確かめてください。", "Could not check for updates. Check your internet connection."), e.message); return; }
    const ver = tag.replace(/^v/, "");
    if (!/^\d+\.\d+\.\d+$/.test(ver) || !newer(ver, APP_VERSION)) { if (manual) say(L(`最新の版です（${APP_VERSION}）。`, `Retriever is up to date (${APP_VERSION}).`)); return; }
    if (!this.canInstall) { if (manual) say(L(`新しい版（${ver}）があります。`, `Version ${ver} is available.`), L("PowerShell で、入れたときの1行をもう一度実行してください。", "Run the install line in PowerShell again.")); return; }
    this.install(tag, ver, manual);
  },
  async install(tag, ver, manual) {
    this.busy = true;
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "retriever-update-"));
    try {
      const r = await fetch(`https://codeload.github.com/${REPO}/zip/refs/tags/${encodeURIComponent(tag)}`, { headers: { "user-agent": "retriever-app" }, signal: AbortSignal.timeout(120000) });
      if (!r.ok) throw new Error(`download ${r.status}`);
      fs.writeFileSync(path.join(tmp, "src.zip"), Buffer.from(await r.arrayBuffer()));
      fs.mkdirSync(path.join(tmp, "x"));
      cp.execFileSync("tar", ["-xf", path.join(tmp, "src.zip"), "-C", path.join(tmp, "x")], { windowsHide: true, timeout: 120000 });
      const tops = fs.readdirSync(path.join(tmp, "x")), dir = path.join(tmp, "x", tops[0] || "");
      if (readVersionFile(path.join(dir, "VERSION")) !== ver) throw new Error(L("中身の版がリリースと合いません", "The downloaded version does not match the release"));
      const ps1 = path.join(dir, "win", "build.ps1");
      if (!fs.existsSync(ps1)) throw new Error(L("この版には Windows 版がありません", "This release has no Windows app"));
      await new Promise((ok, ng) => cp.execFile("powershell.exe", ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", ps1, "-NoLaunch"], { cwd: dir, windowsHide: true, timeout: 30 * 60e3, maxBuffer: 16 << 20 },
        (e, out, err) => e ? ng(new Error(String(err || out || e.message).slice(-800))) : ok()));
      this.installed = ver;
      this.askRelaunch(ver);
    } catch (e) {
      console.error("更新できませんでした: " + e.message);
      if (manual) say(L(`新しい版（${ver}）を入れられませんでした。`, `Could not install version ${ver}.`), e.message);
    } finally { this.busy = false; try { fs.rmSync(tmp, { recursive: true, force: true }); } catch {} }
  },
  askRelaunch(ver) {
    const r = dialog.showMessageBoxSync(win || undefined, { type: "info", message: L(`Retriever ${ver} を入れました`, `Retriever ${ver} is installed`), detail: L("開き直すと新しい版になります。いま開いているタブと面は、開き直しても戻ります。", "Relaunch to use the new version. Your tabs and panes will be restored."), buttons: [L("開き直す", "Relaunch"), L("あとで", "Later")], defaultId: 0, cancelId: 1 });
    if (r !== 0) return;
    let exe = ""; try { exe = fs.readFileSync(path.join(INSTALL_DIR, "current.txt"), "utf8").trim(); } catch {}
    if (exe && fs.existsSync(exe)) { cp.spawn(exe, [], { detached: true, stdio: "ignore" }).unref(); app.quit(); }
  },
};
function say(title, detail) { dialog.showMessageBoxSync(win || undefined, { type: "info", message: title, detail: detail || "", buttons: ["OK"] }); }

// ================================================================
// 起動
// ================================================================
function createWindow() {
  const b = store.bounds || {};
  win = new BrowserWindow({
    width: b.width || 1360, height: b.height || 880, x: b.x, y: b.y, minWidth: 760, minHeight: 480,
    title: "Retriever", backgroundColor: "#262c38", show: false, icon: path.join(UI, "icon.ico"),
    titleBarStyle: "hidden",
    ...(IS_WIN ? { titleBarOverlay: { color: "#262c38", symbolColor: "#d0d4de", height: 38 } } : { trafficLightPosition: { x: 16, y: 12 } }),
    webPreferences: { preload: path.join(UI, "host-preload.cjs"), contextIsolation: true, sandbox: true, webviewTag: true },
  });
  if (b.maximized) win.maximize();
  win.loadFile(path.join(UI, "host.html"));
  win.once("ready-to-show", () => win.show());
  // 面（webview）は、決まった preload で、決まった画面だけを開く
  win.webContents.on("will-attach-webview", (e, wp, params) => {
    wp.preload = path.join(UI, "preload.cjs");
    wp.contextIsolation = true; wp.nodeIntegration = false; wp.sandbox = true;
    delete wp.preloadURL;
    if (params.src && params.src !== "about:blank") e.preventDefault();
  });
  win.webContents.on("will-navigate", e => e.preventDefault());
  win.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
  win.webContents.on("before-input-event", (e, input) => onKey(e, input, null));
  const keep = () => { if (!win.isMaximized() && !win.isMinimized()) store.bounds = { ...win.getBounds(), maximized: false }; else if (win.isMaximized()) store.bounds = { ...(store.bounds || {}), maximized: true }; };
  win.on("resize", keep); win.on("move", keep);
  const active = () => { for (const p of panes.values()) sendActive(p); };
  win.on("focus", active); win.on("blur", active);
  win.on("close", () => { keep(); saveStore(); });
  win.on("closed", () => { for (const p of panes.values()) { p.closed = true; stopShell(p); } panes.clear(); win = null; });
}

function main() {
  if (IS_WIN) app.setAppUserModelId(AUMID);
  if (!app.requestSingleInstanceLock()) { app.quit(); return; }
  app.on("second-instance", () => { if (win) { if (win.isMinimized()) win.restore(); win.focus(); } else if (app.isReady()) createWindow(); });
  app.on("web-contents-created", (e, wc) => { if (wc.getType() === "webview") setupGuest(wc); });
  app.whenReady().then(() => {
    loadStore();
    if (IS_MAC) buildMacMenu(); else Menu.setApplicationMenu(null);
    if (IS_WIN && app.isPackaged) {
      ensureShortcut();
      // サーバーが通知を出すときに、このアプリを --notify で呼べるように、場所を書いておく
      try { fs.mkdirSync(REG_DIR, { recursive: true }); fs.writeFileSync(path.join(REG_DIR, "app.json"), JSON.stringify({ exe: process.execPath, notify: true, version: APP_VERSION }, null, 1)); } catch {}
    }
    createWindow();
    updater.start();
    setTimeout(cleanImages, 5000);
  });
  app.on("window-all-closed", () => { if (!settingsWin) app.quit(); });
  app.on("activate", () => { if (!win) createWindow(); });
  app.on("before-quit", () => { saveStore(); for (const p of panes.values()) stopShell(p); cleanImages(); });
}
