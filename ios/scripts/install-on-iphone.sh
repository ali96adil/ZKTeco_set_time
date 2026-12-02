#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PROJECT="$ROOT/ios/ZKClock.xcodeproj"
SCHEME="ZKClock"
BUNDLE_ID="com.aliadil.zkclock"
LOCAL_PROFILE="$ROOT/ios/LocalProfile.json"
DERIVED_DATA="$ROOT/ios/.build/device-install"

# Honor the locally selected Xcode project team first. A stale certificate in
# Keychain can belong to a different team and must not override this setting.
TEAM_ID="${DEVELOPMENT_TEAM:-}"
if [[ -z "$TEAM_ID" ]]; then
  TEAM_ID="$(python3 - "$PROJECT/project.pbxproj" <<'PYTEAM'
import re, sys
from pathlib import Path
teams = set(re.findall(r'DEVELOPMENT_TEAM\s*=\s*([A-Z0-9]+)', Path(sys.argv[1]).read_text()))
print(next(iter(teams)) if len(teams) == 1 else '')
PYTEAM
)"
fi
if [[ -z "$TEAM_ID" ]]; then
  TEAM_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F '[()]' '/Apple Development:/ {print $(NF-1); exit}')"
fi
if [[ ! "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]]; then
  echo "ما لكيت Apple Development Team واضحة. اختَر Personal Team في Xcode > Signing & Capabilities." >&2
  exit 3
fi

DEVICE_ID="${DEVICE_ID:-$(xcrun devicectl list devices | awk '/iPhone 13 Pro Max/ && /physical/ {print $3; exit}')}"
if [[ -z "$DEVICE_ID" ]]; then
  echo "iPhone 13 Pro Max مو ظاهر في devicectl. وصّله وافتحه وثبّت الثقة بهذا الماك." >&2
  exit 4
fi

APP_LIST="$(xcrun devicectl device info apps --device "$DEVICE_ID")"
APP_INSTALLED=0
if grep -Fq "$BUNDLE_ID" <<<"$APP_LIST"; then APP_INSTALLED=1; fi

# An upgrade must launch without bootstrap data so the installed app's
# UserDefaults and Keychain remain authoritative. Bootstrap only a first install.
ENV_JSON=""
if [[ "$APP_INSTALLED" -eq 0 && -f "$LOCAL_PROFILE" ]]; then
  PROFILE_B64="$(base64 -i "$LOCAL_PROFILE" | tr -d '\n')"
  ENV_JSON="$(python3 -c 'import json,sys; print(json.dumps({"ZKCLOCK_LOCAL_PROFILE_B64":sys.argv[1]}))' "$PROFILE_B64")"
fi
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
if [[ -n "$ENV_JSON" ]]; then
  xcrun devicectl device process launch --device "$DEVICE_ID" \
    --environment-variables "$ENV_JSON" "$BUNDLE_ID" >/dev/null
  echo "تم التثبيت الأولي وتهيئة الملف المحلي."
else
  xcrun devicectl device process launch --device "$DEVICE_ID" "$BUNDLE_ID" >/dev/null
  echo "تم التحديث والتشغيل بدون إعادة حقن الإعدادات؛ بيانات التطبيق وKeychain محفوظة."
fi
