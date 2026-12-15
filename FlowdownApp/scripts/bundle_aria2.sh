#!/usr/bin/env bash
set -euo pipefail

APP_PATH="${1:-${BUILT_PRODUCTS_DIR:-}/${WRAPPER_NAME:-}}"
if [[ -z "${APP_PATH}" || "${APP_PATH}" == "/" ]]; then
  echo "Usage: $0 /path/to/Flowdown.app" >&2
  exit 1
fi

SIGN_IDENTITY="${CODE_SIGN_IDENTITY:--}"
HELPERS_DIR="${APP_PATH}/Contents/Helpers"
FRAMEWORKS_DIR="${APP_PATH}/Contents/Frameworks"

# Locate local aria2c binary
ARIA2_SRC=""
for candidate in "/opt/homebrew/bin/aria2c" "/usr/local/bin/aria2c" "$(command -v aria2c 2>/dev/null || true)"; do
  if [[ -n "${candidate}" && -x "${candidate}" ]]; then
    ARIA2_SRC="${candidate}"
    break
  fi
done

if [[ -z "${ARIA2_SRC}" ]]; then
  echo "warning: aria2c not found on host; skipping self-contained bundling (CI/test-only mode)."
  exit 0
fi

mkdir -p "${HELPERS_DIR}" "${FRAMEWORKS_DIR}"
TARGET_ARIA2="${HELPERS_DIR}/aria2c"
cp -fL "${ARIA2_SRC}" "${TARGET_ARIA2}"
chmod 755 "${TARGET_ARIA2}"

list_non_system_deps() {
  local binary="$1"
  otool -L "${binary}" | tail -n +2 | awk '{print $1}' | while IFS= read -r dep; do
    case "${dep}" in
      ""|/usr/lib/*|/System/Library/*|@executable_path/*|@loader_path/*)
        continue
        ;;
      *)
        echo "${dep}"
        ;;
    esac
  done
}

resolve_dep_path() {
  local dep="$1"
  local parent_bin="$2"
  if [[ -f "${dep}" ]]; then
    echo "${dep}"
    return 0
  fi
  if [[ "${dep}" == @rpath/* ]]; then
    local rel="${dep#@rpath/}"
    local parent_dir
    parent_dir="$(dirname "${parent_bin}")"
    for search_dir in "${parent_dir}" "/opt/homebrew/lib" "/usr/local/lib"; do
      if [[ -f "${search_dir}/${rel}" ]]; then
        echo "${search_dir}/${rel}"
        return 0
      fi
    done
  fi
  return 1
}

# Breadth-first copy & rewrite of all transitive non-system dylibs
PROCESSED_FILE="$(mktemp)"
QUEUE_FILE="$(mktemp)"
trap 'rm -f "${PROCESSED_FILE}" "${QUEUE_FILE}"' EXIT

process_binary() {
  local bin_path="$1"
  local ref_prefix="$2" # "@executable_path/../Frameworks" for aria2c, "@loader_path" for dylibs
  local orig_src="$3"

  while IFS= read -r dep; do
    [[ -z "${dep}" ]] && continue
    local dep_base
    dep_base="$(basename "${dep}")"

    # Skip self-reference
    if [[ "${dep_base}" == "$(basename "${bin_path}")" && "${ref_prefix}" == "@loader_path" ]]; then
      continue
    fi

    local resolved=""
    if ! resolved="$(resolve_dep_path "${dep}" "${orig_src}")"; then
      echo "error: unable to resolve dependency '${dep}' referenced by '${bin_path}'" >&2
      exit 1
    fi

    local dest_dylib="${FRAMEWORKS_DIR}/${dep_base}"
    if ! grep -Fxq "${dep_base}" "${PROCESSED_FILE}"; then
      cp -fL "${resolved}" "${dest_dylib}"
      chmod 755 "${dest_dylib}"
      install_name_tool -id "@loader_path/${dep_base}" "${dest_dylib}"
      echo "${dep_base}" >> "${PROCESSED_FILE}"
      echo "${dest_dylib}|${resolved}" >> "${QUEUE_FILE}"
    fi

    install_name_tool -change "${dep}" "${ref_prefix}/${dep_base}" "${bin_path}"
  done < <(list_non_system_deps "${bin_path}")
}

process_binary "${TARGET_ARIA2}" "@executable_path/../Frameworks" "${ARIA2_SRC}"

line_idx=1
while true; do
  entry="$(sed -n "${line_idx}p" "${QUEUE_FILE}" || true)"
  [[ -z "${entry}" ]] && break
  dylib_dest="${entry%%|*}"
  dylib_orig="${entry#*|}"
  process_binary "${dylib_dest}" "@loader_path" "${dylib_orig}"
  line_idx=$((line_idx + 1))
done

# Re-sign all bundled dylibs and aria2c
if compgen -G "${FRAMEWORKS_DIR}/*.dylib" > /dev/null; then
  for dylib in "${FRAMEWORKS_DIR}"/*.dylib; do
    codesign --force --sign "${SIGN_IDENTITY}" "${dylib}"
  done
fi
codesign --force --sign "${SIGN_IDENTITY}" "${TARGET_ARIA2}"

# Strictly verify zero /opt/homebrew or /usr/local references remain
verify_clean() {
  local target="$1"
  local leaked
  leaked="$(otool -L "${target}" | grep -E '(/opt/homebrew|/usr/local)' || true)"
  if [[ -n "${leaked}" ]]; then
    echo "error: external Homebrew/local dependency still present in ${target}:" >&2
    echo "${leaked}" >&2
    exit 1
  fi
}

verify_clean "${TARGET_ARIA2}"
if compgen -G "${FRAMEWORKS_DIR}/*.dylib" > /dev/null; then
  for dylib in "${FRAMEWORKS_DIR}"/*.dylib; do
    verify_clean "${dylib}"
  done
fi

echo "Bundled self-contained aria2c into ${TARGET_ARIA2} (verified zero external Homebrew dependencies)."
