// 自動の更新。GitHub で「リリース」を付けた版だけを取りに行き、入れ直す。
// main に push しただけの作業途中の版は配らない。配る版は、リリースを付けた人が決める。
//
// 流れ: 最新のリリースの版を確かめる → 今の版（VERSION）より新しければ、そのリリースの中身をダウンロード
//       → 一時フォルダに広げて中身を確かめる → その install.sh を実行して入れ直す。
// 入れ直したあとは、サーバーが自分のファイルが変わったことに気づいて、新しい版に入れ替わる（server.mjs）。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";

const REPO = "Shunny112/Retriever-terminal";
// 試すとき用に、問い合わせ先を差し替えられる（ふだんは GitHub）
const API = process.env.DEV_STATUS_UPDATE_API || `https://api.github.com/repos/${REPO}/releases/latest`;
const TARBALL = process.env.DEV_STATUS_UPDATE_TARBALL || `https://codeload.github.com/${REPO}/tar.gz/refs/tags/{tag}`;
const VER_RE = /^v?(\d+)\.(\d+)\.(\d+)$/;

const run = (cmd, args, opts = {}) => new Promise((ok, ng) => execFile(cmd, args, { timeout: 120000, maxBuffer: 8 << 20, ...opts }, (e, out, err) => e ? ng(new Error((err || e.message).toString().trim().slice(0, 300))) : ok(out)));
const parse = v => { const m = String(v || "").trim().match(VER_RE); return m ? m.slice(1).map(Number) : null; };
const newer = (a, b) => { for (let i = 0; i < 3; i++) if (a[i] !== b[i]) return a[i] > b[i]; return false; };

export function readVersion(skillDir) {
  try { const v = fs.readFileSync(path.join(skillDir, "VERSION"), "utf8").trim(); return parse(v) ? v.replace(/^v/, "") : ""; } catch { return ""; }
}

export function createUpdater({ skillDir, regDir, autoOn, log }) {
  const status = { current: readVersion(skillDir), latest: "", checkedAt: "", updatedTo: "", error: "", busy: false };
  const LOCK = path.join(regDir, "update.lock");

  // いくつものサーバー（プロジェクトごと）が同時に入れ直さないように、ホームの .dev-status に札を置く
  function lock() {
    try { fs.mkdirSync(regDir, { recursive: true }); } catch {}
    try { const st = fs.statSync(LOCK); if (Date.now() - st.mtimeMs > 10 * 60e3) fs.unlinkSync(LOCK); } catch {}
    try { fs.writeFileSync(LOCK, String(process.pid), { flag: "wx" }); return true; } catch { return false; }
  }
  const unlock = () => { try { if (fs.readFileSync(LOCK, "utf8") === String(process.pid)) fs.unlinkSync(LOCK); } catch {} };

  async function latestRelease() {
    const r = await fetch(API, { headers: { accept: "application/vnd.github+json", "user-agent": "dev-status-site" }, signal: AbortSignal.timeout(15000) });
    if (r.status === 404) return null; // まだリリースが無い
    if (!r.ok) throw new Error(`最新の版を確かめられませんでした（${r.status}）`);
    const j = await r.json(), tag = String(j.tag_name || "");
    if (!VER_RE.test(tag) || j.draft || j.prerelease) return null;
    return tag;
  }

  async function install(tag) {
    const ver = tag.replace(/^v/, "");
    const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "dev-status-update-"));
    try {
      const r = await fetch(TARBALL.replace("{tag}", encodeURIComponent(tag)), { headers: { "user-agent": "dev-status-site" }, signal: AbortSignal.timeout(60000) });
      if (!r.ok) throw new Error(`ダウンロードできませんでした（${r.status}）`);
      const buf = Buffer.from(await r.arrayBuffer());
      if (buf.length > 20 << 20) throw new Error("ダウンロードした中身が大きすぎます");
      fs.writeFileSync(path.join(tmp, "src.tar.gz"), buf);
      fs.mkdirSync(path.join(tmp, "x"));
      await run("tar", ["-xzf", path.join(tmp, "src.tar.gz"), "-C", path.join(tmp, "x")]);
      // GitHub の中身は「リポジトリ名-版」のフォルダ1つに入っている
      const tops = fs.readdirSync(path.join(tmp, "x")).filter(n => !n.startsWith("."));
      const dir = tops.length === 1 ? path.join(tmp, "x", tops[0]) : path.join(tmp, "x");
      for (const f of ["install.sh", "VERSION", "SKILL.md", "scripts/server.mjs", "scripts/index.html", "scripts/english.js", "scripts/language.js", "scripts/start.sh"])
        if (!fs.existsSync(path.join(dir, f))) throw new Error(`中身がそろっていません（${f} が無い）`);
      if (readVersion(dir) !== ver) throw new Error(`中身の版（${readVersion(dir) || "なし"}）がリリース（${ver}）と合いません`);
      // Windows には sh が無いので、Node 版（install.mjs）で入れる。Mac・Linux はこれまでどおり install.sh
      if (process.platform === "win32") {
        if (!fs.existsSync(path.join(dir, "install.mjs"))) throw new Error("この版は Windows で入れられません（install.mjs が無い）");
        await run(process.execPath, [path.join(dir, "install.mjs")], { cwd: dir });
      } else await run("sh", [path.join(dir, "install.sh")], { cwd: dir });
      return ver;
    } finally { try { fs.rmSync(tmp, { recursive: true, force: true }); } catch {} }
  }

  // force: 画面の「今すぐ確かめる」から。自動の更新がオフでも、確かめて、新しければ入れる
  async function check(force = false) {
    if (status.busy) return status;
    if (!force && !autoOn()) return status;
    status.busy = true; status.error = "";
    try {
      status.current = readVersion(skillDir);
      const tag = await latestRelease();
      status.checkedAt = new Date().toISOString();
      if (!tag) { status.latest = ""; return status; }
      status.latest = tag.replace(/^v/, "");
      const cur = parse(status.current), lat = parse(tag);
      if (cur && !newer(lat, cur)) return status; // 今の版が最新（か、もっと新しい）
      if (!lock()) return status; // ほかのサーバーが入れ直している
      try {
        const ver = await install(tag);
        status.current = readVersion(skillDir) || ver; status.updatedTo = ver;
        log(`Retriever を v${ver} に更新しました。`, ver);
      } finally { unlock(); }
    } catch (e) { status.error = e.message; console.error("更新できませんでした: " + e.message); }
    finally { status.busy = false; }
    return status;
  }

  return { status, check };
}
