#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

./Scripts/build.sh

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Inkstone.app/Contents/Info.plist)"
mkdir -p dist

dmg="dist/InkStone-${version}-macOS-arm64.dmg"
zip="dist/InkStone-${version}-macOS-arm64.zip"
sums="dist/SHA256SUMS.txt"

stage="$(mktemp -d "${TMPDIR:-/tmp}/inkstone-release.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

ditto Inkstone.app "$stage/Inkstone.app"
ln -s /Applications "$stage/Applications"
cat > "$stage/安装说明.txt" <<'EOF'
砚绘 InkStone (macOS Apple Silicon) 安装说明

1. 将 Inkstone.app 拖入 Applications（应用程序）文件夹即可完成安装。

2. 首次启动提示说明：
   本开源发行版使用本地自签名（未经 Apple 公证）。
   如果首次打开时系统提示“无法验证开发者”或“已损坏”，请使用以下任一方式打开：
   - 方法 A：按住 Control 点击（或右键点击）应用，选择“打开”，并在弹窗中确认；
   - 方法 B：在终端运行以下命令移除隔离属性后正常打开：
     xattr -dr com.apple.quarantine /Applications/Inkstone.app
EOF

rm -f "$dmg" "$zip" "$sums"
hdiutil create -volname "InkStone ${version}" -srcfolder "$stage" -ov -format UDZO "$dmg"
hdiutil verify "$dmg"

ditto -c -k --sequesterRsrc --keepParent Inkstone.app "$zip"

(
    cd dist
    shasum -a 256 "InkStone-${version}-macOS-arm64.dmg" "InkStone-${version}-macOS-arm64.zip" > SHA256SUMS.txt
)

echo "Release artifacts ready:"
ls -lh "$dmg" "$zip" "$sums"
cat "$sums"
