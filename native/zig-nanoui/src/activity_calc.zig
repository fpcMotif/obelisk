// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const format = @import("format.zig");

pub const day_ms = format.day_ms;
pub const Key = [10]u8;

pub const Daily = struct {
    day: []const u8,
    tokens: i64,
};

pub const Usage = struct {
    daily: []const Daily = &.{},
    total_tokens: i64 = 0,
    peak_tokens: ?i64 = null,
    longest_turn_ms: ?i64 = null,
};

pub fn utcKey(ms: i64) Key {
    const days = @divFloor(ms, day_ms);
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    const y = yoe + era * 400 + @as(i64, if (m <= 2) 1 else 0);
    var key: Key = undefined;
    const yy: u64 = @intCast(std.math.clamp(y, 0, 9999));
    _ = std.fmt.bufPrint(&key, "{d:0>4}-{d:0>2}-{d:0>2}", .{ yy, @as(u64, @intCast(m)), @as(u64, @intCast(d)) }) catch {};
    return key;
}

pub const Cell = struct {
    key: Key,
    tokens: i64,
    level: u8,
    col: u16,
    row: u8,
};

pub const MonthLabel = struct {
    col: u32,
    label: []const u8,
};

pub const cell_size: f32 = 11;
pub const cell_step: f32 = 13;

pub const Heatmap = struct {
    cells: []const Cell = &.{},
    labels: []const MonthLabel = &.{},
    grid_w: f32 = 20,
    grid_h: f32 = 7 * cell_step,
};

fn dailyMap(arena: std.mem.Allocator, daily: []const Daily) !std.StringHashMapUnmanaged(i64) {
    var map: std.StringHashMapUnmanaged(i64) = .empty;
    try map.ensureTotalCapacity(arena, @intCast(daily.len));
    for (daily) |d| map.putAssumeCapacity(d.day, d.tokens);
    return map;
}

fn shortMonth(month: u8) []const u8 {
    return format.month_names[month - 1][0..3];
}

pub fn buildHeatmap(arena: std.mem.Allocator, daily: []const Daily, now: i64) !Heatmap {
    const first = now - 364 * day_ms;
    const fl = format.toLocal(first);
    var start = format.localMidnightMs(fl.year, fl.month, fl.day);
    const until_sunday: i64 = @mod(7 - @as(i64, format.toLocal(start).weekday), 7);
    start += until_sunday * day_ms;

    var map = try dailyMap(arena, daily);
    var max_tokens: i64 = 1;
    for (daily) |d| max_tokens = @max(max_tokens, d.tokens);

    var cells: std.ArrayList(Cell) = .empty;
    var labels: std.ArrayList(MonthLabel) = .empty;
    var last_month: i32 = -1;
    var i: i64 = 0;
    while (i < 371) : (i += 1) {
        const date = start + i * day_ms;
        if (date > now) break;
        const key = utcKey(date);
        const tokens = map.get(&key) orelse 0;
        const level: u8 = if (tokens <= 0) 0 else blk: {
            const ratio = @as(f64, @floatFromInt(tokens)) / @as(f64, @floatFromInt(max_tokens));
            break :blk @intFromFloat(@min(4, @ceil(ratio * 4)));
        };
        const col: u16 = @intCast(@divFloor(i, 7));
        const row: u8 = @intCast(@mod(i, 7));
        try cells.append(arena, .{ .key = key, .tokens = tokens, .level = level, .col = col, .row = row });
        const month = format.toLocal(date).month;
        if (month != last_month and row == 0) {
            try labels.append(arena, .{ .col = col, .label = shortMonth(month) });
            last_month = month;
        }
    }
    const max_col: f32 = if (cells.items.len > 0) @floatFromInt(cells.items[cells.items.len - 1].col) else 0;
    return .{
        .cells = try cells.toOwnedSlice(arena),
        .labels = try labels.toOwnedSlice(arena),
        .grid_w = (max_col + 1) * cell_step + 20,
        .grid_h = 7 * cell_step,
    };
}

pub fn currentStreak(arena: std.mem.Allocator, daily: []const Daily, now: i64) !u32 {
    var map = try dailyMap(arena, daily);
    var streak: u32 = 0;
    var started = false;
    var i: i64 = 0;
    while (i <= 365) : (i += 1) {
        const key = utcKey(now - i * day_ms);
        const tokens = map.get(&key) orelse 0;
        if (tokens > 0) {
            started = true;
            streak += 1;
        } else if (started) break;
    }
    return streak;
}

pub fn longestStreak(daily: []const Daily) u32 {
    var longest: u32 = 0;
    var streak: u32 = 0;
    var prev: ?i64 = null;
    for (daily) |d| {
        if (d.tokens <= 0) continue;
        const curr = format.parseIso(d.day) orelse continue;
        streak = if (prev) |p| (if (curr - p == day_ms) streak + 1 else 1) else 1;
        prev = curr;
        longest = @max(longest, streak);
    }
    return longest;
}

pub fn sortDaily(daily: []Daily) void {
    std.mem.sort(Daily, daily, {}, struct {
        fn less(_: void, a: Daily, b: Daily) bool {
            return std.mem.order(u8, a.day, b.day) == .lt;
        }
    }.less);
}

pub const bar_w: f32 = 10;
pub const bar_gap: f32 = 3;
pub const weekly_h: f32 = 120;

pub const Bar = struct {
    x: f32,
    y: f32,
    h: f32,
    tokens: i64,
    week_key: Key,
};

pub const BarLabel = struct { index: u32, label: []const u8 };

pub const Weekly = struct {
    bars: []const Bar = &.{},
    labels: []const BarLabel = &.{},
    chart_w: f32 = 0,
};

fn localKey(ms: i64) Key {
    const l = format.toLocal(ms);
    var key: Key = undefined;
    _ = std.fmt.bufPrint(&key, "{d:0>4}-{d:0>2}-{d:0>2}", .{ @as(u32, @intCast(@max(0, l.year))), l.month, l.day }) catch {};
    return key;
}

pub fn buildWeekly(arena: std.mem.Allocator, daily: []const Daily, now: i64) !Weekly {
    const tl = format.toLocal(now);
    const today = format.localMidnightMs(tl.year, tl.month, tl.day);
    const first = today - 364 * day_ms;
    const fl = format.toLocal(first);
    var start = format.localMidnightMs(fl.year, fl.month, fl.day);
    const dow: i64 = format.toLocal(start).weekday;
    const until_monday: i64 = if (dow == 0) 1 else if (dow == 1) 0 else 8 - dow;
    start += until_monday * day_ms;

    var map = try dailyMap(arena, daily);
    const Week = struct { start: i64, tokens: i64 };
    var weeks: std.ArrayList(Week) = .empty;
    var w: i64 = 0;
    while (w < 53) : (w += 1) {
        const week_start = start + w * 7 * day_ms;
        if (week_start > today) break;
        var tokens: i64 = 0;
        var d: i64 = 0;
        while (d < 7) : (d += 1) {
            const date = week_start + d * day_ms;
            if (date > today) break;
            const key = utcKey(date);
            tokens += map.get(&key) orelse 0;
        }
        try weeks.append(arena, .{ .start = week_start, .tokens = tokens });
    }
    var max_val: i64 = 1;
    for (weeks.items) |wk| max_val = @max(max_val, wk.tokens);

    var bars: std.ArrayList(Bar) = .empty;
    var labels: std.ArrayList(BarLabel) = .empty;
    var last_month: i32 = -1;
    for (weeks.items, 0..) |wk, i| {
        const h: f32 = @floatCast(@as(f64, @floatFromInt(wk.tokens)) / @as(f64, @floatFromInt(max_val)) * weekly_h);
        try bars.append(arena, .{
            .x = @as(f32, @floatFromInt(i)) * (bar_w + bar_gap),
            .y = weekly_h - h,
            .h = @max(h, 0.5),
            .tokens = wk.tokens,
            .week_key = localKey(wk.start),
        });
        const month = format.toLocal(wk.start).month;
        if (month != last_month) {
            try labels.append(arena, .{ .index = @intCast(i), .label = shortMonth(month) });
            last_month = month;
        }
    }
    return .{
        .bars = try bars.toOwnedSlice(arena),
        .labels = try labels.toOwnedSlice(arena),
        .chart_w = @as(f32, @floatFromInt(weeks.items.len)) * (bar_w + bar_gap),
    };
}

pub const cum_w: f32 = 700;
pub const cum_h: f32 = 140;

pub const Dot = struct {
    x: f32,
    y: f32,
    day: Key,
    total: i64,
};

pub const CumLabel = struct { x: f32, label: []const u8 };

pub const Cumulative = struct {
    dots: []const Dot,
    labels: []const CumLabel,
    svg: []const u8,
};

fn round1(v: f32) f32 {
    return @round(v * 10) / 10;
}

pub fn buildCumulative(arena: std.mem.Allocator, daily: []const Daily) !?Cumulative {
    if (daily.len == 0) return null;
    var total: i64 = 0;
    for (daily) |d| total += d.tokens;
    const max_val: f64 = @floatFromInt(if (total == 0) 1 else total);
    const n = daily.len;

    var dots: std.ArrayList(Dot) = .empty;
    var labels: std.ArrayList(CumLabel) = .empty;
    var line: std.ArrayList(u8) = .empty;
    var run: i64 = 0;
    var last_month: i32 = -1;
    for (daily, 0..) |d, i| {
        run += d.tokens;
        const fx: f64 = if (n == 1) 0 else @as(f64, @floatFromInt(i)) / @as(f64, @floatFromInt(n - 1)) * cum_w;
        const fy: f64 = cum_h - @as(f64, @floatFromInt(run)) / max_val * cum_h;
        const x = round1(@floatCast(fx));
        const y = round1(@floatCast(fy));
        var key: Key = @splat('0');
        if (d.day.len >= 10) @memcpy(&key, d.day[0..10]);
        try dots.append(arena, .{ .x = x, .y = y, .day = key, .total = run });
        try line.print(arena, "{s}{d:.1},{d:.1}", .{ if (i == 0) "M" else " L", x, y });
        const ms = format.parseIso(d.day) orelse 0;
        const month = format.toLocal(ms).month;
        if (month != last_month) {
            try labels.append(arena, .{ .x = @floatCast(fx), .label = shortMonth(month) });
            last_month = month;
        }
    }
    const svg = try std.fmt.allocPrint(
        arena,
        "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 700 140'><path d='{s} L700,140 L0,140 Z' fill='#6366f1' fill-opacity='0.12'/><path d='{s}' fill='none' stroke='#a78bfa' stroke-width='1.5'/></svg>",
        .{ line.items, line.items },
    );
    return .{ .dots = try dots.toOwnedSlice(arena), .labels = try labels.toOwnedSlice(arena), .svg = svg };
}

pub const Fit = struct { scale: f32, ox: f32, oy: f32, box_h: f32 };

pub fn fitMeet(avail_w: f32, view_w: f32, view_h: f32, max_h: f32) Fit {
    const natural = avail_w * view_h / view_w;
    const box_h = @min(max_h, natural);
    const s = @min(avail_w / view_w, box_h / view_h);
    return .{ .scale = s, .ox = (avail_w - view_w * s) / 2, .oy = (box_h - view_h * s) / 2, .box_h = box_h };
}

pub fn toFixed(a: std.mem.Allocator, value: f64, decimals: u8) []const u8 {
    const bits: u64 = @bitCast(value);
    const exp: i32 = @intCast((bits >> 52) & 0x7ff);
    const mant: u64 = bits & ((@as(u64, 1) << 52) - 1);
    if (value < 0 or exp == 0x7ff or decimals > 9) return std.fmt.allocPrint(a, "{d}", .{value}) catch "0";
    if (exp == 0) return std.fmt.allocPrint(a, "0.{s}", .{"000000000"[0..decimals]}) catch "0";
    const m: u64 = mant | (@as(u64, 1) << 52);
    const e: i32 = exp - 1075;
    var whole: u128 = undefined;
    var frac: u64 = 0;
    var k: u6 = 0;
    if (e >= 0) {
        if (e > 60) return std.fmt.allocPrint(a, "{d:.0}", .{value}) catch "0";
        whole = @as(u128, m) << @intCast(e);
    } else {
        if (-e > 60) return std.fmt.allocPrint(a, "{d:.9}", .{value}) catch "0";
        k = @intCast(-e);
        whole = m >> k;
        frac = m & ((@as(u64, 1) << k) - 1);
    }
    var scaled: u128 = whole;
    var i: u8 = 0;
    while (i < decimals) : (i += 1) {
        frac *= 10;
        scaled = scaled * 10 + (frac >> k);
        frac &= (@as(u64, 1) << k) - 1;
    }
    frac *= 10;
    if ((frac >> k) >= 5) scaled += 1;
    var unit: u128 = 1;
    i = 0;
    while (i < decimals) : (i += 1) unit *= 10;
    if (decimals == 0) return std.fmt.allocPrint(a, "{d}", .{scaled}) catch "0";
    return std.fmt.allocPrint(a, "{d}.{d:0>[2]}", .{ scaled / unit, scaled % unit, decimals }) catch "0";
}

pub fn fmtTokens(a: std.mem.Allocator, n: i64) []const u8 {
    if (n <= 0) return "0";
    const v: f64 = @floatFromInt(n);
    if (n >= 1_000_000_000) return std.fmt.allocPrint(a, "{s}B", .{toFixed(a, v / 1_000_000_000, 2)}) catch "";
    if (n >= 1_000_000) return std.fmt.allocPrint(a, "{s}M", .{toFixed(a, v / 1_000_000, 1)}) catch "";
    if (n >= 1_000) return std.fmt.allocPrint(a, "{s}K", .{toFixed(a, v / 1_000, 1)}) catch "";
    return std.fmt.allocPrint(a, "{d}", .{n}) catch "";
}

pub fn keyParts(key: Key) ?struct { year: i32, month: u8, day: u8 } {
    const y = std.fmt.parseInt(i32, key[0..4], 10) catch return null;
    const m = std.fmt.parseInt(u8, key[5..7], 10) catch return null;
    const d = std.fmt.parseInt(u8, key[8..10], 10) catch return null;
    if (m < 1 or m > 12 or d < 1 or d > 31) return null;
    return .{ .year = y, .month = m, .day = d };
}

pub fn tooltipForKey(a: std.mem.Allocator, key: Key, this_year: i32) []const u8 {
    const p = keyParts(key) orelse return "";
    return format.tooltipDate(a, p.year, p.month, p.day, this_year);
}

test "utcKey formats the UTC calendar day" {
    try std.testing.expectEqualStrings("1970-01-01", &utcKey(0));
    try std.testing.expectEqualStrings("1969-12-31", &utcKey(-1));
    try std.testing.expectEqualStrings("2026-12-17", &utcKey(1797498960000));
    try std.testing.expectEqualStrings("2024-02-29", &utcKey(1709164800000 + 3_600_000));
    try std.testing.expectEqualStrings("2000-03-01", &utcKey(951868800000));
}

test "toFixed rounds the exact binary value half up like JavaScript" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("1.00", toFixed(a, 1.005, 2));
    try std.testing.expectEqualStrings("1.13", toFixed(a, 1.125, 2));
    try std.testing.expectEqualStrings("26.54", toFixed(a, 26.5412, 2));
    try std.testing.expectEqualStrings("1.4", toFixed(a, 1.45, 1));
    try std.testing.expectEqualStrings("1.6", toFixed(a, 1.55, 1));
    try std.testing.expectEqualStrings("2.0", toFixed(a, 1.96, 1));
    try std.testing.expectEqualStrings("10.0", toFixed(a, 9.96, 1));
    try std.testing.expectEqualStrings("0.3", toFixed(a, 0.25, 1));
}

test "token labels match the original formatter" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("0", fmtTokens(a, 0));
    try std.testing.expectEqualStrings("999", fmtTokens(a, 999));
    try std.testing.expectEqualStrings("1.0K", fmtTokens(a, 1000));
    try std.testing.expectEqualStrings("1.5K", fmtTokens(a, 1500));
    try std.testing.expectEqualStrings("12.3M", fmtTokens(a, 12_345_678));
    try std.testing.expectEqualStrings("26.54B", fmtTokens(a, 26_540_000_000));
    try std.testing.expectEqualStrings("1.13B", fmtTokens(a, 1_125_000_000));
}

test "longest streak counts consecutive UTC days with tokens" {
    const d = [_]Daily{
        .{ .day = "2026-12-01", .tokens = 5 },
        .{ .day = "2026-12-02", .tokens = 5 },
        .{ .day = "2026-12-03", .tokens = 0 },
        .{ .day = "2026-12-04", .tokens = 5 },
        .{ .day = "2026-12-05", .tokens = 5 },
        .{ .day = "2026-12-06", .tokens = 5 },
        .{ .day = "2026-12-08", .tokens = 5 },
    };
    try std.testing.expectEqual(@as(u32, 3), longestStreak(&d));
    try std.testing.expectEqual(@as(u32, 0), longestStreak(&.{}));
    const month = [_]Daily{ .{ .day = "2026-02-28", .tokens = 1 }, .{ .day = "2026-03-01", .tokens = 1 } };
    try std.testing.expectEqual(@as(u32, 2), longestStreak(&month));
}

test "current streak starts at the newest active day and stops at a gap" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const now: i64 = 1797498960000;
    const t0 = utcKey(now);
    const t1 = utcKey(now - day_ms);
    const t3 = utcKey(now - 3 * day_ms);
    const d = [_]Daily{ .{ .day = &t3, .tokens = 5 }, .{ .day = &t1, .tokens = 5 }, .{ .day = &t0, .tokens = 5 } };
    try std.testing.expectEqual(@as(u32, 2), try currentStreak(a, &d, now));
    const gap = [_]Daily{.{ .day = &t3, .tokens = 5 }};
    try std.testing.expectEqual(@as(u32, 1), try currentStreak(a, &gap, now));
    try std.testing.expectEqual(@as(u32, 0), try currentStreak(a, &.{}, now));
}

test "heatmap covers a year of cells with levels and month labels" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const now = format.localMidnightMs(2026, 12, 19) + 13 * format.hour_ms;
    const today_key = utcKey(format.localMidnightMs(2026, 12, 19));
    const d = [_]Daily{.{ .day = &today_key, .tokens = 100 }};
    const hm = try buildHeatmap(a, &d, now);
    try std.testing.expect(hm.cells.len > 350 and hm.cells.len <= 371);
    try std.testing.expectEqual(@as(u8, 0), hm.cells[0].row);
    try std.testing.expectEqual(@as(u8, 0), format.toLocal(format.localMidnightMs(2025, 12, 21)).weekday);
    var top: u8 = 0;
    for (hm.cells) |cell| top = @max(top, cell.level);
    try std.testing.expectEqual(@as(u8, 4), top);
    try std.testing.expect(hm.labels.len >= 12);
    try std.testing.expectEqual(@as(u32, 0), hm.labels[0].col);
    const last = hm.cells[hm.cells.len - 1];
    try std.testing.expectEqual(@as(f32, @floatFromInt(last.col + 1)) * 13 + 20, hm.grid_w);
    for (hm.cells) |cell| try std.testing.expect(cell.row < 7);
}

test "weekly bars align to Monday and scale to the busiest week" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const now = format.localMidnightMs(2026, 12, 19) + 13 * format.hour_ms;
    const k1 = utcKey(format.localMidnightMs(2026, 12, 15));
    const k2 = utcKey(format.localMidnightMs(2026, 12, 8));
    const d = [_]Daily{ .{ .day = &k2, .tokens = 50 }, .{ .day = &k1, .tokens = 100 } };
    const wk = try buildWeekly(a, &d, now);
    try std.testing.expect(wk.bars.len >= 52 and wk.bars.len <= 53);
    try std.testing.expectEqual(@as(f32, @floatFromInt(wk.bars.len)) * 13, wk.chart_w);
    var max_h: f32 = 0;
    for (wk.bars) |b| max_h = @max(max_h, b.h);
    try std.testing.expectEqual(@as(f32, 120), max_h);
    try std.testing.expectEqual(@as(f32, 0.5), wk.bars[0].h);
    try std.testing.expectEqual(@as(f32, 0), wk.bars[1].x - 13);
}

test "cumulative path ends at the full total" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const d = [_]Daily{
        .{ .day = "2026-11-30", .tokens = 10 },
        .{ .day = "2026-12-01", .tokens = 30 },
        .{ .day = "2026-12-02", .tokens = 60 },
    };
    const cum = (try buildCumulative(a, &d)).?;
    try std.testing.expectEqual(@as(usize, 3), cum.dots.len);
    try std.testing.expectEqual(@as(f32, 700), cum.dots[2].x);
    try std.testing.expectEqual(@as(f32, 0), cum.dots[2].y);
    try std.testing.expectEqual(@as(i64, 100), cum.dots[2].total);
    try std.testing.expectEqual(@as(f32, 350), cum.dots[1].x);
    try std.testing.expectEqual(@as(f32, 126), cum.dots[0].y);
    try std.testing.expect(std.mem.find(u8, cum.svg, "M0.0,126.0 L350.0,84.0 L700.0,0.0") != null);
    try std.testing.expect(try buildCumulative(a, &.{}) == null);
}

test "meet fit scales to the limiting side and centres" {
    const wide = fitMeet(796, 700, 164, 160);
    try std.testing.expectApproxEqAbs(@as(f32, 160.0 / 164.0), wide.scale, 0.0001);
    try std.testing.expectEqual(@as(f32, 160), wide.box_h);
    try std.testing.expectApproxEqAbs((796 - 700 * wide.scale) / 2, wide.ox, 0.001);
    const short = fitMeet(400, 700, 164, 160);
    try std.testing.expectApproxEqAbs(@as(f32, 400.0 / 700.0), short.scale, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 0), short.ox, 0.001);
}

test "tooltip dates drop the year only in the current one" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("December 3rd", tooltipForKey(a, "2026-12-03".*, 2026));
    try std.testing.expectEqualStrings("January 1st, 2025", tooltipForKey(a, "2025-01-01".*, 2026));
    try std.testing.expectEqualStrings("", tooltipForKey(a, "garbage!!!".*, 2026));
}
