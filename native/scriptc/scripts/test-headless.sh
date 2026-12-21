#!/usr/bin/env bash
# Copyright (C) 2026 tommy0103 and contributors.
# SPDX-License-Identifier: AGPL-3.0-only

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTC_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
REPO_ROOT="$(cd "${SCRIPTC_DIR}/.." && cd .. && pwd)"
BIN_PATH="${SCRIPTC_DIR}/dist/obelisk-scriptc"

NEEDS_BUILD=0
if [[ ! -x "${BIN_PATH}" ]]; then
  NEEDS_BUILD=1
elif [[ -n "$(
  find \
    "${SCRIPTC_DIR}/src" \
    "${SCRIPTC_DIR}/c" \
    "${SCRIPTC_DIR}/ffi.json" \
    "${SCRIPTC_DIR}/package.json" \
    "${SCRIPTC_DIR}/scripts/build.sh" \
    -newer "${BIN_PATH}" \
    -print -quit
)" ]]; then
  NEEDS_BUILD=1
fi

if [[ "${NEEDS_BUILD}" -eq 1 ]]; then
  bash "${SCRIPTC_DIR}/scripts/build.sh"
fi

cd "${REPO_ROOT}"
exec node --experimental-test-module-mocks --test "${REPO_ROOT}/tests/native-scriptc.test.mjs" "$@"
