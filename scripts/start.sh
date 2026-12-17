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
# この版の印（server.mjs と同じ計算）。動いているサーバーの版と違えば、新しい版に入れ替える。
BUILD=$(node -e 'const fs=require("fs"),p=require("path");let s=fs.readFileSync(p.join(process.argv[1],"index.html"),"utf8")+fs.readFileSync(p.join(process.argv[1],"server.mjs"),"utf8");try{s+=fs.readFileSync(p.join(process.argv[1],"..","VERSION"),"utf8")}catch{};let h=0;for(let i=0;i<s.length;i++)h=(h*31+s.charCodeAt(i))|0;console.log((h>>>0).toString(36))' "$HERE")
INFO="$PROJ/.dev-status/server.json"
info() { node -e 'try{console.log(require(process.argv[1])[process.argv[2]]||"")}catch{}' "$INFO" "$1"; }
if [ -f "$INFO" ]; then
  PID=$(info pid)
  if [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null; then
    if [ "$(info build)" = "$BUILD" ]; then
      echo "すでに動いています: $(info url)（プロセス番号 ${PID}）"; open_url; exit 0
    fi
    echo "古い版のサーバー（プロセス番号 ${PID}）が動いているので、新しい版に入れ替えます。"
  else
    rm -f "$INFO"
  fi
fi
nohup node --max-old-space-size=128 --max-semi-space-size=1 "$HERE/server.mjs" --project "$PROJ" > "$PROJ/.dev-status/server.log" 2>&1 &
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
  if [ -f "$INFO" ] && [ "$(info build)" = "$BUILD" ]; then
    echo "起動しました: $(info url)（プロセス番号 $(info pid)）"; open_url; exit 0
  fi
  sleep 0.3
done
echo "起動できませんでした。${PROJ}/.dev-status/server.log を見てください。" >&2; cat "$PROJ/.dev-status/server.log" >&2; exit 1
