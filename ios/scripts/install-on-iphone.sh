#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PROJECT="$ROOT/ios/ZKClock.xcodeproj"
SCHEME="ZKClock"
BUNDLE_ID="com.aliadil.zkclock"
LOCAL_PROFILE="$ROOT/ios/LocalProfile.json"
DERIVED_DATA="$ROOT/ios/.build/device-install"

if [[ ! -f "$LOCAL_PROFILE" ]]; then
  echo "ملف ios/LocalProfile.json المحلي غير موجود. أنشئه من القيم الخاصة بهذا الجهاز أولاً." >&2
  exit 2
fi

TEAM_ID="${DEVELOPMENT_TEAM:-}"
if [[ -z "$TEAM_ID" ]]; then
  TEAM_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F '[()]' '/Apple Development:/ {print $(NF-1); exit}')"
fi
if [[ ! "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "ما لكيت Apple Development identity صالحة. افتح Xcode > Settings > Accounts وتأكد من Personal Team والشهادة." >&2
  exit 3
fi

DEVICE_ID="${DEVICE_ID:-$(xcrun devicectl list devices | awk '/iPhone 13 Pro Max/ && /physical/ {print $3; exit}')}"
if [[ -z "$DEVICE_ID" ]]; then
  echo "iPhone 13 Pro Max مو ظاهر في devicectl. وصّله وافتحه وثبّت الثقة بهذا الماك." >&2
  exit 4
fi

PROFILE_B64="$(base64 -i "$LOCAL_PROFILE" | tr -d '\n')"
ENV_JSON="$(python3 -c 'import json,sys; print(json.dumps({"ZKCLOCK_LOCAL_PROFILE_B64":sys.argv[1]}))' "$PROFILE_B64")"
mkdir -p "$DERIVED_DATA"
BUILD_LOG="$DERIVED_DATA/xcodebuild-private.log"

echo "بناء ZK Clock لـ iPhone 13 Pro Max بالتوقيع التلقائي..."
if ! xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Debug \
  -destination "platform=iOS,id=$DEVICE_ID" \
  -derivedDataPath "$DERIVED_DATA" \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM_ID" \
  CODE_SIGN_STYLE=Automatic \
  build >"$BUILD_LOG" 2>&1; then
  echo "فشل البناء. السجل المحلي محفوظ داخل ios/.build/device-install/ وما ينرفع إلى Git." >&2
  exit 5
fi

APP_PATH="$DERIVED_DATA/Build/Products/Debug-iphoneos/ZKClock.app"
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH" >/dev/null
xcrun devicectl device process launch --device "$DEVICE_ID" \
  --environment-variables "$ENV_JSON" "$BUNDLE_ID" >/dev/null
echo "تم البناء والتثبيت والتشغيل. إعداد الجهاز يُحفظ محلياً أول مرة، وتبقى بيانات التطبيق عند التحديث بنفس Bundle ID والتوقيع." 
