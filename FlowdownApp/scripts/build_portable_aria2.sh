#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ARIA2_VERSION="1.37.0"
MINOS="15.0"

SRC_ROOT="${APP_ROOT}/build/aria2-src"
VENDOR_DIR="${APP_ROOT}/build/vendor"
OUT_BIN="${VENDOR_DIR}/aria2c"
TARBALL="${SRC_ROOT}/aria2-${ARIA2_VERSION}.tar.xz"
SRC_DIR="${SRC_ROOT}/aria2-${ARIA2_VERSION}"
DOWNLOAD_URL="https://github.com/aria2/aria2/releases/download/release-${ARIA2_VERSION}/aria2-${ARIA2_VERSION}.tar.xz"

mkdir -p "${SRC_ROOT}" "${VENDOR_DIR}"

if [[ ! -f "${TARBALL}" ]]; then
  echo "==> Downloading aria2 ${ARIA2_VERSION} source tarball"
  curl -fL --retry 3 --retry-delay 2 -o "${TARBALL}.tmp" "${DOWNLOAD_URL}"
  mv "${TARBALL}.tmp" "${TARBALL}"
fi

rm -rf "${SRC_DIR}"
echo "==> Extracting aria2-${ARIA2_VERSION}.tar.xz"
tar -xf "${TARBALL}" -C "${SRC_ROOT}"

SDKROOT="$(xcrun --show-sdk-path)"
echo "==> Configuring portable aria2c (arm64, minos=${MINOS}, SDK=${SDKROOT})"

cd "${SRC_DIR}"

# Isolate completely from /opt/homebrew and /usr/local so only Apple system libraries are linked.
export MACOSX_DEPLOYMENT_TARGET="${MINOS}"
export SDKROOT
export CC="$(xcrun --find clang)"
export CXX="$(xcrun --find clang++)"
export CPPFLAGS="-isysroot ${SDKROOT}"
export CFLAGS="-arch arm64 -mmacosx-version-min=${MINOS} -O2 -isysroot ${SDKROOT}"
export CXXFLAGS="-arch arm64 -mmacosx-version-min=${MINOS} -O2 -isysroot ${SDKROOT}"
export LDFLAGS="-arch arm64 -mmacosx-version-min=${MINOS} -isysroot ${SDKROOT}"
export PKG_CONFIG_PATH=""
export PKG_CONFIG_LIBDIR="/usr/lib/pkgconfig"
export LIBXML2_CFLAGS="-I${SDKROOT}/usr/include/libxml2"
export LIBXML2_LIBS="-lxml2"
export SQLITE3_CFLAGS="-I${SDKROOT}/usr/include"
export SQLITE3_LIBS="-lsqlite3"
export ZLIB_CFLAGS="-I${SDKROOT}/usr/include"
export ZLIB_LIBS="-lz"

./configure \
  --host=arm64-apple-darwin \
  --with-appletls \
  --without-openssl \
  --without-gnutls \
  --without-libssh2 \
  --without-libcares \
  --without-libgmp \
  --without-libnettle \
  --without-libgcrypt \
  --without-libexpat \
  --with-libxml2 \
  --with-sqlite3 \
  --disable-nls \
  --quiet

echo "==> Building aria2c with $(sysctl -n hw.ncpu) cores"
make -j"$(sysctl -n hw.ncpu)" -s

cp -f "${SRC_DIR}/src/aria2c" "${OUT_BIN}"
chmod 755 "${OUT_BIN}"
strip -x "${OUT_BIN}" || true
codesign --force --sign - "${OUT_BIN}"

echo "==> Verifying portable aria2c minos and linked libraries"
BUILT_MINOS="$(otool -l "${OUT_BIN}" | awk '/minos / {print $2; exit}')"
echo "minos: ${BUILT_MINOS}"
if [[ "${BUILT_MINOS}" != "${MINOS}" ]]; then
  echo "error: expected minos ${MINOS}, got '${BUILT_MINOS}'" >&2
  exit 1
fi

otool -L "${OUT_BIN}"
NON_SYS="$(otool -L "${OUT_BIN}" | tail -n +2 | awk '{print $1}' | grep -Ev '^(/System/Library/|/usr/lib/)' || true)"
if [[ -n "${NON_SYS}" ]]; then
  echo "error: portable aria2c unexpectedly links to non-system libraries:" >&2
  echo "${NON_SYS}" >&2
  exit 1
fi

"${OUT_BIN}" --version | head -n 2
echo "==> Portable aria2c ready at ${OUT_BIN}"
