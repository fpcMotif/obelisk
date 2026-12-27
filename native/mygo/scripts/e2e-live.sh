#!/usr/bin/env bash
# Copyright (C) 2026 tommy0103 and contributors.
# SPDX-License-Identifier: AGPL-3.0-only
#
# Live end-to-end verification for the compiled CGO_ENABLED=0 Obelisk binaries:
#   1. Drives the real native GUI (obelisk-mygo-e2e) via MyGo's automation socket
#      (under Xvfb on Linux, or native WindowServer on macOS).
#   2. Measures real OS idle memory (VmRSS/VmHWM on Linux; footprint/RSS on macOS)
#      and idle CPU on the stripped Release binary (obelisk-mygo).
#   3. Drives the real Release Bubble Tea TUI (obelisk-tui) inside a live PTY.
#
# Environment variables:
#   E2E_IDLE_SECONDS     Idle sampling window for the Release GUI binary (default: 5)
#   E2E_BENCH_RUNS       Number of --bench-startup runs for median latency (default: 5)
#   E2E_SCREENSHOT_DIR   Optional directory to save live PNG screenshots
#   E2E_RELEASE_BIN      Optional override for the Release GUI binary (e.g. Obelisk.app/Contents/MacOS/Obelisk)
#   E2E_SUMMARY_FILE     Optional markdown file to append a scorecard summary to (e.g. $GITHUB_STEP_SUMMARY)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -x "$HOME/.local/go/bin/go" ]]; then
  export PATH="$HOME/.local/go/bin:$PATH"
fi

export CGO_ENABLED=0
OS="$(uname -s)"
IDLE_SECONDS="${E2E_IDLE_SECONDS:-5}"
BENCH_RUNS="${E2E_BENCH_RUNS:-5}"
SCREENSHOT_DIR="${E2E_SCREENSHOT_DIR:-}"
SUMMARY_FILE="${E2E_SUMMARY_FILE:-}"

mkdir -p bin
if [[ -n "$SCREENSHOT_DIR" ]]; then
  mkdir -p "$SCREENSHOT_DIR"
fi

TMP_DIR="$(mktemp -d)"
XVFB_PID=""
APP_PID=""
REL_PID=""
cleanup() {
  for pid in "$APP_PID" "$REL_PID" "$XVFB_PID"; do
    if [[ -n "$pid" ]]; then
      kill "$pid" 2>/dev/null || true
      wait "$pid" 2>/dev/null || true
    fi
  done
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

echo "==> [1/5] Building CGO_ENABLED=0 binaries (release + e2e automation + TUI)"
go build -trimpath -tags mygo_noinspector -ldflags "-s -w" -o bin/obelisk-mygo ./cmd/obelisk-mygo
go build -trimpath -tags e2e -o bin/obelisk-mygo-e2e ./cmd/obelisk-mygo
go build -trimpath -o bin/mygo-automation github.com/egoist/mygo/plugins/automation/cmd/mygo-automation
go build -trimpath -ldflags "-s -w" -o bin/obelisk-tui ./cmd/obelisk-tui

RELEASE_BIN="${E2E_RELEASE_BIN:-$ROOT_DIR/bin/obelisk-mygo}"

echo "==> [2/5] Seeding realistic multi-provider WAL fixture database"
DB_PATH="$(go run scripts/seed-fixture.go "$TMP_DIR")"
echo "    DB: $DB_PATH"

echo "==> [3/5] Running --bench-startup ($BENCH_RUNS runs, median)"
BENCH_LOG="$TMP_DIR/bench-startup.log"
for i in $(seq 1 "$BENCH_RUNS"); do
  "$RELEASE_BIN" --db "$DB_PATH" --bench-startup | tee -a "$BENCH_LOG"
done
MEDIAN_LAUNCH_MS="$(python3 - "$BENCH_LOG" <<'PY'
import re, statistics, sys
vals = []
with open(sys.argv[1]) as f:
    for line in f:
        m = re.search(r"launch_to_first_frame=([0-9.]+)ms", line)
        if m:
            vals.append(float(m.group(1)))
print(f"{statistics.median(vals):.2f}" if vals else "n/a")
PY
)"
MEDIAN_HEAP_MB="$(python3 - "$BENCH_LOG" <<'PY'
import re, statistics, sys
vals = []
with open(sys.argv[1]) as f:
    for line in f:
        m = re.search(r"heap_alloc=([0-9.]+)MB", line)
        if m:
            vals.append(float(m.group(1)))
print(f"{statistics.median(vals):.2f}" if vals else "n/a")
PY
)"
echo "    Median launch_to_first_frame: ${MEDIAN_LAUNCH_MS} ms (median Go heap_alloc: ${MEDIAN_HEAP_MB} MB)"

echo "==> [4/5] Live GUI E2E (mygo-automation + Release idle memory/CPU)"
if [[ "$OS" == "Linux" ]]; then
  DISPLAY_NUM=97
  Xvfb ":${DISPLAY_NUM}" -screen 0 1280x820x24 -nolisten tcp >/dev/null 2>&1 &
  XVFB_PID=$!
  sleep 0.5
  export DISPLAY=":${DISPLAY_NUM}"
  export GDK_BACKEND=x11
fi

SOCK="$TMP_DIR/obelisk.sock"
SESSION_NAME="obelisk-e2e-$$"
MYGO_AUTOMATION="$SOCK" ./bin/obelisk-mygo-e2e --db "$DB_PATH" >"$TMP_DIR/e2e.log" 2>&1 &
APP_PID=$!

for _ in $(seq 1 60); do
  [[ -S "$SOCK" ]] && break
  if ! kill -0 "$APP_PID" 2>/dev/null; then
    echo "obelisk-mygo-e2e exited before opening automation socket:" >&2
    cat "$TMP_DIR/e2e.log" >&2
    exit 1
  fi
  sleep 0.1
done
if [[ ! -S "$SOCK" ]]; then
  echo "Timed out waiting for MYGO_AUTOMATION socket $SOCK" >&2
  cat "$TMP_DIR/e2e.log" >&2
  exit 1
fi

./bin/mygo-automation open --session "$SESSION_NAME" --socket "$SOCK"
SNAP="$(./bin/mygo-automation snapshot --session "$SESSION_NAME" -i)"
grep -Fq "Implement WAL read-only viewer" <<< "$SNAP"
grep -Fq "Port session-detail seam to Go" <<< "$SNAP"

SEARCH_REF="$(echo "$SNAP" | awk '/"Search sessions"/{print $1; exit}')"
MEM_REF="$(echo "$SNAP" | awk '/"Memories /{print $1; exit}')"
SET_REF="$(echo "$SNAP" | awk '/"Settings"/{print $1; exit}')"
if [[ -z "$SEARCH_REF" || -z "$MEM_REF" || -z "$SET_REF" ]]; then
  echo "Failed to resolve automation refs from snapshot:" >&2
  echo "$SNAP" >&2
  exit 1
fi

if [[ -n "$SCREENSHOT_DIR" ]]; then
  ./bin/mygo-automation screenshot --session "$SESSION_NAME" "$SCREENSHOT_DIR/sessions.png"
fi

# FTS5 search -> narrow to 1 session -> clear back to 4
assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if ! grep -Fq -- "$needle" <<< "$haystack"; then
    echo "E2E assertion failed ($label): expected to find $needle in:" >&2
    echo "$haystack" >&2
    exit 1
  fi
}

OUT="$(./bin/mygo-automation fill --session "$SESSION_NAME" "$SEARCH_REF" "WAL" --settle)"
assert_contains "$OUT" '"1 session"' "FTS5 search WAL"
OUT="$(./bin/mygo-automation fill --session "$SESSION_NAME" "$SEARCH_REF" "" --settle)"
assert_contains "$OUT" '"4 sessions"' "clear FTS5 search"

# Subagent drilldown
OUT="$(./bin/mygo-automation press --session "$SESSION_NAME" key=sub-claude-01 --settle)"
assert_contains "$OUT" '"3 subagent messages"' "subagent drilldown"
if [[ -n "$SCREENSHOT_DIR" ]]; then
  ./bin/mygo-automation screenshot --session "$SESSION_NAME" "$SCREENSHOT_DIR/subagent.png"
fi

# Memories tab
OUT="$(./bin/mygo-automation press --session "$SESSION_NAME" "$MEM_REF" --settle)"
assert_contains "$OUT" '"3 active · 1 archived"' "memories tab"
if [[ -n "$SCREENSHOT_DIR" ]]; then
  ./bin/mygo-automation screenshot --session "$SESSION_NAME" "$SCREENSHOT_DIR/memories.png"
fi

# Settings tab
OUT="$(./bin/mygo-automation press --session "$SESSION_NAME" "$SET_REF" --settle)"
assert_contains "$OUT" '"Settings & Storage"' "settings tab"
if [[ -n "$SCREENSHOT_DIR" ]]; then
  ./bin/mygo-automation screenshot --session "$SESSION_NAME" "$SCREENSHOT_DIR/settings.png"
fi

./bin/mygo-automation close --session "$SESSION_NAME"
kill "$APP_PID" 2>/dev/null || true
wait "$APP_PID" 2>/dev/null || true
APP_PID=""
echo "    Live GUI automation walkthrough: PASS (Sessions, FTS5 search, Subagent drilldown, Memories, Settings)"

# Measure real OS idle memory & CPU on the stripped Release GUI binary
"$RELEASE_BIN" --db "$DB_PATH" >"$TMP_DIR/release.log" 2>&1 &
REL_PID=$!
sleep 2
if ! kill -0 "$REL_PID" 2>/dev/null; then
  echo "Release GUI binary exited early:" >&2
  cat "$TMP_DIR/release.log" >&2
  exit 1
fi

IDLE_MEM_REPORT=""
IDLE_CPU_REPORT=""
if [[ "$OS" == "Linux" ]]; then
  CPU1="$(awk '{print $14+$15}' "/proc/$REL_PID/stat")"
  sleep "$IDLE_SECONDS"
  CPU2="$(awk '{print $14+$15}' "/proc/$REL_PID/stat")"
  CLK="$(getconf CLK_TCK)"
  IDLE_CPU_REPORT="$(awk -v c1="$CPU1" -v c2="$CPU2" -v hz="$CLK" -v s="$IDLE_SECONDS" 'BEGIN { printf "%.2f%%", ((c2 - c1) / (s * hz)) * 100.0 }')"
  RSS_KB="$(awk '/^VmRSS:/{print $2}' "/proc/$REL_PID/status")"
  HWM_KB="$(awk '/^VmHWM:/{print $2}' "/proc/$REL_PID/status")"
  IDLE_MEM_REPORT="$(awk -v r="$RSS_KB" -v h="$HWM_KB" 'BEGIN { printf "%.2f MiB VmRSS (%.2f MiB VmHWM)", r/1024.0, h/1024.0 }')"
elif [[ "$OS" == "Darwin" ]]; then
  sleep "$IDLE_SECONDS"
  RSS_KB="$(ps -o rss= -p "$REL_PID" | tr -d ' ')"
  IDLE_CPU_REPORT="$(ps -o %cpu= -p "$REL_PID" | tr -d ' ')%"
  FOOTPRINT_OUT=""
  if command -v footprint >/dev/null 2>&1; then
    FOOTPRINT_OUT="$(footprint --pid "$REL_PID" 2>/dev/null | grep -iE 'phys_footprint|dirty|Summary' | head -n 5 || true)"
  fi
  RSS_MIB="$(awk -v r="${RSS_KB:-0}" 'BEGIN { printf "%.2f MiB RSS", r/1024.0 }')"
  if [[ -n "$FOOTPRINT_OUT" ]]; then
    FOOTPRINT_LINE="$(echo "$FOOTPRINT_OUT" | tr '\n' ' ' | sed 's/  */ /g')"
    IDLE_MEM_REPORT="${RSS_MIB} | ${FOOTPRINT_LINE}"
  else
    IDLE_MEM_REPORT="${RSS_MIB}"
  fi
fi

echo "    Release GUI after ${IDLE_SECONDS}s idle: mem=${IDLE_MEM_REPORT}, cpu=${IDLE_CPU_REPORT}"
kill "$REL_PID" 2>/dev/null || true
wait "$REL_PID" 2>/dev/null || true
REL_PID=""

echo "==> [5/5] Live real-PTY E2E of Release bin/obelisk-tui"
TUI_REPORT="$(python3 - "$ROOT_DIR/bin/obelisk-tui" "$DB_PATH" "$OS" <<'PY'
import fcntl, os, pty, re, select, struct, subprocess, sys, termios, time

bin_path, db_path, os_name = sys.argv[1], sys.argv[2], sys.argv[3]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 34, 132, 0, 0))
env = os.environ.copy()
env["TERM"] = "xterm-256color"
env["COLORTERM"] = "truecolor"

proc = subprocess.Popen(
    [bin_path, "--db", db_path],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True,
)
os.close(slave)

ansi_re = re.compile(r"\x1b\[[0-9;?]*[a-zA-Z]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")

def drain(wait_s=0.45):
    buf = b""
    deadline = time.time() + wait_s
    while time.time() < deadline:
        r, _, _ = select.select([master], [], [], 0.05)
        if r:
            try:
                chunk = os.read(master, 65536)
                if not chunk:
                    break
                buf += chunk
            except OSError:
                break
    return ansi_re.sub("", buf.decode("utf-8", errors="replace"))

def read_rss_mib(pid):
    if os_name == "Linux":
        with open(f"/proc/{pid}/status") as f:
            for line in f:
                if line.startswith("VmRSS:"):
                    return float(line.split()[1]) / 1024.0
    else:
        out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True).strip()
        if out:
            return float(out) / 1024.0
    return 0.0

out_init = drain(0.8)
assert "OBELISK" in out_init and "Implement WAL read-only viewer" in out_init, f"missing initial sessions frame: {out_init[:400]!r}"

os.write(master, b"a")
out_sub = drain(0.5)
assert "sub-claude-01" in out_sub, f"subagent drilldown failed: {out_sub[:400]!r}"
os.write(master, b"\x1b")
drain(0.3)

os.write(master, b"2")
out_mem = drain(0.5)
assert "mem-inline-004" in out_mem or "SYNC-READY" in out_mem, f"memories tab failed: {out_mem[:400]!r}"

os.write(master, b"3")
out_set = drain(0.5)
assert "Settings" in out_set and "liustack/sqlite" in out_set, f"settings tab failed: {out_set[:400]!r}"

os.write(master, b"?")
out_help = drain(0.4)
assert "Keyboard Reference" in out_help, f"help modal failed: {out_help[:400]!r}"
os.write(master, b"\x1b")
drain(0.25)

rss_mib = read_rss_mib(proc.pid)
os.write(master, b"q")
rc = proc.wait(timeout=5)
os.close(master)
assert rc == 0, f"non-zero exit code: {rc}"
print(f"PASS (Sessions, Subagent, Memories, Settings, Help modal, exit=0, RSS={rss_mib:.2f} MiB)")
PY
)"
echo "    Live PTY TUI: $TUI_REPORT"

if [[ -n "$SUMMARY_FILE" ]]; then
  GUI_BYTES="$(wc -c < "$RELEASE_BIN" | tr -d ' ')"
  TUI_BYTES="$(wc -c < "$ROOT_DIR/bin/obelisk-tui" | tr -d ' ')"
  GUI_MIB="$(awk -v b="$GUI_BYTES" 'BEGIN { printf "%.2f MiB", b/1048576.0 }')"
  TUI_MIB="$(awk -v b="$TUI_BYTES" 'BEGIN { printf "%.2f MiB", b/1048576.0 }')"
  {
    echo "### Live E2E & Footprint Scorecard (${OS} / $(uname -m))"
    echo ""
    echo "| Metric | Measured Value |"
    echo "| --- | --- |"
    echo "| Launch to first frame (median of ${BENCH_RUNS}) | **${MEDIAN_LAUNCH_MS} ms** (Go heap \`${MEDIAN_HEAP_MB} MB\`) |"
    echo "| Release GUI idle memory (${IDLE_SECONDS}s) | **${IDLE_MEM_REPORT}** |"
    echo "| Release GUI idle CPU (${IDLE_SECONDS}s) | **${IDLE_CPU_REPORT}** |"
    echo "| Release GUI binary size | **${GUI_MIB}** (${GUI_BYTES} bytes) |"
    echo "| Release TUI binary size | **${TUI_MIB}** (${TUI_BYTES} bytes) |"
    echo "| Live GUI automation E2E | PASS (Sessions, FTS5 search, Subagent drilldown, Memories, Settings) |"
    echo "| Live PTY TUI E2E | ${TUI_REPORT} |"
    echo ""
  } >> "$SUMMARY_FILE"
fi

echo "==> All live E2E checks passed."
