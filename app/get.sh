#!/bin/sh
# Retriever の Mac アプリを、GitHub から取ってきて、このパソコンで組み立てて入れる。
# App Store を通さずに入れる方法。使い方（ターミナルで1行）:
#   curl -fsSL https://raw.githubusercontent.com/Shunny112/chacking-real-tool/main/app/get.sh | sh
# このパソコンで組み立てるので、「開発元を確認できない」の警告は出ない。
# 要るもの: Xcode か Command Line Tools（無ければ xcode-select --install で入る）、Node.js 18 以上
set -e
REPO="${RETRIEVER_REPO:-Shunny112/chacking-real-tool}"
command -v swiftc >/dev/null 2>&1 || {
  echo "組み立てに使う Command Line Tools がありません。出てくる窓で「インストール」を押し、終わったらもう一度この1行を実行してください。" >&2
  xcode-select --install 2>/dev/null || true
  exit 1
}
command -v node >/dev/null 2>&1 || echo "注意: Node.js が見つかりません。アプリは Node.js を使うので、https://nodejs.org/ から入れておいてください。" >&2
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
echo "GitHub から取ってきています…"
curl -fsSL "https://codeload.github.com/$REPO/tar.gz/refs/heads/main" -o "$TMP/src.tgz"
mkdir "$TMP/src"; tar -xzf "$TMP/src.tgz" -C "$TMP/src" --strip-components 1
[ -f "$TMP/src/app/build.sh" ] || { echo "取ってきた中身に app/build.sh がありません。" >&2; exit 1; }
sh "$TMP/src/app/build.sh" --install
APP=/Applications/Retriever.app; [ -d "$APP" ] || APP="$HOME/Applications/Retriever.app"
echo "開きます。はじめて開くと、Dock に置いておくかを聞きます。"
open "$APP"
