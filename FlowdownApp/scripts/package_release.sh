#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DIST_DIR="${APP_ROOT}/dist"
BUILD_DIR="${APP_ROOT}/build-release"
APP_NAME="Flowdown"

cd "${APP_ROOT}"

echo "==> Generating Xcode project via XcodeGen"
xcodegen generate

echo "==> Building Release ${APP_NAME}.app"
xcodebuild \
  -project Flowdown.xcodeproj \
  -scheme Flowdown \
  -configuration Release \
  -derivedDataPath "${BUILD_DIR}" \
  -destination 'platform=macOS' \
  build

APP_BUNDLE="${BUILD_DIR}/Build/Products/Release/${APP_NAME}.app"
if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "error: Release app bundle not found at ${APP_BUNDLE}" >&2
  exit 1
fi

ARIA2_BIN="${APP_BUNDLE}/Contents/Helpers/aria2c"
if [[ -x "${ARIA2_BIN}" ]]; then
  echo "==> Verifying self-contained aria2c dependencies"
  otool -L "${ARIA2_BIN}"
  if otool -L "${ARIA2_BIN}" | grep -qE '(/opt/homebrew|/usr/local)'; then
    echo "error: bundled aria2c still links to /opt/homebrew or /usr/local" >&2
    exit 1
  fi
  "${ARIA2_BIN}" --version | head -n 1
fi

# Optional Developer ID signing + notarization
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "==> Signing with Developer ID: ${DEVELOPER_ID}"
  if compgen -G "${APP_BUNDLE}/Contents/Frameworks/*.dylib" > /dev/null; then
    for dylib in "${APP_BUNDLE}/Contents/Frameworks/"*.dylib; do
      codesign --force --options runtime --timestamp --sign "${DEVELOPER_ID}" "${dylib}"
    done
  fi
  if [[ -x "${ARIA2_BIN}" ]]; then
    codesign --force --options runtime --timestamp --sign "${DEVELOPER_ID}" "${ARIA2_BIN}"
  fi
  codesign --force --deep --options runtime --timestamp --sign "${DEVELOPER_ID}" "${APP_BUNDLE}"
  codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"
else
  echo "==> DEVELOPER_ID not set: using local ad-hoc signature (set DEVELOPER_ID & NOTARY_PROFILE for distribution)."
fi

mkdir -p "${DIST_DIR}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo '1.0.0')"
DMG_PATH="${DIST_DIR}/${APP_NAME}-${VERSION}-macOS.dmg"
rm -f "${DMG_PATH}"

STAGING_DMG_DIR="$(mktemp -d)"
trap 'rm -rf "${STAGING_DMG_DIR}"' EXIT
cp -R "${APP_BUNDLE}" "${STAGING_DMG_DIR}/"
ln -s /Applications "${STAGING_DMG_DIR}/Applications"

echo "==> Creating DMG at ${DMG_PATH}"
hdiutil create \
  -volname "${APP_NAME}" \
  -srcfolder "${STAGING_DMG_DIR}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

if [[ -n "${DEVELOPER_ID:-}" ]]; then
  codesign --force --timestamp --sign "${DEVELOPER_ID}" "${DMG_PATH}"
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    echo "==> Submitting DMG for Apple notarization (profile: ${NOTARY_PROFILE})"
    xcrun notarytool submit "${DMG_PATH}" --keychain-profile "${NOTARY_PROFILE}" --wait
    xcrun stapler staple "${DMG_PATH}"
  fi
fi

echo "==> Release artifact SHA-256:"
shasum -a 256 "${DMG_PATH}"
