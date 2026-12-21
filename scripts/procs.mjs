// このプロジェクトのフォルダ（かその親）で今動いている AI の CLI を、プロセスの一覧から割り出す。
// - 作業記録を読めない AI（Gemini CLI・Aider・OpenCode など）でも、「動いているかどうか」と「どこで動いているか」は分かる。
// - ファイルが書き換えられたとき、作業記録で分からなければ「その時にこのフォルダで動いていた AI」を候補として出すのに使う。
// - 読むのはコマンド名と作業フォルダだけ。引数は名前の見分けに使うだけで、外には出さない（秘密が入ることがあるため）。
// - macOS は ps と lsof、Linux は ps と /proc/<pid>/cwd。Windows では作業フォルダを安全に読めないので使わない（空を返す）。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";

// [見分けの名前, 画面に出す名前, コマンドの見分け方]。コマンドの最初の語か、node などで動かしているスクリプトの場所で見分ける。
export const AI_CLIS = [
  ["claude", "Claude Code", /(^|\/)claude$|@anthropic-ai\/claude-code\//],
  ["codex", "Codex", /(^|\/)codex$|@openai\/codex\//],
  ["gemini", "Gemini CLI", /(^|\/)(gemini|agy)$|@google\/gemini-cli\/|antigravity-cli/],
  ["cursor", "Cursor", /(^|\/)cursor-agent$|cursor-agent\//],
  ["copilot", "GitHub Copilot CLI", /(^|\/)copilot$|@github\/copilot\//],
  ["aider", "Aider", /(^|\/)aider$/],
  ["opencode", "OpenCode", /(^|\/)opencode$|opencode-ai\//],
  ["qwen", "Qwen Code", /(^|\/)qwen$|@qwen-code\//],
  ["amp", "Amp", /(^|\/)amp$|@sourcegraph\/amp\//],
  ["droid", "Factory Droid", /(^|\/)droid$/],
  ["crush", "Crush", /(^|\/)crush$/],
  ["goose", "Goose", /(^|\/)goose$/],
  ["kiro", "Kiro CLI", /(^|\/)kiro-cli$/],
  ["grok", "Grok CLI", /(^|\/)grok$|\.grok\/bin\/grok$/],
];
// アプリの中から AI がコマンドを動かすもの。アプリ本体の子孫のプロセス（.app の中のヘルパーを除く）を、その AI の作業とみなす。
// 4つ目は、そのアプリ自身のヘルパーの場所（ここにあるプロセスは画面や通信の係なので、AI の作業とはみなさない）。
const APP_HOSTS = [["grokbot", "Grok Bot", /\/Grok Bot\.app\/Contents\/MacOS\/Grok Bot$/, "/Grok Bot.app/Contents/"]];
// AI そのものではなく、手伝いで動いているもの（作業フォルダが同じでもファイルは書かない）
const HELPER = /--chrome-native-host|\bmcp\b|app-server|--native-messaging|\blsp\b|language-server/;
const RUNTIME = /(^|\/)(node|bun|deno|python3?(\.\d+)?|uv|npx|pnpm|tsx)$/;

const run = (cmd, args) => new Promise(ok => execFile(cmd, args, { timeout: 5000, maxBuffer: 8 << 20 }, (e, out) => ok(e && !out ? "" : String(out || ""))));

// 1つのプロセスの args から、どの AI かを決める
export function whichAi(args) {
  const words = String(args || "").trim().split(/\s+/);
  if (!words[0] || HELPER.test(args)) return null;
  // 最初の語が node などなら、次の語（スクリプトの場所）で見分ける
  const cands = RUNTIME.test(words[0]) ? words.slice(1).filter(w => !w.startsWith("-")).slice(0, 2) : [words[0]];
  for (const w of cands) for (const [id, name, re] of AI_CLIS) if (re.test(w)) return { id, name };
  return null;
}

export function createProcWatcher(ROOT) {
  const HOME = os.homedir();
  const inside = p => !!p && (p === ROOT || p.startsWith(ROOT + path.sep));
  // ROOT の親だが、/ やホームそのものではないフォルダ（ホームで開いた AI まで候補に入れると、いつも候補だらけになる）
  const parentOf = p => !!p && p !== "/" && p !== HOME && ROOT.startsWith(p.endsWith(path.sep) ? p : p + path.sep);
  let last = { at: 0, list: [] }, busy = null;

  async function cwds(pids) {
    const out = new Map();
    if (process.platform === "linux") { for (const p of pids) { try { out.set(p, fs.readlinkSync(`/proc/${p}/cwd`)); } catch {} } return out; }
    const txt = await run("lsof", ["-a", "-d", "cwd", "-Fpn", "-p", pids.join(",")]);
    let pid = 0;
    for (const l of txt.split("\n")) { if (l[0] === "p") pid = Number(l.slice(1)); else if (l[0] === "n" && pid) out.set(pid, l.slice(1)); }
    return out;
  }

  // ps の一覧（pid → { ppid, args }）。AI の子孫かどうかを親をたどって決めるのに使う。
  let snap = new Map();
  async function readPs() {
    const txt = await run("ps", ["-axww", "-o", "pid=,ppid=,args="]), m2 = new Map();
    for (const l of txt.split("\n")) { const m = l.match(/^\s*(\d+)\s+(\d+)\s+(.*)$/); if (m) m2.set(Number(m[1]), { ppid: Number(m[2]), args: m[3] }); }
    return (snap = m2);
  }
  // そのプロセス自身が AI か（CLI 本体、または Grok Bot のようなアプリの本体）
  function rootAi(p) {
    if (!p) return null;
    const ai = whichAi(p.args); if (ai) return ai;
    for (const [id, name, re] of APP_HOSTS) if (re.test(p.args)) return { id, name };
    return null;
  }
  // そのプロセスを動かしている AI。自分か親をたどって最初に見つかった AI と、その pid を返す。
  // アプリ自身のヘルパー（Grok Bot.app の中のもの）は AI の作業とはみなさないが、その子（ヘルパーが起こしたコマンド）はみなす。
  // ほかのアプリの中にあるプログラム（Xcode の python3 など）は、AI が動かしたコマンドとしてふつうに数える。
  function ownerOf(pid, ps = snap) {
    const self = ps.get(pid); if (!self || pid === process.pid) return null;
    if (rootAi(self)) return { ...rootAi(self), root: pid };
    let cur = self.ppid;
    for (let i = 0; i < 40 && cur > 1; i++) {
      const p = ps.get(cur); if (!p) return null;
      const ai = rootAi(p);
      if (ai) { const host = APP_HOSTS.find(h => h[0] === ai.id); return host && self.args.includes(host[3]) ? null : { ...ai, root: cur }; }
      cur = p.ppid;
    }
    return null;
  }
  // いちばん上の AI の pid（node と本体の2つで動く AI は、上のほうにまとめる）
  function topRoot(o, ps) {
    let r = o.root;
    for (let i = 0; i < 40; i++) { const p = ps.get(ps.get(r)?.ppid); const ai = rootAi(p); if (!ai || ai.id !== o.id) break; r = ps.get(r).ppid; }
    return r;
  }

  async function scan() {
    if (process.platform === "win32") return [];
    const ps = await readPs();
    // AI 本体と、その子孫のプロセス（AI がコマンドでファイルを書き換えることがあるため、子孫の作業フォルダも見る）
    const owned = [];
    for (const pid of ps.keys()) { const o = ownerOf(pid, ps); if (o) owned.push({ pid, ...o, top: topRoot(o, ps) }); }
    if (!owned.length) return [];
    const cw = await cwds(owned.slice(0, 600).map(o => o.pid));
    const byTop = new Map();
    for (const o of owned) {
      const cwd = cw.get(o.pid) || ""; if (!(inside(cwd) || parentOf(cwd))) continue;
      const k = o.top, cur = byTop.get(k), deep = inside(cwd);
      const where = deep ? (path.relative(ROOT, cwd).split(path.sep).join("/") || ".") : "親のフォルダ";
      // 同じ AI の中では、プロジェクトの中で動いているものを優先する
      if (!cur || (deep && cur.where === "親のフォルダ")) byTop.set(k, { id: o.id, name: o.name, pid: k, where, via: o.pid === o.root || o.pid === k ? "self" : "child" });
    }
    return [...byTop.values()];
  }

  // 今そのファイルを開いているプロセスから、書き換えている AI を探す（保存を見つけた直後に呼ぶ）。見つからなければ null。
  async function writerOf(abs) {
    if (process.platform === "win32" || !abs) return null;
    const txt = await run("lsof", ["-t", "--", abs]);
    const pids = txt.split("\n").map(Number).filter(n => n > 0 && n !== process.pid); if (!pids.length) return null;
    let ps = snap; if (pids.some(p => !ps.has(p))) ps = await readPs();
    for (const p of pids) { const o = ownerOf(p, ps); if (o) return { id: o.id, name: o.name, pid: p }; }
    return null;
  }

  // 一覧を返す。maxAge ミリ秒より新しい結果があれば、調べ直さずにそれを返す。
  async function get(maxAge = 5000) {
    if (Date.now() - last.at < maxAge) return last.list;
    if (!busy) busy = scan().catch(() => []).then(list => { last = { at: Date.now(), list }; busy = null; return list; });
    return busy;
  }
  return { get, writerOf, get latest() { return last.list; } };
}
