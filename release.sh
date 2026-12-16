#!/bin/sh
# 配る版を決める（リリースを付ける）。付けた版は、使っている人のサイトが自動で取りに来て入れ直す。
# 使い方（このリポジトリの git のフォルダで）: sh release.sh 1.1.0 "変えたことの短い説明"
# すること: VERSION を書き換えてコミット → main を push → v1.1.0 の印（タグ）を付けて push → GitHub にリリースを作る
set -e
V="${1:-}"; NOTE="${2:-}"
case "$V" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "使い方: sh release.sh 1.1.0 \"変えたことの短い説明\"" >&2; exit 1 ;;
esac
cd "$(dirname "$0")"
command -v gh >/dev/null || { echo "gh（GitHub のコマンド）が要ります: https://cli.github.com/" >&2; exit 1; }
[ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || { echo "main のブランチで実行してください。" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "コミットしていない変更があります。先にコミットしてください。" >&2; exit 1; }
git fetch -q origin
[ "$(git rev-list --count HEAD..origin/main)" = "0" ] || { echo "GitHub の main のほうが進んでいます。先に git pull してください。" >&2; exit 1; }
git rev-parse -q --verify "refs/tags/v$V" >/dev/null && { echo "v$V はもうあります。別の番号にしてください。" >&2; exit 1; }
OLD=$(cat VERSION 2>/dev/null || echo "なし")
echo "v$OLD → v$V をリリースします。"
echo "$V" > VERSION
git add VERSION && git commit -q -m "v$V をリリースする" && git push -q origin main
git tag -a "v$V" -m "v$V" && git push -q origin "v$V"
gh release create "v$V" --title "v$V" --notes "${NOTE:-v$V}" >/dev/null
echo "リリースしました: v$V"
echo "使っている人のサイトは、6時間以内（起動したときにも）に自動でこの版になります。"
