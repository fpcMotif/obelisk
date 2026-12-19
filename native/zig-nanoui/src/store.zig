// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! UI-free SQLite read-only storage engine and ADR 0007 canonical session-detail
//! projection layer for Obelisk's Stage 1 Zig native viewer.
//! Deliberately never imports `nanoui`.

const std = @import("std");
const root = @This();
pub const types = @import("types.zig");
pub const paths = @import("paths.zig");

/// System `libsqlite3` C ABI bindings (compatible with Zig 0.18 where `@cImport` is removed).
pub const c = struct {
    pub const sqlite3 = opaque {};
    pub const sqlite3_stmt = opaque {};
    pub const sqlite3_int64 = i64;
    pub const sqlite3_uint64 = u64;
    pub const sqlite3_destructor_type = ?*align(1) const fn (?*anyopaque) callconv(.c) void;
    pub const sqlite3_exec_callback = ?*const fn (?*anyopaque, c_int, [*c][*c]u8, [*c][*c]u8) callconv(.c) c_int;

    pub const SQLITE_OK: c_int = 0;
    pub const SQLITE_ERROR: c_int = 1;
    pub const SQLITE_INTERNAL: c_int = 2;
    pub const SQLITE_PERM: c_int = 3;
    pub const SQLITE_ABORT: c_int = 4;
    pub const SQLITE_BUSY: c_int = 5;
    pub const SQLITE_LOCKED: c_int = 6;
    pub const SQLITE_NOMEM: c_int = 7;
    pub const SQLITE_READONLY: c_int = 8;
    pub const SQLITE_INTERRUPT: c_int = 9;
    pub const SQLITE_IOERR: c_int = 10;
    pub const SQLITE_CORRUPT: c_int = 11;
    pub const SQLITE_NOTFOUND: c_int = 12;
    pub const SQLITE_FULL: c_int = 13;
    pub const SQLITE_CANTOPEN: c_int = 14;
    pub const SQLITE_NOTADB: c_int = 26;
    pub const SQLITE_ROW: c_int = 100;
    pub const SQLITE_DONE: c_int = 101;

    pub const SQLITE_INTEGER: c_int = 1;
    pub const SQLITE_FLOAT: c_int = 2;
    pub const SQLITE_TEXT: c_int = 3;
    pub const SQLITE_BLOB: c_int = 4;
    pub const SQLITE_NULL: c_int = 5;

    pub const SQLITE_OPEN_READONLY: c_int = 0x00000001;
    pub const SQLITE_OPEN_READWRITE: c_int = 0x00000002;
    pub const SQLITE_OPEN_CREATE: c_int = 0x00000004;
    pub const SQLITE_OPEN_URI: c_int = 0x00000040;
    pub const SQLITE_OPEN_MEMORY: c_int = 0x00000080;
    pub const SQLITE_OPEN_NOMUTEX: c_int = 0x00008000;
    pub const SQLITE_OPEN_FULLMUTEX: c_int = 0x00010000;
    pub const SQLITE_OPEN_SHAREDCACHE: c_int = 0x00020000;
    pub const SQLITE_OPEN_PRIVATECACHE: c_int = 0x00040000;
    pub const SQLITE_OPEN_NOFOLLOW: c_int = 0x01000000;
    pub const SQLITE_OPEN_EXRESCODE: c_int = 0x02000000;

    pub const SQLITE_STATIC: sqlite3_destructor_type = null;
    pub const SQLITE_TRANSIENT: sqlite3_destructor_type = @ptrFromInt(std.math.maxInt(usize));

    pub extern "c" fn sqlite3_libversion() [*:0]const u8;
    pub extern "c" fn sqlite3_libversion_number() c_int;
    pub extern "c" fn sqlite3_open(filename: [*c]const u8, ppDb: [*c]?*sqlite3) c_int;
    pub extern "c" fn sqlite3_open_v2(filename: [*c]const u8, ppDb: [*c]?*sqlite3, flags: c_int, zVfs: [*c]const u8) c_int;
    pub extern "c" fn sqlite3_close(db: ?*sqlite3) c_int;
    pub extern "c" fn sqlite3_close_v2(db: ?*sqlite3) c_int;
    pub extern "c" fn sqlite3_exec(db: ?*sqlite3, sql: [*c]const u8, callback: sqlite3_exec_callback, arg: ?*anyopaque, errmsg: [*c][*c]u8) c_int;
    pub extern "c" fn sqlite3_free(ptr: ?*anyopaque) void;
    pub extern "c" fn sqlite3_errmsg(db: ?*sqlite3) [*c]const u8;
    pub extern "c" fn sqlite3_errstr(rc: c_int) [*c]const u8;
    pub extern "c" fn sqlite3_errcode(db: ?*sqlite3) c_int;
    pub extern "c" fn sqlite3_extended_errcode(db: ?*sqlite3) c_int;
    pub extern "c" fn sqlite3_busy_timeout(db: ?*sqlite3, ms: c_int) c_int;
    pub extern "c" fn sqlite3_db_readonly(db: ?*sqlite3, zDbName: [*c]const u8) c_int;
    pub extern "c" fn sqlite3_changes(db: ?*sqlite3) c_int;
    pub extern "c" fn sqlite3_last_insert_rowid(db: ?*sqlite3) sqlite3_int64;

    pub extern "c" fn sqlite3_prepare_v2(db: ?*sqlite3, zSql: [*c]const u8, nByte: c_int, ppStmt: [*c]?*sqlite3_stmt, pzTail: [*c][*c]const u8) c_int;
    pub extern "c" fn sqlite3_prepare_v3(db: ?*sqlite3, zSql: [*c]const u8, nByte: c_int, prepFlags: c_uint, ppStmt: [*c]?*sqlite3_stmt, pzTail: [*c][*c]const u8) c_int;
    pub extern "c" fn sqlite3_step(pStmt: ?*sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_reset(pStmt: ?*sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_clear_bindings(pStmt: ?*sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_finalize(pStmt: ?*sqlite3_stmt) c_int;

    pub extern "c" fn sqlite3_bind_blob(pStmt: ?*sqlite3_stmt, idx: c_int, val: ?*const anyopaque, n: c_int, destructor: sqlite3_destructor_type) c_int;
    pub extern "c" fn sqlite3_bind_double(pStmt: ?*sqlite3_stmt, idx: c_int, val: f64) c_int;
    pub extern "c" fn sqlite3_bind_int(pStmt: ?*sqlite3_stmt, idx: c_int, val: c_int) c_int;
    pub extern "c" fn sqlite3_bind_int64(pStmt: ?*sqlite3_stmt, idx: c_int, val: sqlite3_int64) c_int;
    pub extern "c" fn sqlite3_bind_null(pStmt: ?*sqlite3_stmt, idx: c_int) c_int;
    pub extern "c" fn sqlite3_bind_text(pStmt: ?*sqlite3_stmt, idx: c_int, val: [*c]const u8, n: c_int, destructor: sqlite3_destructor_type) c_int;
    pub extern "c" fn sqlite3_bind_parameter_count(pStmt: ?*sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_bind_parameter_index(pStmt: ?*sqlite3_stmt, zName: [*c]const u8) c_int;

    pub extern "c" fn sqlite3_column_count(pStmt: ?*sqlite3_stmt) c_int;
    pub extern "c" fn sqlite3_column_type(pStmt: ?*sqlite3_stmt, iCol: c_int) c_int;
    pub extern "c" fn sqlite3_column_name(pStmt: ?*sqlite3_stmt, N: c_int) [*c]const u8;
    pub extern "c" fn sqlite3_column_blob(pStmt: ?*sqlite3_stmt, iCol: c_int) ?*const anyopaque;
    pub extern "c" fn sqlite3_column_double(pStmt: ?*sqlite3_stmt, iCol: c_int) f64;
    pub extern "c" fn sqlite3_column_int(pStmt: ?*sqlite3_stmt, iCol: c_int) c_int;
    pub extern "c" fn sqlite3_column_int64(pStmt: ?*sqlite3_stmt, iCol: c_int) sqlite3_int64;
    pub extern "c" fn sqlite3_column_text(pStmt: ?*sqlite3_stmt, iCol: c_int) [*c]const u8;
    pub extern "c" fn sqlite3_column_bytes(pStmt: ?*sqlite3_stmt, iCol: c_int) c_int;
};

pub const StoreError = error{
    OutOfMemory,
    DatabaseNotFound,
    SqliteOpenFailed,
    SqlitePragmaFailed,
    SqlitePrepareFailed,
    SqliteStepFailed,
    InvalidQuery,
};

pub const ToolPresentationExtract = struct {
    file_path: ?[]const u8,
    arg_preview: []const u8,
    command: ?[]const u8,
    diff: ?types.ToolDiff,
};

const max_memory_file_bytes: usize = 1024 * 1024;
const max_fts_tokens: usize = 12;
const max_preview_bytes: usize = 100;

const RawToolCall = struct {
    id: []const u8,
    message_uuid: []const u8,
    session_id: []const u8,
    name: []const u8,
    presentation: types.ToolPresentation,
    input_json: []const u8,
    file_path: ?[]const u8,
};

const FtsAttemptError = error{
    FtsQueryRejected,
} || StoreError;

fn isEffectiveFilter(opt: ?[]const u8) ?[]const u8 {
    const val = opt orelse return null;
    if (val.len == 0) return null;
    if (std.mem.eql(u8, val, "all")) return null;
    return val;
}

fn isNonEmptyFilter(opt: ?[]const u8) ?[]const u8 {
    const val = opt orelse return null;
    if (val.len == 0) return null;
    return val;
}

fn isStr(opt: ?[]const u8, target: []const u8) bool {
    const s = opt orelse return false;
    return std.mem.eql(u8, s, target);
}

fn hasNonEmptyText(opt: ?[]const u8) bool {
    const s = opt orelse return false;
    return s.len > 0;
}

/// Truncates `s` to at most `max_bytes` bytes while guaranteeing the cut lands on
/// a valid UTF-8 codepoint boundary.
pub fn truncateUtf8(s: []const u8, max_bytes: usize) []const u8 {
    if (s.len <= max_bytes) return s;
    var end = max_bytes;
    while (end > 0 and (s[end] & 0xC0) == 0x80) {
        end -= 1;
    }
    return s[0..end];
}

fn isUnicodeSeparatorCodepoint(cp: u21) bool {
    if (cp < 0x80) return !std.ascii.isAlphanumeric(@intCast(cp));
    // Latin-1 supplement non-breaking space and punctuation (e.g. «, »).
    if (cp >= 0x00A0 and cp <= 0x00BF) return true;
    // General Unicode whitespace & punctuation (e.g. en/em dash, smart quotes, …).
    if (cp >= 0x2000 and cp <= 0x206F) return true;
    // CJK symbols and punctuation (e.g. ideographic space, 、, 。, 「, 」).
    if (cp >= 0x3000 and cp <= 0x303F) return true;
    // Fullwidth ASCII punctuation (`！`..`／`, `：`..`＠`, etc.) and BOM.
    if (cp >= 0xFF01 and cp <= 0xFF0F) return true;
    if (cp >= 0xFF1A and cp <= 0xFF20) return true;
    if (cp >= 0xFF3B and cp <= 0xFF40) return true;
    if (cp >= 0xFF5B and cp <= 0xFF65) return true;
    if (cp == 0xFEFF) return true;
    return false;
}

fn isFtsBooleanOperator(tok: []const u8) bool {
    return std.mem.eql(u8, tok, "AND") or
        std.mem.eql(u8, tok, "OR") or
        std.mem.eql(u8, tok, "NOT") or
        std.mem.eql(u8, tok, "NEAR");
}

/// Extracts up to 12 alphanumeric / identifier / multi-byte UTF-8 word tokens
/// (splitting on ASCII whitespace and punctuation while keeping `_` identifiers,
/// multi-byte UTF-8 letters, and CJK intact and stripping `"`), quoting each as
/// `"token"` joined by `" "` or `" OR "`.
pub fn buildSafeFtsQuery(
    arena: std.mem.Allocator,
    raw_query: []const u8,
    join_or: bool,
) std.mem.Allocator.Error![]const u8 {
    var raw_tokens: [max_fts_tokens + 8][]const u8 = undefined;
    var raw_count: usize = 0;

    var i: usize = 0;
    var tok_start: ?usize = null;

    while (i < raw_query.len) {
        const b = raw_query[i];
        if (b < 0x80) {
            if (std.ascii.isAlphanumeric(b) or b == '_') {
                if (tok_start == null) tok_start = i;
            } else {
                if (tok_start) |start| {
                    raw_tokens[raw_count] = raw_query[start..i];
                    raw_count += 1;
                    tok_start = null;
                    if (raw_count >= raw_tokens.len) break;
                }
            }
            i += 1;
        } else {
            const seq_len = std.unicode.utf8ByteSequenceLength(b) catch {
                if (tok_start) |start| {
                    raw_tokens[raw_count] = raw_query[start..i];
                    raw_count += 1;
                    tok_start = null;
                    if (raw_count >= raw_tokens.len) break;
                }
                i += 1;
                continue;
            };
            if (i + seq_len > raw_query.len) {
                if (tok_start) |start| {
                    raw_tokens[raw_count] = raw_query[start..i];
                    raw_count += 1;
                    tok_start = null;
                }
                break;
            }
            const cp = std.unicode.utf8Decode(raw_query[i .. i + seq_len]) catch {
                if (tok_start) |start| {
                    raw_tokens[raw_count] = raw_query[start..i];
                    raw_count += 1;
                    tok_start = null;
                    if (raw_count >= raw_tokens.len) break;
                }
                i += 1;
                continue;
            };
            if (isUnicodeSeparatorCodepoint(cp)) {
                if (tok_start) |start| {
                    raw_tokens[raw_count] = raw_query[start..i];
                    raw_count += 1;
                    tok_start = null;
                    if (raw_count >= raw_tokens.len) break;
                }
            } else {
                if (tok_start == null) tok_start = i;
            }
            i += seq_len;
        }
    }

    if (tok_start) |start| {
        if (raw_count < raw_tokens.len and start < raw_query.len) {
            raw_tokens[raw_count] = raw_query[start..];
            raw_count += 1;
        }
    }

    if (raw_count == 0) return "";

    var has_non_operator = false;
    for (raw_tokens[0..raw_count]) |tok| {
        if (!isFtsBooleanOperator(tok)) {
            has_non_operator = true;
            break;
        }
    }

    var tokens: [max_fts_tokens][]const u8 = undefined;
    var token_count: usize = 0;
    for (raw_tokens[0..raw_count]) |tok| {
        if (has_non_operator and isFtsBooleanOperator(tok)) continue;
        tokens[token_count] = tok;
        token_count += 1;
        if (token_count >= max_fts_tokens) break;
    }
    if (token_count == 0) return "";

    const sep: []const u8 = if (join_or) " OR " else " ";
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(arena);

    for (tokens[0..token_count], 0..) |tok, idx| {
        if (idx > 0) try out.appendSlice(arena, sep);
        try out.append(arena, '"');
        for (tok) |ch| {
            if (ch != '"') try out.append(arena, ch);
        }
        try out.append(arena, '"');
    }
    return try out.toOwnedSlice(arena);
}

fn compactPreviewAlloc(arena: std.mem.Allocator, raw: []const u8) std.mem.Allocator.Error![]const u8 {
    const trimmed = std.mem.trim(u8, raw, " \t\r\n");
    if (trimmed.len == 0) return "";

    var buf: [max_preview_bytes + 4]u8 = undefined;
    var out_len: usize = 0;
    var prev_space = false;

    for (trimmed) |ch| {
        const is_ws = (ch == ' ' or ch == '\t' or ch == '\r' or ch == '\n');
        if (is_ws) {
            if (!prev_space and out_len < buf.len) {
                buf[out_len] = ' ';
                out_len += 1;
            }
            prev_space = true;
        } else {
            if (out_len >= buf.len) break;
            buf[out_len] = ch;
            out_len += 1;
            prev_space = false;
        }
    }
    const capped = truncateUtf8(buf[0..out_len], max_preview_bytes);
    return arena.dupe(u8, capped);
}

fn computeStringPairDiff(
    arena: std.mem.Allocator,
    file_path: ?[]const u8,
    old_str: []const u8,
    new_str: []const u8,
) std.mem.Allocator.Error!types.ToolDiff {
    var old_list: std.ArrayList([]const u8) = .empty;
    defer old_list.deinit(arena);
    var old_it = std.mem.splitScalar(u8, old_str, '\n');
    while (old_it.next()) |line| {
        try old_list.append(arena, line);
    }

    var new_list: std.ArrayList([]const u8) = .empty;
    defer new_list.deinit(arena);
    var new_it = std.mem.splitScalar(u8, new_str, '\n');
    while (new_it.next()) |line| {
        try new_list.append(arena, line);
    }

    const old_lines = old_list.items;
    const new_lines = new_list.items;

    var prefix: usize = 0;
    while (prefix < old_lines.len and prefix < new_lines.len and std.mem.eql(u8, old_lines[prefix], new_lines[prefix])) {
        prefix += 1;
    }

    var suffix: usize = 0;
    while (suffix < old_lines.len - prefix and
        suffix < new_lines.len - prefix and
        std.mem.eql(u8, old_lines[old_lines.len - 1 - suffix], new_lines[new_lines.len - 1 - suffix]))
    {
        suffix += 1;
    }

    var lines: std.ArrayList(types.DiffLine) = .empty;
    errdefer lines.deinit(arena);

    var idx: usize = 0;
    while (idx < prefix) : (idx += 1) {
        const line_no: u32 = @intCast(idx + 1);
        try lines.append(arena, .{
            .kind = .context,
            .text = try arena.dupe(u8, old_lines[idx]),
            .old_line = line_no,
            .new_line = line_no,
        });
    }

    var dels: u32 = 0;
    idx = prefix;
    while (idx < old_lines.len - suffix) : (idx += 1) {
        try lines.append(arena, .{
            .kind = .del,
            .text = try arena.dupe(u8, old_lines[idx]),
            .old_line = @intCast(idx + 1),
            .new_line = null,
        });
        dels += 1;
    }

    var adds: u32 = 0;
    idx = prefix;
    while (idx < new_lines.len - suffix) : (idx += 1) {
        try lines.append(arena, .{
            .kind = .add,
            .text = try arena.dupe(u8, new_lines[idx]),
            .old_line = null,
            .new_line = @intCast(idx + 1),
        });
        adds += 1;
    }

    idx = 0;
    while (idx < suffix) : (idx += 1) {
        const old_idx = old_lines.len - suffix + idx;
        const new_idx = new_lines.len - suffix + idx;
        try lines.append(arena, .{
            .kind = .context,
            .text = try arena.dupe(u8, old_lines[old_idx]),
            .old_line = @intCast(old_idx + 1),
            .new_line = @intCast(new_idx + 1),
        });
    }

    return .{
        .file_path = file_path,
        .adds = adds,
        .dels = dels,
        .lines = try lines.toOwnedSlice(arena),
    };
}

fn parseHunkNumbers(header: []const u8) ?struct { old_start: u32, new_start: u32 } {
    // Expected form: `@@ -<old>[,<cnt>] +<new>[,<cnt>] @@...`
    if (!std.mem.startsWith(u8, header, "@@")) return null;
    const minus_pos = std.mem.indexOfScalarPos(u8, header, 2, '-') orelse return null;
    var pos = minus_pos + 1;
    var old_end = pos;
    while (old_end < header.len and std.ascii.isDigit(header[old_end])) : (old_end += 1) {}
    if (old_end == pos) return null;
    const old_start = std.fmt.parseInt(u32, header[pos..old_end], 10) catch return null;

    const plus_pos = std.mem.indexOfScalarPos(u8, header, old_end, '+') orelse return null;
    pos = plus_pos + 1;
    var new_end = pos;
    while (new_end < header.len and std.ascii.isDigit(header[new_end])) : (new_end += 1) {}
    if (new_end == pos) return null;
    const new_start = std.fmt.parseInt(u32, header[pos..new_end], 10) catch return null;

    return .{
        .old_start = if (old_start == 0) 1 else old_start,
        .new_start = if (new_start == 0) 1 else new_start,
    };
}

fn parseUnifiedPatchDiff(
    arena: std.mem.Allocator,
    initial_file_path: ?[]const u8,
    patch_text: []const u8,
) std.mem.Allocator.Error!struct { diff: ?types.ToolDiff, inferred_path: ?[]const u8 } {
    var inferred_path: ?[]const u8 = initial_file_path;
    var lines: std.ArrayList(types.DiffLine) = .empty;
    errdefer lines.deinit(arena);

    var old_no: u32 = 1;
    var new_no: u32 = 1;
    var adds: u32 = 0;
    var dels: u32 = 0;
    var saw_hunk_or_header = false;

    var it = std.mem.splitScalar(u8, patch_text, '\n');
    while (it.next()) |raw_line| {
        const line = if (raw_line.len > 0 and raw_line[raw_line.len - 1] == '\r')
            raw_line[0 .. raw_line.len - 1]
        else
            raw_line;

        if (line.len == 0) continue;

        if (std.mem.startsWith(u8, line, "*** ")) {
            saw_hunk_or_header = true;
            if (inferred_path == null) {
                const prefixes = [_][]const u8{
                    "*** Update File: ",
                    "*** Add File: ",
                    "*** Delete File: ",
                };
                for (prefixes) |pfx| {
                    if (std.mem.startsWith(u8, line, pfx)) {
                        const p = std.mem.trim(u8, line[pfx.len..], " \t");
                        if (p.len > 0) inferred_path = try arena.dupe(u8, p);
                    }
                }
            }
            continue;
        }
        if (std.mem.startsWith(u8, line, "diff --git ") or
            std.mem.startsWith(u8, line, "index ") or
            std.mem.startsWith(u8, line, "new file mode ") or
            std.mem.startsWith(u8, line, "deleted file mode ") or
            std.mem.startsWith(u8, line, "\\ No newline"))
        {
            saw_hunk_or_header = true;
            continue;
        }
        if (std.mem.eql(u8, line, "---") or std.mem.startsWith(u8, line, "--- ")) {
            saw_hunk_or_header = true;
            continue;
        }
        if (std.mem.eql(u8, line, "+++") or std.mem.startsWith(u8, line, "+++ ")) {
            saw_hunk_or_header = true;
            if (inferred_path == null and line.len > 4) {
                var p = std.mem.trim(u8, line[4..], " \t");
                if (!std.mem.eql(u8, p, "/dev/null")) {
                    if (std.mem.startsWith(u8, p, "b/") or std.mem.startsWith(u8, p, "a/")) {
                        p = p[2..];
                    }
                    if (p.len > 0) inferred_path = try arena.dupe(u8, p);
                }
            }
            continue;
        }
        if (std.mem.startsWith(u8, line, "@@")) {
            saw_hunk_or_header = true;
            if (parseHunkNumbers(line)) |nums| {
                old_no = nums.old_start;
                new_no = nums.new_start;
            }
            continue;
        }

        switch (line[0]) {
            '+' => {
                try lines.append(arena, .{
                    .kind = .add,
                    .text = try arena.dupe(u8, line[1..]),
                    .old_line = null,
                    .new_line = new_no,
                });
                new_no += 1;
                adds += 1;
            },
            '-' => {
                try lines.append(arena, .{
                    .kind = .del,
                    .text = try arena.dupe(u8, line[1..]),
                    .old_line = old_no,
                    .new_line = null,
                });
                old_no += 1;
                dels += 1;
            },
            ' ' => {
                try lines.append(arena, .{
                    .kind = .context,
                    .text = try arena.dupe(u8, line[1..]),
                    .old_line = old_no,
                    .new_line = new_no,
                });
                old_no += 1;
                new_no += 1;
            },
            else => {},
        }
    }

    if (lines.items.len == 0 and !saw_hunk_or_header) {
        return .{ .diff = null, .inferred_path = inferred_path };
    }
    if (lines.items.len == 0) {
        return .{ .diff = null, .inferred_path = inferred_path };
    }

    return .{
        .diff = .{
            .file_path = inferred_path,
            .adds = adds,
            .dels = dels,
            .lines = try lines.toOwnedSlice(arena),
        },
        .inferred_path = inferred_path,
    };
}

fn getJsonString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = obj.get(key) orelse return null;
    return switch (val) {
        .string => |s| s,
        else => null,
    };
}

fn getNonEmptyJsonString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const s = getJsonString(obj, key) orelse return null;
    if (s.len == 0) return null;
    return s;
}

/// Provider-neutral tool call input presentation extractor (ADR 0007: `tool_name` is
/// never used for provider branching). Gracefully handles empty, non-JSON, or truncated
/// JSON strings without failing.
pub fn extractToolPresentation(
    arena: std.mem.Allocator,
    tool_name: []const u8,
    col_file_path: ?[]const u8,
    input_json: []const u8,
) std.mem.Allocator.Error!ToolPresentationExtract {
    _ = tool_name;

    var file_path: ?[]const u8 = if (col_file_path) |fp|
        (if (fp.len > 0) try arena.dupe(u8, fp) else null)
    else
        null;

    const trimmed = std.mem.trim(u8, input_json, " \t\r\n");
    if (trimmed.len == 0) {
        const preview = if (file_path) |fp| try arena.dupe(u8, truncateUtf8(fp, max_preview_bytes)) else "";
        return .{
            .file_path = file_path,
            .arg_preview = preview,
            .command = null,
            .diff = null,
        };
    }

    var parsed = std.json.parseFromSlice(std.json.Value, arena, trimmed, .{}) catch {
        // Non-JSON or truncated JSON (e.g. raw apply_patch payload or partial stream).
        var raw_diff: ?types.ToolDiff = null;
        if (std.mem.startsWith(u8, trimmed, "*** Begin Patch") or std.mem.startsWith(u8, trimmed, "@@") or std.mem.startsWith(u8, trimmed, "diff --git ")) {
            const patch_res = try parseUnifiedPatchDiff(arena, file_path, trimmed);
            file_path = patch_res.inferred_path;
            raw_diff = patch_res.diff;
        }
        const preview = if (file_path) |fp|
            try arena.dupe(u8, truncateUtf8(fp, max_preview_bytes))
        else
            try compactPreviewAlloc(arena, trimmed);
        return .{
            .file_path = file_path,
            .arg_preview = preview,
            .command = null,
            .diff = raw_diff,
        };
    };
    defer parsed.deinit();

    switch (parsed.value) {
        .string => |s| {
            var str_diff: ?types.ToolDiff = null;
            if (std.mem.startsWith(u8, s, "*** Begin Patch") or std.mem.startsWith(u8, s, "@@") or std.mem.startsWith(u8, s, "diff --git ")) {
                const patch_res = try parseUnifiedPatchDiff(arena, file_path, s);
                file_path = patch_res.inferred_path;
                str_diff = patch_res.diff;
            }
            const preview = if (file_path) |fp|
                try arena.dupe(u8, truncateUtf8(fp, max_preview_bytes))
            else
                try arena.dupe(u8, truncateUtf8(s, max_preview_bytes));
            return .{
                .file_path = file_path,
                .arg_preview = preview,
                .command = null,
                .diff = str_diff,
            };
        },
        .object => |obj| {
            if (file_path == null) {
                const fp_keys = [_][]const u8{ "file_path", "path", "TargetFile" };
                for (fp_keys) |k| {
                    if (getNonEmptyJsonString(obj, k)) |s| {
                        file_path = try arena.dupe(u8, s);
                        break;
                    }
                }
            }

            var command: ?[]const u8 = null;
            const cmd_keys = [_][]const u8{ "command", "CommandLine", "cmd" };
            for (cmd_keys) |k| {
                if (getNonEmptyJsonString(obj, k)) |s| {
                    command = try arena.dupe(u8, s);
                    break;
                }
            }

            var diff: ?types.ToolDiff = null;
            const edit_pairs = [_][2][]const u8{
                .{ "old_string", "new_string" },
                .{ "oldText", "newText" },
                .{ "TargetContent", "ReplacementContent" },
            };
            for (edit_pairs) |pair| {
                const old_s = getJsonString(obj, pair[0]);
                const new_s = getJsonString(obj, pair[1]);
                if (old_s != null and new_s != null) {
                    diff = try computeStringPairDiff(arena, file_path, old_s.?, new_s.?);
                    break;
                }
            }
            if (diff == null) {
                const patch_str = getNonEmptyJsonString(obj, "patch") orelse getNonEmptyJsonString(obj, "diff");
                if (patch_str) |ps| {
                    const patch_res = try parseUnifiedPatchDiff(arena, file_path, ps);
                    if (file_path == null) file_path = patch_res.inferred_path;
                    diff = patch_res.diff;
                }
            }

            var arg_preview: ?[]const u8 = null;
            const preview_keys = [_][]const u8{
                "file_path",
                "command",
                "CommandLine",
                "path",
                "TargetFile",
                "query",
                "description",
                "pattern",
                "url",
                "name",
                "title",
                "cmd",
                "skill",
            };
            for (preview_keys) |k| {
                if (getNonEmptyJsonString(obj, k)) |s| {
                    arg_preview = try arena.dupe(u8, truncateUtf8(s, max_preview_bytes));
                    break;
                }
            }
            if (arg_preview == null) {
                if (file_path) |fp| {
                    arg_preview = try arena.dupe(u8, truncateUtf8(fp, max_preview_bytes));
                }
            }
            if (arg_preview == null) {
                for (obj.values()) |v| {
                    if (v == .string and v.string.len > 0 and v.string.len <= max_preview_bytes) {
                        arg_preview = try arena.dupe(u8, truncateUtf8(v.string, max_preview_bytes));
                        break;
                    }
                }
            }
            if (arg_preview == null) {
                arg_preview = try compactPreviewAlloc(arena, trimmed);
            }

            return .{
                .file_path = file_path,
                .arg_preview = arg_preview.?,
                .command = command,
                .diff = diff,
            };
        },
        else => {
            const preview = if (file_path) |fp|
                try arena.dupe(u8, truncateUtf8(fp, max_preview_bytes))
            else
                try compactPreviewAlloc(arena, trimmed);
            return .{
                .file_path = file_path,
                .arg_preview = preview,
                .command = null,
                .diff = null,
            };
        },
    }
}

fn readRegularFileUpTo1MiB(arena: std.mem.Allocator, file_path: []const u8) std.mem.Allocator.Error!?[]const u8 {
    var path_buf: [paths.max_fs_path + 1]u8 = undefined;
    const path_z = paths.toStackZ(&path_buf, file_path) orelse return null;
    const st = paths.statPathZ(path_z.ptr) orelse return null;
    if (!st.isRegularFile()) return null;

    const fp = std.c.fopen(path_z.ptr, "rb") orelse return null;
    defer _ = std.c.fclose(fp);

    const cap: usize = @intCast(@min(st.size, @as(u64, max_memory_file_bytes)));
    if (cap == 0) {
        // Still try a small read in case stat reported 0 on a synthetic file, else return "".
        var probe: [256]u8 = undefined;
        const n = std.c.fread(&probe, 1, probe.len, fp);
        if (n == 0) return "";
        return try arena.dupe(u8, probe[0..n]);
    }

    const buf = try arena.alloc(u8, cap);
    var total: usize = 0;
    while (total < cap) {
        const n = std.c.fread(buf[total..].ptr, 1, cap - total, fp);
        if (n == 0) break;
        total += n;
    }
    return buf[0..total];
}

/// Exact Zig port of `assembleMessages` in `packages/core/src/session-detail.ts:196-371` (ADR 0007).
/// Contains zero provider/source switches and zero message-text heuristics.
fn assembleMessages(
    arena: std.mem.Allocator,
    raw_messages: []types.AssembledMessage,
    tool_calls: []const RawToolCall,
    tool_results: []const types.ToolResult,
    subagents: []const types.SubagentInfo,
    workflows: []const types.WorkflowInfo,
) std.mem.Allocator.Error![]const types.AssembledMessage {
    if (raw_messages.len == 0) return &.{};

    // 1. Map visible message UUIDs -> index in `raw_messages`.
    var visible_msg_uuids: std.StringHashMapUnmanaged(usize) = .empty;
    defer visible_msg_uuids.deinit(arena);
    try visible_msg_uuids.ensureTotalCapacity(arena, @intCast(raw_messages.len));
    for (raw_messages, 0..) |msg, idx| {
        visible_msg_uuids.putAssumeCapacity(msg.uuid, idx);
    }

    // Filter tool calls and tool results to visible messages.
    var visible_calls: std.ArrayList(RawToolCall) = .empty;
    defer visible_calls.deinit(arena);
    var visible_call_ids: std.StringHashMapUnmanaged(void) = .empty;
    defer visible_call_ids.deinit(arena);

    for (tool_calls) |tc| {
        if (visible_msg_uuids.contains(tc.message_uuid)) {
            try visible_calls.append(arena, tc);
            try visible_call_ids.put(arena, tc.id, {});
        }
    }

    var results_by_call_id: std.StringHashMapUnmanaged(types.ToolResult) = .empty;
    defer results_by_call_id.deinit(arena);
    var attached_result_msg_uuids: std.StringHashMapUnmanaged(void) = .empty;
    defer attached_result_msg_uuids.deinit(arena);

    for (tool_results) |tr| {
        if (!visible_msg_uuids.contains(tr.message_uuid)) continue;
        try results_by_call_id.put(arena, tr.tool_use_id, tr);
        if (visible_call_ids.contains(tr.tool_use_id)) {
            try attached_result_msg_uuids.put(arena, tr.message_uuid, {});
        }
    }

    // 2. Index subagents and workflows by `parent_tool_use_id`.
    var subagents_by_call_id: std.StringHashMapUnmanaged(types.SubagentInfo) = .empty;
    defer subagents_by_call_id.deinit(arena);
    for (subagents) |sa| {
        if (isNonEmptyFilter(sa.parent_tool_use_id)) |ptid| {
            try subagents_by_call_id.put(arena, ptid, sa);
        }
    }

    var workflows_by_call_id: std.StringHashMapUnmanaged(types.WorkflowInfo) = .empty;
    defer workflows_by_call_id.deinit(arena);
    for (workflows) |wf| {
        if (isNonEmptyFilter(wf.parent_tool_use_id)) |ptid| {
            try workflows_by_call_id.put(arena, ptid, wf);
        }
    }

    // Build `AssembledToolCall` lists per message UUID, preserving `tc.rowid` order.
    var calls_by_msg_uuid: std.StringHashMapUnmanaged(std.ArrayList(types.AssembledToolCall)) = .empty;
    defer calls_by_msg_uuid.deinit(arena);

    for (visible_calls.items) |tc| {
        const pres = try extractToolPresentation(arena, tc.name, tc.file_path, tc.input_json);
        const assembled_call: types.AssembledToolCall = .{
            .id = tc.id,
            .name = tc.name,
            .presentation = tc.presentation,
            .input_json = tc.input_json,
            .file_path = pres.file_path,
            .arg_preview = pres.arg_preview,
            .command = pres.command,
            .diff = pres.diff,
            .result = results_by_call_id.get(tc.id),
            .subagent = subagents_by_call_id.get(tc.id),
            .workflow = workflows_by_call_id.get(tc.id),
        };
        const gop = try calls_by_msg_uuid.getOrPut(arena, tc.message_uuid);
        if (!gop.found_existing) {
            gop.value_ptr.* = .empty;
        }
        try gop.value_ptr.append(arena, assembled_call);
    }

    for (raw_messages) |*msg| {
        if (calls_by_msg_uuid.getPtr(msg.uuid)) |list_ptr| {
            if (list_ptr.items.len > 0) {
                msg.tool_calls = try list_ptr.toOwnedSlice(arena);
            }
        }
    }

    // 4. Parent-linked thinking pass (`{parent.uuid}:think*`).
    var attached_thinking: std.StringHashMapUnmanaged(void) = .empty;
    defer attached_thinking.deinit(arena);

    for (raw_messages) |msg| {
        if (!isStr(msg.type, "assistant") or !isStr(msg.content_type, "thinking")) continue;
        const parent_uuid = msg.parent_uuid orelse continue;
        const parent_idx = visible_msg_uuids.get(parent_uuid) orelse continue;
        const parent = &raw_messages[parent_idx];

        if (!isStr(parent.type, "assistant") or isStr(parent.content_type, "thinking")) continue;
        if (msg.uuid.len < parent.uuid.len + ":think".len) continue;
        if (!std.mem.startsWith(u8, msg.uuid, parent.uuid)) continue;
        if (!std.mem.startsWith(u8, msg.uuid[parent.uuid.len..], ":think")) continue;

        const chunk = msg.text orelse "";
        if (parent.thinking) |existing| {
            if (existing.len > 0) {
                parent.thinking = try arena.print("{s}\n\n{s}", .{ existing, chunk });
            } else {
                parent.thinking = chunk;
            }
        } else {
            parent.thinking = chunk;
        }
        try attached_thinking.put(arena, msg.uuid, {});
    }

    // 5. Main output pass.
    var output: std.ArrayList(types.AssembledMessage) = .empty;
    errdefer output.deinit(arena);

    var index: usize = 0;
    while (index < raw_messages.len) : (index += 1) {
        const message = raw_messages[index];
        if (attached_thinking.contains(message.uuid)) continue;
        if (omitToolResultMessage(message, &attached_result_msg_uuids)) continue;

        if (isStr(message.type, "assistant") and isStr(message.content_type, "thinking")) {
            var thinking_buf: std.ArrayList(u8) = .empty;
            try thinking_buf.appendSlice(arena, message.text orelse "");

            var next_index = index + 1;
            while (next_index < raw_messages.len and
                isStr(raw_messages[next_index].type, "assistant") and
                isStr(raw_messages[next_index].content_type, "thinking")) : (next_index += 1)
            {
                if (!attached_thinking.contains(raw_messages[next_index].uuid)) {
                    try thinking_buf.appendSlice(arena, "\n\n");
                    try thinking_buf.appendSlice(arena, raw_messages[next_index].text orelse "");
                }
            }

            const joined_thinking = try thinking_buf.toOwnedSlice(arena);
            if (next_index < raw_messages.len and
                isStr(raw_messages[next_index].type, "assistant") and
                !isStr(raw_messages[next_index].content_type, "thinking"))
            {
                raw_messages[next_index].thinking = joined_thinking;
                index = next_index - 1;
                continue;
            }

            var standalone = message;
            standalone.text = joined_thinking;
            standalone.content_type = "thinking";
            try output.append(arena, standalone);
            index = next_index - 1;
            continue;
        }

        if (isStr(message.type, "assistant") and isStr(message.content_type, "tool_use")) {
            var merged = message;
            var merged_calls: std.ArrayList(types.AssembledToolCall) = .empty;
            try merged_calls.appendSlice(arena, message.tool_calls);

            const skill_only = (merged_calls.items.len == 1 and merged_calls.items[0].presentation == .skill);
            var next_index = index + 1;
            while (next_index < raw_messages.len) {
                const next = raw_messages[next_index];
                if (attached_thinking.contains(next.uuid) or omitToolResultMessage(next, &attached_result_msg_uuids)) {
                    next_index += 1;
                    continue;
                }
                if (isStr(next.content_type, "skill_instructions") and hasNonEmptyText(next.text)) {
                    merged.skill_md = next.text;
                    next_index += 1;
                    continue;
                }
                if (!skill_only and isStr(next.type, "assistant") and isStr(next.content_type, "tool_use")) {
                    try merged_calls.appendSlice(arena, next.tool_calls);
                    if (hasNonEmptyText(next.text) and !hasNonEmptyText(merged.text)) {
                        merged.text = next.text;
                    }
                    next_index += 1;
                    continue;
                }
                break;
            }
            merged.tool_calls = if (merged_calls.items.len > 0) try merged_calls.toOwnedSlice(arena) else &.{};
            try output.append(arena, merged);
            index = next_index - 1;
            continue;
        }

        var assembled = message;
        if (isStr(message.type, "assistant") and
            !isStr(message.content_type, "tool_use") and
            !isStr(message.content_type, "thinking"))
        {
            var merged_calls: std.ArrayList(types.AssembledToolCall) = .empty;
            try merged_calls.appendSlice(arena, message.tool_calls);

            var next_index = index + 1;
            while (next_index < raw_messages.len) {
                const next = raw_messages[next_index];
                if (attached_thinking.contains(next.uuid) or omitToolResultMessage(next, &attached_result_msg_uuids)) {
                    next_index += 1;
                    continue;
                }
                if (isStr(next.type, "assistant") and isStr(next.content_type, "tool_use")) {
                    try merged_calls.appendSlice(arena, next.tool_calls);
                    next_index += 1;
                    continue;
                }
                break;
            }
            assembled.tool_calls = if (merged_calls.items.len > 0) try merged_calls.toOwnedSlice(arena) else &.{};
            index = next_index - 1;
        }
        try output.append(arena, assembled);
    }

    return try output.toOwnedSlice(arena);
}

fn omitToolResultMessage(
    msg: types.AssembledMessage,
    attached_result_msg_uuids: *const std.StringHashMapUnmanaged(void),
) bool {
    if (!isStr(msg.content_type, "tool_result")) return false;
    if (attached_result_msg_uuids.contains(msg.uuid)) return true;
    const txt = msg.text orelse return true;
    return txt.len == 0;
}

pub const Store = struct {
    gpa: std.mem.Allocator,
    path_buf: [paths.max_fs_path + 1]u8 = @splat(0),
    path_len: usize = 0,
    opts: types.OpenOptions = .{},
    db: ?*c.sqlite3 = null,

    last_err_buf: [512]u8 = @splat(0),
    last_err_len: usize = 0,

    // Cached schema flags inspected at open / reopen time.
    has_messages_fts: bool = false,
    has_memories_table: bool = false,
    has_memories_fts: bool = false,
    memories_has_body: bool = false,
    memories_has_updated_at: bool = false,
    memories_has_content_hash: bool = false,

    has_sessions_table: bool = false,
    has_messages_table: bool = false,
    has_tool_calls_table: bool = false,
    has_tool_results_table: bool = false,
    has_subagents_table: bool = false,
    has_workflows_table: bool = false,
    has_workflow_agents_table: bool = false,
    has_summaries_table: bool = false,
    has_index_state_table: bool = false,
    sessions_has_project_path: bool = false,
    sessions_has_started_by: bool = false,
    messages_has_harness_kind: bool = false,

    pub const buildSafeFtsQuery = root.buildSafeFtsQuery;
    pub const extractToolPresentation = root.extractToolPresentation;

    pub fn openReadOnly(
        gpa: std.mem.Allocator,
        db_path: []const u8,
        opts: types.OpenOptions,
    ) StoreError!Store {
        if (db_path.len == 0 or db_path.len > paths.max_fs_path) return error.DatabaseNotFound;
        if (std.mem.indexOfScalar(u8, db_path, 0) != null) return error.DatabaseNotFound;

        var self: Store = .{
            .gpa = gpa,
            .path_len = db_path.len,
            .opts = opts,
        };
        @memcpy(self.path_buf[0..db_path.len], db_path);
        self.path_buf[db_path.len] = 0;

        try self.openInternal();
        return self;
    }

    pub fn close(self: *Store) void {
        if (self.db) |handle| {
            _ = c.sqlite3_close_v2(handle);
            self.db = null;
        }
    }

    pub fn reopen(self: *Store) StoreError!void {
        self.close();
        try self.openInternal();
    }

    pub fn lastErrorMessage(self: *const Store) []const u8 {
        if (self.last_err_len > 0) {
            return self.last_err_buf[0..self.last_err_len];
        }
        if (self.db) |handle| {
            if (c.sqlite3_errmsg(handle)) |ptr| {
                const msg = std.mem.span(@as([*:0]const u8, @ptrCast(ptr)));
                if (!std.mem.eql(u8, msg, "not an error")) return msg;
            }
        }
        return "";
    }

    pub fn dbPath(self: *const Store) []const u8 {
        return self.path_buf[0..self.path_len];
    }

    fn dbPathZ(self: *const Store) [:0]const u8 {
        return self.path_buf[0..self.path_len :0];
    }

    fn setErrorText(self: *Store, msg: []const u8) void {
        const n = @min(msg.len, self.last_err_buf.len);
        @memcpy(self.last_err_buf[0..n], msg[0..n]);
        self.last_err_len = n;
    }

    fn captureDbError(self: *Store, handle: ?*c.sqlite3, fallback: []const u8) void {
        if (handle) |h| {
            if (c.sqlite3_errmsg(h)) |ptr| {
                const span = std.mem.span(@as([*:0]const u8, @ptrCast(ptr)));
                if (span.len > 0) {
                    self.setErrorText(span);
                    return;
                }
            }
        }
        self.setErrorText(fallback);
    }

    fn resetSchemaFlags(self: *Store) void {
        self.has_messages_fts = false;
        self.has_memories_table = false;
        self.has_memories_fts = false;
        self.memories_has_body = false;
        self.memories_has_updated_at = false;
        self.memories_has_content_hash = false;
        self.has_sessions_table = false;
        self.has_messages_table = false;
        self.has_tool_calls_table = false;
        self.has_tool_results_table = false;
        self.has_subagents_table = false;
        self.has_workflows_table = false;
        self.has_workflow_agents_table = false;
        self.has_summaries_table = false;
        self.has_index_state_table = false;
        self.sessions_has_project_path = false;
        self.sessions_has_started_by = false;
        self.messages_has_harness_kind = false;
    }

    fn openInternal(self: *Store) StoreError!void {
        self.last_err_len = 0;
        self.resetSchemaFlags();

        const path_z = self.dbPathZ();
        const st = paths.statPathZ(path_z.ptr) orelse {
            self.setErrorText("database file not found");
            return error.DatabaseNotFound;
        };
        if (st.isDir()) {
            self.setErrorText("database path is a directory");
            return error.DatabaseNotFound;
        }

        self.openConnection() catch |err| {
            const helper = self.openWalSidecarHelper() orelse return err;
            defer _ = c.sqlite3_close_v2(helper);
            self.last_err_len = 0;
            self.resetSchemaFlags();
            try self.openConnection();
        };
    }

    fn openWalSidecarHelper(self: *const Store) ?*c.sqlite3 {
        var shm_buf: [paths.max_fs_path + 5]u8 = undefined;
        const shm_z = std.mem.printSentinel(&shm_buf, "{s}-shm", .{self.dbPath()}, 0) catch return null;
        if (paths.statPathZ(shm_z.ptr) != null) return null;

        var raw_db: ?*c.sqlite3 = null;
        const open_flags = c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_NOMUTEX;
        const open_rc = c.sqlite3_open_v2(self.dbPathZ().ptr, &raw_db, open_flags, null);
        if (open_rc == c.SQLITE_OK and
            c.sqlite3_exec(raw_db, "SELECT 1 FROM sqlite_master LIMIT 1;", null, null, null) == c.SQLITE_OK)
        {
            return raw_db;
        }
        if (raw_db) |h| _ = c.sqlite3_close_v2(h);
        return null;
    }

    fn openConnection(self: *Store) StoreError!void {
        const path_z = self.dbPathZ();
        var raw_db: ?*c.sqlite3 = null;
        const open_flags = c.SQLITE_OPEN_READONLY | c.SQLITE_OPEN_NOMUTEX;
        const rc = c.sqlite3_open_v2(path_z.ptr, &raw_db, open_flags, null);
        if (rc != c.SQLITE_OK or raw_db == null) {
            self.captureDbError(raw_db, "sqlite3_open_v2 failed");
            if (raw_db) |h| _ = c.sqlite3_close_v2(h);
            return if (rc == c.SQLITE_CANTOPEN and paths.statPathZ(path_z.ptr) == null)
                error.DatabaseNotFound
            else
                error.SqliteOpenFailed;
        }
        self.db = raw_db;
        errdefer self.close();

        var pragma_buf: [128]u8 = undefined;
        const p_busy = std.mem.printSentinel(&pragma_buf, "PRAGMA busy_timeout = {d};", .{self.opts.busy_timeout_ms}, 0) catch unreachable;
        try self.execPragma(p_busy);

        const p_cache = std.mem.printSentinel(&pragma_buf, "PRAGMA cache_size = {d};", .{self.opts.cache_size_kib}, 0) catch unreachable;
        try self.execPragma(p_cache);

        try self.execPragma("PRAGMA temp_store = MEMORY;");

        const p_mmap = std.mem.printSentinel(&pragma_buf, "PRAGMA mmap_size = {d};", .{self.opts.mmap_size_bytes}, 0) catch unreachable;
        try self.execPragma(p_mmap);

        try self.execPragma("PRAGMA query_only = ON;");

        try self.inspectSchema();
    }

    fn execPragma(self: *Store, sql_z: [:0]const u8) StoreError!void {
        const handle = self.db orelse return error.SqliteOpenFailed;
        var errmsg: [*c]u8 = null;
        const rc = c.sqlite3_exec(handle, sql_z.ptr, null, null, &errmsg);
        if (rc != c.SQLITE_OK) {
            if (errmsg != null) {
                const span = std.mem.span(@as([*:0]const u8, @ptrCast(errmsg)));
                self.setErrorText(span);
                c.sqlite3_free(errmsg);
            } else {
                self.captureDbError(handle, "pragma failed");
            }
            if (rc == c.SQLITE_NOTADB or rc == c.SQLITE_CORRUPT) return error.SqliteOpenFailed;
            return error.SqlitePragmaFailed;
        }
    }

    fn inspectSchema(self: *Store) StoreError!void {
        const handle = self.db orelse return error.SqliteOpenFailed;

        var stmt: ?*c.sqlite3_stmt = null;
        const sql = "SELECT name FROM sqlite_master WHERE type IN ('table', 'view')";
        const prep_rc = c.sqlite3_prepare_v2(handle, sql.ptr, @intCast(sql.len), &stmt, null);
        if (prep_rc != c.SQLITE_OK or stmt == null) {
            self.captureDbError(handle, "failed reading sqlite_master");
            if (prep_rc == c.SQLITE_NOTADB or prep_rc == c.SQLITE_CORRUPT) return error.SqliteOpenFailed;
            return error.SqlitePrepareFailed;
        }
        defer _ = c.sqlite3_finalize(stmt);

        while (true) {
            const step_rc = c.sqlite3_step(stmt);
            if (step_rc == c.SQLITE_DONE) break;
            if (step_rc != c.SQLITE_ROW) {
                self.captureDbError(handle, "failed stepping sqlite_master");
                if (step_rc == c.SQLITE_NOTADB or step_rc == c.SQLITE_CORRUPT) return error.SqliteOpenFailed;
                return error.SqliteStepFailed;
            }
            const name = colSliceRaw(stmt.?, 0) orelse continue;
            if (std.mem.eql(u8, name, "sessions")) self.has_sessions_table = true;
            if (std.mem.eql(u8, name, "messages")) self.has_messages_table = true;
            if (std.mem.eql(u8, name, "messages_fts")) self.has_messages_fts = true;
            if (std.mem.eql(u8, name, "tool_calls")) self.has_tool_calls_table = true;
            if (std.mem.eql(u8, name, "tool_results")) self.has_tool_results_table = true;
            if (std.mem.eql(u8, name, "subagents")) self.has_subagents_table = true;
            if (std.mem.eql(u8, name, "workflows")) self.has_workflows_table = true;
            if (std.mem.eql(u8, name, "workflow_agents")) self.has_workflow_agents_table = true;
            if (std.mem.eql(u8, name, "summaries")) self.has_summaries_table = true;
            if (std.mem.eql(u8, name, "index_state")) self.has_index_state_table = true;
            if (std.mem.eql(u8, name, "memories")) self.has_memories_table = true;
            if (std.mem.eql(u8, name, "memories_fts")) self.has_memories_fts = true;
        }

        if (self.has_memories_table) {
            try self.inspectTableColumns("PRAGMA table_info(memories);", .memories);
        }
        if (self.has_sessions_table) {
            try self.inspectTableColumns("PRAGMA table_info(sessions);", .sessions);
        }
        if (self.has_messages_table) {
            try self.inspectTableColumns("PRAGMA table_info(messages);", .messages);
        }
    }

    const TableKind = enum { memories, sessions, messages };

    fn inspectTableColumns(self: *Store, pragma_sql: []const u8, kind: TableKind) StoreError!void {
        const stmt = try self.prepareSql(pragma_sql);
        defer _ = c.sqlite3_finalize(stmt);

        while (try self.stepRow(stmt)) {
            const col_name = colSliceRaw(stmt, 1) orelse continue;
            switch (kind) {
                .memories => {
                    if (std.mem.eql(u8, col_name, "body")) self.memories_has_body = true;
                    if (std.mem.eql(u8, col_name, "updated_at")) self.memories_has_updated_at = true;
                    if (std.mem.eql(u8, col_name, "content_hash")) self.memories_has_content_hash = true;
                },
                .sessions => {
                    if (std.mem.eql(u8, col_name, "project_path")) self.sessions_has_project_path = true;
                    if (std.mem.eql(u8, col_name, "started_by")) self.sessions_has_started_by = true;
                },
                .messages => {
                    if (std.mem.eql(u8, col_name, "harness_kind")) self.messages_has_harness_kind = true;
                },
            }
        }
    }

    pub fn ensureHandle(self: *Store) StoreError!*c.sqlite3 {
        if (self.db) |h| return h;
        self.setErrorText("store handle is closed");
        return error.SqliteOpenFailed;
    }

    pub fn prepareSql(self: *Store, sql: []const u8) StoreError!*c.sqlite3_stmt {
        const handle = try self.ensureHandle();
        var stmt: ?*c.sqlite3_stmt = null;
        const rc = c.sqlite3_prepare_v2(handle, sql.ptr, @intCast(sql.len), &stmt, null);
        if (rc != c.SQLITE_OK or stmt == null) {
            self.captureDbError(handle, "sqlite3_prepare_v2 failed");
            return error.SqlitePrepareFailed;
        }
        return stmt.?;
    }

    pub fn stepRow(self: *Store, stmt: *c.sqlite3_stmt) StoreError!bool {
        const handle = try self.ensureHandle();
        const rc = c.sqlite3_step(stmt);
        if (rc == c.SQLITE_ROW) return true;
        if (rc == c.SQLITE_DONE) return false;
        self.captureDbError(handle, "sqlite3_step failed");
        return error.SqliteStepFailed;
    }

    pub fn bindText(self: *Store, stmt: *c.sqlite3_stmt, idx: c_int, val: []const u8) StoreError!void {
        const handle = try self.ensureHandle();
        const ptr: [*c]const u8 = if (val.len == 0) "" else val.ptr;
        const rc = c.sqlite3_bind_text(stmt, idx, ptr, @intCast(val.len), c.SQLITE_TRANSIENT);
        if (rc != c.SQLITE_OK) {
            self.captureDbError(handle, "sqlite3_bind_text failed");
            return error.SqlitePrepareFailed;
        }
    }

    pub fn bindInt64(self: *Store, stmt: *c.sqlite3_stmt, idx: c_int, val: i64) StoreError!void {
        const handle = try self.ensureHandle();
        const rc = c.sqlite3_bind_int64(stmt, idx, val);
        if (rc != c.SQLITE_OK) {
            self.captureDbError(handle, "sqlite3_bind_int64 failed");
            return error.SqlitePrepareFailed;
        }
    }

    pub fn colSliceRaw(stmt: *c.sqlite3_stmt, col: c_int) ?[]const u8 {
        if (c.sqlite3_column_type(stmt, col) == c.SQLITE_NULL) return null;
        const ptr = c.sqlite3_column_text(stmt, col) orelse return "";
        const len_c = c.sqlite3_column_bytes(stmt, col);
        if (len_c <= 0) return "";
        return ptr[0..@intCast(len_c)];
    }

    pub fn colDupeOpt(arena: std.mem.Allocator, stmt: *c.sqlite3_stmt, col: c_int) std.mem.Allocator.Error!?[]const u8 {
        const raw = colSliceRaw(stmt, col) orelse return null;
        return try arena.dupe(u8, raw);
    }

    pub fn colDupeOrEmpty(arena: std.mem.Allocator, stmt: *c.sqlite3_stmt, col: c_int) std.mem.Allocator.Error![]const u8 {
        const raw = colSliceRaw(stmt, col) orelse return "";
        if (raw.len == 0) return "";
        return try arena.dupe(u8, raw);
    }

    fn colDupeDefault(arena: std.mem.Allocator, stmt: *c.sqlite3_stmt, col: c_int, default_val: []const u8) std.mem.Allocator.Error![]const u8 {
        const raw = colSliceRaw(stmt, col) orelse return try arena.dupe(u8, default_val);
        if (raw.len == 0) return try arena.dupe(u8, default_val);
        return try arena.dupe(u8, raw);
    }

    fn colInt64Opt(stmt: *c.sqlite3_stmt, col: c_int) ?i64 {
        if (c.sqlite3_column_type(stmt, col) == c.SQLITE_NULL) return null;
        return c.sqlite3_column_int64(stmt, col);
    }

    pub fn colInt64(stmt: *c.sqlite3_stmt, col: c_int) i64 {
        if (c.sqlite3_column_type(stmt, col) == c.SQLITE_NULL) return 0;
        return c.sqlite3_column_int64(stmt, col);
    }

    pub fn querySingleInt64(self: *Store, sql: []const u8) StoreError!i64 {
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        if (try self.stepRow(stmt)) {
            return colInt64(stmt, 0);
        }
        return 0;
    }

    fn querySingleText(self: *Store, arena: std.mem.Allocator, sql: []const u8, fallback: []const u8) StoreError![]const u8 {
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        if (try self.stepRow(stmt)) {
            return try colDupeDefault(arena, stmt, 0, fallback);
        }
        return try arena.dupe(u8, fallback);
    }

    fn queryIndexStateMtime(self: *Store, marker: []const u8) StoreError!?f64 {
        if (!self.has_index_state_table) return null;
        const stmt = try self.prepareSql("SELECT mtime FROM index_state WHERE jsonl_path = ?1");
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, marker);
        if (try self.stepRow(stmt)) {
            if (c.sqlite3_column_type(stmt, 0) != c.SQLITE_NULL) {
                return c.sqlite3_column_double(stmt, 0);
            }
        }
        return null;
    }

    pub fn diagnostics(
        self: *Store,
        arena: std.mem.Allocator,
        data_dir: ?[]const u8,
    ) StoreError!types.StoreDiagnostics {
        const handle = try self.ensureHandle();
        const path_slice = self.dbPath();
        const st_opt = paths.statPathZ(self.dbPathZ().ptr);

        const journal_mode = try self.querySingleText(arena, "PRAGMA journal_mode;", "unknown");
        const busy_timeout_ms = try self.querySingleInt64("PRAGMA busy_timeout;");
        const cache_size_kib = try self.querySingleInt64("PRAGMA cache_size;");
        const temp_store = try self.querySingleInt64("PRAGMA temp_store;");
        const mmap_size_bytes = try self.querySingleInt64("PRAGMA mmap_size;");
        const page_size_bytes = try self.querySingleInt64("PRAGMA page_size;");
        const query_only = try self.querySingleInt64("PRAGMA query_only;");
        const ro_db = c.sqlite3_db_readonly(handle, "main") == 1;

        const meta_present = if (isNonEmptyFilter(data_dir)) |dd|
            paths.hasMetadataNeverIndex(dd)
        else if (std.fs.path.dirname(path_slice)) |dir|
            paths.hasMetadataNeverIndex(dir)
        else
            false;

        const session_count: u32 = if (self.has_sessions_table)
            @intCast(@max(0, try self.querySingleInt64("SELECT COUNT(*) FROM sessions;")))
        else
            0;

        const active_memory_count: u32 = if (self.has_memories_table)
            @intCast(@max(0, try self.querySingleInt64("SELECT COUNT(*) FROM memories WHERE deleted_at IS NULL;")))
        else
            0;

        const archived_memory_count: u32 = if (self.has_memories_table)
            @intCast(@max(0, try self.querySingleInt64("SELECT COUNT(*) FROM memories WHERE deleted_at IS NOT NULL;")))
        else
            0;

        const heartbeat = try self.queryIndexStateMtime("__app_heartbeat__");
        const last_build = try self.queryIndexStateMtime("__app_last_successful_build__");
        const sources = try self.listSources(arena);

        return .{
            .db_path = try arena.dupe(u8, path_slice),
            .db_exists = st_opt != null,
            .db_size_bytes = if (st_opt) |st| st.size else 0,
            .journal_mode = journal_mode,
            .busy_timeout_ms = busy_timeout_ms,
            .cache_size_kib = cache_size_kib,
            .temp_store = temp_store,
            .mmap_size_bytes = mmap_size_bytes,
            .page_size_bytes = page_size_bytes,
            .read_only = ro_db or (query_only != 0),
            .metadata_never_index_present = meta_present,
            .session_count = session_count,
            .active_memory_count = active_memory_count,
            .archived_memory_count = archived_memory_count,
            .daemon_heartbeat_mtime = heartbeat,
            .last_successful_build_mtime = last_build,
            .sources = sources,
        };
    }

    pub fn countActiveMemories(self: *Store) StoreError!u32 {
        _ = try self.ensureHandle();
        if (!self.has_memories_table) return 0;
        return @intCast(@max(0, try self.querySingleInt64("SELECT COUNT(*) FROM memories WHERE deleted_at IS NULL;")));
    }

    pub fn countArchivedMemories(self: *Store) StoreError!u32 {
        _ = try self.ensureHandle();
        if (!self.has_memories_table) return 0;
        return @intCast(@max(0, try self.querySingleInt64("SELECT COUNT(*) FROM memories WHERE deleted_at IS NOT NULL;")));
    }

    pub fn listMemoryProjects(
        self: *Store,
        arena: std.mem.Allocator,
    ) StoreError![]const types.MemoryProjectCount {
        _ = try self.ensureHandle();
        if (!self.has_memories_table) return &.{};
        const stmt = try self.prepareSql(
            \\SELECT project, SUM(deleted_at IS NULL), SUM(deleted_at IS NOT NULL)
            \\FROM memories
            \\WHERE project IS NOT NULL AND project != ''
            \\GROUP BY project
            \\ORDER BY project ASC
        );
        defer _ = c.sqlite3_finalize(stmt);
        var list: std.ArrayList(types.MemoryProjectCount) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .project = try colDupeOrEmpty(arena, stmt, 0),
                .active = @intCast(@max(0, colInt64(stmt, 1))),
                .archived = @intCast(@max(0, colInt64(stmt, 2))),
            });
        }
        return try list.toOwnedSlice(arena);
    }

    pub fn listSources(
        self: *Store,
        arena: std.mem.Allocator,
    ) StoreError![]const types.SourceSummary {
        _ = try self.ensureHandle();
        if (!self.has_sessions_table) return &.{};

        const sql =
            \\SELECT COALESCE(source, 'claude') AS src,
            \\       COUNT(*),
            \\       MAX(COALESCE(ended_at, started_at))
            \\FROM sessions
            \\GROUP BY src
            \\ORDER BY COUNT(*) DESC, src ASC
        ;
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);

        var list: std.ArrayList(types.SourceSummary) = .empty;
        errdefer list.deinit(arena);

        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .source = try colDupeDefault(arena, stmt, 0, "claude"),
                .session_count = @intCast(@max(0, colInt64(stmt, 1))),
                .last_indexed = try colDupeOpt(arena, stmt, 2),
            });
        }
        return try list.toOwnedSlice(arena);
    }

    pub fn listProjects(
        self: *Store,
        arena: std.mem.Allocator,
        source: ?[]const u8,
    ) StoreError![]const types.ProjectSummary {
        _ = try self.ensureHandle();
        if (!self.has_sessions_table) return &.{};

        const src_filter = isEffectiveFilter(source);
        const proj_path_expr = if (self.sessions_has_project_path) "project_path" else "NULL";

        const sql = if (src_filter != null)
            try arena.print(
                \\SELECT project, {s}, COUNT(*), MAX(COALESCE(ended_at, started_at))
                \\FROM sessions
                \\WHERE project IS NOT NULL AND project != ''
                \\  AND COALESCE(source, 'claude') = ?1
                \\GROUP BY project
                \\ORDER BY MAX(COALESCE(ended_at, started_at)) DESC, project ASC
            , .{proj_path_expr})
        else
            try arena.print(
                \\SELECT project, {s}, COUNT(*), MAX(COALESCE(ended_at, started_at))
                \\FROM sessions
                \\WHERE project IS NOT NULL AND project != ''
                \\GROUP BY project
                \\ORDER BY MAX(COALESCE(ended_at, started_at)) DESC, project ASC
            , .{proj_path_expr});

        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);

        if (src_filter) |sf| {
            try self.bindText(stmt, 1, sf);
        }

        var list: std.ArrayList(types.ProjectSummary) = .empty;
        errdefer list.deinit(arena);

        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .project = try colDupeOrEmpty(arena, stmt, 0),
                .project_path = try colDupeOpt(arena, stmt, 1),
                .session_count = @intCast(@max(0, colInt64(stmt, 2))),
                .last_active = try colDupeOpt(arena, stmt, 3),
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn sessionSelectColumns(self: *const Store, alias: []const u8, arena: std.mem.Allocator) std.mem.Allocator.Error![]const u8 {
        const pp = if (self.sessions_has_project_path)
            try arena.print("{s}.project_path", .{alias})
        else
            "NULL";
        const sb = if (self.sessions_has_started_by)
            try arena.print("{s}.started_by", .{alias})
        else
            "NULL";
        return arena.print(
            "{s}.id, {s}.title, {s}.project, {s}, {s}.started_at, {s}.ended_at, {s}.git_branch, {s}.version, COALESCE({s}.message_count, 0), {s}.jsonl_path, COALESCE({s}.source, 'claude'), {s}",
            .{ alias, alias, alias, pp, alias, alias, alias, alias, alias, alias, alias, sb },
        );
    }

    fn readSessionSummaryCols(arena: std.mem.Allocator, stmt: *c.sqlite3_stmt) std.mem.Allocator.Error!types.SessionSummary {
        return .{
            .id = try colDupeOrEmpty(arena, stmt, 0),
            .title = try colDupeOpt(arena, stmt, 1),
            .project = try colDupeOpt(arena, stmt, 2),
            .project_path = try colDupeOpt(arena, stmt, 3),
            .started_at = try colDupeOpt(arena, stmt, 4),
            .ended_at = try colDupeOpt(arena, stmt, 5),
            .git_branch = try colDupeOpt(arena, stmt, 6),
            .version = try colDupeOpt(arena, stmt, 7),
            .message_count = colInt64(stmt, 8),
            .jsonl_path = try colDupeOpt(arena, stmt, 9),
            .source = try colDupeDefault(arena, stmt, 10, "claude"),
            .started_by = try colDupeOpt(arena, stmt, 11),
        };
    }

    pub fn listCatalogue(
        self: *Store,
        arena: std.mem.Allocator,
        filter: types.CatalogueFilter,
    ) StoreError!types.CataloguePage {
        _ = try self.ensureHandle();
        if (!self.has_sessions_table) {
            return .{ .rows = &.{}, .total = 0, .used_fts = false };
        }

        const trimmed_q = std.mem.trim(u8, filter.query, " \t\r\n");
        if (trimmed_q.len == 0) {
            return self.listCataloguePlain(arena, filter, null);
        }

        if (filter.metadata_only or !self.has_messages_fts or !self.has_messages_table) {
            return self.listCataloguePlain(arena, filter, trimmed_q);
        }

        // FTS5 search with raw -> safe AND -> safe OR fallback.
        if (self.tryCatalogueFts(arena, filter, trimmed_q)) |page| {
            if (page.total > 0) return page;
        } else |err| switch (err) {
            error.FtsQueryRejected => {},
            else => |e| return e,
        }

        const safe_and = try root.buildSafeFtsQuery(arena, trimmed_q, false);
        if (safe_and.len == 0) {
            return .{ .rows = &.{}, .total = 0, .used_fts = true };
        }

        if (!std.mem.eql(u8, safe_and, trimmed_q)) {
            if (self.tryCatalogueFts(arena, filter, safe_and)) |page| {
                if (page.total > 0) return page;
            } else |err| switch (err) {
                error.FtsQueryRejected => {},
                else => |e| return e,
            }
        }

        const safe_or = try root.buildSafeFtsQuery(arena, trimmed_q, true);
        if (safe_or.len > 0 and !std.mem.eql(u8, safe_or, safe_and) and !std.mem.eql(u8, safe_or, trimmed_q)) {
            if (self.tryCatalogueFts(arena, filter, safe_or)) |page| {
                return page;
            } else |err| switch (err) {
                error.FtsQueryRejected => return .{ .rows = &.{}, .total = 0, .used_fts = true },
                else => |e| return e,
            }
        }

        return .{ .rows = &.{}, .total = 0, .used_fts = true };
    }

    fn listCataloguePlain(
        self: *Store,
        arena: std.mem.Allocator,
        filter: types.CatalogueFilter,
        like_query: ?[]const u8,
    ) StoreError!types.CataloguePage {
        const src_filter = isEffectiveFilter(filter.source);
        const proj_filter = isEffectiveFilter(filter.project);

        var where_buf: std.ArrayList(u8) = .empty;
        defer where_buf.deinit(arena);
        var bind_vals: std.ArrayList([]const u8) = .empty;
        defer bind_vals.deinit(arena);

        try where_buf.appendSlice(arena, "WHERE 1=1");
        if (src_filter) |sf| {
            try bind_vals.append(arena, sf);
            try where_buf.appendSlice(arena, try arena.print(" AND COALESCE(s.source, 'claude') = ?{d}", .{bind_vals.items.len}));
        }
        if (proj_filter) |pf| {
            try bind_vals.append(arena, pf);
            try where_buf.appendSlice(arena, try arena.print(" AND s.project = ?{d}", .{bind_vals.items.len}));
        }
        if (filter.quiet_only) {
            try where_buf.appendSlice(arena, " AND (s.title IS NULL OR s.title = '')");
        } else if (!filter.include_quiet) {
            try where_buf.appendSlice(arena, " AND s.title IS NOT NULL AND s.title != ''");
        }
        if (like_query) |lq| {
            const pat = try formatLikePattern(arena, lq);
            try bind_vals.append(arena, pat);
            const p_idx = bind_vals.items.len;
            try where_buf.appendSlice(
                arena,
                try arena.print(
                    " AND (LOWER(COALESCE(s.title, '')) LIKE ?{d} ESCAPE '\\' OR LOWER(COALESCE(s.project, '')) LIKE ?{d} ESCAPE '\\' OR LOWER(COALESCE(s.git_branch, '')) LIKE ?{d} ESCAPE '\\')",
                    .{ p_idx, p_idx, p_idx },
                ),
            );
        }

        const count_sql = try arena.print("SELECT COUNT(*) FROM sessions s {s}", .{where_buf.items});
        const count_stmt = try self.prepareSql(count_sql);
        defer _ = c.sqlite3_finalize(count_stmt);
        for (bind_vals.items, 0..) |val, idx| {
            try self.bindText(count_stmt, @intCast(idx + 1), val);
        }
        const total: u32 = if (try self.stepRow(count_stmt))
            @intCast(@max(0, colInt64(count_stmt, 0)))
        else
            0;

        if (filter.limit == 0 or total == 0) {
            return .{ .rows = &.{}, .total = total, .used_fts = false };
        }

        const dir = if (filter.descending) "DESC" else "ASC";
        const cols = try self.sessionSelectColumns("s", arena);
        const limit_idx = bind_vals.items.len + 1;
        const offset_idx = bind_vals.items.len + 2;
        const rows_sql = try arena.print(
            "SELECT {s} FROM sessions s {s} ORDER BY COALESCE(s.ended_at, s.started_at) {s}, s.id {s} LIMIT ?{d} OFFSET ?{d}",
            .{ cols, where_buf.items, dir, dir, limit_idx, offset_idx },
        );

        const rows_stmt = try self.prepareSql(rows_sql);
        defer _ = c.sqlite3_finalize(rows_stmt);
        for (bind_vals.items, 0..) |val, idx| {
            try self.bindText(rows_stmt, @intCast(idx + 1), val);
        }
        try self.bindInt64(rows_stmt, @intCast(limit_idx), @intCast(filter.limit));
        try self.bindInt64(rows_stmt, @intCast(offset_idx), @intCast(filter.offset));

        var list: std.ArrayList(types.SessionSummary) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(rows_stmt)) {
            try list.append(arena, try readSessionSummaryCols(arena, rows_stmt));
        }

        return .{
            .rows = try list.toOwnedSlice(arena),
            .total = total,
            .used_fts = false,
        };
    }

    fn tryCatalogueFts(
        self: *Store,
        arena: std.mem.Allocator,
        filter: types.CatalogueFilter,
        fts_expr: []const u8,
    ) FtsAttemptError!types.CataloguePage {
        const handle = try self.ensureHandle();
        const src_filter = isEffectiveFilter(filter.source);
        const proj_filter = isEffectiveFilter(filter.project);

        var extra_where: std.ArrayList(u8) = .empty;
        defer extra_where.deinit(arena);
        var bind_vals: std.ArrayList([]const u8) = .empty;
        defer bind_vals.deinit(arena);

        // ?1 is always `fts_expr`.
        try bind_vals.append(arena, fts_expr);

        if (src_filter) |sf| {
            try bind_vals.append(arena, sf);
            try extra_where.appendSlice(arena, try arena.print(" AND COALESCE(s.source, 'claude') = ?{d}", .{bind_vals.items.len}));
        }
        if (proj_filter) |pf| {
            try bind_vals.append(arena, pf);
            try extra_where.appendSlice(arena, try arena.print(" AND s.project = ?{d}", .{bind_vals.items.len}));
        }
        if (filter.quiet_only) {
            try extra_where.appendSlice(arena, " AND (s.title IS NULL OR s.title = '')");
        } else if (!filter.include_quiet) {
            try extra_where.appendSlice(arena, " AND s.title IS NOT NULL AND s.title != ''");
        }

        const cols_paged = try self.sessionSelectColumns("paged", arena);
        const limit_idx = bind_vals.items.len + 1;
        const offset_idx = bind_vals.items.len + 2;

        const pp_select = if (self.sessions_has_project_path) "s.project_path" else "NULL AS project_path";
        const sb_select = if (self.sessions_has_started_by) "s.started_by" else "NULL AS started_by";

        const sql = try arena.print(
            \\WITH grouped AS (
            \\  SELECT s.id AS sid,
            \\         COUNT(*) AS match_count,
            \\         MIN(mf.rank) AS best_rank,
            \\         m.rowid AS best_rowid,
            \\         m.uuid AS best_uuid
            \\  FROM messages_fts mf
            \\  JOIN messages m ON m.rowid = mf.rowid
            \\  JOIN sessions s ON s.id = m.session_id
            \\  WHERE messages_fts MATCH ?1
            \\    AND COALESCE(m.visibility, 'visible') = 'visible'
            \\    AND COALESCE(m.is_meta, 0) = 0{s}
            \\  GROUP BY s.id
            \\),
            \\paged AS (
            \\  SELECT s.id, s.title, s.project, {s}, s.started_at, s.ended_at,
            \\         s.git_branch, s.version, s.message_count, s.jsonl_path,
            \\         s.source, {s},
            \\         grouped.match_count, grouped.best_rank, grouped.best_rowid, grouped.best_uuid,
            \\         COUNT(*) OVER () AS total_groups
            \\  FROM grouped
            \\  JOIN sessions s ON s.id = grouped.sid
            \\  ORDER BY grouped.best_rank ASC, COALESCE(s.ended_at, s.started_at) DESC, s.id DESC
            \\  LIMIT ?{d} OFFSET ?{d}
            \\)
            \\SELECT {s},
            \\       paged.match_count,
            \\       paged.best_uuid,
            \\       paged.total_groups,
            \\       (SELECT snippet(messages_fts, 2, '«', '»', '…', 20)
            \\        FROM messages_fts mf2
            \\        WHERE messages_fts MATCH ?1 AND mf2.rowid = paged.best_rowid) AS snip
            \\FROM paged
        , .{ extra_where.items, pp_select, sb_select, limit_idx, offset_idx, cols_paged });

        var stmt: ?*c.sqlite3_stmt = null;
        const prep_rc = c.sqlite3_prepare_v2(handle, sql.ptr, @intCast(sql.len), &stmt, null);
        if (prep_rc != c.SQLITE_OK or stmt == null) {
            if (prep_rc == c.SQLITE_ERROR) return error.FtsQueryRejected;
            self.captureDbError(handle, "catalogue FTS prepare failed");
            return error.SqlitePrepareFailed;
        }
        defer _ = c.sqlite3_finalize(stmt);

        for (bind_vals.items, 0..) |val, idx| {
            try self.bindText(stmt.?, @intCast(idx + 1), val);
        }
        try self.bindInt64(stmt.?, @intCast(limit_idx), @intCast(filter.limit));
        try self.bindInt64(stmt.?, @intCast(offset_idx), @intCast(filter.offset));

        var list: std.ArrayList(types.SessionSummary) = .empty;
        errdefer list.deinit(arena);
        var total: u32 = 0;

        while (true) {
            const rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) {
                if (rc == c.SQLITE_ERROR) return error.FtsQueryRejected;
                self.captureDbError(handle, "catalogue FTS step failed");
                return error.SqliteStepFailed;
            }
            var row = try readSessionSummaryCols(arena, stmt.?);
            row.fts_match_count = @intCast(@max(0, colInt64(stmt.?, 12)));
            row.fts_hit_uuid = try colDupeOpt(arena, stmt.?, 13);
            total = @intCast(@max(0, colInt64(stmt.?, 14)));
            row.fts_snippet = try colDupeOpt(arena, stmt.?, 15);
            try list.append(arena, row);
        }

        // If `offset > 0` or `limit == 0` hid all rows while matches exist, fetch exact total.
        if (list.items.len == 0 and (filter.offset > 0 or filter.limit == 0)) {
            const cnt_sql = try arena.print(
                \\SELECT COUNT(DISTINCT s.id)
                \\FROM messages_fts mf
                \\JOIN messages m ON m.rowid = mf.rowid
                \\JOIN sessions s ON s.id = m.session_id
                \\WHERE messages_fts MATCH ?1
                \\  AND COALESCE(m.visibility, 'visible') = 'visible'
                \\  AND COALESCE(m.is_meta, 0) = 0{s}
            , .{extra_where.items});
            var cnt_stmt: ?*c.sqlite3_stmt = null;
            const c_prep = c.sqlite3_prepare_v2(handle, cnt_sql.ptr, @intCast(cnt_sql.len), &cnt_stmt, null);
            if (c_prep != c.SQLITE_OK or cnt_stmt == null) {
                if (c_prep == c.SQLITE_ERROR) return error.FtsQueryRejected;
                self.captureDbError(handle, "catalogue FTS count prepare failed");
                return error.SqlitePrepareFailed;
            }
            defer _ = c.sqlite3_finalize(cnt_stmt);
            for (bind_vals.items, 0..) |val, idx| {
                try self.bindText(cnt_stmt.?, @intCast(idx + 1), val);
            }
            const c_step = c.sqlite3_step(cnt_stmt);
            if (c_step == c.SQLITE_ROW) {
                total = @intCast(@max(0, colInt64(cnt_stmt.?, 0)));
            } else if (c_step != c.SQLITE_DONE) {
                if (c_step == c.SQLITE_ERROR) return error.FtsQueryRejected;
                self.captureDbError(handle, "catalogue FTS count step failed");
                return error.SqliteStepFailed;
            }
        }

        self.last_err_len = 0;
        return .{
            .rows = try list.toOwnedSlice(arena),
            .total = total,
            .used_fts = true,
        };
    }

    pub fn searchMessages(
        self: *Store,
        arena: std.mem.Allocator,
        filter: types.FtsSearchFilter,
    ) StoreError![]const types.FtsHit {
        _ = try self.ensureHandle();
        if (!self.has_messages_fts or !self.has_messages_table or filter.limit == 0) return &.{};

        const trimmed_q = std.mem.trim(u8, filter.query, " \t\r\n");
        if (trimmed_q.len == 0) return &.{};

        if (self.trySearchMessagesFts(arena, filter, trimmed_q)) |hits| {
            if (hits.len > 0) return hits;
        } else |err| switch (err) {
            error.FtsQueryRejected => {},
            else => |e| return e,
        }

        const safe_and = try root.buildSafeFtsQuery(arena, trimmed_q, false);
        if (safe_and.len == 0) return &.{};

        if (!std.mem.eql(u8, safe_and, trimmed_q)) {
            if (self.trySearchMessagesFts(arena, filter, safe_and)) |hits| {
                if (hits.len > 0) return hits;
            } else |err| switch (err) {
                error.FtsQueryRejected => {},
                else => |e| return e,
            }
        }

        if (filter.fallback_or) {
            const safe_or = try root.buildSafeFtsQuery(arena, trimmed_q, true);
            if (safe_or.len > 0 and !std.mem.eql(u8, safe_or, safe_and) and !std.mem.eql(u8, safe_or, trimmed_q)) {
                if (self.trySearchMessagesFts(arena, filter, safe_or)) |hits| {
                    return hits;
                } else |err| switch (err) {
                    error.FtsQueryRejected => return &.{},
                    else => |e| return e,
                }
            }
        }

        return &.{};
    }

    fn trySearchMessagesFts(
        self: *Store,
        arena: std.mem.Allocator,
        filter: types.FtsSearchFilter,
        fts_expr: []const u8,
    ) FtsAttemptError![]const types.FtsHit {
        const handle = try self.ensureHandle();
        const snippet_tokens: i64 = @intCast(@max(@as(u32, 1), @min(filter.snippet_tokens, 64)));

        var where_extra: std.ArrayList(u8) = .empty;
        defer where_extra.deinit(arena);
        var bind_texts: std.ArrayList([]const u8) = .empty;
        defer bind_texts.deinit(arena);

        // ?1 = fts_expr, ?2 = snippet_tokens, ?3.. = optional text filters, last = limit.
        if (!filter.include_meta) {
            try where_extra.appendSlice(arena, " AND COALESCE(m.is_meta, 0) = 0");
        }
        if (isNonEmptyFilter(filter.session_id)) |sid| {
            try bind_texts.append(arena, sid);
            try where_extra.appendSlice(arena, try arena.print(" AND m.session_id = ?{d}", .{bind_texts.items.len + 2}));
        }
        if (isEffectiveFilter(filter.project)) |pf| {
            try bind_texts.append(arena, pf);
            if (self.has_sessions_table) {
                try where_extra.appendSlice(arena, try arena.print(" AND s.project = ?{d}", .{bind_texts.items.len + 2}));
            }
        }
        if (isEffectiveFilter(filter.source)) |sf| {
            try bind_texts.append(arena, sf);
            if (self.has_sessions_table) {
                try where_extra.appendSlice(arena, try arena.print(" AND COALESCE(s.source, m.source, 'claude') = ?{d}", .{bind_texts.items.len + 2}));
            } else {
                try where_extra.appendSlice(arena, try arena.print(" AND COALESCE(m.source, 'claude') = ?{d}", .{bind_texts.items.len + 2}));
            }
        }

        const limit_idx = bind_texts.items.len + 3;
        const join_sessions = if (self.has_sessions_table) "LEFT JOIN sessions s ON s.id = m.session_id" else "";
        const src_col = if (self.has_sessions_table) "COALESCE(s.source, m.source, 'claude')" else "COALESCE(m.source, 'claude')";
        const title_col = if (self.has_sessions_table) "s.title" else "NULL";
        const proj_col = if (self.has_sessions_table) "s.project" else "NULL";

        const sql = try arena.print(
            \\SELECT m.uuid,
            \\       COALESCE(m.session_id, ''),
            \\       COALESCE(snippet(messages_fts, 2, '«', '»', '…', ?2), ''),
            \\       m.role,
            \\       m.timestamp,
            \\       m.content_type,
            \\       COALESCE(m.is_meta, 0),
            \\       {s},
            \\       {s},
            \\       {s},
            \\       mf.rank
            \\FROM messages_fts mf
            \\JOIN messages m ON m.rowid = mf.rowid
            \\{s}
            \\WHERE messages_fts MATCH ?1
            \\  AND COALESCE(m.visibility, 'visible') = 'visible'{s}
            \\ORDER BY mf.rank ASC, m.rowid ASC
            \\LIMIT ?{d}
        , .{ src_col, title_col, proj_col, join_sessions, where_extra.items, limit_idx });

        var stmt: ?*c.sqlite3_stmt = null;
        const prep_rc = c.sqlite3_prepare_v2(handle, sql.ptr, @intCast(sql.len), &stmt, null);
        if (prep_rc != c.SQLITE_OK or stmt == null) {
            if (prep_rc == c.SQLITE_ERROR) return error.FtsQueryRejected;
            self.captureDbError(handle, "searchMessages prepare failed");
            return error.SqlitePrepareFailed;
        }
        defer _ = c.sqlite3_finalize(stmt);

        try self.bindText(stmt.?, 1, fts_expr);
        try self.bindInt64(stmt.?, 2, snippet_tokens);
        for (bind_texts.items, 0..) |val, idx| {
            try self.bindText(stmt.?, @intCast(idx + 3), val);
        }
        try self.bindInt64(stmt.?, @intCast(limit_idx), @intCast(filter.limit));

        var list: std.ArrayList(types.FtsHit) = .empty;
        errdefer list.deinit(arena);

        while (true) {
            const rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) {
                if (rc == c.SQLITE_ERROR) return error.FtsQueryRejected;
                self.captureDbError(handle, "searchMessages step failed");
                return error.SqliteStepFailed;
            }
            try list.append(arena, .{
                .uuid = try colDupeOrEmpty(arena, stmt.?, 0),
                .session_id = try colDupeOrEmpty(arena, stmt.?, 1),
                .snippet = try colDupeOrEmpty(arena, stmt.?, 2),
                .role = try colDupeOpt(arena, stmt.?, 3),
                .timestamp = try colDupeOpt(arena, stmt.?, 4),
                .content_type = try colDupeOpt(arena, stmt.?, 5),
                .is_meta = colInt64(stmt.?, 6) != 0,
                .source = try colDupeDefault(arena, stmt.?, 7, "claude"),
                .session_title = try colDupeOpt(arena, stmt.?, 8),
                .project = try colDupeOpt(arena, stmt.?, 9),
                .rank = c.sqlite3_column_double(stmt.?, 10),
            });
        }

        self.last_err_len = 0;
        return try list.toOwnedSlice(arena);
    }

    pub fn loadSessionDetail(
        self: *Store,
        arena: std.mem.Allocator,
        session_id: []const u8,
    ) StoreError!types.SessionDetailSnapshot {
        _ = try self.ensureHandle();

        const session = try self.querySessionById(arena, session_id);
        const raw_messages = try self.queryMainVisibleMessages(arena, session_id);
        const tool_calls = try self.queryMainVisibleToolCalls(arena, session_id);
        const tool_results = try self.queryMainVisibleToolResults(arena, session_id);
        const subagents = try self.querySessionSubagents(arena, session_id);
        const workflows = try self.querySessionWorkflows(arena, session_id);
        const summaries = try self.querySessionVisibleSummaries(arena, session_id);

        const assembled_messages = try assembleMessages(
            arena,
            raw_messages,
            tool_calls,
            tool_results,
            subagents,
            workflows,
        );

        return .{
            .session = session,
            .messages = assembled_messages,
            .subagents = subagents,
            .workflows = workflows,
            .summaries = summaries,
        };
    }

    pub fn loadSubagentMessages(
        self: *Store,
        arena: std.mem.Allocator,
        agent_id: []const u8,
    ) StoreError![]const types.AssembledMessage {
        _ = try self.ensureHandle();
        if (!self.has_messages_table) return &.{};

        const raw_messages = try self.querySubagentVisibleMessages(arena, agent_id);
        const tool_calls = try self.querySubagentVisibleToolCalls(arena, agent_id);
        const tool_results = try self.querySubagentVisibleToolResults(arena, agent_id);

        return try assembleMessages(
            arena,
            raw_messages,
            tool_calls,
            tool_results,
            &.{},
            &.{},
        );
    }

    fn querySessionById(
        self: *Store,
        arena: std.mem.Allocator,
        session_id: []const u8,
    ) StoreError!?types.SessionSummary {
        if (!self.has_sessions_table) return null;
        const cols = try self.sessionSelectColumns("s", arena);
        const sql = try arena.print("SELECT {s} FROM sessions s WHERE s.id = ?1", .{cols});
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, session_id);

        if (try self.stepRow(stmt)) {
            return try readSessionSummaryCols(arena, stmt);
        }
        return null;
    }

    fn readMessageRow(arena: std.mem.Allocator, stmt: *c.sqlite3_stmt) std.mem.Allocator.Error!types.AssembledMessage {
        const raw_type = try colDupeOpt(arena, stmt, 2);
        const raw_role = try colDupeOpt(arena, stmt, 3);
        const normalized_type = if (hasNonEmptyText(raw_type)) raw_type else raw_role;

        return .{
            .uuid = try colDupeOrEmpty(arena, stmt, 0),
            .session_id = try colDupeOpt(arena, stmt, 1),
            .type = normalized_type,
            .role = raw_role,
            .parent_uuid = try colDupeOpt(arena, stmt, 4),
            .timestamp = try colDupeOpt(arena, stmt, 5),
            .text = try colDupeOpt(arena, stmt, 6),
            .content_type = try colDupeOpt(arena, stmt, 7),
            .is_meta = colInt64(stmt, 8) != 0,
            .model = try colDupeOpt(arena, stmt, 9),
            .cwd = try colDupeOpt(arena, stmt, 10),
            .skill = try colDupeOpt(arena, stmt, 11),
            .turn_duration_ms = colInt64Opt(stmt, 12),
            .input_tokens = colInt64Opt(stmt, 13),
            .output_tokens = colInt64Opt(stmt, 14),
            .harness_kind = try colDupeOpt(arena, stmt, 15),
        };
    }

    fn queryMainVisibleMessages(
        self: *Store,
        arena: std.mem.Allocator,
        session_id: []const u8,
    ) StoreError![]types.AssembledMessage {
        if (!self.has_messages_table) return &.{};
        const hk_col = if (self.messages_has_harness_kind) "m.harness_kind" else "NULL";
        const sql = try arena.print(
            \\SELECT m.uuid, m.session_id, m.type, m.role, m.parent_uuid, m.timestamp,
            \\       m.text, m.content_type, COALESCE(m.is_meta, 0), m.model, m.cwd,
            \\       m.skill, m.turn_duration_ms, m.input_tokens, m.output_tokens, {s}
            \\FROM messages m
            \\WHERE m.session_id = ?1
            \\  AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
            \\  AND COALESCE(m.visibility, 'visible') = 'visible'
            \\ORDER BY COALESCE(m.timestamp, '') ASC, m.uuid ASC
        , .{hk_col});

        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, session_id);

        var list: std.ArrayList(types.AssembledMessage) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, try readMessageRow(arena, stmt));
        }
        return try list.toOwnedSlice(arena);
    }

    fn querySubagentVisibleMessages(
        self: *Store,
        arena: std.mem.Allocator,
        agent_id: []const u8,
    ) StoreError![]types.AssembledMessage {
        if (!self.has_messages_table) return &.{};
        const hk_col = if (self.messages_has_harness_kind) "m.harness_kind" else "NULL";
        const sql = try arena.print(
            \\SELECT m.uuid, m.session_id, m.type, m.role, m.parent_uuid, m.timestamp,
            \\       m.text, m.content_type, COALESCE(m.is_meta, 0), m.model, m.cwd,
            \\       m.skill, m.turn_duration_ms, m.input_tokens, m.output_tokens, {s}
            \\FROM messages m
            \\WHERE m.agent_id = ?1
            \\  AND COALESCE(m.visibility, 'visible') = 'visible'
            \\ORDER BY COALESCE(m.timestamp, '') ASC, m.uuid ASC
        , .{hk_col});

        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, agent_id);

        var list: std.ArrayList(types.AssembledMessage) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, try readMessageRow(arena, stmt));
        }
        return try list.toOwnedSlice(arena);
    }

    fn queryMainVisibleToolCalls(
        self: *Store,
        arena: std.mem.Allocator,
        session_id: []const u8,
    ) StoreError![]const RawToolCall {
        if (!self.has_tool_calls_table or !self.has_messages_table) return &.{};
        const sql =
            \\SELECT tc.id, tc.message_uuid, COALESCE(tc.session_id, m.session_id, ''),
            \\       COALESCE(tc.name, ''), tc.presentation, COALESCE(tc.input_json, ''), tc.file_path
            \\FROM messages m
            \\CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
            \\WHERE m.session_id = ?1
            \\  AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
            \\  AND COALESCE(m.visibility, 'visible') = 'visible'
            \\  AND (tc.session_id IS NULL OR tc.session_id = ?1)
            \\ORDER BY tc.rowid ASC
        ;
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, session_id);

        var list: std.ArrayList(RawToolCall) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .id = try colDupeOrEmpty(arena, stmt, 0),
                .message_uuid = try colDupeOrEmpty(arena, stmt, 1),
                .session_id = try colDupeOrEmpty(arena, stmt, 2),
                .name = try colDupeOrEmpty(arena, stmt, 3),
                .presentation = types.ToolPresentation.fromString(colSliceRaw(stmt, 4)),
                .input_json = try colDupeOrEmpty(arena, stmt, 5),
                .file_path = try colDupeOpt(arena, stmt, 6),
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn querySubagentVisibleToolCalls(
        self: *Store,
        arena: std.mem.Allocator,
        agent_id: []const u8,
    ) StoreError![]const RawToolCall {
        if (!self.has_tool_calls_table or !self.has_messages_table) return &.{};
        const sql =
            \\SELECT tc.id, tc.message_uuid, COALESCE(tc.session_id, m.session_id, ''),
            \\       COALESCE(tc.name, ''), tc.presentation, COALESCE(tc.input_json, ''), tc.file_path
            \\FROM messages m
            \\CROSS JOIN tool_calls tc ON tc.message_uuid = m.uuid
            \\WHERE m.agent_id = ?1
            \\  AND COALESCE(m.visibility, 'visible') = 'visible'
            \\ORDER BY tc.rowid ASC
        ;
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, agent_id);

        var list: std.ArrayList(RawToolCall) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .id = try colDupeOrEmpty(arena, stmt, 0),
                .message_uuid = try colDupeOrEmpty(arena, stmt, 1),
                .session_id = try colDupeOrEmpty(arena, stmt, 2),
                .name = try colDupeOrEmpty(arena, stmt, 3),
                .presentation = types.ToolPresentation.fromString(colSliceRaw(stmt, 4)),
                .input_json = try colDupeOrEmpty(arena, stmt, 5),
                .file_path = try colDupeOpt(arena, stmt, 6),
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn queryMainVisibleToolResults(
        self: *Store,
        arena: std.mem.Allocator,
        session_id: []const u8,
    ) StoreError![]const types.ToolResult {
        if (!self.has_tool_results_table or !self.has_messages_table) return &.{};
        const sql =
            \\SELECT tr.tool_use_id, tr.message_uuid, COALESCE(tr.session_id, m.session_id, ''),
            \\       COALESCE(tr.content, ''), tr.file_path, COALESCE(tr.is_error, 0)
            \\FROM messages m
            \\CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
            \\WHERE m.session_id = ?1
            \\  AND (m.agent_id IS NULL OR m.agent_id = m.session_id)
            \\  AND COALESCE(m.visibility, 'visible') = 'visible'
            \\  AND (tr.session_id IS NULL OR tr.session_id = ?1)
            \\ORDER BY tr.rowid ASC
        ;
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, session_id);

        var list: std.ArrayList(types.ToolResult) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .tool_use_id = try colDupeOrEmpty(arena, stmt, 0),
                .message_uuid = try colDupeOrEmpty(arena, stmt, 1),
                .session_id = try colDupeOrEmpty(arena, stmt, 2),
                .content = try colDupeOrEmpty(arena, stmt, 3),
                .file_path = try colDupeOpt(arena, stmt, 4),
                .is_error = colInt64(stmt, 5) != 0,
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn querySubagentVisibleToolResults(
        self: *Store,
        arena: std.mem.Allocator,
        agent_id: []const u8,
    ) StoreError![]const types.ToolResult {
        if (!self.has_tool_results_table or !self.has_messages_table) return &.{};
        const sql =
            \\SELECT tr.tool_use_id, tr.message_uuid, COALESCE(tr.session_id, m.session_id, ''),
            \\       COALESCE(tr.content, ''), tr.file_path, COALESCE(tr.is_error, 0)
            \\FROM messages m
            \\CROSS JOIN tool_results tr ON tr.message_uuid = m.uuid
            \\WHERE m.agent_id = ?1
            \\  AND COALESCE(m.visibility, 'visible') = 'visible'
            \\ORDER BY tr.rowid ASC
        ;
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, agent_id);

        var list: std.ArrayList(types.ToolResult) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .tool_use_id = try colDupeOrEmpty(arena, stmt, 0),
                .message_uuid = try colDupeOrEmpty(arena, stmt, 1),
                .session_id = try colDupeOrEmpty(arena, stmt, 2),
                .content = try colDupeOrEmpty(arena, stmt, 3),
                .file_path = try colDupeOpt(arena, stmt, 4),
                .is_error = colInt64(stmt, 5) != 0,
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn querySessionSubagents(
        self: *Store,
        arena: std.mem.Allocator,
        session_id: []const u8,
    ) StoreError![]const types.SubagentInfo {
        if (!self.has_subagents_table) return &.{};
        const sql = if (self.has_messages_table)
            \\SELECT sa.agent_id,
            \\       COALESCE(sa.session_id, ?1),
            \\       sa.parent_tool_use_id,
            \\       sa.agent_type,
            \\       sa.description,
            \\       sa.duration_ms,
            \\       COALESCE(
            \\         sa.total_tokens,
            \\         (SELECT SUM(COALESCE(m.input_tokens, 0) + COALESCE(m.output_tokens, 0))
            \\          FROM messages m
            \\          WHERE m.agent_id = sa.agent_id
            \\            AND (m.input_tokens IS NOT NULL OR m.output_tokens IS NOT NULL))
            \\       )
            \\FROM subagents sa
            \\WHERE sa.session_id = ?1
            \\ORDER BY sa.rowid ASC
        else
            \\SELECT sa.agent_id,
            \\       COALESCE(sa.session_id, ?1),
            \\       sa.parent_tool_use_id,
            \\       sa.agent_type,
            \\       sa.description,
            \\       sa.duration_ms,
            \\       sa.total_tokens
            \\FROM subagents sa
            \\WHERE sa.session_id = ?1
            \\ORDER BY sa.rowid ASC
        ;

        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, session_id);

        var list: std.ArrayList(types.SubagentInfo) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .agent_id = try colDupeOrEmpty(arena, stmt, 0),
                .session_id = try colDupeOrEmpty(arena, stmt, 1),
                .parent_tool_use_id = try colDupeOpt(arena, stmt, 2),
                .agent_type = try colDupeOpt(arena, stmt, 3),
                .description = try colDupeOpt(arena, stmt, 4),
                .duration_ms = colInt64Opt(stmt, 5),
                .total_tokens = colInt64Opt(stmt, 6),
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn querySessionWorkflows(
        self: *Store,
        arena: std.mem.Allocator,
        session_id: []const u8,
    ) StoreError![]const types.WorkflowInfo {
        if (!self.has_workflows_table) return &.{};
        const sql =
            \\SELECT run_id, parent_tool_use_id, workflow_name, status, duration_ms,
            \\       total_tokens, agent_count, script, result_json
            \\FROM workflows
            \\WHERE session_id = ?1
            \\ORDER BY rowid ASC
        ;
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, session_id);

        var list: std.ArrayList(types.WorkflowInfo) = .empty;
        errdefer list.deinit(arena);

        while (try self.stepRow(stmt)) {
            const run_id = try colDupeOrEmpty(arena, stmt, 0);
            const agents = try self.queryWorkflowAgents(arena, run_id);
            const raw_cnt = colInt64Opt(stmt, 6);
            const resolved_cnt: u32 = if (raw_cnt) |rc|
                (if (rc > 0) @intCast(rc) else @intCast(agents.len))
            else
                @intCast(agents.len);

            try list.append(arena, .{
                .run_id = run_id,
                .parent_tool_use_id = try colDupeOpt(arena, stmt, 1),
                .workflow_name = try colDupeOpt(arena, stmt, 2),
                .status = try colDupeOpt(arena, stmt, 3),
                .duration_ms = colInt64Opt(stmt, 4),
                .total_tokens = colInt64Opt(stmt, 5),
                .agent_count = resolved_cnt,
                .script = try colDupeOpt(arena, stmt, 7),
                .result_json = try colDupeOpt(arena, stmt, 8),
                .agents = agents,
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn queryWorkflowAgents(
        self: *Store,
        arena: std.mem.Allocator,
        run_id: []const u8,
    ) StoreError![]const types.WorkflowAgent {
        if (!self.has_workflow_agents_table) return &.{};
        const sql =
            \\SELECT agent_id, phase, label, model, state, tokens, duration_ms, tool_calls
            \\FROM workflow_agents
            \\WHERE run_id = ?1
            \\ORDER BY rowid ASC
        ;
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, run_id);

        var list: std.ArrayList(types.WorkflowAgent) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .agent_id = try colDupeOrEmpty(arena, stmt, 0),
                .phase = try colDupeOpt(arena, stmt, 1),
                .label = try colDupeOpt(arena, stmt, 2),
                .model = try colDupeOpt(arena, stmt, 3),
                .state = try colDupeOpt(arena, stmt, 4),
                .tokens = colInt64Opt(stmt, 5),
                .duration_ms = colInt64Opt(stmt, 6),
                .tool_calls = colInt64Opt(stmt, 7),
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn querySessionVisibleSummaries(
        self: *Store,
        arena: std.mem.Allocator,
        session_id: []const u8,
    ) StoreError![]const types.SessionSummaryRecord {
        if (!self.has_summaries_table) return &.{};
        const sql =
            \\SELECT id, COALESCE(session_id, ?1), timestamp, source, COALESCE(content, ''),
            \\       input_tokens, output_tokens
            \\FROM summaries
            \\WHERE session_id = ?1
            \\  AND COALESCE(visibility, 'visible') = 'visible'
            \\ORDER BY COALESCE(timestamp, '') ASC, rowid ASC
        ;
        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, session_id);

        var list: std.ArrayList(types.SessionSummaryRecord) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, .{
                .id = try colDupeOrEmpty(arena, stmt, 0),
                .session_id = try colDupeOrEmpty(arena, stmt, 1),
                .timestamp = try colDupeOpt(arena, stmt, 2),
                .source = try colDupeOpt(arena, stmt, 3),
                .content = try colDupeOrEmpty(arena, stmt, 4),
                .input_tokens = colInt64Opt(stmt, 5),
                .output_tokens = colInt64Opt(stmt, 6),
            });
        }
        return try list.toOwnedSlice(arena);
    }

    fn memorySelectColumns(self: *const Store, arena: std.mem.Allocator) std.mem.Allocator.Error![]const u8 {
        const title_col = if (self.has_sessions_table) "s.title" else "NULL";
        const body_col = if (self.memories_has_body) "m.body" else "NULL";
        const upd_col = if (self.memories_has_updated_at) "m.updated_at" else "NULL";
        const hash_col = if (self.memories_has_content_hash) "m.content_hash" else "NULL";

        return arena.print(
            "m.id, m.session_id, m.project, m.message_start, m.message_end, m.path, m.anchors, m.summary, m.created_at, m.deleted_at, m.deleted_reason, {s}, {s}, {s}, {s}",
            .{ title_col, body_col, upd_col, hash_col },
        );
    }

    fn readMemoryRow(arena: std.mem.Allocator, stmt: *c.sqlite3_stmt) std.mem.Allocator.Error!types.MemoryRecord {
        const id = try colDupeOrEmpty(arena, stmt, 0);
        const session_id = try colDupeOpt(arena, stmt, 1);
        const project = try colDupeOpt(arena, stmt, 2);
        const message_start = try colDupeOpt(arena, stmt, 3);
        const message_end = try colDupeOpt(arena, stmt, 4);
        const path = try colDupeOpt(arena, stmt, 5);
        const anchors = try colDupeOpt(arena, stmt, 6);
        const summary = try colDupeOrEmpty(arena, stmt, 7);
        const created_at = try colDupeOpt(arena, stmt, 8);
        const deleted_at = try colDupeOpt(arena, stmt, 9);
        const deleted_reason = try colDupeOpt(arena, stmt, 10);
        const session_title = try colDupeOpt(arena, stmt, 11);
        const inline_body = try colDupeOpt(arena, stmt, 12);
        const col_updated_at = try colDupeOpt(arena, stmt, 13);
        const content_hash = try colDupeOpt(arena, stmt, 14);

        var body: []const u8 = "";
        var body_source: types.MemoryBodySource = .empty;

        if (inline_body) |ib| {
            if (ib.len > 0) {
                body = ib;
                body_source = .inline_column;
            }
        }
        if (body_source == .empty) {
            if (path) |p| {
                if (p.len > 0) {
                    if (try readRegularFileUpTo1MiB(arena, p)) |file_content| {
                        body = file_content;
                        body_source = .local_file;
                    }
                }
            }
        }
        if (body_source == .empty and summary.len > 0) {
            body = summary;
            body_source = .summary_fallback;
        }

        const updated_at: []const u8 = if (hasNonEmptyText(col_updated_at))
            col_updated_at.?
        else if (hasNonEmptyText(deleted_at))
            deleted_at.?
        else if (hasNonEmptyText(created_at))
            created_at.?
        else
            "";

        return .{
            .id = id,
            .body = body,
            .updated_at = updated_at,
            .deleted_at = deleted_at,
            .deleted_reason = deleted_reason,
            .summary = summary,
            .path = path,
            .project = project,
            .session_id = session_id,
            .session_title = session_title,
            .message_start = message_start,
            .message_end = message_end,
            .anchors = anchors,
            .created_at = created_at,
            .content_hash = content_hash,
            .body_source = body_source,
        };
    }

    pub fn getMemory(
        self: *Store,
        arena: std.mem.Allocator,
        memory_id: []const u8,
    ) StoreError!?types.MemoryRecord {
        _ = try self.ensureHandle();
        if (!self.has_memories_table) return null;

        const cols = try self.memorySelectColumns(arena);
        const join_sessions = if (self.has_sessions_table) "LEFT JOIN sessions s ON s.id = m.session_id" else "";
        const sql = try arena.print(
            "SELECT {s} FROM memories m {s} WHERE m.id = ?1",
            .{ cols, join_sessions },
        );

        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        try self.bindText(stmt, 1, memory_id);

        if (try self.stepRow(stmt)) {
            return try readMemoryRow(arena, stmt);
        }
        return null;
    }

    pub fn listMemories(
        self: *Store,
        arena: std.mem.Allocator,
        filter: types.MemoryFilter,
    ) StoreError![]const types.MemoryRecord {
        _ = try self.ensureHandle();
        if (!self.has_memories_table or filter.limit == 0) return &.{};

        const trimmed_q = std.mem.trim(u8, filter.query, " \t\r\n");
        if (trimmed_q.len == 0) {
            return self.listMemoriesPlain(arena, filter, null);
        }

        if (self.has_memories_fts) {
            if (self.tryMemoriesFts(arena, filter, trimmed_q)) |rows| {
                if (rows.len > 0) return rows;
            } else |err| switch (err) {
                error.FtsQueryRejected => {},
                else => |e| return e,
            }

            const safe_and = try root.buildSafeFtsQuery(arena, trimmed_q, false);
            if (safe_and.len > 0 and !std.mem.eql(u8, safe_and, trimmed_q)) {
                if (self.tryMemoriesFts(arena, filter, safe_and)) |rows| {
                    if (rows.len > 0) return rows;
                } else |err| switch (err) {
                    error.FtsQueryRejected => {},
                    else => |e| return e,
                }
            }

            const safe_or = try root.buildSafeFtsQuery(arena, trimmed_q, true);
            if (safe_or.len > 0 and !std.mem.eql(u8, safe_or, safe_and) and !std.mem.eql(u8, safe_or, trimmed_q)) {
                if (self.tryMemoriesFts(arena, filter, safe_or)) |rows| {
                    if (rows.len > 0) return rows;
                } else |err| switch (err) {
                    error.FtsQueryRejected => {},
                    else => |e| return e,
                }
            }

            // If `memories` has an unindexed `body` column, fall back to LIKE so inline body matches are not missed.
            if (self.memories_has_body) {
                return self.listMemoriesPlain(arena, filter, trimmed_q);
            }
            return &.{};
        }

        return self.listMemoriesPlain(arena, filter, trimmed_q);
    }

    fn tryMemoriesFts(
        self: *Store,
        arena: std.mem.Allocator,
        filter: types.MemoryFilter,
        fts_expr: []const u8,
    ) FtsAttemptError![]const types.MemoryRecord {
        const handle = try self.ensureHandle();
        const cols = try self.memorySelectColumns(arena);
        const join_sessions = if (self.has_sessions_table) "LEFT JOIN sessions s ON s.id = m.session_id" else "";

        var where_extra: std.ArrayList(u8) = .empty;
        defer where_extra.deinit(arena);
        var bind_vals: std.ArrayList([]const u8) = .empty;
        defer bind_vals.deinit(arena);

        try bind_vals.append(arena, fts_expr);
        if (filter.deleted_only) {
            try where_extra.appendSlice(arena, " AND m.deleted_at IS NOT NULL");
        } else if (!filter.include_deleted) {
            try where_extra.appendSlice(arena, " AND m.deleted_at IS NULL");
        }
        if (isEffectiveFilter(filter.project)) |pf| {
            try bind_vals.append(arena, pf);
            try where_extra.appendSlice(arena, try arena.print(" AND m.project = ?{d}", .{bind_vals.items.len}));
        }

        const limit_idx = bind_vals.items.len + 1;
        const sql = try arena.print(
            \\SELECT {s}
            \\FROM memories_fts mf
            \\JOIN memories m ON m.rowid = mf.rowid
            \\{s}
            \\WHERE memories_fts MATCH ?1{s}
            \\ORDER BY mf.rank ASC, COALESCE(m.created_at, '') DESC, m.id DESC
            \\LIMIT ?{d}
        , .{ cols, join_sessions, where_extra.items, limit_idx });

        var stmt: ?*c.sqlite3_stmt = null;
        const prep_rc = c.sqlite3_prepare_v2(handle, sql.ptr, @intCast(sql.len), &stmt, null);
        if (prep_rc != c.SQLITE_OK or stmt == null) {
            if (prep_rc == c.SQLITE_ERROR) return error.FtsQueryRejected;
            self.captureDbError(handle, "memories FTS prepare failed");
            return error.SqlitePrepareFailed;
        }
        defer _ = c.sqlite3_finalize(stmt);

        for (bind_vals.items, 0..) |val, idx| {
            try self.bindText(stmt.?, @intCast(idx + 1), val);
        }
        try self.bindInt64(stmt.?, @intCast(limit_idx), @intCast(filter.limit));

        var list: std.ArrayList(types.MemoryRecord) = .empty;
        errdefer list.deinit(arena);

        while (true) {
            const rc = c.sqlite3_step(stmt);
            if (rc == c.SQLITE_DONE) break;
            if (rc != c.SQLITE_ROW) {
                if (rc == c.SQLITE_ERROR) return error.FtsQueryRejected;
                self.captureDbError(handle, "memories FTS step failed");
                return error.SqliteStepFailed;
            }
            try list.append(arena, try readMemoryRow(arena, stmt.?));
        }

        self.last_err_len = 0;
        return try list.toOwnedSlice(arena);
    }

    fn listMemoriesPlain(
        self: *Store,
        arena: std.mem.Allocator,
        filter: types.MemoryFilter,
        like_query: ?[]const u8,
    ) StoreError![]const types.MemoryRecord {
        const cols = try self.memorySelectColumns(arena);
        const join_sessions = if (self.has_sessions_table) "LEFT JOIN sessions s ON s.id = m.session_id" else "";

        var where_buf: std.ArrayList(u8) = .empty;
        defer where_buf.deinit(arena);
        var bind_vals: std.ArrayList([]const u8) = .empty;
        defer bind_vals.deinit(arena);

        try where_buf.appendSlice(arena, "WHERE 1=1");
        if (filter.deleted_only) {
            try where_buf.appendSlice(arena, " AND m.deleted_at IS NOT NULL");
        } else if (!filter.include_deleted) {
            try where_buf.appendSlice(arena, " AND m.deleted_at IS NULL");
        }
        if (isEffectiveFilter(filter.project)) |pf| {
            try bind_vals.append(arena, pf);
            try where_buf.appendSlice(arena, try arena.print(" AND m.project = ?{d}", .{bind_vals.items.len}));
        }
        if (like_query) |lq| {
            const pat = try formatLikePattern(arena, lq);
            try bind_vals.append(arena, pat);
            const p_idx = bind_vals.items.len;
            if (self.memories_has_body) {
                try where_buf.appendSlice(
                    arena,
                    try arena.print(
                        " AND (LOWER(COALESCE(m.summary, '')) LIKE ?{d} ESCAPE '\\' OR LOWER(COALESCE(m.path, '')) LIKE ?{d} ESCAPE '\\' OR LOWER(COALESCE(m.anchors, '')) LIKE ?{d} ESCAPE '\\' OR LOWER(COALESCE(m.body, '')) LIKE ?{d} ESCAPE '\\')",
                        .{ p_idx, p_idx, p_idx, p_idx },
                    ),
                );
            } else {
                try where_buf.appendSlice(
                    arena,
                    try arena.print(
                        " AND (LOWER(COALESCE(m.summary, '')) LIKE ?{d} ESCAPE '\\' OR LOWER(COALESCE(m.path, '')) LIKE ?{d} ESCAPE '\\' OR LOWER(COALESCE(m.anchors, '')) LIKE ?{d} ESCAPE '\\')",
                        .{ p_idx, p_idx, p_idx },
                    ),
                );
            }
        }

        const dir = if (filter.descending) "DESC" else "ASC";
        const order_expr = if (self.memories_has_updated_at)
            try arena.print("COALESCE(NULLIF(m.updated_at, ''), m.deleted_at, m.created_at, '') {s}, m.id {s}", .{ dir, dir })
        else
            try arena.print("COALESCE(m.created_at, '') {s}, m.id {s}", .{ dir, dir });

        const limit_idx = bind_vals.items.len + 1;
        const sql = try arena.print(
            "SELECT {s} FROM memories m {s} {s} ORDER BY {s} LIMIT ?{d}",
            .{ cols, join_sessions, where_buf.items, order_expr, limit_idx },
        );

        const stmt = try self.prepareSql(sql);
        defer _ = c.sqlite3_finalize(stmt);
        for (bind_vals.items, 0..) |val, idx| {
            try self.bindText(stmt, @intCast(idx + 1), val);
        }
        try self.bindInt64(stmt, @intCast(limit_idx), @intCast(filter.limit));

        var list: std.ArrayList(types.MemoryRecord) = .empty;
        errdefer list.deinit(arena);
        while (try self.stepRow(stmt)) {
            try list.append(arena, try readMemoryRow(arena, stmt));
        }
        return try list.toOwnedSlice(arena);
    }
};

fn formatLikePattern(arena: std.mem.Allocator, raw: []const u8) std.mem.Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(arena);
    try out.append(arena, '%');
    for (raw) |ch| {
        const lower = std.ascii.toLower(ch);
        if (lower == '%' or lower == '_' or lower == '\\') {
            try out.append(arena, '\\');
        }
        try out.append(arena, lower);
    }
    try out.append(arena, '%');
    return try out.toOwnedSlice(arena);
}

// ---------------------------------------------------------------------------
// Internal Unit Tests
// ---------------------------------------------------------------------------

comptime {
    _ = paths;
}

const core_schema_sql =
    \\CREATE TABLE sessions (
    \\  id TEXT PRIMARY KEY, title TEXT, project TEXT, project_path TEXT,
    \\  started_at TEXT, ended_at TEXT, git_branch TEXT, version TEXT,
    \\  message_count INTEGER DEFAULT 0, jsonl_path TEXT, source TEXT DEFAULT 'claude',
    \\  started_by TEXT);
    \\CREATE TABLE messages (
    \\  uuid TEXT PRIMARY KEY, session_id TEXT, type TEXT, parent_uuid TEXT,
    \\  timestamp TEXT, role TEXT, text TEXT, content_type TEXT,
    \\  is_meta INTEGER DEFAULT 0, visibility TEXT DEFAULT 'visible', model TEXT,
    \\  is_sidechain INTEGER DEFAULT 0, agent_id TEXT,
    \\  input_tokens INTEGER, output_tokens INTEGER,
    \\  cwd TEXT, skill TEXT, turn_duration_ms INTEGER,
    \\  source TEXT DEFAULT 'claude', harness_kind TEXT);
    \\CREATE TABLE tool_calls (
    \\  id TEXT PRIMARY KEY, message_uuid TEXT, session_id TEXT,
    \\  name TEXT, presentation TEXT DEFAULT 'default', input_json TEXT, file_path TEXT);
    \\CREATE TABLE tool_results (
    \\  tool_use_id TEXT PRIMARY KEY, message_uuid TEXT, session_id TEXT,
    \\  content TEXT, file_path TEXT, is_error INTEGER DEFAULT 0);
    \\CREATE TABLE subagents (
    \\  agent_id TEXT PRIMARY KEY, session_id TEXT, parent_tool_use_id TEXT,
    \\  agent_type TEXT, description TEXT, duration_ms INTEGER, total_tokens INTEGER);
    \\CREATE TABLE workflows (
    \\  run_id TEXT PRIMARY KEY, session_id TEXT, parent_tool_use_id TEXT, task_id TEXT,
    \\  script TEXT, result_json TEXT, timestamp TEXT, agent_count INTEGER DEFAULT 0,
    \\  duration_ms INTEGER, total_tokens INTEGER, status TEXT, workflow_name TEXT);
    \\CREATE TABLE workflow_agents (
    \\  agent_id TEXT PRIMARY KEY, run_id TEXT, session_id TEXT,
    \\  agent_type TEXT, description TEXT,
    \\  phase TEXT, label TEXT, model TEXT, state TEXT,
    \\  duration_ms INTEGER, tokens INTEGER, tool_calls INTEGER);
    \\CREATE TABLE index_state (
    \\  jsonl_path TEXT PRIMARY KEY, mtime REAL, lines_processed INTEGER, replay_required INTEGER NOT NULL DEFAULT 0, cursor TEXT);
    \\CREATE TABLE summaries (
    \\  id TEXT PRIMARY KEY, session_id TEXT, timestamp TEXT,
    \\  source TEXT, content TEXT, visibility TEXT DEFAULT 'visible',
    \\  input_tokens INTEGER, output_tokens INTEGER);
    \\CREATE VIRTUAL TABLE messages_fts USING fts5(
    \\  uuid UNINDEXED, session_id UNINDEXED, text, content=messages, content_rowid=rowid);
    \\CREATE TRIGGER messages_fts_ai AFTER INSERT ON messages BEGIN
    \\  INSERT INTO messages_fts(rowid, uuid, session_id, text)
    \\  VALUES (new.rowid, new.uuid, new.session_id, new.text);
    \\END;
    \\CREATE TABLE memories (
    \\  id TEXT PRIMARY KEY, session_id TEXT, project TEXT,
    \\  message_start TEXT, message_end TEXT,
    \\  path TEXT, anchors TEXT, summary TEXT, created_at TEXT,
    \\  deleted_at TEXT, deleted_reason TEXT);
    \\CREATE VIRTUAL TABLE memories_fts USING fts5(
    \\  id UNINDEXED, path, summary,
    \\  content=memories, content_rowid=rowid,
    \\  tokenize='unicode61 remove_diacritics 1');
    \\CREATE TRIGGER memories_fts_ai AFTER INSERT ON memories BEGIN
    \\  INSERT INTO memories_fts(rowid, id, path, summary)
    \\  VALUES (new.rowid, new.id, new.path, new.summary);
    \\END;
;

const TempTestDb = struct {
    tmp: std.testing.TmpDir,
    dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined,
    dir_len: usize = 0,
    db_buf: [std.Io.Dir.max_path_bytes + 64]u8 = undefined,
    db_len: usize = 0,

    fn create(enable_wal: bool, seed_sql: [:0]const u8) !TempTestDb {
        var t: TempTestDb = .{
            .tmp = std.testing.tmpDir(.{}),
        };
        errdefer t.tmp.cleanup();

        t.dir_len = try t.tmp.dir.realPath(std.testing.io, &t.dir_buf);
        const db_z = try std.mem.printSentinel(&t.db_buf, "{s}/obelisk.sqlite", .{t.dir_buf[0..t.dir_len]}, 0);
        t.db_len = db_z.len;

        var raw: ?*c.sqlite3 = null;
        const rc = c.sqlite3_open_v2(db_z.ptr, &raw, c.SQLITE_OPEN_READWRITE | c.SQLITE_OPEN_CREATE, null);
        try std.testing.expectEqual(c.SQLITE_OK, rc);
        defer _ = c.sqlite3_close_v2(raw);

        if (enable_wal) {
            try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(raw, "PRAGMA journal_mode = WAL;", null, null, null));
        }
        try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(raw, core_schema_sql, null, null, null));
        if (seed_sql.len > 0) {
            try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(raw, seed_sql.ptr, null, null, null));
        }
        return t;
    }

    fn dirPath(self: *const TempTestDb) []const u8 {
        return self.dir_buf[0..self.dir_len];
    }

    fn dbPath(self: *const TempTestDb) []const u8 {
        return self.db_buf[0..self.db_len];
    }

    fn cleanup(self: *TempTestDb) void {
        self.tmp.cleanup();
    }
};

test "openReadOnly missing DB, pragmas, WAL and DELETE journal modes, reopen, and diagnostics" {
    const gpa = std.testing.allocator;
    {
        var empty_tmp = std.testing.tmpDir(.{});
        defer empty_tmp.cleanup();
        var missing_dir_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const missing_dir_len = try empty_tmp.dir.realPath(std.testing.io, &missing_dir_buf);
        const missing_db = try std.fs.path.join(gpa, &.{ missing_dir_buf[0..missing_dir_len], "missing.sqlite" });
        defer gpa.free(missing_db);
        try std.testing.expectError(
            error.DatabaseNotFound,
            Store.openReadOnly(gpa, missing_db, .{}),
        );
    }

    const seed =
        \\INSERT INTO sessions (id, title, project, project_path, started_at, ended_at, source, message_count)
        \\VALUES ('s1', 'First Session', 'obelisk', '/repo/obelisk', '2026-06-01T10:00:00Z', '2026-06-01T10:05:00Z', 'claude', 4),
        \\       ('s2', 'Codex Run', 'obelisk', '/repo/obelisk', '2026-06-02T10:00:00Z', '2026-06-02T10:09:00Z', 'codex', 2);
        \\INSERT INTO memories (id, summary, created_at) VALUES ('mem-active', 'Active summary', '2026-06-01T12:00:00Z');
        \\INSERT INTO memories (id, summary, created_at, deleted_at) VALUES ('mem-del', 'Archived', '2026-06-01T11:00:00Z', '2026-06-02T00:00:00Z');
        \\INSERT INTO index_state (jsonl_path, mtime) VALUES ('__app_heartbeat__', 1750000123.5), ('__app_last_successful_build__', 1750000100.25);
    ;

    // 1. WAL database
    var wal_fixture = try TempTestDb.create(true, seed);
    defer wal_fixture.cleanup();
    try paths.ensureMetadataNeverIndex(wal_fixture.dirPath());

    var store_wal = try Store.openReadOnly(gpa, wal_fixture.dbPath(), .{
        .busy_timeout_ms = 300,
        .cache_size_kib = -8000,
        .mmap_size_bytes = 0,
    });
    defer store_wal.close();

    try std.testing.expect(store_wal.has_messages_fts);
    try std.testing.expect(store_wal.has_memories_table);
    try std.testing.expect(store_wal.has_memories_fts);
    try std.testing.expect(!store_wal.memories_has_body);

    // Read-only connection + query_only=ON must reject writes.
    const write_rc = c.sqlite3_exec(store_wal.db, "DELETE FROM sessions;", null, null, null);
    try std.testing.expect(write_rc != c.SQLITE_OK);

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const diag = try store_wal.diagnostics(arena, wal_fixture.dirPath());
    try std.testing.expect(diag.db_exists);
    try std.testing.expect(diag.db_size_bytes > 0);
    try std.testing.expectEqualStrings("wal", diag.journal_mode);
    try std.testing.expectEqual(@as(i64, 300), diag.busy_timeout_ms);
    try std.testing.expectEqual(@as(i64, -8000), diag.cache_size_kib);
    try std.testing.expectEqual(@as(i64, 2), diag.temp_store); // 2 == MEMORY
    try std.testing.expect(diag.read_only);
    try std.testing.expect(diag.metadata_never_index_present);
    try std.testing.expectEqual(@as(u32, 2), diag.session_count);
    try std.testing.expectEqual(@as(u32, 1), diag.active_memory_count);
    try std.testing.expectEqual(@as(u32, 1), diag.archived_memory_count);
    try std.testing.expectEqual(@as(?f64, 1750000123.5), diag.daemon_heartbeat_mtime);
    try std.testing.expectEqual(@as(?f64, 1750000100.25), diag.last_successful_build_mtime);
    try std.testing.expectEqual(@as(usize, 2), diag.sources.len);

    // Reopen works both while open and after close.
    try store_wal.reopen();
    store_wal.close();
    try store_wal.reopen();
    const projects = try store_wal.listProjects(arena, "all");
    try std.testing.expectEqual(@as(usize, 1), projects.len);
    try std.testing.expectEqualStrings("obelisk", projects[0].project);
    try std.testing.expectEqual(@as(u32, 2), projects[0].session_count);

    const codex_projects = try store_wal.listProjects(arena, "codex");
    try std.testing.expectEqual(@as(usize, 1), codex_projects.len);
    try std.testing.expectEqual(@as(u32, 1), codex_projects[0].session_count);

    // 2. Non-WAL (DELETE) database opens without failing and reports "delete".
    var del_fixture = try TempTestDb.create(false, "");
    defer del_fixture.cleanup();
    var store_del = try Store.openReadOnly(gpa, del_fixture.dbPath(), .{});
    defer store_del.close();
    const diag_del = try store_del.diagnostics(arena, del_fixture.dirPath());
    try std.testing.expectEqualStrings("delete", diag_del.journal_mode);
}

test "openReadOnly opens a cleanly closed WAL database whose sidecar files are gone" {
    const gpa = std.testing.allocator;
    var fixture = try TempTestDb.create(true, "INSERT INTO sessions (id, source) VALUES ('s1', 'claude');");
    defer fixture.cleanup();

    fixture.tmp.dir.deleteFile(std.testing.io, "obelisk.sqlite-wal") catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };
    fixture.tmp.dir.deleteFile(std.testing.io, "obelisk.sqlite-shm") catch |err| switch (err) {
        error.FileNotFound => {},
        else => return err,
    };

    var store = try Store.openReadOnly(gpa, fixture.dbPath(), .{});
    defer store.close();

    try std.testing.expectEqual(@as(i64, 1), try store.querySingleInt64("SELECT COUNT(*) FROM sessions;"));
    try std.testing.expectEqual(@as(c_int, 1), c.sqlite3_db_readonly(store.db, "main"));
    try std.testing.expect(c.sqlite3_exec(store.db, "DELETE FROM sessions;", null, null, null) != c.SQLITE_OK);
}

test "buildSafeFtsQuery, listCatalogue, and searchMessages with raw -> safe AND -> safe OR fallback" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    try std.testing.expectEqualStrings(
        "\"zig\" \"sqlite3\" \"日本語\"",
        try buildSafeFtsQuery(arena, "  \"zig-sqlite3! «日本語»… ", false),
    );
    try std.testing.expectEqualStrings(
        "\"alpha\" OR \"beta\"",
        try buildSafeFtsQuery(arena, "alpha, beta", true),
    );
    try std.testing.expectEqualStrings("", try buildSafeFtsQuery(arena, "  ??? ((( \"\"  ", false));

    const capped = try buildSafeFtsQuery(arena, "t1 t2 t3 t4 t5 t6 t7 t8 t9 t10 t11 t12 t13 t14", false);
    try std.testing.expect(std.mem.indexOf(u8, capped, "\"t12\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, capped, "\"t13\"") == null);

    const seed =
        \\INSERT INTO sessions (id, title, project, started_at, ended_at, source, message_count) VALUES
        \\  ('s1', 'Zig Storage Engine', 'obelisk', '2026-06-01T10:00:00Z', '2026-06-01T10:10:00Z', 'claude', 2),
        \\  ('s2', 'Quiet Session', 'other', '2026-06-02T10:00:00Z', '2026-06-02T10:10:00Z', 'codex', 1),
        \\  ('s3', '', 'obelisk', '2026-06-03T10:00:00Z', '2026-06-03T10:10:00Z', 'claude', 1);
        \\INSERT INTO messages (uuid, session_id, role, type, content_type, text, is_meta, visibility, timestamp) VALUES
        \\  ('m1', 's1', 'user', 'user', 'text', 'implement quantumflux adapter in zig', 0, 'visible', '2026-06-01T10:01:00Z'),
        \\  ('m2', 's1', 'assistant', 'assistant', 'text', 'quantumflux quantumflux ready for日本語テスト', 0, 'visible', '2026-06-01T10:02:00Z'),
        \\  ('m3', 's1', 'user', 'user', 'text', 'secretmeta token only in meta', 1, 'visible', '2026-06-01T10:03:00Z'),
        \\  ('m4', 's1', 'user', 'user', 'text', 'ghostinactive token', 0, 'inactive', '2026-06-01T10:04:00Z'),
        \\  ('m5', 's2', 'user', 'user', 'text', 'hyperdrive calibration notes', 0, 'visible', '2026-06-02T10:01:00Z');
    ;

    var fixture = try TempTestDb.create(true, seed);
    defer fixture.cleanup();

    var store = try Store.openReadOnly(gpa, fixture.dbPath(), .{});
    defer store.close();

    // Empty query excludes quiet untitled session by default.
    const p_default = try store.listCatalogue(arena, .{});
    try std.testing.expect(!p_default.used_fts);
    try std.testing.expectEqual(@as(u32, 2), p_default.total);
    try std.testing.expectEqualStrings("s2", p_default.rows[0].id);
    try std.testing.expectEqualStrings("s1", p_default.rows[1].id);

    // include_quiet = true + ascending order.
    const p_quiet = try store.listCatalogue(arena, .{ .include_quiet = true, .descending = false });
    try std.testing.expectEqual(@as(u32, 3), p_quiet.total);
    try std.testing.expectEqualStrings("s1", p_quiet.rows[0].id);
    try std.testing.expectEqualStrings("s3", p_quiet.rows[2].id);

    // Malformed FTS5 syntax ("unterminated quote + parens) falls back cleanly to safe AND.
    const p_malformed = try store.listCatalogue(arena, .{ .query = "\"quantumflux (adapter" });
    try std.testing.expect(p_malformed.used_fts);
    try std.testing.expectEqual(@as(u32, 1), p_malformed.total);
    try std.testing.expectEqualStrings("s1", p_malformed.rows[0].id);
    try std.testing.expect(p_malformed.rows[0].fts_snippet != null);
    try std.testing.expect(std.mem.indexOf(u8, p_malformed.rows[0].fts_snippet.?, "«") != null);

    // Multi-term query with 0 AND matches falls back to safe OR across sessions.
    const p_or = try store.listCatalogue(arena, .{ .query = "quantumflux nonexistentwordxyz" });
    try std.testing.expect(p_or.used_fts);
    try std.testing.expectEqual(@as(u32, 1), p_or.total);
    try std.testing.expectEqual(@as(u32, 2), p_or.rows[0].fts_match_count);
    try std.testing.expectEqualStrings("m2", p_or.rows[0].fts_hit_uuid.?);

    // Inactive and meta messages stay excluded from catalogue FTS and default searchMessages.
    const p_inactive = try store.listCatalogue(arena, .{ .query = "ghostinactive" });
    try std.testing.expectEqual(@as(u32, 0), p_inactive.total);

    const hits_no_meta = try store.searchMessages(arena, .{ .query = "secretmeta", .include_meta = false });
    try std.testing.expectEqual(@as(usize, 0), hits_no_meta.len);

    const hits_with_meta = try store.searchMessages(arena, .{ .query = "secretmeta", .include_meta = true });
    try std.testing.expectEqual(@as(usize, 1), hits_with_meta.len);
    try std.testing.expect(hits_with_meta[0].is_meta);
}

test "loadSessionDetail and loadSubagentMessages enforce ADR 0007 and ADR 0010 rules" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const seed =
        \\INSERT INTO sessions (id, title, project, started_at, ended_at, source, message_count)
        \\VALUES ('sess-1', 'ADR 0007 Verification', 'obelisk', '2026-06-10T10:00:00Z', '2026-06-10T10:10:00Z', 'pi', 12);
        \\
        \\-- Sequential thinking -> assistant text -> tool_use (with 2 calls in non-alphabetical tool order!) -> attached tool_result + orphan empty tool_result
        \\INSERT INTO messages (uuid, session_id, type, role, parent_uuid, timestamp, text, content_type, visibility) VALUES
        \\  ('m-user', 'sess-1', NULL, 'user', NULL, '2026-06-10T10:00:00Z', 'Inspect repo', 'text', 'visible'),
        \\  ('m-hidden', 'sess-1', 'user', 'user', NULL, '2026-06-10T10:00:00Z', '<env>secret</env>', 'text', 'hidden'),
        \\  ('m-inactive', 'sess-1', 'user', 'user', NULL, '2026-06-10T10:00:00Z', 'superseded branch', 'text', 'inactive'),
        \\  ('m-think-1', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:01Z', 'step one', 'thinking', 'visible'),
        \\  ('m-think-2', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:02Z', 'step two', 'thinking', 'visible'),
        \\  ('m-ans', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:03Z', 'Checking files.', 'text', 'visible'),
        \\  ('m-orphan-res', 'sess-1', 'user', 'user', NULL, '2026-06-10T10:00:04Z', '', 'tool_result', 'visible'),
        \\  ('m-tool-a', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:05Z', '', 'tool_use', 'visible'),
        \\  ('m-res-a', 'sess-1', 'user', 'user', NULL, '2026-06-10T10:00:06Z', 'tool output text', 'tool_result', 'visible'),
        \\  ('m-user-2', 'sess-1', 'user', 'user', NULL, '2026-06-10T10:00:06.500Z', 'Run skill and workflow', 'text', 'visible'),
        \\  -- Skill standalone + skill_instructions + workflow tool_use
        \\  ('m-skill', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:07Z', '', 'tool_use', 'visible'),
        \\  ('m-skill-md', 'sess-1', 'user', 'user', NULL, '2026-06-10T10:00:08Z', '# Obelisk Skill Docs', 'skill_instructions', 'visible'),
        \\  ('m-wf', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:09Z', '', 'tool_use', 'visible'),
        \\  -- Parent-linked thinking sorting AFTER parent at identical timestamp (`m-parent` < `m-parent:thinking`)
        \\  ('m-parent', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:10Z', 'Final answer.', 'text', 'visible'),
        \\  ('m-parent:thinking', 'sess-1', 'assistant', 'assistant', 'm-parent', '2026-06-10T10:00:10Z', 'linked reasoning', 'thinking', 'visible'),
        \\  ('m-trailing-think', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:11Z', 'trailing thought', 'thinking', 'visible'),
        \\  -- Sidechain subagent messages (for ADR 0010 token derivation + loadSubagentMessages)
        \\  ('sa-m1', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:05Z', 'Subagent working', 'text', 'visible'),
        \\  ('sa-m2', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:06Z', '', 'tool_use', 'visible'),
        \\  ('sa-m3', 'sess-1', 'user', 'user', NULL, '2026-06-10T10:00:07Z', '', 'tool_result', 'visible'),
        \\  ('sa-zero', 'sess-1', 'assistant', 'assistant', NULL, '2026-06-10T10:00:08Z', 'Zero usage', 'text', 'visible');
        \\
        \\UPDATE messages SET agent_id = 'agent-derived', is_sidechain = 1, input_tokens = 120, output_tokens = 30 WHERE uuid = 'sa-m1';
        \\UPDATE messages SET agent_id = 'agent-derived', is_sidechain = 1, input_tokens = 50, output_tokens = NULL WHERE uuid = 'sa-m2';
        \\UPDATE messages SET agent_id = 'agent-derived', is_sidechain = 1 WHERE uuid = 'sa-m3';
        \\UPDATE messages SET agent_id = 'agent-zero', is_sidechain = 1, input_tokens = 0, output_tokens = 0 WHERE uuid = 'sa-zero';
        \\
        \\-- Insert tool calls in Z -> A name order so rowid order != alphabetical name order!
        \\INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json) VALUES
        \\  ('call-z', 'm-tool-a', 'sess-1', 'ZetaExec', 'default', '{"command":"zig test"}'),
        \\  ('call-a', 'm-tool-a', 'sess-1', 'AlphaAgent', 'default', '{"description":"audit subagent"}'),
        \\  ('call-skill', 'm-skill', 'sess-1', 'Skill', 'skill', '{"name":"obelisk"}'),
        \\  ('call-wf', 'm-wf', 'sess-1', 'Workflow', 'default', '{}'),
        \\  ('call-sa-edit', 'sa-m2', 'sess-1', 'Edit', 'default', '{"file_path":"/src/a.zig","old_string":"const a = 1;","new_string":"const a = 2;"}');
        \\
        \\INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, is_error) VALUES
        \\  ('call-z', 'm-res-a', 'sess-1', 'All tests passed', 0),
        \\  ('call-sa-edit', 'sa-m3', 'sess-1', 'edited', 0);
        \\
        \\INSERT INTO subagents (agent_id, session_id, parent_tool_use_id, agent_type, description, total_tokens) VALUES
        \\  ('agent-derived', 'sess-1', 'call-a', 'reviewer', 'audit subagent', NULL),
        \\  ('agent-stored', 'sess-1', NULL, 'codex', 'stored wins', 999),
        \\  ('agent-zero', 'sess-1', NULL, 'deepseek', 'legitimate zero stays zero', NULL),
        \\  ('agent-empty', 'sess-1', NULL, 'deepseek', 'no usage rows', NULL);
        \\
        \\INSERT INTO workflows (run_id, session_id, parent_tool_use_id, workflow_name, status, total_tokens)
        \\VALUES ('wf-1', 'sess-1', 'call-wf', 'verify', 'complete', 450);
        \\INSERT INTO workflow_agents (agent_id, run_id, session_id, phase, label, state, tokens)
        \\VALUES ('wa-1', 'wf-1', 'sess-1', 'check', 'Checker', 'done', 450);
        \\
        \\INSERT INTO summaries (id, session_id, content, visibility, input_tokens, output_tokens) VALUES
        \\  ('sum-vis', 'sess-1', 'Visible compaction summary', 'visible', 100, 25),
        \\  ('sum-inact', 'sess-1', 'Superseded branch summary', 'inactive', 50, 10);
    ;

    var fixture = try TempTestDb.create(true, seed);
    defer fixture.cleanup();

    var store = try Store.openReadOnly(gpa, fixture.dbPath(), .{});
    defer store.close();

    const snap = try store.loadSessionDetail(arena, "sess-1");
    try std.testing.expect(snap.session != null);
    try std.testing.expectEqualStrings("ADR 0007 Verification", snap.session.?.title.?);

    // ADR 0010 subagent total_tokens: derived=200, stored=999, zero=0, empty=null.
    try std.testing.expectEqual(@as(usize, 4), snap.subagents.len);
    try std.testing.expectEqual(@as(?i64, 200), snap.subagents[0].total_tokens);
    try std.testing.expectEqual(@as(?i64, 999), snap.subagents[1].total_tokens);
    try std.testing.expectEqual(@as(?i64, 0), snap.subagents[2].total_tokens);
    try std.testing.expectEqual(@as(?i64, null), snap.subagents[3].total_tokens);

    // Summaries: only visible included.
    try std.testing.expectEqual(@as(usize, 1), snap.summaries.len);
    try std.testing.expectEqualStrings("Visible compaction summary", snap.summaries[0].content);

    // Assembled timeline:
    // [0] m-user (type normalized from role="user")
    // [1] m-ans (thinking="step one\n\nstep two", tool_calls=[call-z, call-a] in rowid order!)
    // [2] m-user-2
    // [3] m-skill (standalone skill with skill_md="# Obelisk Skill Docs", NOT merged with m-wf)
    // [4] m-wf (workflow call with wf-1 & wa-1 attached)
    // [5] m-parent (thinking="linked reasoning")
    // [6] m-trailing-think (standalone thinking at end of session)
    try std.testing.expectEqual(@as(usize, 7), snap.messages.len);

    try std.testing.expectEqualStrings("m-user", snap.messages[0].uuid);
    try std.testing.expectEqualStrings("user", snap.messages[0].type.?);

    try std.testing.expectEqualStrings("m-ans", snap.messages[1].uuid);
    try std.testing.expectEqualStrings("step one\n\nstep two", snap.messages[1].thinking.?);
    try std.testing.expectEqual(@as(usize, 2), snap.messages[1].tool_calls.len);
    try std.testing.expectEqualStrings("ZetaExec", snap.messages[1].tool_calls[0].name);
    try std.testing.expectEqualStrings("zig test", snap.messages[1].tool_calls[0].command.?);
    try std.testing.expectEqualStrings("All tests passed", snap.messages[1].tool_calls[0].result.?.content);
    try std.testing.expectEqualStrings("AlphaAgent", snap.messages[1].tool_calls[1].name);
    try std.testing.expectEqual(@as(?i64, 200), snap.messages[1].tool_calls[1].subagent.?.total_tokens);

    try std.testing.expectEqualStrings("m-user-2", snap.messages[2].uuid);

    try std.testing.expectEqualStrings("m-skill", snap.messages[3].uuid);
    try std.testing.expectEqualStrings("# Obelisk Skill Docs", snap.messages[3].skill_md.?);
    try std.testing.expectEqual(@as(usize, 1), snap.messages[3].tool_calls.len);

    try std.testing.expectEqualStrings("m-wf", snap.messages[4].uuid);
    try std.testing.expectEqualStrings("wf-1", snap.messages[4].tool_calls[0].workflow.?.run_id);
    try std.testing.expectEqual(@as(usize, 1), snap.messages[4].tool_calls[0].workflow.?.agents.len);

    try std.testing.expectEqualStrings("m-parent", snap.messages[5].uuid);
    try std.testing.expectEqualStrings("linked reasoning", snap.messages[5].thinking.?);

    try std.testing.expectEqualStrings("m-trailing-think", snap.messages[6].uuid);
    try std.testing.expectEqualStrings("thinking", snap.messages[6].content_type.?);
    try std.testing.expectEqualStrings("trailing thought", snap.messages[6].text.?);

    // Subagent message assembly + diff extraction.
    const sa_msgs = try store.loadSubagentMessages(arena, "agent-derived");
    try std.testing.expectEqual(@as(usize, 1), sa_msgs.len);
    try std.testing.expectEqualStrings("sa-m1", sa_msgs[0].uuid);
    try std.testing.expectEqual(@as(usize, 1), sa_msgs[0].tool_calls.len);
    const edit_diff = sa_msgs[0].tool_calls[0].diff.?;
    try std.testing.expectEqual(@as(u32, 1), edit_diff.adds);
    try std.testing.expectEqual(@as(u32, 1), edit_diff.dels);
}

test "listMemories and getMemory support both stock schema.sql and sync-extended columns" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var fixture = try TempTestDb.create(true, "");
    defer fixture.cleanup();

    // Write a local markdown memory file inside fixture dir.
    var md_path_buf: [384]u8 = undefined;
    const md_path_z = try std.mem.printSentinel(&md_path_buf, "{s}/memory-note.md", .{fixture.dirPath()}, 0);
    {
        const fp = std.c.fopen(md_path_z.ptr, "wb").?;
        const content = "# Local Markdown Body\nVerified.";
        _ = std.c.fwrite(content.ptr, 1, content.len, fp);
        _ = std.c.fclose(fp);
    }

    // Seed stock schema memories.
    {
        var raw: ?*c.sqlite3 = null;
        _ = c.sqlite3_open_v2(fixture.db_buf[0..fixture.db_len :0].ptr, &raw, c.SQLITE_OPEN_READWRITE, null);
        defer _ = c.sqlite3_close_v2(raw);

        var sql_buf: [1024]u8 = undefined;
        const ins = try std.mem.printSentinel(
            &sql_buf,
            \\INSERT INTO sessions (id, title) VALUES ('s-mem', 'Memory Origin Session');
            \\INSERT INTO memories (id, session_id, project, path, summary, created_at)
            \\VALUES ('m-file', 's-mem', 'obelisk', '{s}', 'Short summary', '2026-06-05T10:00:00Z'),
            \\       ('m-fallback', 's-mem', 'obelisk', '/nonexistent/missing.md', 'Fallback summary body', '2026-06-04T10:00:00Z'),
            \\       ('m-empty', 's-mem', 'other', NULL, '', '2026-06-03T10:00:00Z');
        ,
            .{md_path_z},
            0,
        );
        try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(raw, ins.ptr, null, null, null));
    }

    var store = try Store.openReadOnly(gpa, fixture.dbPath(), .{});
    defer store.close();

    const m_file = (try store.getMemory(arena, "m-file")).?;
    try std.testing.expectEqual(types.MemoryBodySource.local_file, m_file.body_source);
    try std.testing.expectEqualStrings("# Local Markdown Body\nVerified.", m_file.body);
    try std.testing.expectEqualStrings("2026-06-05T10:00:00Z", m_file.updated_at);
    try std.testing.expectEqualStrings("Memory Origin Session", m_file.session_title.?);

    const m_fb = (try store.getMemory(arena, "m-fallback")).?;
    try std.testing.expectEqual(types.MemoryBodySource.summary_fallback, m_fb.body_source);
    try std.testing.expectEqualStrings("Fallback summary body", m_fb.body);

    const m_emp = (try store.getMemory(arena, "m-empty")).?;
    try std.testing.expectEqual(types.MemoryBodySource.empty, m_emp.body_source);
    try std.testing.expectEqualStrings("", m_emp.body);

    // Upgrade schema with sync-ready columns (`body`, `updated_at`, `content_hash`) and reopen!
    {
        var raw: ?*c.sqlite3 = null;
        _ = c.sqlite3_open_v2(fixture.db_buf[0..fixture.db_len :0].ptr, &raw, c.SQLITE_OPEN_READWRITE, null);
        defer _ = c.sqlite3_close_v2(raw);
        const alter =
            \\ALTER TABLE memories ADD COLUMN body TEXT;
            \\ALTER TABLE memories ADD COLUMN updated_at TEXT;
            \\ALTER TABLE memories ADD COLUMN content_hash TEXT;
            \\INSERT INTO memories (id, project, summary, body, created_at, updated_at, content_hash)
            \\VALUES ('m-sync', 'obelisk', 'Sync sum', '# Inline Sync Markdown', '2026-06-06T00:00:00Z', '2026-06-07T00:00:00Z', 'sha256:abcd');
        ;
        try std.testing.expectEqual(c.SQLITE_OK, c.sqlite3_exec(raw, alter, null, null, null));
    }
    try store.reopen();
    try std.testing.expect(store.memories_has_body);
    try std.testing.expect(store.memories_has_updated_at);
    try std.testing.expect(store.memories_has_content_hash);

    const m_sync = (try store.getMemory(arena, "m-sync")).?;
    try std.testing.expectEqual(types.MemoryBodySource.inline_column, m_sync.body_source);
    try std.testing.expectEqualStrings("# Inline Sync Markdown", m_sync.body);
    try std.testing.expectEqualStrings("2026-06-07T00:00:00Z", m_sync.updated_at);
    try std.testing.expectEqualStrings("sha256:abcd", m_sync.content_hash.?);

    const searched = try store.listMemories(arena, .{ .query = "Inline Sync Markdown", .project = "obelisk" });
    try std.testing.expectEqual(@as(usize, 1), searched.len);
    try std.testing.expectEqualStrings("m-sync", searched[0].id);
}

test "extractToolPresentation handles UTF-8 100-byte truncation, diffs, patches, and broken JSON" {
    const gpa = std.testing.allocator;
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 35 CJK characters = 105 UTF-8 bytes; must truncate cleanly to 99 bytes (33 chars), valid UTF-8.
    const long_cjk = "{\"query\":\"日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日日\"}";
    const p_cjk = try extractToolPresentation(arena, "Search", null, long_cjk);
    try std.testing.expectEqual(@as(usize, 99), p_cjk.arg_preview.len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(p_cjk.arg_preview));

    // Common-prefix + common-suffix line diff matching renderDiff in session-timeline-presentation.mjs.
    const replace_json =
        \\{"TargetFile":"/app/main.zig","TargetContent":"line1\nold2\nline3","ReplacementContent":"line1\nnew2a\nnew2b\nline3"}
    ;
    const p_diff = try extractToolPresentation(arena, "replace_file_content", null, replace_json);
    try std.testing.expectEqualStrings("/app/main.zig", p_diff.file_path.?);
    try std.testing.expect(p_diff.diff != null);
    try std.testing.expectEqual(@as(u32, 2), p_diff.diff.?.adds);
    try std.testing.expectEqual(@as(u32, 1), p_diff.diff.?.dels);
    try std.testing.expectEqual(@as(usize, 5), p_diff.diff.?.lines.len);
    try std.testing.expectEqual(types.DiffLineKind.context, p_diff.diff.?.lines[0].kind);
    try std.testing.expectEqual(@as(?u32, 1), p_diff.diff.?.lines[0].old_line);
    try std.testing.expectEqual(types.DiffLineKind.del, p_diff.diff.?.lines[1].kind);
    try std.testing.expectEqual(@as(?u32, 2), p_diff.diff.?.lines[1].old_line);
    try std.testing.expectEqual(types.DiffLineKind.add, p_diff.diff.?.lines[2].kind);
    try std.testing.expectEqual(@as(?u32, 2), p_diff.diff.?.lines[2].new_line);
    try std.testing.expectEqual(types.DiffLineKind.add, p_diff.diff.?.lines[3].kind);
    try std.testing.expectEqual(@as(?u32, 3), p_diff.diff.?.lines[3].new_line);
    try std.testing.expectEqual(types.DiffLineKind.context, p_diff.diff.?.lines[4].kind);
    try std.testing.expectEqual(@as(?u32, 3), p_diff.diff.?.lines[4].old_line);
    try std.testing.expectEqual(@as(?u32, 4), p_diff.diff.?.lines[4].new_line);

    // Unified patch string inside JSON.
    const patch_json =
        \\{"patch":"--- a/src/lib.zig\n+++ b/src/lib.zig\n@@ -10,2 +10,2 @@\n keep\n-before\n+after"}
    ;
    const p_patch = try extractToolPresentation(arena, "apply_patch", null, patch_json);
    try std.testing.expectEqualStrings("src/lib.zig", p_patch.file_path.?);
    try std.testing.expectEqual(@as(u32, 1), p_patch.diff.?.adds);
    try std.testing.expectEqual(@as(u32, 1), p_patch.diff.?.dels);
    try std.testing.expectEqual(@as(?u32, 10), p_patch.diff.?.lines[0].old_line);
    try std.testing.expectEqual(@as(?u32, 11), p_patch.diff.?.lines[1].old_line);
    try std.testing.expectEqual(@as(?u32, 11), p_patch.diff.?.lines[2].new_line);

    // Truncated JSON must not error.
    const p_trunc = try extractToolPresentation(arena, "Bash", null, "{\"command\":\"echo truncated");
    try std.testing.expect(p_trunc.arg_preview.len > 0);
    try std.testing.expectEqual(@as(?[]const u8, null), p_trunc.command);
}
