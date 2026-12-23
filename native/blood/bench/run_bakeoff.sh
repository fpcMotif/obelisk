#!/usr/bin/env bash
set -euo pipefail

DB_PATH="${1:-$HOME/.obelisk/obelisk.sqlite}"
OUT_DIR="${2:-/tmp/obelisk-blood-bakeoff}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BLOOD_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$BLOOD_DIR/../.." && pwd)"
BIN_DIR="$OUT_DIR/bin"
RES_DIR="$OUT_DIR/results"
PROF_DIR="$OUT_DIR/prof"

mkdir -p "$BIN_DIR" "$RES_DIR" "$PROF_DIR"

check_parity() {
  local label="$1"
  local expected="$2"
  local actual="$3"
  if [ "$expected" != "$actual" ]; then
    echo "PARITY_MISMATCH [$label]: expected='$expected' actual='$actual'" >&2
    return 1
  fi
  return 0
}

run_parity_selftest() {
  if check_parity "selftest_version" "0.2.0" "0.1.9" 2>/dev/null; then
    echo "SELFTEST_FAILED: parity check accepted mismatch on version" >&2
    exit 99
  fi
  if check_parity "selftest_session_count" "4821" "4820" 2>/dev/null; then
    echo "SELFTEST_FAILED: parity check accepted mismatch on session_count" >&2
    exit 99
  fi
  if check_parity "selftest_search_uuids" "u1,u2,u3" "u1,u2,u9" 2>/dev/null; then
    echo "SELFTEST_FAILED: parity check accepted mismatch on search_uuids" >&2
    exit 99
  fi
  if check_parity "selftest_jsonl_newlines" "131072" "131071" 2>/dev/null; then
    echo "SELFTEST_FAILED: parity check accepted mismatch on jsonl_newlines" >&2
    exit 99
  fi
  echo "ok: parity self-test caught all 4 seeded bad outputs"
}

measure_hw() {
  local name="$1"
  shift
  local tf="$RES_DIR/time_${name}.txt"
  "$@" >/dev/null 2>"$tf" || true
  /usr/bin/time -l "$@" >/dev/null 2>"$tf"
  local rss
  local foot
  local insn
  local cyc
  rss="$(bawk '/maximum resident set size/ {print $1}' "$tf")"
  foot="$(bawk '/peak memory footprint/ {print $1}' "$tf")"
  insn="$(bawk '/instructions retired/ {print $1}' "$tf")"
  cyc="$(bawk '/cycles elapsed/ {print $1}' "$tf")"
  printf "%-30s rss=%-12s footprint=%-12s insns=%-14s cycles=%-14s\n" "$name" "${rss:-na}" "${foot:-na}" "${insn:-na}" "${cyc:-na}"
}

generate_corpus() {
  local target="$1"
  if [ -s "$target" ]; then
    local existing_bytes
    existing_bytes="$(stat -f '%z' "$target" 2>/dev/null || wc -c < "$target" | tr -d ' ')"
    if [ "$existing_bytes" -ge 67108864 ]; then
      echo "ok: reusing deterministic JSONL corpus at $target ($existing_bytes bytes)"
      return 0
    fi
  fi
  bawk 'BEGIN {
    for (i = 0; i < 120000; i++) {
      mod = i % 5;
      sid = sprintf("sess-%04d", int(i / 40));
      sec = i % 60;
      min = int(i / 60) % 60;
      hr = int(i / 3600) % 24;
      ts = sprintf("2026-12-23T%02d:%02d:%02d.000Z", hr, min, sec);
      if (mod == 0) {
        printf("{\"type\":\"user\",\"uuid\":\"msg-u-%07d\",\"sessionId\":\"%s\",\"timestamp\":\"%s\",\"cwd\":\"/workspace/obelisk\",\"message\":{\"role\":\"user\",\"content\":\"Verify sqlite WAL query_only pragma, FTS5 rank parity, and arm64 NEON JSONL scan throughput on record %d with deterministic payload padding alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau upsilon.\"}}\n", i, sid, ts, i);
      } else if (mod == 1) {
        printf("{\"type\":\"assistant\",\"uuid\":\"msg-a-%07d\",\"parentUuid\":\"msg-u-%07d\",\"sessionId\":\"%s\",\"timestamp\":\"%s\",\"cwd\":\"/workspace/obelisk\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-opus-4-6\",\"usage\":{\"input_tokens\":1420,\"output_tokens\":380},\"content\":[{\"type\":\"text\",\"text\":\"Verified SQLite FTS5 rowid join and 64 MiB mmap pragma settings for record %d across all active sessions and memories without write-lock contention or heap churn.\"}]}}\n", i, i - 1, sid, ts, i);
      } else if (mod == 2) {
        printf("{\"type\":\"assistant\",\"uuid\":\"msg-t-%07d\",\"parentUuid\":\"msg-a-%07d\",\"sessionId\":\"%s\",\"timestamp\":\"%s\",\"cwd\":\"/workspace/obelisk\",\"message\":{\"role\":\"assistant\",\"model\":\"claude-opus-4-6\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_%07d\",\"name\":\"Read\",\"input\":{\"file_path\":\"native/blood/store/sqlite.blood\",\"offset\":1,\"limit\":195,\"note\":\"deterministic benchmark tool_use payload %d padding for 64MiB corpus generation\"}}]}}\n", i, i - 1, sid, ts, i, i);
      } else if (mod == 3) {
        printf("{\"type\":\"user\",\"uuid\":\"msg-r-%07d\",\"parentUuid\":\"msg-t-%07d\",\"sessionId\":\"%s\",\"timestamp\":\"%s\",\"cwd\":\"/workspace/obelisk\",\"message\":{\"role\":\"user\",\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"toolu_%07d\",\"is_error\":false,\"content\":\"namespace obelisk.store\\nconst OPEN_READONLY: i32 = 1\\nconst OPEN_NOMUTEX: i32 = 32768\\nPRAGMA query_only = ON; PRAGMA mmap_size = 67108864; record=%d\"}]}}\n", i, i - 1, sid, ts, i - 1, i);
      } else {
        printf("{\"timestamp\":\"%s\",\"type\":\"response_item\",\"payload\":{\"type\":\"function_call\",\"name\":\"shell\",\"call_id\":\"call_%07d\",\"arguments\":\"{\\\"cmd\\\":\\\"hyperfine --warmup 3 --runs 9 obelisk-cli c_ref\\\",\\\"workdir\\\":\\\"/workspace/obelisk\\\",\\\"seq\\\":%d,\\\"tag\\\":\\\"codex-rollout-record-benchmark-fixture-line\\\"}\"}}\n", ts, i, i);
      }
    }
  }' > "$target.tmp"
  mv "$target.tmp" "$target"
  local gen_bytes
  gen_bytes="$(stat -f '%z' "$target" 2>/dev/null || wc -c < "$target" | tr -d ' ')"
  echo "ok: generated deterministic JSONL corpus at $target ($gen_bytes bytes)"
}

detect_ffi_cflags() {
  local hdr="$1"
  if [ ! -f "$hdr" ]; then
    echo ""
    return 0
  fi
  bawk '
    /obelisk_blood_version\(/ {
      n = split($0, parts, ",");
      if ($0 ~ /\(void\)/) printf("-DOBELISK_VER_ABI=0 ");
      else if (n == 2) printf("-DOBELISK_VER_ABI=2 ");
    }
    /obelisk_blood_diagnostics_json\(/ {
      n = split($0, parts, ",");
      if (n == 3) printf("-DOBELISK_DIAG_ABI=3 ");
      else printf("-DOBELISK_DIAG_ABI=4 ");
    }
    /obelisk_blood_scan_jsonl\(/ {
      n = split($0, parts, ",");
      if (n == 3) printf("-DOBELISK_SCAN_ABI=3 ");
      else printf("-DOBELISK_SCAN_ABI=4 ");
      if ($0 ~ /data_ptr|bytes_ptr|jsonl_ptr|input_ptr|buf_ptr/) printf("-DOBELISK_SCAN_TAKES_DATA=1 ");
    }
    /obelisk_blood_search_json\(/ {
      n = split($0, parts, ",");
      is_cstr = ($0 ~ /const char \*/);
      if (n == 5) printf("-DOBELISK_SEARCH_ABI=5 ");
      else if (n == 6) printf("-DOBELISK_SEARCH_ABI=6 ");
      else if (n == 7 && is_cstr) printf("-DOBELISK_SEARCH_ABI=70 ");
      else if (n == 7) printf("-DOBELISK_SEARCH_ABI=7 ");
      else if (n == 8 && is_cstr) printf("-DOBELISK_SEARCH_ABI=80 ");
      else if (n == 8) printf("-DOBELISK_SEARCH_ABI=8 ");
      else if (n == 9) printf("-DOBELISK_SEARCH_ABI=9 ");
      else if (n == 10) printf("-DOBELISK_SEARCH_ABI=10 ");
    }
  ' "$hdr"
}

run_parity_selftest

if [ ! -f "$DB_PATH" ]; then
  echo "ERROR: Obelisk SQLite database not found at $DB_PATH" >&2
  exit 1
fi

CORPUS_PATH="$OUT_DIR/corpus.jsonl"
generate_corpus "$CORPUS_PATH"

DB_HOME_DIR="$(cd "$(dirname "$DB_PATH")" && pwd)"
if [ "$(basename "$DB_PATH")" != "obelisk.sqlite" ]; then
  DB_HOME_DIR="$OUT_DIR/node_obelisk_home"
  mkdir -p "$DB_HOME_DIR"
  ln -sf "$DB_PATH" "$DB_HOME_DIR/obelisk.sqlite"
  if [ -f "${DB_PATH}-wal" ]; then ln -sf "${DB_PATH}-wal" "$DB_HOME_DIR/obelisk.sqlite-wal"; fi
  if [ -f "${DB_PATH}-shm" ]; then ln -sf "${DB_PATH}-shm" "$DB_HOME_DIR/obelisk.sqlite-shm"; fi
fi

echo "=== BUILDING C11 REFERENCE (clang -O3 -mcpu=apple-m4 -flto -lsqlite3) ==="
clang -std=c11 -O3 -mcpu=apple-m4 -flto "$SCRIPT_DIR/c_ref.c" -lsqlite3 -o "$BIN_DIR/c_ref"

SAMPLE_SESSION_ID="$("$BIN_DIR/c_ref" --diagnostics --db "$DB_PATH" | bjq -r 'if .top_session_id then .top_session_id else empty end')"
if [ -z "$SAMPLE_SESSION_ID" ]; then
  SAMPLE_SESSION_ID="$("$BIN_DIR/c_ref" --search sqlite --limit 1 --context-limit 0 --compact --db "$DB_PATH" | bjq -r 'if .[0].session.id then .[0].session.id else empty end')"
fi

echo "=== BUILDING BLOOD TARGETS (default, M4+LTO, PGO, viewer, cdylib) ==="
(cd "$BLOOD_DIR" && blood build obelisk.cli.main --release -o "$BIN_DIR/obelisk-cli-default")
(cd "$BLOOD_DIR" && BLOOD_CPU=apple-m4 blood build obelisk.cli.main --release --opt 3 --lto full -o "$BIN_DIR/obelisk-cli")

PGO_STATUS="skipped_no_llvm_profdata"
BLOOD_PGO_BIN=""
PROFDATA_BIN=""
if command -v llvm-profdata >/dev/null 2>&1; then
  PROFDATA_BIN="$(command -v llvm-profdata)"
elif command -v xcrun >/dev/null 2>&1 && xcrun -f llvm-profdata >/dev/null 2>&1; then
  PROFDATA_BIN="$(xcrun -f llvm-profdata)"
fi

if [ -n "$PROFDATA_BIN" ]; then
  rm -rf "$PROF_DIR" "$OUT_DIR/merged.profdata"
  mkdir -p "$PROF_DIR"
  if (cd "$BLOOD_DIR" && BLOOD_CPU=apple-m4 blood build obelisk.cli.main --release --opt 3 --lto full --pgo "generate=$PROF_DIR" -o "$BIN_DIR/obelisk-cli-profgen" >"$RES_DIR/build_blood_pgo.log" 2>&1); then
    LLVM_PROFILE_FILE="$PROF_DIR/obelisk-%p-%m.profraw" "$BIN_DIR/obelisk-cli-profgen" --version >/dev/null 2>&1 || true
    LLVM_PROFILE_FILE="$PROF_DIR/obelisk-%p-%m.profraw" OBELISK_HOME="$DB_HOME_DIR" "$BIN_DIR/obelisk-cli-profgen" --diagnostics --db "$DB_PATH" >/dev/null 2>&1 || true
    LLVM_PROFILE_FILE="$PROF_DIR/obelisk-%p-%m.profraw" OBELISK_HOME="$DB_HOME_DIR" "$BIN_DIR/obelisk-cli-profgen" --search sqlite --limit 20 --snippet-tokens 24 --context-limit 0 --compact --db "$DB_PATH" >/dev/null 2>&1 || true
    LLVM_PROFILE_FILE="$PROF_DIR/obelisk-%p-%m.profraw" OBELISK_HOME="$DB_HOME_DIR" "$BIN_DIR/obelisk-cli-profgen" --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --db "$DB_PATH" >/dev/null 2>&1 || true
    if [ -n "$SAMPLE_SESSION_ID" ]; then
      LLVM_PROFILE_FILE="$PROF_DIR/obelisk-%p-%m.profraw" OBELISK_HOME="$DB_HOME_DIR" "$BIN_DIR/obelisk-cli-profgen" --session "$SAMPLE_SESSION_ID" --db "$DB_PATH" >/dev/null 2>&1 || true
    fi
    LLVM_PROFILE_FILE="$PROF_DIR/obelisk-%p-%m.profraw" "$BIN_DIR/obelisk-cli-profgen" --scan "$CORPUS_PATH" >/dev/null 2>&1 || true
    if compgen -G "$PROF_DIR/"'*.profraw' >/dev/null && "$PROFDATA_BIN" merge -output="$OUT_DIR/merged.profdata" "$PROF_DIR/"*.profraw >>"$RES_DIR/build_blood_pgo.log" 2>&1; then
      if (cd "$BLOOD_DIR" && BLOOD_CPU=apple-m4 blood build obelisk.cli.main --release --opt 3 --lto full --pgo "use=$OUT_DIR/merged.profdata" -o "$BIN_DIR/obelisk-cli-pgo" >>"$RES_DIR/build_blood_pgo.log" 2>&1); then
        BLOOD_PGO_BIN="$BIN_DIR/obelisk-cli-pgo"
        PGO_STATUS="ok"
      else
        PGO_STATUS="pgo_use_failed"
      fi
    else
      PGO_STATUS="profdata_merge_failed"
    fi
  else
    PGO_STATUS="pgo_generate_failed"
  fi
fi

BLOOD_VIEWER_STATUS="failed"
BLOOD_VIEWER_BIN=""
if (cd "$BLOOD_DIR" && BLOOD_CPU=apple-m4 blood build obelisk.app.main --release --opt 3 --lto full -o "$BIN_DIR/obelisk" >"$RES_DIR/build_blood_viewer.log" 2>&1); then
  BLOOD_VIEWER_BIN="$BIN_DIR/obelisk"
  BLOOD_VIEWER_STATUS="ok"
fi

BLOOD_FFI_STATUS="failed"
if (cd "$BLOOD_DIR" && BLOOD_CPU=apple-m4 blood build obelisk.ffi --release --opt 3 --lto full --emit cdylib --emit-header "$OUT_DIR/obelisk_blood.h" -o "$BIN_DIR/libobelisk_blood.dylib" >"$RES_DIR/build_blood_ffi.log" 2>&1); then
  BLOOD_FFI_STATUS="ok"
fi
clang -std=c11 -O3 -mcpu=apple-m4 -flto "$SCRIPT_DIR/c_ffi_hook.c" -o "$BIN_DIR/c_ffi_hook"

echo "=== BUILDING CROSS-BRANCH NATIVE TARGETS (Zig, Rust, Swift, Node) ==="
ZIG_STATUS="skipped_no_zig"
ZIG_BIN=""
if command -v zig >/dev/null 2>&1; then
  if git -C "$REPO_ROOT" rev-parse --verify origin/zig-nanoui >/dev/null 2>&1; then
    rm -rf "$OUT_DIR/zigsrc"
    mkdir -p "$OUT_DIR/zigsrc"
    git -C "$REPO_ROOT" archive origin/zig-nanoui native/zig-nanoui | tar -x -C "$OUT_DIR/zigsrc"
    cat > "$OUT_DIR/zigsrc/native/zig-nanoui/src/zig_bench.zig" <<'ZIGEOF'
const std = @import("std");
const store = @import("store.zig");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    var arg_list: std.ArrayList([]const u8) = .empty;
    defer {
        for (arg_list.items) |a| gpa.free(a);
        arg_list.deinit(gpa);
    }
    {
        var it = try std.process.Args.Iterator.initAllocator(init.minimal.args, gpa);
        defer it.deinit();
        _ = it.skip();
        while (it.next()) |arg| {
            try arg_list.append(gpa, try gpa.dupe(u8, arg));
        }
    }
    const args = arg_list.items;
    if (args.len == 0 or std.mem.eql(u8, args[0], "--version") or std.mem.eql(u8, args[0], "-v") or std.mem.eql(u8, args[0], "--help")) {
        try std.Io.File.stdout().writeStreamingAll(io, "0.2.0\n");
        return;
    }
    if (std.mem.eql(u8, args[0], "--scan") and args.len >= 2) {
        const file = try std.Io.Dir.cwd().openFile(io, args[1], .{});
        defer file.close(io);
        const st = try file.stat(io);
        const sz: usize = @intCast(st.size);
        const buf = try gpa.alloc(u8, sz);
        defer gpa.free(buf);
        _ = try file.readPositionalAll(io, buf, 0);
        var nl: usize = 0;
        for (buf) |b| {
            if (b == '\n') nl += 1;
        }
        const lines = nl + @as(usize, if (sz > 0 and buf[sz - 1] != '\n') 1 else 0);
        const msg = try std.fmt.allocPrint(gpa, "{{\"bytes\":{d},\"newlines\":{d},\"lines\":{d}}}\n", .{ sz, nl, lines });
        defer gpa.free(msg);
        try std.Io.File.stdout().writeStreamingAll(io, msg);
        return;
    }
    var db_path: ?[]const u8 = null;
    var limit: u32 = 20;
    var i: usize = 1;
    while (i < args.len) {
        if (std.mem.eql(u8, args[i], "--db") and i + 1 < args.len) {
            db_path = args[i + 1];
            i += 2;
        } else if (std.mem.eql(u8, args[i], "--limit") and i + 1 < args.len) {
            limit = std.fmt.parseInt(u32, args[i + 1], 10) catch 20;
            i += 2;
        } else {
            i += 1;
        }
    }
    const paths = try store.paths.resolvePathsFromEnvMap(gpa, init.environ_map);
    defer paths.deinit(gpa);
    const chosen_db = db_path orelse paths.db_path;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var st = try store.Store.openReadOnly(gpa, chosen_db, .{});
    defer st.close();
    if (std.mem.eql(u8, args[0], "--diagnostics")) {
        const diag = try st.diagnostics(arena, paths.data_dir);
        const msg = try std.fmt.allocPrint(
            gpa,
            "{{\"session_count\":{d},\"active_memory_count\":{d},\"archived_memory_count\":{d},\"read_only\":{}}}\n",
            .{ diag.session_count, diag.active_memory_count, diag.archived_memory_count, diag.read_only },
        );
        defer gpa.free(msg);
        try std.Io.File.stdout().writeStreamingAll(io, msg);
    } else if (std.mem.eql(u8, args[0], "--search") and args.len >= 2) {
        const hits = try st.searchMessages(arena, .{ .query = args[1], .limit = limit, .snippet_tokens = 24 });
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(gpa);
        try out.append(gpa, '[');
        for (hits, 0..) |h, idx| {
            if (idx > 0) try out.append(gpa, ',');
            const part = try std.fmt.allocPrint(arena, "{{\"uuid\":\"{s}\",\"session_id\":\"{s}\",\"text_len\":{d}}}", .{ h.uuid, h.session_id, h.snippet.len });
            try out.appendSlice(gpa, part);
        }
        try out.appendSlice(gpa, "]\n");
        try std.Io.File.stdout().writeStreamingAll(io, out.items);
    } else if (std.mem.eql(u8, args[0], "--session") and args.len >= 2) {
        const detail = try st.loadSessionDetail(arena, args[1]);
        const msg = try std.fmt.allocPrint(gpa, "{{\"messages\":{d},\"summaries\":{d}}}\n", .{ detail.messages.len, detail.summaries.len });
        defer gpa.free(msg);
        try std.Io.File.stdout().writeStreamingAll(io, msg);
    }
}
ZIGEOF
    if (cd "$OUT_DIR/zigsrc/native/zig-nanoui" && env -u NIX_CFLAGS_COMPILE -u NIX_LDFLAGS zig build-exe src/zig_bench.zig -O ReleaseFast -lc -lsqlite3 -femit-bin="$BIN_DIR/obelisk-zig" >"$RES_DIR/build_zig.log" 2>&1); then
      ZIG_BIN="$BIN_DIR/obelisk-zig"
      ZIG_STATUS="ok"
    elif (cd "$OUT_DIR/zigsrc/native/zig-nanoui" && env -u NIX_CFLAGS_COMPILE -u NIX_LDFLAGS zig build -Doptimize=ReleaseFast >>"$RES_DIR/build_zig.log" 2>&1); then
      cp "$OUT_DIR/zigsrc/native/zig-nanoui/zig-out/bin/obelisk-native" "$BIN_DIR/obelisk-zig"
      ZIG_BIN="$BIN_DIR/obelisk-zig"
      ZIG_STATUS="ok"
    else
      ZIG_STATUS="build_failed_zig_version_or_deps"
    fi
  else
    ZIG_STATUS="skipped_missing_origin_zig_nanoui"
  fi
fi

RUST_STATUS="skipped_no_cargo"
RUST_BIN=""
if command -v cargo >/dev/null 2>&1 && [ -f "$REPO_ROOT/native/rust-gpui/crates/obelisk-store/Cargo.toml" ]; then
  mkdir -p "$OUT_DIR/rustbench/src"
  cat > "$OUT_DIR/rustbench/Cargo.toml" <<EOF
[package]
name = "obelisk-rust-bench"
version = "0.2.0"
edition = "2024"

[[bin]]
name = "obelisk-rust"
path = "src/main.rs"

[dependencies]
obelisk-store = { path = "$REPO_ROOT/native/rust-gpui/crates/obelisk-store" }
serde_json = "1.0"
EOF
  cp "$REPO_ROOT/native/rust-gpui/Cargo.lock" "$OUT_DIR/rustbench/Cargo.lock"
  cat > "$OUT_DIR/rustbench/src/main.rs" <<'EOF'
use std::fs;
use std::path::PathBuf;
use obelisk_store::{FtsSearchQuery, ObeliskReadStore, StorageEngine};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.is_empty() || args[0] == "--version" || args[0] == "-v" {
        println!("0.2.0");
        return;
    }
    if args[0] == "--scan" && args.len() >= 2 {
        let bytes = fs::read(&args[1]).expect("read jsonl");
        let newlines = bytes.iter().filter(|&&b| b == b'\n').count();
        let lines = newlines + usize::from(!bytes.is_empty() && bytes[bytes.len() - 1] != b'\n');
        println!("{{\"bytes\":{},\"newlines\":{},\"lines\":{}}}", bytes.len(), newlines, lines);
        return;
    }
    let mut db = std::env::var("HOME").unwrap_or_default() + "/.obelisk/obelisk.sqlite";
    let mut limit: usize = 20;
    let mut i = 1;
    while i < args.len() {
        if args[i] == "--db" && i + 1 < args.len() {
            db = args[i + 1].clone();
            i += 2;
        } else if args[i] == "--limit" && i + 1 < args.len() {
            limit = args[i + 1].parse().unwrap_or(20);
            i += 2;
        } else {
            i += 1;
        }
    }
    let store = ObeliskReadStore::open_read_only(PathBuf::from(&db)).expect("open ro sqlite");
    if args[0] == "--diagnostics" {
        let stats = store.store_stats().expect("stats");
        println!(
            "{{\"session_count\":{},\"titled_session_count\":{},\"active_memory_count\":{},\"archived_memory_count\":{}}}",
            stats.total_sessions, stats.titled_sessions, stats.active_memories, stats.archived_memories
        );
    } else if args[0] == "--search" && args.len() >= 2 {
        let hits = store.search_messages_fts(&FtsSearchQuery {
            query: args[1].clone(),
            limit,
            ..Default::default()
        }).expect("fts search");
        println!("{}", serde_json::to_string(&hits).expect("json"));
    } else if args[0] == "--session" && args.len() >= 2 {
        let detail = store.load_session_detail(&args[1]).expect("session detail");
        println!("{{\"message_count\":{},\"summary_count\":{}}}", detail.messages.len(), detail.summaries.len());
    }
}
EOF
  if CARGO_TARGET_DIR="$OUT_DIR/rust-target" cargo build --manifest-path "$OUT_DIR/rustbench/Cargo.toml" --release --offline >"$RES_DIR/build_rust.log" 2>&1 ||
     CARGO_TARGET_DIR="$OUT_DIR/rust-target" cargo build --manifest-path "$OUT_DIR/rustbench/Cargo.toml" --release >>"$RES_DIR/build_rust.log" 2>&1; then
    cp "$OUT_DIR/rust-target/release/obelisk-rust" "$BIN_DIR/obelisk-rust"
    RUST_BIN="$BIN_DIR/obelisk-rust"
    RUST_STATUS="ok"
  elif CARGO_TARGET_DIR="$OUT_DIR/rust-gpui-target" cargo build --manifest-path "$REPO_ROOT/native/rust-gpui/Cargo.toml" --release --offline >>"$RES_DIR/build_rust.log" 2>&1; then
    cp "$OUT_DIR/rust-gpui-target/release/obelisk-gpui" "$BIN_DIR/obelisk-rust"
    RUST_BIN="$BIN_DIR/obelisk-rust"
    RUST_STATUS="ok_gpui"
  else
    RUST_STATUS="offline_cache_missing_crates"
  fi
fi

SWIFT_STATUS="skipped_no_swift"
SWIFT_BIN=""
if command -v swift >/dev/null 2>&1 && [ -f "$REPO_ROOT/native/loom/Package.swift" ]; then
  if swift build --package-path "$REPO_ROOT/native/loom" --scratch-path "$OUT_DIR/swift-build" -c release --disable-automatic-resolution >"$RES_DIR/build_swift.log" 2>&1 ||
     swift build --package-path "$REPO_ROOT/native/loom" --scratch-path "$OUT_DIR/swift-build" -c release >>"$RES_DIR/build_swift.log" 2>&1; then
    if [ -x "$OUT_DIR/swift-build/release/obelisk-loom" ]; then
      cp "$OUT_DIR/swift-build/release/obelisk-loom" "$BIN_DIR/obelisk-loom"
      if [ -d "$OUT_DIR/swift-build/release/ObeliskLoom_ObeliskLoomApp.bundle" ]; then
        rm -rf "$BIN_DIR/ObeliskLoom_ObeliskLoomApp.bundle"
        cp -R "$OUT_DIR/swift-build/release/ObeliskLoom_ObeliskLoomApp.bundle" "$BIN_DIR/ObeliskLoom_ObeliskLoomApp.bundle"
      fi
      SWIFT_BIN="$BIN_DIR/obelisk-loom"
      SWIFT_STATUS="ok"
    else
      SWIFT_STATUS="binary_missing_after_build"
    fi
  else
    SWIFT_STATUS="offline_or_dep_unavailable"
  fi
fi

NODE_CLI="$REPO_ROOT/packages/cli/dist/cli/src/obelisk.js"
if [ ! -f "$NODE_CLI" ] && [ -f "$REPO_ROOT/packages/cli/dist/obelisk.js" ]; then
  NODE_CLI="$REPO_ROOT/packages/cli/dist/obelisk.js"
fi
if [ ! -f "$NODE_CLI" ]; then
  (cd "$REPO_ROOT" && node packages/cli/scripts/build.mjs >"$RES_DIR/build_node_cli.log" 2>&1) || true
fi
NODE_STATUS="missing"
if [ -f "$NODE_CLI" ]; then
  NODE_STATUS="ok"
fi

printf '{"blood_cli":"ok","blood_pgo":"%s","blood_viewer":"%s","blood_ffi":"%s","c_ref":"ok","zig":"%s","rust":"%s","swift":"%s","node":"%s"}\n' \
  "$PGO_STATUS" "$BLOOD_VIEWER_STATUS" "$BLOOD_FFI_STATUS" "$ZIG_STATUS" "$RUST_STATUS" "$SWIFT_STATUS" "$NODE_STATUS" \
  | tee "$RES_DIR/build_status.json"

echo "=== MACH-O BINARY SIZES & LINKED LIBRARIES ==="
for candidate in obelisk-cli-default obelisk-cli obelisk-cli-pgo obelisk libobelisk_blood.dylib c_ref c_ffi_hook obelisk-zig obelisk-rust obelisk-loom; do
  if [ -e "$BIN_DIR/$candidate" ]; then
    sz="$(stat -f '%z' "$BIN_DIR/$candidate")"
    printf "%-26s %10s bytes\n" "$candidate" "$sz"
  fi
done
for candidate in obelisk-cli c_ref libobelisk_blood.dylib; do
  if [ -e "$BIN_DIR/$candidate" ]; then
    echo "--- otool -L $candidate ---"
    otool -L "$BIN_DIR/$candidate"
  fi
done

echo "=== PARITY VERIFICATION (Blood vs C vs Node) ==="
check_parity "version_c_ref" "0.2.0" "$("$BIN_DIR/c_ref" --version)"
check_parity "version_blood" "0.2.0" "$("$BIN_DIR/obelisk-cli" --version)"
if [ -n "$BLOOD_PGO_BIN" ]; then
  check_parity "version_blood_pgo" "0.2.0" "$("$BLOOD_PGO_BIN" --version)"
fi

NODE_SEARCH_UUIDS=""
if [ "$NODE_STATUS" = "ok" ] && [ "${OBELISK_SKIP_NODE_SEARCH:-0}" != "1" ]; then
  NODE_SEARCH_UUIDS="$(env -u OBELISK_BLOOD_CLI -u OBELISK_FAST_SEARCH OBELISK_HOME="$DB_HOME_DIR" node "$NODE_CLI" --search sqlite --limit 10 --snippet-tokens 24 --context-limit 0 | bjq -r '.[].message.uuid')"
fi

C_SESSION_COUNT="$("$BIN_DIR/c_ref" --diagnostics --db "$DB_PATH" | bjq -r 'if .session_count != null then .session_count elif .stats != null then .stats.total_sessions else .total_sessions end')"
BLOOD_SESSION_COUNT="$(OBELISK_HOME="$DB_HOME_DIR" "$BIN_DIR/obelisk-cli" --diagnostics --db "$DB_PATH" | bjq -r 'if .session_count != null then .session_count elif .stats != null then .stats.total_sessions else .total_sessions end')"
check_parity "diagnostics_session_count_blood_vs_c" "$C_SESSION_COUNT" "$BLOOD_SESSION_COUNT"
if [ -n "$ZIG_BIN" ]; then
  ZIG_SESSION_COUNT="$(OBELISK_HOME="$DB_HOME_DIR" "$ZIG_BIN" --diagnostics | bjq -r 'if .session_count != null then .session_count elif .stats != null then .stats.total_sessions else .total_sessions end')"
  check_parity "diagnostics_session_count_zig_vs_c" "$C_SESSION_COUNT" "$ZIG_SESSION_COUNT"
fi

C_SEARCH_UUIDS="$("$BIN_DIR/c_ref" --search sqlite --limit 10 --snippet-tokens 24 --context-limit 0 --db "$DB_PATH" | bjq -r '.[].message.uuid')"
BLOOD_SEARCH_UUIDS="$(OBELISK_HOME="$DB_HOME_DIR" "$BIN_DIR/obelisk-cli" --search sqlite --limit 10 --snippet-tokens 24 --context-limit 0 --db "$DB_PATH" | bjq -r '.[].message.uuid')"
check_parity "search_uuids_blood_vs_c" "$C_SEARCH_UUIDS" "$BLOOD_SEARCH_UUIDS"
if [ -n "$NODE_SEARCH_UUIDS" ]; then
  check_parity "search_uuids_node_vs_c" "$C_SEARCH_UUIDS" "$NODE_SEARCH_UUIDS"
  OPTIN_UUIDS="$(env OBELISK_HOME="$DB_HOME_DIR" OBELISK_BLOOD_CLI="$BIN_DIR/obelisk-cli" OBELISK_FAST_SEARCH=1 node "$NODE_CLI" --search sqlite --limit 10 --snippet-tokens 24 --context-limit 0 | bjq -r '.[].message.uuid')"
  check_parity "search_uuids_node_optin_fast_vs_c" "$C_SEARCH_UUIDS" "$OPTIN_UUIDS"
fi

WC_BYTES="$(wc -c < "$CORPUS_PATH" | tr -d ' ')"
WC_LINES="$(wc -l < "$CORPUS_PATH" | tr -d ' ')"
C_SCAN="$("$BIN_DIR/c_ref" --scan "$CORPUS_PATH" | bjq -r '"\(.bytes):\(if .newlines != null then .newlines else .lines end)"')"
BLOOD_SCAN="$("$BIN_DIR/obelisk-cli" --scan "$CORPUS_PATH" | bjq -r '"\(.bytes):\(if .newlines != null then .newlines else .lines end)"')"
check_parity "scan_jsonl_c_vs_wc" "${WC_BYTES}:${WC_LINES}" "$C_SCAN"
check_parity "scan_jsonl_blood_vs_c" "$C_SCAN" "$BLOOD_SCAN"
echo "ok: parity verified across Blood, C, and Node (sessions=$C_SESSION_COUNT, corpus=${WC_BYTES}B/${WC_LINES}L)"

echo "=== UPTIME BEFORE BENCHMARKS ==="
uptime

run_hf_version() {
  local args=(-N --warmup 3 --runs 9 --export-json "$RES_DIR/hf_version.json"
    -n "blood_default" "$BIN_DIR/obelisk-cli-default --version"
    -n "blood_m4_lto" "$BIN_DIR/obelisk-cli --version"
    -n "c_clang_O3_m4_lto" "$BIN_DIR/c_ref --version")
  if [ -n "$BLOOD_PGO_BIN" ]; then args+=(-n "blood_m4_lto_pgo" "$BLOOD_PGO_BIN --version"); fi
  if [ -n "$ZIG_BIN" ]; then args+=(-n "zig_ReleaseFast" "$ZIG_BIN --version"); fi
  if [ -n "$RUST_BIN" ] && [ "$RUST_STATUS" = "ok" ]; then args+=(-n "rust_release" "$RUST_BIN --version"); fi
  if [ "$NODE_STATUS" = "ok" ]; then args+=(-n "node_cli_lazy" "node $NODE_CLI --version"); fi
  hyperfine "${args[@]}"
}

run_hf_diagnostics() {
  local args=(-N --warmup 3 --runs 9 --export-json "$RES_DIR/hf_diagnostics.json"
    -n "blood_default" "$BIN_DIR/obelisk-cli-default --diagnostics --db $DB_PATH"
    -n "blood_m4_lto" "$BIN_DIR/obelisk-cli --diagnostics --db $DB_PATH"
    -n "c_clang_O3_m4_lto" "$BIN_DIR/c_ref --diagnostics --db $DB_PATH")
  if [ -n "$BLOOD_PGO_BIN" ]; then args+=(-n "blood_m4_lto_pgo" "$BLOOD_PGO_BIN --diagnostics --db $DB_PATH"); fi
  if [ -n "$ZIG_BIN" ]; then args+=(-n "zig_ReleaseFast" "$ZIG_BIN --diagnostics --db $DB_PATH"); fi
  if [ -n "$RUST_BIN" ] && [ "$RUST_STATUS" = "ok" ]; then args+=(-n "rust_release" "$RUST_BIN --diagnostics --db $DB_PATH"); fi
  hyperfine "${args[@]}"
}

run_hf_search_compact() {
  local args=(-N --warmup 3 --runs 9 --export-json "$RES_DIR/hf_search_compact.json"
    -n "blood_default" "$BIN_DIR/obelisk-cli-default --search sqlite --limit 20 --snippet-tokens 24 --context-limit 0 --compact --db $DB_PATH"
    -n "blood_m4_lto" "$BIN_DIR/obelisk-cli --search sqlite --limit 20 --snippet-tokens 24 --context-limit 0 --compact --db $DB_PATH"
    -n "c_clang_O3_m4_lto" "$BIN_DIR/c_ref --search sqlite --limit 20 --snippet-tokens 24 --context-limit 0 --compact --db $DB_PATH")
  if [ -n "$BLOOD_PGO_BIN" ]; then args+=(-n "blood_m4_lto_pgo" "$BLOOD_PGO_BIN --search sqlite --limit 20 --snippet-tokens 24 --context-limit 0 --compact --db $DB_PATH"); fi
  if [ -n "$ZIG_BIN" ]; then args+=(-n "zig_ReleaseFast" "$ZIG_BIN --search sqlite --limit 20 --db $DB_PATH"); fi
  if [ -n "$RUST_BIN" ] && [ "$RUST_STATUS" = "ok" ]; then args+=(-n "rust_release" "$RUST_BIN --search sqlite --limit 20 --db $DB_PATH"); fi
  if [ "$NODE_STATUS" = "ok" ]; then args+=(-n "node_optin_blood_fast" "env OBELISK_BLOOD_CLI=$BIN_DIR/obelisk-cli OBELISK_FAST_SEARCH=1 node $NODE_CLI --search sqlite --limit 20 --snippet-tokens 24 --context-limit 0"); fi
  hyperfine "${args[@]}"
}

run_hf_search_ctx6() {
  local args=(-N --warmup 3 --runs 9 --export-json "$RES_DIR/hf_search_ctx6.json"
    -n "blood_default" "$BIN_DIR/obelisk-cli-default --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --compact --db $DB_PATH"
    -n "blood_m4_lto" "$BIN_DIR/obelisk-cli --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --compact --db $DB_PATH"
    -n "c_clang_O3_m4_lto" "$BIN_DIR/c_ref --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --compact --db $DB_PATH")
  if [ -n "$BLOOD_PGO_BIN" ]; then args+=(-n "blood_m4_lto_pgo" "$BLOOD_PGO_BIN --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --compact --db $DB_PATH"); fi
  hyperfine "${args[@]}"
}

run_hf_session_detail() {
  if [ -z "$SAMPLE_SESSION_ID" ]; then return 0; fi
  local args=(-N --warmup 3 --runs 9 --export-json "$RES_DIR/hf_session_detail.json"
    -n "blood_default" "$BIN_DIR/obelisk-cli-default --session $SAMPLE_SESSION_ID --compact --db $DB_PATH"
    -n "blood_m4_lto" "$BIN_DIR/obelisk-cli --session $SAMPLE_SESSION_ID --compact --db $DB_PATH"
    -n "c_clang_O3_m4_lto" "$BIN_DIR/c_ref --session $SAMPLE_SESSION_ID --db $DB_PATH")
  if [ -n "$BLOOD_PGO_BIN" ]; then args+=(-n "blood_m4_lto_pgo" "$BLOOD_PGO_BIN --session $SAMPLE_SESSION_ID --compact --db $DB_PATH"); fi
  if [ -n "$ZIG_BIN" ]; then args+=(-n "zig_ReleaseFast" "$ZIG_BIN --session $SAMPLE_SESSION_ID --db $DB_PATH"); fi
  if [ -n "$RUST_BIN" ] && [ "$RUST_STATUS" = "ok" ]; then args+=(-n "rust_release" "$RUST_BIN --session $SAMPLE_SESSION_ID --db $DB_PATH"); fi
  hyperfine "${args[@]}"
}

run_hf_scan_jsonl() {
  local args=(-N --warmup 3 --runs 9 --export-json "$RES_DIR/hf_scan_jsonl.json"
    -n "blood_default" "$BIN_DIR/obelisk-cli-default --scan $CORPUS_PATH"
    -n "blood_m4_lto" "$BIN_DIR/obelisk-cli --scan $CORPUS_PATH"
    -n "c_neon_O3_m4_lto" "$BIN_DIR/c_ref --scan $CORPUS_PATH")
  if [ -n "$BLOOD_PGO_BIN" ]; then args+=(-n "blood_m4_lto_pgo" "$BLOOD_PGO_BIN --scan $CORPUS_PATH"); fi
  if [ -n "$ZIG_BIN" ]; then args+=(-n "zig_ReleaseFast" "$ZIG_BIN --scan $CORPUS_PATH"); fi
  if [ -n "$RUST_BIN" ] && [ "$RUST_STATUS" = "ok" ]; then args+=(-n "rust_release" "$RUST_BIN --scan $CORPUS_PATH"); fi
  hyperfine "${args[@]}"
}

run_hf_viewer_measure() {
  local args=(-N --warmup 3 --runs 9 --export-json "$RES_DIR/hf_viewer_measure.json")
  local count=0
  if [ -n "$BLOOD_VIEWER_BIN" ] && "$BLOOD_VIEWER_BIN" --measure --db "$DB_PATH" >/dev/null 2>&1; then
    args+=(-n "blood_viewer_m4_lto" "$BLOOD_VIEWER_BIN --measure --db $DB_PATH")
    count=$((count + 1))
  fi
  if [ -n "$SWIFT_BIN" ] && "$SWIFT_BIN" --measure --db "$DB_PATH" >/dev/null 2>&1; then
    args+=(-n "swift_loom_release" "$SWIFT_BIN --measure --db $DB_PATH")
    count=$((count + 1))
  fi
  if [ "$count" -gt 0 ]; then
    hyperfine "${args[@]}"
  fi
}

run_hf_node_search() {
  if [ "$NODE_STATUS" != "ok" ] || [ "${OBELISK_SKIP_NODE_SEARCH:-0}" = "1" ]; then return 0; fi
  hyperfine -N --warmup 1 --runs 3 --export-json "$RES_DIR/hf_node_search.json" \
    -n "blood_m4_lto" "$BIN_DIR/obelisk-cli --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --compact --db $DB_PATH" \
    -n "c_clang_O3_m4_lto" "$BIN_DIR/c_ref --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --compact --db $DB_PATH" \
    -n "node_optin_blood_fast" "env OBELISK_BLOOD_CLI=$BIN_DIR/obelisk-cli OBELISK_FAST_SEARCH=1 node $NODE_CLI --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6" \
    -n "node_core_sqlite" "env -u OBELISK_BLOOD_CLI -u OBELISK_FAST_SEARCH OBELISK_HOME=$DB_HOME_DIR node $NODE_CLI --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6"
}

echo "=== WORKLOAD 1: VERSION / STARTUP FLOOR ==="
run_hf_version

echo "=== WORKLOAD 2: READ-ONLY SQLITE DIAGNOSTICS ==="
run_hf_diagnostics

echo "=== WORKLOAD 3: FTS5 SEARCH COMPACT (20 HITS) ==="
run_hf_search_compact

echo "=== WORKLOAD 4: FTS5 SEARCH WITH 6-ROW CONTEXT ==="
run_hf_search_ctx6

echo "=== WORKLOAD 5: SESSION DETAIL ASSEMBLY ==="
run_hf_session_detail

echo "=== WORKLOAD 6: 64+ MiB JSONL SIMD SCANNER ==="
run_hf_scan_jsonl

echo "=== WORKLOAD 7: HEADLESS VIEWER MEASURE ==="
run_hf_viewer_measure

echo "=== WORKLOAD 8: NODE SEARCH VS BLOOD NATIVE ==="
run_hf_node_search

echo "=== WORKLOAD 9: IN-PROCESS C FFI HOOK (libobelisk_blood.dylib, 500 WARM ITERS) ==="
if [ -f "$BIN_DIR/libobelisk_blood.dylib" ]; then
  "$BIN_DIR/c_ffi_hook" "$BIN_DIR/libobelisk_blood.dylib" "$DB_PATH" "$CORPUS_PATH" 500 sqlite | tee "$RES_DIR/c_ffi_hook.json"
fi

echo "=== HARDWARE PMU & PEAK MEMORY FOOTPRINT (/usr/bin/time -l) ==="
measure_hw version_blood_m4 "$BIN_DIR/obelisk-cli" --version
measure_hw version_c_ref "$BIN_DIR/c_ref" --version
if [ -n "$ZIG_BIN" ]; then measure_hw version_zig "$ZIG_BIN" --version; fi
if [ -n "$RUST_BIN" ]; then measure_hw version_rust "$RUST_BIN" --version; fi
if [ "$NODE_STATUS" = "ok" ]; then measure_hw version_node_lazy node "$NODE_CLI" --version; fi

measure_hw diag_blood_m4 "$BIN_DIR/obelisk-cli" --diagnostics --db "$DB_PATH"
measure_hw diag_c_ref "$BIN_DIR/c_ref" --diagnostics --db "$DB_PATH"
if [ -n "$ZIG_BIN" ]; then measure_hw diag_zig "$ZIG_BIN" --diagnostics --db "$DB_PATH"; fi
if [ -n "$RUST_BIN" ]; then measure_hw diag_rust "$RUST_BIN" --diagnostics --db "$DB_PATH"; fi

measure_hw search_compact_blood_m4 "$BIN_DIR/obelisk-cli" --search sqlite --limit 20 --snippet-tokens 24 --context-limit 0 --compact --db "$DB_PATH"
measure_hw search_compact_c_ref "$BIN_DIR/c_ref" --search sqlite --limit 20 --snippet-tokens 24 --context-limit 0 --compact --db "$DB_PATH"
if [ -n "$ZIG_BIN" ]; then measure_hw search_compact_zig "$ZIG_BIN" --search sqlite --limit 20 --db "$DB_PATH"; fi
if [ -n "$RUST_BIN" ]; then measure_hw search_compact_rust "$RUST_BIN" --search sqlite --limit 20 --db "$DB_PATH"; fi

measure_hw search_ctx6_blood_m4 "$BIN_DIR/obelisk-cli" --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --compact --db "$DB_PATH"
measure_hw search_ctx6_c_ref "$BIN_DIR/c_ref" --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6 --compact --db "$DB_PATH"

if [ -n "$SAMPLE_SESSION_ID" ]; then
  measure_hw session_blood_m4 "$BIN_DIR/obelisk-cli" --session "$SAMPLE_SESSION_ID" --compact --db "$DB_PATH"
  measure_hw session_c_ref "$BIN_DIR/c_ref" --session "$SAMPLE_SESSION_ID" --db "$DB_PATH"
  if [ -n "$ZIG_BIN" ]; then measure_hw session_zig "$ZIG_BIN" --session "$SAMPLE_SESSION_ID" --db "$DB_PATH"; fi
  if [ -n "$RUST_BIN" ]; then measure_hw session_rust "$RUST_BIN" --session "$SAMPLE_SESSION_ID" --db "$DB_PATH"; fi
fi

measure_hw scan_blood_m4 "$BIN_DIR/obelisk-cli" --scan "$CORPUS_PATH"
measure_hw scan_c_neon "$BIN_DIR/c_ref" --scan "$CORPUS_PATH"
if [ -n "$ZIG_BIN" ]; then measure_hw scan_zig "$ZIG_BIN" --scan "$CORPUS_PATH"; fi
if [ -n "$RUST_BIN" ]; then measure_hw scan_rust "$RUST_BIN" --scan "$CORPUS_PATH"; fi

if [ -n "$BLOOD_VIEWER_BIN" ] && "$BLOOD_VIEWER_BIN" --measure --db "$DB_PATH" >/dev/null 2>&1; then
  measure_hw viewer_blood_m4 "$BLOOD_VIEWER_BIN" --measure --db "$DB_PATH"
fi
if [ -f "$BIN_DIR/libobelisk_blood.dylib" ]; then
  measure_hw ffi_hook_500 "$BIN_DIR/c_ffi_hook" "$BIN_DIR/libobelisk_blood.dylib" "$DB_PATH" "$CORPUS_PATH" 500 sqlite
fi
if [ "$NODE_STATUS" = "ok" ] && [ "${OBELISK_SKIP_NODE_SEARCH:-0}" != "1" ]; then
  measure_hw search_node_optin_fast env OBELISK_BLOOD_CLI="$BIN_DIR/obelisk-cli" OBELISK_FAST_SEARCH=1 node "$NODE_CLI" --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6
  measure_hw search_node_core env -u OBELISK_BLOOD_CLI -u OBELISK_FAST_SEARCH OBELISK_HOME="$DB_HOME_DIR" node "$NODE_CLI" --search sqlite --limit 20 --snippet-tokens 24 --context-limit 6
fi

echo "=== UPTIME AFTER BENCHMARKS ==="
uptime
