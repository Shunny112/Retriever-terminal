// AI のアイコン。このパソコンに入っているアプリや VS Code の拡張機能から取り出す（ロゴを自前で持たない）。
// 見つからなければ、頭文字の入った四角（SVG）を返す。取り出した PNG は <REG_DIR>/icons/ に置いて使い回す。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFileSync } from "node:child_process";

const HOME = os.homedir();
const EXT_DIRS = [path.join(HOME, ".vscode", "extensions"), path.join(HOME, ".cursor", "extensions"), path.join(HOME, ".vscode-insiders", "extensions")];
const VSCODE_APP = ["/Applications/Visual Studio Code.app/Contents/Resources/app/extensions"];
const APPS = ["/Applications", path.join(HOME, "Applications")];

// どこから取るか。ext: 拡張機能の名前の頭（package.json の icon を使う）、builtin: VS Code に入っている拡張機能、app: macOS のアプリ
const SOURCES = {
  claude: [{ ext: "anthropic.claude-code-" }, { app: "Claude.app" }],
  codex: [{ app: "Codex.app" }, { ext: "openai.chatgpt-" }, { app: "ChatGPT.app" }],
  copilot: [{ builtin: "copilot" }, { ext: "github.copilot-chat-" }, { ext: "github.copilot-" }],
  cursor: [{ app: "Cursor.app" }],
  gemini: [{ ext: "google.geminicodeassist-" }, { app: "Gemini.app" }],
  grok: [{ app: "Grok.app" }, { app: "Grok Bot.app" }],
  grokbot: [{ app: "Grok Bot.app" }, { app: "Grok.app" }],
  windsurf: [{ app: "Windsurf.app" }],
  kiro: [{ app: "Kiro.app" }],
  amp: [{ ext: "sourcegraph.amp-" }],
};
const LETTER = { claude: "C", codex: "X", copilot: "P", cursor: "Cu", gemini: "G", grok: "Gr", grokbot: "Gr", aider: "A", opencode: "O", qwen: "Q", amp: "Am", droid: "D", crush: "Cr", goose: "Go", kiro: "K", windsurf: "W" };

const isFile = f => { try { return fs.statSync(f).isFile(); } catch { return false; } };
function extIcon(dir) {
  try { const icon = JSON.parse(fs.readFileSync(path.join(dir, "package.json"), "utf8")).icon; const f = icon && path.join(dir, icon); return f && /\.png$/i.test(f) && isFile(f) ? f : ""; } catch { return ""; }
}
function findSource(id) {
  for (const s of SOURCES[id] || []) {
    if (s.ext) for (const d of EXT_DIRS) {
      let names = []; try { names = fs.readdirSync(d).filter(n => n.startsWith(s.ext)).sort().reverse(); } catch {}
      for (const n of names) { const f = extIcon(path.join(d, n)); if (f) return { png: f }; }
    }
    if (s.builtin) for (const d of VSCODE_APP) { const f = extIcon(path.join(d, s.builtin)); if (f) return { png: f }; }
    if (s.app && process.platform === "darwin") for (const d of APPS) {
      const app = path.join(d, s.app), res = path.join(app, "Contents", "Resources");
      if (!fs.existsSync(app)) continue;
      let name = ""; try { name = execFileSync("plutil", ["-extract", "CFBundleIconFile", "raw", path.join(app, "Contents", "Info.plist")], { timeout: 3000 }).toString().trim(); } catch {}
      const cands = [name && (name.endsWith(".icns") ? name : name + ".icns"), "icon.icns", "AppIcon.icns", "electron.icns"].filter(Boolean);
      for (const c of cands) if (isFile(path.join(res, c))) return { icns: path.join(res, c) };
    }
  }
  return null;
}

function letterSvg(id) {
  const t = (LETTER[id] || String(id || "?").slice(0, 1).toUpperCase()).replace(/[^A-Za-z]/g, "");
  return `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32"><rect width="32" height="32" rx="7" fill="#6b7280"/><text x="16" y="21.5" text-anchor="middle" font-family="-apple-system,Segoe UI,sans-serif" font-size="${t.length > 1 ? 13 : 16}" font-weight="700" fill="#fff">${t}</text></svg>`;
}

export function createIcons(regDir) {
  const cacheDir = path.join(regDir, "icons"), mem = new Map();
  // { type, body } を返す。id は英小文字だけを受け付ける。
  function get(id) {
    // 知っている AI の名前だけを受け付ける（それ以外は1つの「?」にまとめ、名前ごとに覚えない）
    id = String(id || "").toLowerCase(); if (!Object.hasOwn(SOURCES, id) && !Object.hasOwn(LETTER, id)) id = "";
    if (mem.has(id)) return mem.get(id);
    let out = null;
    try {
      const src = id && findSource(id);
      if (src?.png) out = { type: "image/png", body: fs.readFileSync(src.png) };
      else if (src?.icns) {
        fs.mkdirSync(cacheDir, { recursive: true });
        const f = path.join(cacheDir, id + ".png");
        if (!isFile(f) || fs.statSync(f).mtimeMs < fs.statSync(src.icns).mtimeMs) execFileSync("sips", ["-s", "format", "png", "-Z", "64", src.icns, "--out", f], { timeout: 10000, stdio: "ignore" });
        out = { type: "image/png", body: fs.readFileSync(f) };
      }
    } catch {}
    if (!out) out = { type: "image/svg+xml", body: Buffer.from(letterSvg(id)) };
    mem.set(id, out);
    return out;
  }
  return { get };
}
