// 「必須の資料」を登録する・外す・一覧にする。設定（<プロジェクト>/.dev-status/config.json）の docs.pinned だけを書き換える。
// 使い方:
//   node pin.mjs --project <フォルダ> list
//   node pin.mjs --project <フォルダ> add <ファイル> [--title "画面に出す名前"]
//   node pin.mjs --project <フォルダ> remove <ファイル または 番号>
//   node pin.mjs --project <フォルダ> candidates     必須の資料の候補を出す（README などから読んだ名前と、よくある設計書の名前で探す）
// - ファイルはプロジェクトの外にあってもよい（設計書を別のフォルダに置いている場合など）。.md / .html だけを受け付ける。
// - サイトが動いていれば、2秒ほどで画面に反映される。
import fs from "node:fs";
import path from "node:path";
import { projectRoot } from "./detect.mjs";

const a = process.argv.slice(2);
const opt = k => { const i = a.indexOf(k); if (i < 0) return undefined; const v = a[i + 1]; a.splice(i, 2); return v; };
const ROOT = projectRoot(opt("--project") || process.cwd());
const title = opt("--title");
const [cmd, target] = a;
const CONFIG = path.join(ROOT, ".dev-status", "config.json");
const fail = m => { console.error(m); process.exit(1); };

let cfg = {};
try { cfg = JSON.parse(fs.readFileSync(CONFIG, "utf8")); } catch (e) { if (cmd !== "candidates") fail(`設定を読めませんでした: ${CONFIG}\n先に detect.mjs --write か start.sh で設定を作ってください。`); }
const list = (cfg.docs?.pinned || []).map(x => typeof x === "string" ? { file: x } : x);
const abs = f => path.resolve(ROOT, f);
const save = () => {
  cfg.docs = { ...(cfg.docs || {}), pinned: list };
  const tmp = CONFIG + ".tmp-" + process.pid; fs.writeFileSync(tmp, JSON.stringify(cfg, null, 2) + "\n"); fs.renameSync(tmp, CONFIG);
};
const show = () => {
  if (!list.length) return console.log("必須の資料はまだありません。");
  list.forEach((p, i) => console.log(`${i + 1}. ${p.title || path.basename(p.file)}  ${p.file}${fs.existsSync(abs(p.file)) ? "" : "（見つかりません）"}`));
};
const titleOf = f => {
  try { const s = fs.readFileSync(f, "utf8").slice(0, 4096); return ((/\.html?$/i.test(f) ? s.match(/<title>([^<]+)<\/title>/i)?.[1] : s.match(/^#\s+(.+)$/m)?.[1]) || "").trim(); } catch { return ""; }
};

if (cmd === "list" || !cmd) show();
else if (cmd === "add") {
  if (!target) fail("追加するファイルを指定してください。");
  const f = path.resolve(process.cwd(), target);
  if (!fs.existsSync(f) || !fs.statSync(f).isFile()) fail(`ファイルがありません: ${f}`);
  if (!/\.(md|markdown|html?)$/i.test(f)) fail(".md か .html のファイルだけを追加できます。");
  if (path.basename(f).startsWith(".") || /(^|[\\/])\.env/.test(f)) fail(". で始まるファイルは追加できません。");
  const rel = path.relative(ROOT, f);
  const file = rel.startsWith("..") ? f : rel.split(path.sep).join("/");
  const i = list.findIndex(p => abs(p.file) === f);
  if (i >= 0) { if (title) list[i].title = title; } else list.push({ file, title: title || titleOf(f) || path.basename(f) });
  save(); show();
} else if (cmd === "remove") {
  if (!target) fail("外すファイルか番号を指定してください。");
  const n = /^\d+$/.test(target) ? +target - 1 : list.findIndex(p => abs(p.file) === path.resolve(process.cwd(), target) || p.file === target);
  if (n < 0 || !list[n]) fail("一覧にありません。list で番号を確かめてください。");
  list.splice(n, 1); save(); show();
} else if (cmd === "candidates") {
  // 候補: 設計・構成・引き継ぎ・現状・要件などの名前を持つ .md / .html（node_modules などは見ない。中身は先頭だけ読む）
  const RE = /(status|handoff|architecture|design|overview|requirement|spec|setup|runbook|仕様|設計|構成|構想|引き継|引継|現状|要件|手順|全体)/i;
  const SKIP = new Set(["node_modules", ".git", "dist", "build", "out", ".next", "vendor", ".dev-status", "coverage"]);
  const found = [];
  const visit = (dir, depth) => {
    let ents = []; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return; }
    for (const e of ents) {
      if (e.name.startsWith(".") || SKIP.has(e.name)) continue;
      const p = path.join(dir, e.name);
      if (e.isDirectory()) { if (depth < 3) visit(p, depth + 1); }
      else if (/\.(md|markdown|html?)$/i.test(e.name)) { const t = titleOf(p); if (RE.test(e.name) || RE.test(t) || /^readme\./i.test(e.name)) found.push({ p, t }); }
    }
  };
  visit(ROOT, 0);
  if (!found.length) console.log("候補は見つかりませんでした。必須にしたいファイルを add で指定してください。");
  for (const { p, t } of found.slice(0, 40)) console.log(`${path.relative(ROOT, p)}${t ? `  （${t}）` : ""}`);
} else fail("使い方: node pin.mjs --project <フォルダ> list | add <ファイル> [--title 名前] | remove <ファイル|番号> | candidates");
