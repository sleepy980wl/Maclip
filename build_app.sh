#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Maclip"
BUNDLE_DIR="dist/${APP_NAME}.app"
CONTENTS_DIR="${BUNDLE_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
ENTITLEMENTS="Resources/Maclip.entitlements"

# 推荐通过环境变量指定固定开发/分发证书：
#   SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./build_app.sh
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" ./build_app.sh
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

echo "🔨 [1/4] 正在使用 Swift Package Manager 编译 Release 版本..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -f "${BIN_PATH}" ]]; then
    echo "❌ 编译产物未找到: ${BIN_PATH}"
    exit 1
fi

echo "📦 [2/4] 正在组装 ${BUNDLE_DIR}（含图标与 Info.plist）..."
rm -rf "${BUNDLE_DIR}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
cp "Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
if [[ -f "Resources/AppIcon.icns" ]]; then
    cp "Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi
chmod +x "${MACOS_DIR}/${APP_NAME}"

echo "✂️ [3/4] 剥离调试符号..."
strip -x "${MACOS_DIR}/${APP_NAME}" || true

echo "🔏 [4/4] 执行代码签名（Identity: ${SIGN_IDENTITY}）..."
if [[ "${SIGN_IDENTITY}" == "-" ]]; then
    codesign --force --deep --entitlements "${ENTITLEMENTS}" --sign - "${BUNDLE_DIR}"
    echo ""
    echo "⚠️  当前使用 ad-hoc 临时签名（--sign -）："
    echo "   1. 每次重编后 CDHash 会变化，macOS 的 TCC 录屏权限可能需要重新勾选。"
    echo "   2. 如需开发期保留 TCC 权限，请使用固定证书：SIGN_IDENTITY=\"你的证书名\" ./build_app.sh"
    echo "   3. 对外分发需使用 Developer ID Application 证书并通过 xcrun notarytool 公证。"
else
    codesign --force --deep --options runtime --timestamp \
        --entitlements "${ENTITLEMENTS}" \
        --sign "${SIGN_IDENTITY}" "${BUNDLE_DIR}"
fi

SIZE_MB=$(du -sh "${BUNDLE_DIR}" | awk '{print $1}')
echo ""
echo "✅ 构建完成！"
echo "   应用路径: $(pwd)/${BUNDLE_DIR}"
echo "   应用体积: ${SIZE_MB}"
echo "   运行方式: open \"$(pwd)/${BUNDLE_DIR}\""
