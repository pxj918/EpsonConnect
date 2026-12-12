#!/usr/bin/env bash
# 在 Mac 本地出未签名 IPA。用法：./build_ipa.sh
# 前提：装了 Xcode 和 xcodegen（brew install xcodegen）
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v xcodegen >/dev/null; then
  echo "缺 xcodegen： brew install xcodegen"
  exit 1
fi

echo "==> 生成工程"
xcodegen generate

echo "==> 编译"
xcodebuild \
  -project EpsonConnect.xcodeproj \
  -scheme EpsonConnect \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  ONLY_ACTIVE_ARCH=NO \
  build

APP=$(find build/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' -print -quit)
if [ -z "$APP" ]; then
  echo "构建产物里没有 .app"
  exit 1
fi
echo "==> $APP"

rm -rf Payload EpsonConnect-unsigned.ipa
mkdir -p Payload
cp -R "$APP" Payload/
zip -qry EpsonConnect-unsigned.ipa Payload
rm -rf Payload

ls -lh EpsonConnect-unsigned.ipa
echo
echo "丢进 TrollStore / 巨魔 安装即可（未签名，需要越狱或 TrollStore 环境）。"
