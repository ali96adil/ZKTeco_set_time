#!/bin/bash
# Usage: APP_VERSION=1.0.2 ios/scripts/build-sidestore-ipa.sh [output.ipa]
# SideStore applies the device-specific development signature when importing it.
set -euo pipefail

IOS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$IOS_ROOT/ZKClock.xcodeproj"
SCHEME="ZKClock"
BUNDLE_ID="com.aliadil.zkclock"
APP_VERSION="${APP_VERSION:-1.0.1}"
GIT_BUILD_NUMBER="$(git -C "$IOS_ROOT/.." rev-list --count HEAD 2>/dev/null || date +%y%m%d%H%M)"
BUILD_NUMBER="${BUILD_NUMBER:-$GIT_BUILD_NUMBER}"
if [[ ! "$APP_VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}$ || ! "$BUILD_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "استخدم APP_VERSION مثل 1.0.2 وBUILD_NUMBER رقم صحيح." >&2
  exit 5
fi
OUTPUT_PATH="${1:-$IOS_ROOT/.build/SideStore/ZKClock.ipa}"
OUTPUT_DIR="$(dirname "$OUTPUT_PATH")"
mkdir -p "$OUTPUT_DIR" "$IOS_ROOT/.build"
OUTPUT_PATH="$(cd "$OUTPUT_DIR" && pwd)/$(basename "$OUTPUT_PATH")"

TEMP_DIR="$(mktemp -d "$IOS_ROOT/.build/sidestore-ipa.XXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT
BUILD_LOG="$TEMP_DIR/xcodebuild.log"

echo "بناء ZK Clock لمعمارية iOS مع تعطيل توقيع Xcode ليعيد SideStore توقيعه..."
if ! xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$TEMP_DIR/DerivedData" \
  MARKETING_VERSION="$APP_VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build >"$BUILD_LOG" 2>&1; then
  tail -n 80 "$BUILD_LOG" >&2
  exit 1
fi

APP_PATH="$TEMP_DIR/DerivedData/Build/Products/Release-iphoneos/ZKClock.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ما لقيت ZKClock.app ضمن ناتج بناء iOS." >&2
  exit 2
fi

BUILT_BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP_PATH/Info.plist")"
if [[ "$BUILT_BUNDLE_ID" != "$BUNDLE_ID" ]]; then
  echo "Bundle ID غير متوقع: $BUILT_BUNDLE_ID" >&2
  exit 3
fi

APP_EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP_PATH/Info.plist")"
ARCHS="$(/usr/bin/lipo -archs "$APP_PATH/$APP_EXECUTABLE")"
if [[ " $ARCHS " != *" arm64 "* ]]; then
  echo "الملف الناتج لا يحتوي arm64 الخاص بأجهزة iPhone: $ARCHS" >&2
  exit 4
fi

mkdir -p "$TEMP_DIR/Payload"
/usr/bin/ditto "$APP_PATH" "$TEMP_DIR/Payload/ZKClock.app"
TEMP_IPA="$TEMP_DIR/ZKClock.ipa"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$TEMP_DIR/Payload" "$TEMP_IPA"
/usr/bin/unzip -tq "$TEMP_IPA"
/usr/bin/unzip -Z1 "$TEMP_IPA" | /usr/bin/grep -Fxq 'Payload/ZKClock.app/Info.plist'
mv -f "$TEMP_IPA" "$OUTPUT_PATH"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Info.plist" 2>/dev/null || echo 'غير محدد')"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP_PATH/Info.plist" 2>/dev/null || echo 'غير محدد')"
echo "اكتمل IPA: $OUTPUT_PATH"
echo "Bundle ID: $BUILT_BUNDLE_ID | النسخة: $VERSION ($BUILD) | المعمارية: $ARCHS"
echo "الملف غير موقّع من Xcode؛ افتحه في SideStore ليوقّعه بحساب Apple المسجل هناك."
