// このスキルを Claude Code と Codex に入れる（コピーする）。install.sh と同じことを Node で行う（sh の無い Windows 用）。
// 使い方: node install.mjs
// 入れる場所:
//   Claude Code: $CLAUDE_CONFIG_DIR/skills（無ければ ~/.claude/skills）。~/.claude-* にすでに入っていれば、そこも新しくする
//   Codex:       $CODEX_HOME/skills（無ければ ~/.codex/skills）と ~/.agents/skills（新しい Codex はここを読む）
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const SRC = path.dirname(fileURLToPath(import.meta.url));
const NAME = "dev-status-site";
const HOME = os.homedir();
const same = (a, b) => path.resolve(a).toLowerCase() === path.resolve(b).toLowerCase();

const targets = [
  path.join(process.env.CLAUDE_CONFIG_DIR || path.join(HOME, ".claude"), "skills"),
  path.join(process.env.CODEX_HOME || path.join(HOME, ".codex"), "skills"),
  path.join(HOME, ".agents", "skills"),
];
for (const d of fs.readdirSync(HOME)) {
  if (d !== ".claude" && !d.startsWith(".claude-")) continue;
  if (fs.existsSync(path.join(HOME, d, "skills", NAME))) targets.push(path.join(HOME, d, "skills"));
}

const seen = new Set();
for (const base of targets) {
  const key = path.resolve(base).toLowerCase();
  if (seen.has(key)) continue;
  seen.add(key);
  const dest = path.join(base, NAME);
  if (same(SRC, dest)) continue;
  fs.mkdirSync(base, { recursive: true });
  fs.rmSync(dest, { recursive: true, force: true });
  fs.mkdirSync(dest, { recursive: true });
  for (const f of ["SKILL.md", "README.md", "GUIDE.md", "VERSION"]) {
    if (fs.existsSync(path.join(SRC, f))) fs.copyFileSync(path.join(SRC, f), path.join(dest, f));
  }
  fs.cpSync(path.join(SRC, "scripts"), path.join(dest, "scripts"), { recursive: true });
  console.log(`入れました: ${dest}`);
}
console.log("");
console.log("Claude Code・Codex を開き直すと使えます。「状況サイトを開いて」と頼んでください。");
