#!/bin/sh
# 状況サイトを裏で起動して、URL を表示する。使い方: sh start.sh [プロジェクトのフォルダ]（省略すると今いるフォルダ）
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
# プロジェクトの一番上のフォルダ（git のリポジトリならその一番上。たどった先がホームか / なら、指定したフォルダそのもの）
DIR=$(cd "${1:-.}" && pwd -P)
TOP=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null || true)
HOMEP=$(cd "$HOME" && pwd -P)
if [ -n "$TOP" ] && [ "$TOP" != "$HOMEP" ] && [ "$TOP" != "/" ]; then PROJ=$TOP; else PROJ=$DIR; fi
mkdir -p "$PROJ/.dev-status"
# ターミナルから人が実行したときは、ブラウザで開く（AI が実行したときは AI が開くので何もしない）
open_url() {
  [ -t 1 ] || return 0
  U=$(node -e 'console.log(require(process.argv[1]).url)' "$PROJ/.dev-status/server.json" 2>/dev/null) || return 0
  if command -v open >/dev/null 2>&1; then open "$U"; elif command -v xdg-open >/dev/null 2>&1; then xdg-open "$U" >/dev/null 2>&1; fi
  return 0
}
if [ -f "$PROJ/.dev-status/server.json" ]; then
  PID=$(node -e 'try{console.log(require(process.argv[1]).pid)}catch{}' "$PROJ/.dev-status/server.json")
  if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
    node -e 'const i=require(process.argv[1]);console.log("すでに動いています: "+i.url+"（プロセス番号 "+i.pid+"）")' "$PROJ/.dev-status/server.json"; open_url; exit 0
  fi
fi
rm -f "$PROJ/.dev-status/server.json"
nohup node "$HERE/server.mjs" --project "$PROJ" > "$PROJ/.dev-status/server.log" 2>&1 &
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  if [ -f "$PROJ/.dev-status/server.json" ]; then
    node -e 'const i=require(process.argv[1]);console.log("起動しました: "+i.url+"（プロセス番号 "+i.pid+"）")' "$PROJ/.dev-status/server.json"; open_url; exit 0
  fi
  sleep 0.3
done
echo "起動できませんでした。${PROJ}/.dev-status/server.log を見てください。" >&2; cat "$PROJ/.dev-status/server.log" >&2; exit 1
