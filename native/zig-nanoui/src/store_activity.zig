// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const store = @import("store");
const calc = @import("activity_calc.zig");
const ledger = @import("activity_ledger.zig");
const c = store.c;
const Store = store.Store;
const StoreError = store.StoreError;

pub const page_size: u32 = 200;

pub const Page = struct {
    rows: []const ledger.Session = &.{},
    total: u32 = 0,
};

const usage_sql_messages =
    \\SELECT timestamp, input_tokens, output_tokens
    \\FROM messages
    \\WHERE (input_tokens IS NOT NULL OR output_tokens IS NOT NULL)
;

const usage_sql_summaries =
    \\
    \\UNION ALL
    \\SELECT su.timestamp, su.input_tokens, su.output_tokens
    \\FROM summaries su
    \\LEFT JOIN sessions s ON s.id = su.session_id
    \\WHERE (su.input_tokens IS NOT NULL OR su.output_tokens IS NOT NULL)
;

const usage_sql_tail =
    \\
    \\)
    \\SELECT DATE(timestamp) AS day,
    \\       SUM(COALESCE(input_tokens, 0) + COALESCE(output_tokens, 0)) AS tokens
    \\FROM usage_events
    \\GROUP BY DATE(timestamp)
    \\ORDER BY day
;

pub fn loadUsage(st: *Store, arena: std.mem.Allocator) (StoreError || std.mem.Allocator.Error)!calc.Usage {
    _ = try st.ensureHandle();
    if (!st.has_messages_table) return .{};

    const sql = try std.fmt.allocPrint(arena, "WITH usage_events AS (\n{s}{s}{s}", .{
        usage_sql_messages,
        if (st.has_summaries_table) usage_sql_summaries else "",
        usage_sql_tail,
    });
    const stmt = try st.prepareSql(sql);
    defer _ = c.sqlite3_finalize(stmt);

    var daily: std.ArrayList(calc.Daily) = .empty;
    var total: i64 = 0;
    var peak: ?i64 = null;
    while (try st.stepRow(stmt)) {
        const tokens = Store.colInt64(stmt, 1);
        total +|= tokens;
        const day = Store.colSliceRaw(stmt, 0) orelse continue;
        try daily.append(arena, .{ .day = try arena.dupe(u8, day), .tokens = tokens });
        if (peak == null or tokens > peak.?) peak = tokens;
    }

    var longest: ?i64 = null;
    const turn = try st.prepareSql(
        \\SELECT turn_duration_ms
        \\FROM messages
        \\WHERE turn_duration_ms IS NOT NULL
        \\ORDER BY turn_duration_ms DESC
        \\LIMIT 1
    );
    defer _ = c.sqlite3_finalize(turn);
    if (try st.stepRow(turn)) longest = Store.colInt64(turn, 0);

    return .{
        .daily = try daily.toOwnedSlice(arena),
        .total_tokens = total,
        .peak_tokens = peak,
        .longest_turn_ms = longest,
    };
}

const range_where = "s.started_at < ?1 AND COALESCE(s.ended_at, s.started_at) >= ?2";

pub fn loadSessions(
    st: *Store,
    arena: std.mem.Allocator,
    from: []const u8,
    to: []const u8,
    offset: u32,
) (StoreError || std.mem.Allocator.Error)!Page {
    _ = try st.ensureHandle();
    if (!st.has_sessions_table) return .{};

    const count_stmt = try st.prepareSql("SELECT COUNT(*) FROM sessions s WHERE " ++ range_where);
    defer _ = c.sqlite3_finalize(count_stmt);
    try st.bindText(count_stmt, 1, to);
    try st.bindText(count_stmt, 2, from);
    var total: u32 = 0;
    if (try st.stepRow(count_stmt)) total = @intCast(@max(0, Store.colInt64(count_stmt, 0)));

    const stmt = try st.prepareSql(
        "SELECT s.id, s.title, s.project, s.started_at, s.source, s.message_count," ++
            " EXISTS (SELECT 1 FROM sessions earlier WHERE earlier.project = s.project" ++
            " AND earlier.id != s.id AND earlier.started_at < s.started_at) AS has_earlier" ++
            " FROM sessions s WHERE " ++ range_where ++
            " ORDER BY COALESCE(s.ended_at, s.started_at) DESC, s.id DESC LIMIT 200 OFFSET ?3",
    );
    defer _ = c.sqlite3_finalize(stmt);
    try st.bindText(stmt, 1, to);
    try st.bindText(stmt, 2, from);
    try st.bindInt64(stmt, 3, offset);

    var rows: std.ArrayList(ledger.Session) = .empty;
    while (try st.stepRow(stmt)) {
        try rows.append(arena, .{
            .id = try Store.colDupeOrEmpty(arena, stmt, 0),
            .title = try Store.colDupeOpt(arena, stmt, 1),
            .project = try Store.colDupeOpt(arena, stmt, 2),
            .started_at = try Store.colDupeOrEmpty(arena, stmt, 3),
            .source = try Store.colDupeOpt(arena, stmt, 4),
            .message_count = Store.colInt64(stmt, 5),
            .has_earlier = Store.colInt64(stmt, 6) != 0,
        });
    }
    return .{ .rows = try rows.toOwnedSlice(arena), .total = total };
}

test "usage and session pages read the fixture database" {
    const gpa = std.testing.allocator;
    const fixture_sql = @import("fixture_sql.zig");
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);
    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "activity.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var st = try Store.openReadOnly(gpa, db_path, .{});
    defer st.close();
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const a = arena_state.allocator();

    const usage = try loadUsage(&st, a);
    const expected_total = try st.querySingleInt64(
        "SELECT COALESCE(SUM(COALESCE(input_tokens,0)+COALESCE(output_tokens,0)),0) FROM (SELECT input_tokens, output_tokens FROM messages WHERE input_tokens IS NOT NULL OR output_tokens IS NOT NULL UNION ALL SELECT input_tokens, output_tokens FROM summaries WHERE input_tokens IS NOT NULL OR output_tokens IS NOT NULL)",
    );
    try std.testing.expect(usage.total_tokens > 0);
    try std.testing.expectEqual(expected_total, usage.total_tokens);
    var sum: i64 = 0;
    for (usage.daily) |d| sum += d.tokens;
    try std.testing.expect(sum <= usage.total_tokens);
    try std.testing.expect(usage.daily.len > 0);
    try std.testing.expect(usage.peak_tokens.? > 0);
    for (usage.daily[1..], 1..) |d, i| try std.testing.expect(std.mem.order(u8, usage.daily[i - 1].day, d.day) == .lt);

    const all = try loadSessions(&st, a, "0000-01-01", "9999-01-01", 0);
    const session_count = try st.querySingleInt64("SELECT COUNT(*) FROM sessions");
    try std.testing.expectEqual(@as(u32, @intCast(session_count)), all.total);
    try std.testing.expectEqual(@as(usize, @intCast(session_count)), all.rows.len);
    for (all.rows[1..], 1..) |_, i| {
        try std.testing.expect(all.rows[i].id.len > 0);
    }
    const none = try loadSessions(&st, a, "2001-01-01", "2001-02-01", 0);
    try std.testing.expectEqual(@as(u32, 0), none.total);
    try std.testing.expectEqual(@as(usize, 0), none.rows.len);
    const past = try loadSessions(&st, a, "0000-01-01", "9999-01-01", 1000);
    try std.testing.expectEqual(all.total, past.total);
    try std.testing.expectEqual(@as(usize, 0), past.rows.len);
}
