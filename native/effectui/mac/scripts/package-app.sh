#!/usr/bin/env bash
# Copyright (C) 2026 tommy0103 and contributors.
# SPDX-License-Identifier: AGPL-3.0-only

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAC_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
SCRATCH_PATH="${SWIFTPM_SCRATCH_PATH:-${MAC_DIR}/dist/.build}"
OUT_DIR="${OBELISK_MAC_OUT_DIR:-${MAC_DIR}/dist}"
APP_DIR="${OUT_DIR}/ObeliskMac.app"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "package-app.sh requires macOS (Darwin)." >&2
  exit 1
fi

swift build \
  --package-path "${MAC_DIR}" \
  --scratch-path "${SCRATCH_PATH}" \
  -c release \
  --product ObeliskMac

BIN_DIR="$(swift build \
  --package-path "${MAC_DIR}" \
  --scratch-path "${SCRATCH_PATH}" \
  -c release \
  --show-bin-path)"

rm -rf "${APP_DIR}"
mkdir -p "${APP_DIR}/Contents/MacOS" "${APP_DIR}/Contents/Resources/Resources"

cp "${BIN_DIR}/ObeliskMac" "${APP_DIR}/Contents/MacOS/ObeliskMac"
chmod 755 "${APP_DIR}/Contents/MacOS/ObeliskMac"

# Copy SwiftPM resource bundles and direct fallback resources into Contents/Resources
# so the packaged .app resolves App.window.json & App.jsbundle from any install path.
shopt -s nullglob
for bundle in "${BIN_DIR}"/*.bundle; do
  cp -R "${bundle}" "${APP_DIR}/Contents/Resources/"
done
shopt -u nullglob

cp "${MAC_DIR}/Sources/ObeliskMac/Resources/App.window.json" \
   "${APP_DIR}/Contents/Resources/Resources/App.window.json"
cp "${MAC_DIR}/Sources/ObeliskMac/Resources/App.jsbundle" \
   "${APP_DIR}/Contents/Resources/Resources/App.jsbundle"

cat > "${APP_DIR}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Obelisk</string>
  <key>CFBundleExecutable</key>
  <string>ObeliskMac</string>
  <key>CFBundleIdentifier</key>
  <string>com.obelisk.effectui.mac</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Obelisk</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.1.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>15.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
</dict>
</plist>
PLIST

if command -v codesign >/dev/null 2>&1; then
  codesign --force --deep --sign - "${APP_DIR}"
fi

# Verify the packaged .app executable loads its bundled resources and boots ObeliskSQLiteActor.
SMOKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/obelisk-mac-smoke.XXXXXX")"
trap 'rm -rf "${SMOKE_HOME}"' EXIT
HOME="${SMOKE_HOME}" OBELISK_HOME="${SMOKE_HOME}/.obelisk" \
  "${APP_DIR}/Contents/MacOS/ObeliskMac" --verify-smoke

echo "Packaged and verified: ${APP_DIR}"
