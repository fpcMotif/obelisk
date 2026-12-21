#!/usr/bin/env bash
# Copyright (C) 2026 tommy0103 and contributors.
# SPDX-License-Identifier: AGPL-3.0-only

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"

MODE="release"
if [[ $# -gt 1 ]]; then
  echo "Usage: bash scripts/build.sh [--dev | --coverage]" >&2
  exit 1
fi
if [[ $# -eq 1 ]]; then
  case "$1" in
    --dev)
      MODE="dev"
      ;;
    --coverage)
      MODE="coverage"
      ;;
    *)
      echo "Unknown option '$1'. Usage: bash scripts/build.sh [--dev | --coverage]" >&2
      exit 1
      ;;
  esac
fi

EXPECTED_SCRIPTC_VERSION="$(
  node -p "JSON.parse(require('node:fs').readFileSync(process.argv[1], 'utf8')).devDependencies.scriptc" \
    "${ROOT_DIR}/package.json"
)"

SCRIPTC_BIN="${ROOT_DIR}/node_modules/.bin/scriptc"
if [[ ! -x "${SCRIPTC_BIN}" ]]; then
  echo "[obelisk-scriptc] Installing pinned scriptc@${EXPECTED_SCRIPTC_VERSION}..." >&2
  npm --prefix "${ROOT_DIR}" ci
fi

if [[ ! -x "${SCRIPTC_BIN}" ]]; then
  echo "Error: ${SCRIPTC_BIN} not found after npm ci." >&2
  exit 1
fi

ACTUAL_SCRIPTC_VERSION="$("${SCRIPTC_BIN}" --version | tr -d '[:space:]')"
ACTUAL_SCRIPTC_VERSION="${ACTUAL_SCRIPTC_VERSION#scriptc}"
if [[ "${ACTUAL_SCRIPTC_VERSION}" != "${EXPECTED_SCRIPTC_VERSION}" ]]; then
  echo "Error: pinned scriptc version mismatch (expected '${EXPECTED_SCRIPTC_VERSION}', got '${ACTUAL_SCRIPTC_VERSION}')." >&2
  exit 1
fi

DIST_DIR="${ROOT_DIR}/dist"
mkdir -p "${DIST_DIR}"

UNAME_S="$(uname -s)"
CC_BIN="${CC:-clang}"

case "${UNAME_S}" in
  Darwin)
    "${CC_BIN}" -O3 -std=c11 -mmacosx-version-min=14.0 -Wall -Wextra -c \
      "${ROOT_DIR}/c/sqlite_shim.c" -o "${DIST_DIR}/sqlite_shim.o"
    "${CC_BIN}" -O3 -mmacosx-version-min=14.0 -fobjc-arc -Wall -Wextra -c \
      "${ROOT_DIR}/c/macos_appkit.m" -o "${DIST_DIR}/platform.o"
    rm -f "${DIST_DIR}/libobelisk_shim.a"
    ar rcs "${DIST_DIR}/libobelisk_shim.a" "${DIST_DIR}/sqlite_shim.o" "${DIST_DIR}/platform.o"
    FFI_MANIFEST="${ROOT_DIR}/ffi.json"
    ;;
  Linux)
    "${CC_BIN}" -O3 -std=c11 -Wall -Wextra -c \
      "${ROOT_DIR}/c/sqlite_shim.c" -o "${DIST_DIR}/sqlite_shim.o"
    "${CC_BIN}" -O3 -std=c11 -Wall -Wextra -c \
      "${ROOT_DIR}/c/linux_headless.c" -o "${DIST_DIR}/platform.o"
    rm -f "${DIST_DIR}/libobelisk_shim.a"
    ar rcs "${DIST_DIR}/libobelisk_shim.a" "${DIST_DIR}/sqlite_shim.o" "${DIST_DIR}/platform.o"
    node -e '
      const fs = require("node:fs");
      const manifest = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
      manifest.libraries = ["./libobelisk_shim.a"];
      manifest.system_libraries = ["sqlite3"];
      delete manifest.frameworks;
      fs.writeFileSync(process.argv[2], JSON.stringify(manifest, null, 2) + "\n", "utf8");
    ' "${ROOT_DIR}/ffi.json" "${DIST_DIR}/ffi.linux.json"
    FFI_MANIFEST="${DIST_DIR}/ffi.linux.json"
    ;;
  *)
    echo "Error: unsupported platform '${UNAME_S}' (expected Darwin or Linux)." >&2
    exit 1
    ;;
esac

if [[ "${MODE}" == "coverage" ]]; then
  (
    cd "${ROOT_DIR}"
    "${SCRIPTC_BIN}" coverage src/main.ts --ffi "${FFI_MANIFEST}"
  )
  exit 0
fi

if [[ "${MODE}" == "dev" ]]; then
  (
    cd "${ROOT_DIR}"
    "${SCRIPTC_BIN}" build src/main.ts \
      --ffi "${FFI_MANIFEST}" \
      --optimization=dev \
      --debug=line-tables \
      --no-keep-llvm \
      -o "${DIST_DIR}/obelisk-scriptc"
  )
else
  (
    cd "${ROOT_DIR}"
    "${SCRIPTC_BIN}" build src/main.ts \
      --ffi "${FFI_MANIFEST}" \
      --optimization=release \
      --strip \
      --no-keep-llvm \
      -o "${DIST_DIR}/obelisk-scriptc"
  )
fi

if [[ "${UNAME_S}" == "Darwin" ]]; then
  APP_BUNDLE_DIR="${DIST_DIR}/Obelisk.app/Contents"
  mkdir -p "${APP_BUNDLE_DIR}/MacOS"
  cat > "${APP_BUNDLE_DIR}/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>
  <string>Obelisk</string>
  <key>CFBundleDisplayName</key>
  <string>Obelisk</string>
  <key>CFBundleIdentifier</key>
  <string>dev.obelisk.native-scriptc</string>
  <key>CFBundleVersion</key>
  <string>0.1.0</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleExecutable</key>
  <string>obelisk-scriptc</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST
  cp "${DIST_DIR}/obelisk-scriptc" "${APP_BUNDLE_DIR}/MacOS/obelisk-scriptc"
  chmod +x "${APP_BUNDLE_DIR}/MacOS/obelisk-scriptc"
fi
