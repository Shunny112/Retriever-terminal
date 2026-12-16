#!/bin/sh
# Retriever（Mac の部品だけで作った版）を組み立てる。使い方（このフォルダで）:
#   sh build.sh      dist/Retriever Native.app を作る（アプリケーションフォルダには入れない）
# 入れてある Retriever.app とは別のアプリ（bundle id も別）なので、並べて試せる。
# 使い方の本文（GUIDE.md）は、GUIDE=場所 で渡すか、ひとつ上のフォルダ（リポジトリ）の GUIDE.md、なければ Resources/GUIDE.md を使う。
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/dist"; APP="$OUT/Retriever Native.app"
VER=$(cat "$HERE/../VERSION" 2>/dev/null || echo 0.0.0)
command -v swift >/dev/null || { echo "swift がありません。Xcode か Command Line Tools（xcode-select --install）を入れてください。" >&2; exit 1; }

echo "組み立てています（v${VER}、arm64 と x86_64）…"
cd "$HERE"
swift build -c release --arch arm64 --arch x86_64 --product Retriever
BIN="$(swift build -c release --arch arm64 --arch x86_64 --product Retriever --show-bin-path)/Retriever"
[ -f "$BIN" ] || { echo "組み立てた実行ファイルが見つかりません: $BIN" >&2; exit 1; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Retriever"

# アイコン（Resources/icon.png、1024×1024）
mkdir "$TMP/AppIcon.iconset"
for n in 16 32 128 256 512; do
  sips -z "$n" "$n" "$HERE/Resources/icon.png" --out "$TMP/AppIcon.iconset/icon_${n}x${n}.png" >/dev/null
  sips -z "$((n * 2))" "$((n * 2))" "$HERE/Resources/icon.png" --out "$TMP/AppIcon.iconset/icon_${n}x${n}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

# 使い方
GUIDE_SRC="${GUIDE:-}"
[ -z "$GUIDE_SRC" ] && [ -f "$HERE/../GUIDE.md" ] && GUIDE_SRC="$HERE/../GUIDE.md"
[ -z "$GUIDE_SRC" ] && [ -f "$HERE/Resources/GUIDE.md" ] && GUIDE_SRC="$HERE/Resources/GUIDE.md"
if [ -n "$GUIDE_SRC" ]; then cp "$GUIDE_SRC" "$APP/Contents/Resources/GUIDE.md"; else echo "GUIDE.md が見つからないので、使い方は入れません。" >&2; fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.shunny112.retriever-native</string>
  <key>CFBundleName</key><string>Retriever</string>
  <key>CFBundleDisplayName</key><string>Retriever Native</string>
  <key>CFBundleExecutable</key><string>Retriever</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VER</string>
  <key>CFBundleVersion</key><string>$VER</string>
  <key>CFBundleDevelopmentRegion</key><string>ja</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>ベータ版</string>
</dict></plist>
PLIST

# このパソコンだけで使える署名
codesign --force --deep -s - "$APP"
codesign --verify --deep --strict "$APP"
echo "できました: $APP"
