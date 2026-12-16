#!/bin/sh
# Retriever（開発の現状）の Mac アプリを組み立てる。使い方（このリポジトリのフォルダで）:
#   sh app/build.sh             app/dist/Retriever.app と app/dist/Retriever-mac.zip を作る
#   sh app/build.sh --install   作ったアプリを「アプリケーション」フォルダに入れる
# 署名: 「Developer ID Application」の証明書があればそれで署名する（ほかの人に配れる形）。無ければ、このパソコンだけで使える署名にする。
# 公証: Developer ID で署名し、NOTARY_PROFILE（xcrun notarytool store-credentials で付けた名前）を渡すと、Apple の公証を通す。
#   例: NOTARY_PROFILE=dev-status sh app/build.sh
# 要るもの: Xcode か Command Line Tools（swiftc）
set -e
HERE=$(cd "$(dirname "$0")" && pwd); ROOT=$(dirname "$HERE")
OUT="$HERE/dist"; APP="$OUT/Retriever.app"
VER=$(cat "$ROOT/VERSION" 2>/dev/null || echo 0.0.0)
command -v swiftc >/dev/null || { echo "swiftc がありません。Xcode か Command Line Tools（xcode-select --install）を入れてください。" >&2; exit 1; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/skill"

echo "組み立てています（v${VER}）…"
swiftc -O -target arm64-apple-macos13 -o "$TMP/arm64" "$HERE/DevStatus.swift"
swiftc -O -target x86_64-apple-macos13 -o "$TMP/x86_64" "$HERE/DevStatus.swift"
lipo -create -output "$APP/Contents/MacOS/DevStatus" "$TMP/arm64" "$TMP/x86_64"

# アイコン：app/icon.png（1024×1024、角の外は透明）があればそれを使う。無ければ make-icon.swift で描く。
mkdir "$TMP/AppIcon.iconset"
if [ -f "$HERE/icon.png" ]; then
  for n in 16 32 128 256 512; do
    sips -z "$n" "$n" "$HERE/icon.png" --out "$TMP/AppIcon.iconset/icon_${n}x${n}.png" >/dev/null
    sips -z "$((n * 2))" "$((n * 2))" "$HERE/icon.png" --out "$TMP/AppIcon.iconset/icon_${n}x${n}@2x.png" >/dev/null
  done
else
  swiftc -O -o "$TMP/mkicon" "$HERE/make-icon.swift"
  for n in 16 32 128 256 512; do
    "$TMP/mkicon" "$TMP/AppIcon.iconset/icon_${n}x${n}.png" "$n"
    "$TMP/mkicon" "$TMP/AppIcon.iconset/icon_${n}x${n}@2x.png" "$((n * 2))"
  done
fi
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

# スキルを中に入れておく（まだスキルを入れていない人が、アプリだけで使い始められるように）
cp "$ROOT/GUIDE.md" "$APP/Contents/Resources/skill/"
cp -R "$ROOT/SKILL.md" "$ROOT/README.md" "$ROOT/install.sh" "$ROOT/scripts" "$APP/Contents/Resources/skill/"
[ -f "$ROOT/VERSION" ] && cp "$ROOT/VERSION" "$APP/Contents/Resources/skill/"
# ターミナルの面の画面（xterm.js を同梱。インターネットからは読まない）
cp -R "$HERE/term" "$APP/Contents/Resources/term"
find "$APP" -name .DS_Store -delete

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.shunny112.retriever</string>
  <key>CFBundleName</key><string>Retriever</string>
  <key>CFBundleDisplayName</key><string>Retriever</string>
  <key>CFBundleExecutable</key><string>DevStatus</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VER</string>
  <key>CFBundleVersion</key><string>$VER</string>
  <key>RetrieverNotify</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>ja</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>ベータ版</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST

# 署名
ID=$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)
if [ -n "$ID" ]; then
  echo "Developer ID で署名します。"
  codesign --force --deep --options runtime --timestamp -s "$ID" "$APP"
else
  echo "Developer ID の証明書が無いので、このパソコンだけで使える署名にします（ほかの人に配ると警告が出ます）。"
  codesign --force --deep -s - "$APP"
fi
codesign --verify --deep --strict "$APP"

# 公証（Developer ID で署名し、NOTARY_PROFILE があるとき）
if [ -n "$ID" ] && [ -n "${NOTARY_PROFILE:-}" ]; then
  echo "Apple の公証に出しています（数分かかります）…"
  ditto -c -k --keepParent "$APP" "$TMP/notarize.zip"
  xcrun notarytool submit "$TMP/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
fi
rm -f "$OUT/Retriever-mac.zip"; ditto -c -k --keepParent "$APP" "$OUT/Retriever-mac.zip"
echo "できました: $APP"
echo "配る用の zip: $OUT/Retriever-mac.zip"

if [ "${1:-}" = "--install" ]; then
  DEST=/Applications; [ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
  rm -rf "$DEST/開発の現状.app"  # 前の名前で入れていたもの
  rm -rf "$DEST/Retriever.app"; ditto "$APP" "$DEST/Retriever.app"
  echo "入れました: $DEST/Retriever.app"
fi
