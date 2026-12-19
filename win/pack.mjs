// Retriever の Windows アプリを組み立てる（Electron のアプリの形にする）。build.ps1 から呼ぶ。
// 使い方: node pack.mjs --out <出す場所> [--arch x64|arm64] [--platform win32|darwin]
// アプリの中の resources/ に、ターミナルの画面（app/term）とスキル（skill/）を入れる。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { packager } from "@electron/packager";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "..");
const arg = (name, def) => { const i = process.argv.indexOf(name); return i > 0 && process.argv[i + 1] ? process.argv[i + 1] : def; };
const out = path.resolve(arg("--out", path.join(here, "out")));
const arch = arg("--arch", process.arch);
const platform = arg("--platform", process.platform);
const version = fs.readFileSync(path.join(root, "VERSION"), "utf8").trim();

// スキル（サイトとサーバー）を一時フォルダにまとめる。アプリの中では resources/skill になる
const stage = fs.mkdtempSync(path.join(os.tmpdir(), "retriever-pack-"));
const skill = path.join(stage, "skill");
fs.mkdirSync(skill);
for (const f of ["SKILL.md", "README.md", "GUIDE.md", "VERSION", "install.sh", "install.mjs"]) {
  if (fs.existsSync(path.join(root, f))) fs.copyFileSync(path.join(root, f), path.join(skill, f));
}
fs.cpSync(path.join(root, "scripts"), path.join(skill, "scripts"), { recursive: true });

try {
  const paths = await packager({
    dir: here, out, arch, platform, overwrite: true, prune: true, asar: false,
    name: "Retriever", executableName: "Retriever", appVersion: version, buildVersion: version,
    icon: path.join(here, platform === "win32" ? "icon.ico" : "icon-64.png"),
    extraResource: [path.join(root, "app", "term"), skill],
    // 組み立てにだけ使うファイルは入れない
    ignore: [/^\/(out|pack\.mjs|build\.ps1|get\.ps1|README\.md|package-lock\.json|\.gitignore)(\/|$)/, /^\/node_modules\/(?!node-pty\/|node-addon-api\/)/, /^\/node_modules\/node-pty\/(src|deps|third_party|scripts|typings)(\/|$)/, /\.pdb$/],
    win32metadata: { CompanyName: "Retriever", FileDescription: "Retriever", ProductName: "Retriever", InternalName: "Retriever", OriginalFilename: "Retriever.exe" },
  });
  for (const p of paths) console.log(p);
} finally {
  fs.rmSync(stage, { recursive: true, force: true });
}
