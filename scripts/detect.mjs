// プロジェクトの中身を見て、状況サイトの設定（.dev-status/config.json）の下書きを作る。
// 使い方: node detect.mjs --project <フォルダ> [--write]
//   --write を付けると .dev-status/config.json に書き出す（すでにあれば上書きしない）。
// 読むのは git の設定、README などの .md、package.json だけ。.env などの秘密のファイルは開かない。
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";

const SKIP = new Set(["node_modules", ".git", "dist", "build", "out", ".next", ".turbo", ".wrangler", ".vercel", "coverage", ".dev-status", "vendor", ".venv", "venv", "__pycache__", "旧版"]);
const git = (cwd, args) => { try { return execFileSync("git", ["-C", cwd, ...args], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"], timeout: 5000 }).trim(); } catch { return ""; } };

// プロジェクトの一番上のフォルダ。git のリポジトリならその一番上、そうでなければ指定したフォルダそのもの。
// ホームのフォルダ全体を git で管理している人もいるので、たどった先がホームか / なら、指定したフォルダを使う。
export function projectRoot(dir) {
  let abs = path.resolve(dir); try { abs = fs.realpathSync(abs); } catch {}
  // Windows の git は C:/Users/... のように / で返すので、path.resolve で C:\Users\... にそろえる（アプリと同じ書き方で覚えるため）
  const raw = git(abs, ["rev-parse", "--show-toplevel"]), top = raw ? path.resolve(raw) : "";
  let home = os.homedir(); try { home = fs.realpathSync(home); } catch {}
  return top && top !== home && top !== "/" ? top : abs;
}

// GitHub の owner/repo を origin の URL から取り出す
export function githubSlug(url) {
  const m = String(url).match(/github\.com[:/]([^/\s]+)\/([^/\s]+?)(?:\.git)?\/?$/);
  return m ? `${m[1]}/${m[2]}` : "";
}

function findRepos(root) {
  const out = []; let seen = 0;
  const visit = (dir, depth) => {
    if (++seen > 2000 || out.length >= 12) return;
    if (fs.existsSync(path.join(dir, ".git"))) out.push(dir);
    if (depth >= 2) return;
    let ents = []; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of ents) if (e.isDirectory() && !e.name.startsWith(".") && !SKIP.has(e.name)) visit(path.join(dir, e.name), depth + 1);
  };
  visit(root, 0);
  return out.map(dir => {
    const slug = githubSlug(git(dir, ["remote", "get-url", "origin"]));
    const head = git(dir, ["symbolic-ref", "--short", "refs/remotes/origin/HEAD"]).replace(/^origin\//, "");
    const rel = path.relative(root, dir) || ".";
    return { name: rel === "." ? (slug.split("/")[1] || path.basename(dir)) : rel, repo: slug || undefined, path: rel, branch: head || git(dir, ["branch", "--show-current"]) || "main" };
  });
}

const URL_RE = /https:\/\/[a-z0-9][a-z0-9.-]*\.(?:workers\.dev|pages\.dev|vercel\.app|netlify\.app|fly\.dev|onrender\.com|herokuapp\.com|web\.app|firebaseapp\.com|railway\.app|azurewebsites\.net|run\.app)(?:\/[^\s)"'`<>\]]*)?/gi;
function findSites(root) {
  const files = []; let seen = 0;
  const visit = (dir, depth) => {
    if (++seen > 2000 || files.length >= 400) return;
    let ents = []; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      const p = path.join(dir, e.name);
      if (e.isDirectory()) { if (depth < 3 && !e.name.startsWith(".") && !SKIP.has(e.name)) visit(p, depth + 1); }
      else if (/^(README.*\.md|.*\.md|package\.json|wrangler\.(toml|jsonc?))$/i.test(e.name) && !/^\.env/i.test(e.name)) files.push(p);
    }
  };
  visit(root, 0);
  const byHost = new Map();
  for (const f of files.slice(0, 400)) {
    let s = ""; try { const st = fs.statSync(f); if (st.size > 512 * 1024) continue; s = fs.readFileSync(f, "utf8"); } catch { continue; }
    for (const raw of s.match(URL_RE) || []) {
      const u = raw.replace(/[.,;:]+$/, ""); let host; try { host = new URL(u).host; } catch { continue; }
      if (/<|>|\$\{|\*|example|xxx|your-|アカウント/i.test(u)) continue;
      const prev = byHost.get(host); const health = /\/health\b/.test(u);
      if (!prev || (health && prev.kind !== "health")) byHost.set(host, { name: host.split(".")[0], url: health ? u : `https://${host}/`, kind: health ? "health" : "page" });
    }
  }
  return [...byHost.values()].slice(0, 6);
}

function findDocs(root) {
  for (const d of ["docs", "doc", "資料", "原稿", "documentation"]) {
    const p = path.join(root, d);
    try { if (fs.statSync(p).isDirectory() && fs.readdirSync(p).some(f => /\.(md|html)$/i.test(f))) return d; } catch {}
  }
  return ".";
}

export function detect(dir) {
  const root = projectRoot(dir);
  let title = path.basename(root);
  try { const pj = JSON.parse(fs.readFileSync(path.join(root, "package.json"), "utf8")); if (pj.name) title = pj.name; } catch {}
  return {
    title,
    port: 8160,
    repos: findRepos(root),
    sites: findSites(root),
    docs: { dir: findDocs(root) },
    intervals: { sites: 30, github: 60, local: 10 },
  };
}

// 直接実行されたときだけ動く。シンボリックリンクを通って呼ばれても同じファイルと分かるよう、実体のパスで比べる。
const real = p => { try { return fs.realpathSync(p); } catch { return path.resolve(p); } };
if (process.argv[1] && real(process.argv[1]) === real(fileURLToPath(import.meta.url))) {
  const a = process.argv.slice(2); const i = a.indexOf("--project");
  const dir = i >= 0 ? a[i + 1] : process.cwd();
  const cfg = detect(dir);
  if (a.includes("--write")) {
    const root = projectRoot(dir), out = path.join(root, ".dev-status", "config.json");
    if (fs.existsSync(out)) { console.error(`すでにあります: ${out}（上書きしません）`); process.exit(1); }
    fs.mkdirSync(path.dirname(out), { recursive: true }); fs.writeFileSync(out, JSON.stringify(cfg, null, 2) + "\n");
    console.error(`書き出しました: ${out}`);
  }
  console.log(JSON.stringify(cfg, null, 2));
}
