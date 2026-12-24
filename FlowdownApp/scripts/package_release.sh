#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
RELEASE_DIR="${APP_ROOT}/build/release"
BUILD_DIR="${APP_ROOT}/build/release-derived"
VENDOR_ARIA2="${APP_ROOT}/build/vendor/aria2c"
APP_NAME="Flowdown"

cd "${APP_ROOT}"

# Ensure portable minos=15.0 aria2c exists before building Release
if [[ ! -x "${VENDOR_ARIA2}" ]]; then
  echo "==> Portable aria2c not found at ${VENDOR_ARIA2}; building from source"
  "${SCRIPT_DIR}/build_portable_aria2.sh"
fi

export ARIA2C_BIN="${VENDOR_ARIA2}"
export REQUIRE_PORTABLE_MINOS=1

echo "==> Generating Xcode project via XcodeGen"
xcodegen generate

echo "==> Building Release ${APP_NAME}.app"
xcodebuild \
  -project Flowdown.xcodeproj \
  -scheme Flowdown \
  -configuration Release \
  -derivedDataPath "${BUILD_DIR}" \
  -destination 'platform=macOS,arch=arm64' \
  ARIA2C_BIN="${VENDOR_ARIA2}" \
  REQUIRE_PORTABLE_MINOS=1 \
  build

APP_BUNDLE="${BUILD_DIR}/Build/Products/Release/${APP_NAME}.app"
if [[ ! -d "${APP_BUNDLE}" ]]; then
  echo "error: Release app bundle not found at ${APP_BUNDLE}" >&2
  exit 1
fi

ARIA2_BIN="${APP_BUNDLE}/Contents/Helpers/aria2c"
if [[ ! -x "${ARIA2_BIN}" ]]; then
  echo "error: Bundled aria2c not found at ${ARIA2_BIN}" >&2
  exit 1
fi

echo "==> Verifying Release aria2c minos and dependencies"
otool -l "${ARIA2_BIN}" | grep -A 3 LC_BUILD_VERSION || true
otool -L "${ARIA2_BIN}"
if otool -L "${ARIA2_BIN}" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/System/Library/|/usr/lib/)' | grep -q .; then
  echo "error: Release aria2c links to non-system libraries" >&2
  exit 1
fi
"${ARIA2_BIN}" --version | head -n 1

# Optional Developer ID signing + notarization
if [[ -n "${DEVELOPER_ID:-}" ]]; then
  echo "==> Signing with Developer ID: ${DEVELOPER_ID}"
  if compgen -G "${APP_BUNDLE}/Contents/Frameworks/*.dylib" > /dev/null; then
    for dylib in "${APP_BUNDLE}/Contents/Frameworks/"*.dylib; do
      codesign --force --options runtime --timestamp --sign "${DEVELOPER_ID}" "${dylib}"
    done
  fi
  codesign --force --options runtime --timestamp --sign "${DEVELOPER_ID}" "${ARIA2_BIN}"
  codesign --force --deep --options runtime --timestamp --sign "${DEVELOPER_ID}" "${APP_BUNDLE}"
  codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"
else
  echo "==> DEVELOPER_ID not set: using local ad-hoc signature (set DEVELOPER_ID & NOTARY_PROFILE for distribution)."
fi

mkdir -p "${RELEASE_DIR}"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_BUNDLE}/Contents/Info.plist" 2>/dev/null || echo '1.0.0')"
DMG_PATH="${RELEASE_DIR}/${APP_NAME}-${VERSION}-macOS.dmg"
SHA_PATH="${DMG_PATH}.sha256"
rm -f "${DMG_PATH}" "${SHA_PATH}"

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
(cd "${RELEASE_DIR}" && shasum -a 256 "$(basename "${DMG_PATH}")" | tee "$(basename "${SHA_PATH}")")
