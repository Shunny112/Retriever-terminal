// PATH を補う。Mac のアプリ（Finder や Dock から開いたもの）から起動したサーバーは PATH が短く、
// ~/.zshrc で足している場所（~/.npm-global/bin など）にある gh が見つからず、GitHub の欄が空になる。
// 1) 起動してすぐ、よく使われる場所のうち実在するものを足す（同期・速い）
// 2) 続けて裏で、ログインシェルを対話モードで動かして本当の PATH を聞き、足りないものを足す（非同期・数秒まで）
// 足すのは PATH の後ろだけ。今ある PATH の順番は変えない。
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { execFile } from "node:child_process";

const HOME = os.homedir();
const COMMON = [
  "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/local/sbin",
  "/usr/bin", "/bin", "/usr/sbin", "/sbin",
  `${HOME}/.npm-global/bin`, `${HOME}/.local/bin`, `${HOME}/bin`, `${HOME}/.volta/bin`, `${HOME}/.bun/bin`,
  `${HOME}/.nix-profile/bin`, "/nix/var/nix/profiles/default/bin", "/run/current-system/sw/bin",
  `${HOME}/.asdf/shims`, `${HOME}/.local/share/mise/shims`, `${HOME}/.cargo/bin`, `${HOME}/.deno/bin`,
  "/opt/local/bin", "/home/linuxbrew/.linuxbrew/bin",
];

const isDir = d => { try { return fs.statSync(d).isDirectory(); } catch { return false; } };

export function addToPath(dirs) {
  const cur = String(process.env.PATH || "").split(path.delimiter).filter(Boolean);
  const have = new Set(cur), added = [];
  for (const d of dirs) {
    if (!d || !path.isAbsolute(d) || have.has(d) || !isDir(d)) continue;
    have.add(d); cur.push(d); added.push(d);
  }
  if (added.length) process.env.PATH = cur.join(path.delimiter);
  return added;
}

// 1) よく使われる場所
export function fillCommonPath() {
  if (process.platform === "win32") return [];
  return addToPath(COMMON);
}

// 2) ログインシェルの PATH を聞く。rc ファイルが何かを表示しても混ざらないよう、印で挟んで取り出す。
export function fillShellPath(timeoutMs = 8000) {
  if (process.platform === "win32") return Promise.resolve([]);
  let shell = process.env.SHELL || "";
  if (!shell || !path.isAbsolute(shell) || !fs.existsSync(shell)) shell = fs.existsSync("/bin/zsh") ? "/bin/zsh" : "/bin/sh";
  const name = path.basename(shell);
  const MARK = "__DEV_STATUS_PATH__";
  const script = `printf '%s%s%s' '${MARK}' "$PATH" '${MARK}'`;
  // fish は -l -i -c、ほかは -i -l -c。対話モードでないと ~/.zshrc・~/.bashrc が読まれない。
  const args = name === "fish" ? ["-l", "-i", "-c", script] : ["-i", "-l", "-c", script];
  return new Promise(resolve => {
    try {
      const child = execFile(shell, args, {
        timeout: timeoutMs, maxBuffer: 1 << 20, cwd: HOME,
        // tmux などを自動で起動する rc ファイルが動かないよう、端末ではないことを伝える
        env: { ...process.env, TERM: "dumb", DEV_STATUS_PATH_PROBE: "1" },
      }, (e, out) => {
        const m = String(out || "").match(new RegExp(`${MARK}([^\\n]*?)${MARK}`));
        if (!m) return resolve([]);
        resolve(addToPath(m[1].split(path.delimiter)));
      });
      child.stdin?.end();
    } catch { resolve([]); }
  });
}
