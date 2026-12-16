#!/bin/sh
# このスキルを Claude Code と Codex に入れる（コピーする）。もう一度実行すると新しい版で置き換える。
# 入れる場所:
#   Claude Code: $CLAUDE_CONFIG_DIR/skills（無ければ ~/.claude/skills）。~/.claude-* にすでに入っていれば、そこも新しくする
#   Codex:       $CODEX_HOME/skills（無ければ ~/.codex/skills）と ~/.agents/skills（新しい Codex はここを読む）
set -e
SRC=$(cd "$(dirname "$0")" && pwd)
NAME=dev-status-site
TARGETS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills
${CODEX_HOME:-$HOME/.codex}/skills
$HOME/.agents/skills"
for D in "$HOME"/.claude "$HOME"/.claude-*; do
  [ -d "$D/skills/$NAME" ] && TARGETS="$TARGETS
$D/skills"
done
echo "$TARGETS" | awk '!seen[$0]++' | while IFS= read -r BASE; do
  [ -n "$BASE" ] || continue
  mkdir -p "$BASE"
  DEST="$BASE/$NAME"
  if [ "$SRC" = "$DEST" ]; then continue; fi
  rm -rf "$DEST"; mkdir -p "$DEST"
  cp -R "$SRC/SKILL.md" "$SRC/README.md" "$SRC/scripts" "$DEST/"
  [ -f "$SRC/GUIDE.md" ] && cp "$SRC/GUIDE.md" "$DEST/"
  [ -f "$SRC/VERSION" ] && cp "$SRC/VERSION" "$DEST/"
  echo "入れました: ${DEST}"
done
echo ""
echo "Claude Code・Codex を開き直すと使えます。「状況サイトを開いて」と頼んでください。"
echo "AI を使わずに起動するときは、プロジェクトのフォルダで次を実行します:"
echo "  sh $HOME/.agents/skills/$NAME/scripts/start.sh"
echo "止めるとき:"
echo "  sh $HOME/.agents/skills/$NAME/scripts/stop.sh"
