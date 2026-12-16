#!/bin/sh
# このプロジェクトの状況サイトを止める。使い方: sh stop.sh [プロジェクトのフォルダ]
# プロジェクトの一番上のフォルダ（git のリポジトリならその一番上。たどった先がホームか / なら、指定したフォルダそのもの）
DIR=$(cd "${1:-.}" && pwd -P)
TOP=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null || true)
HOMEP=$(cd "$HOME" && pwd -P)
if [ -n "$TOP" ] && [ "$TOP" != "$HOMEP" ] && [ "$TOP" != "/" ]; then PROJ=$TOP; else PROJ=$DIR; fi
F="$PROJ/.dev-status/server.json"
[ -f "$F" ] || { echo "動いていません（${F} がありません）。"; exit 0; }
PID=$(node -e 'console.log(require(process.argv[1]).pid)' "$F")
if kill "$PID" 2>/dev/null; then echo "止めました（プロセス番号 ${PID}）。"; else echo "動いていませんでした。"; rm -f "$F"; fi
