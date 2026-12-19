// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const Allocator = std.mem.Allocator;

const CTm = extern struct {
    sec: c_int = 0,
    min: c_int = 0,
    hour: c_int = 0,
    mday: c_int = 0,
    mon: c_int = 0,
    year: c_int = 0,
    wday: c_int = 0,
    yday: c_int = 0,
    isdst: c_int = 0,
    gmtoff: c_long = 0,
    zone: ?[*:0]const u8 = null,
};

extern "c" fn localtime_r(timep: *const c_longlong, result: *CTm) ?*CTm;
extern "c" fn mktime(tm: *CTm) c_longlong;
extern "c" fn time(out: ?*c_longlong) c_longlong;

pub const minute_ms: i64 = 60_000;
pub const hour_ms: i64 = 60 * minute_ms;
pub const day_ms: i64 = 24 * hour_ms;

pub const Local = struct {
    year: i32,
    month: u8,
    day: u8,
    hour: u8,
    minute: u8,
    weekday: u8,
};

pub fn nowMs() i64 {
    return @as(i64, time(null)) * 1000;
}

pub fn toLocal(ms: i64) Local {
    const secs: c_longlong = @divFloor(ms, 1000);
    var tm: CTm = .{};
    _ = localtime_r(&secs, &tm);
    return .{
        .year = @as(i32, tm.year) + 1900,
        .month = @intCast(std.math.clamp(tm.mon + 1, 1, 12)),
        .day = @intCast(std.math.clamp(tm.mday, 1, 31)),
        .hour = @intCast(std.math.clamp(tm.hour, 0, 23)),
        .minute = @intCast(std.math.clamp(tm.min, 0, 59)),
        .weekday = @intCast(std.math.clamp(tm.wday, 0, 6)),
    };
}

pub fn localMidnightMs(year: i32, month: i32, day: i32) i64 {
    var tm: CTm = .{
        .year = @intCast(year - 1900),
        .mon = @intCast(month - 1),
        .mday = @intCast(day),
        .isdst = -1,
    };
    return @as(i64, mktime(&tm)) * 1000;
}

fn daysFromCivil(y_in: i64, m: i64, d: i64) i64 {
    const y = if (m <= 2) y_in - 1 else y_in;
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const mp = @mod(m + 9, 12);
    const doy = @divFloor(153 * mp + 2, 5) + d - 1;
    const doe = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

fn digits(s: []const u8) ?i64 {
    if (s.len == 0) return null;
    var v: i64 = 0;
    for (s) |ch| {
        if (!std.ascii.isDigit(ch)) return null;
        v = v * 10 + (ch - '0');
    }
    return v;
}

pub fn parseIso(text: []const u8) ?i64 {
    const s = std.mem.trim(u8, text, " ");
    if (s.len < 10 or s[4] != '-' or s[7] != '-') return null;
    const year = digits(s[0..4]) orelse return null;
    const month = digits(s[5..7]) orelse return null;
    const day = digits(s[8..10]) orelse return null;
    if (month < 1 or month > 12 or day < 1 or day > 31) return null;
    const day_start = daysFromCivil(year, month, day) * day_ms;
    if (s.len == 10) return day_start;
    if (s.len < 16 or (s[10] != 'T' and s[10] != ' ') or s[13] != ':') return null;
    const hour = digits(s[11..13]) orelse return null;
    const minute = digits(s[14..16]) orelse return null;
    var ms = day_start + hour * hour_ms + minute * minute_ms;
    var i: usize = 16;
    if (i + 3 <= s.len and s[i] == ':') {
        ms += (digits(s[i + 1 .. i + 3]) orelse return null) * 1000;
        i += 3;
    }
    if (i < s.len and s[i] == '.') {
        i += 1;
        var scale: i64 = 100;
        while (i < s.len and std.ascii.isDigit(s[i])) : (i += 1) {
            ms += @as(i64, s[i] - '0') * scale;
            scale = @divTrunc(scale, 10);
        }
    }
    if (i + 6 <= s.len and (s[i] == '+' or s[i] == '-') and s[i + 3] == ':') {
        const oh = digits(s[i + 1 .. i + 3]) orelse return null;
        const om = digits(s[i + 4 .. i + 6]) orelse return null;
        const off = oh * hour_ms + om * minute_ms;
        ms += if (s[i] == '+') -off else off;
    }
    return ms;
}

pub fn listTime(a: Allocator, ms: i64, now_ms: i64) []const u8 {
    const d = toLocal(ms);
    const n = toLocal(now_ms);
    if (d.year == n.year and d.month == n.month and d.day == n.day) {
        return a.print("{d:0>2}:{d:0>2}", .{ d.hour, d.minute }) catch "";
    }
    if (d.year == n.year) {
        return a.print("{d:0>2}/{d:0>2} {d:0>2}:{d:0>2}", .{ d.month, d.day, d.hour, d.minute }) catch "";
    }
    const year: u32 = @intCast(@max(0, d.year));
    return a.print("{d}/{d:0>2}/{d:0>2} {d:0>2}:{d:0>2}", .{ year, d.month, d.day, d.hour, d.minute }) catch "";
}

pub fn clockTime(a: Allocator, iso: []const u8) []const u8 {
    const d = toLocal(parseIso(iso) orelse return "");
    return a.print("{d:0>2}:{d:0>2}", .{ d.hour, d.minute }) catch "";
}

pub fn relative(a: Allocator, ms: i64, now_ms: i64) []const u8 {
    const diff = now_ms - ms;
    if (diff < 0) return "in the future";
    if (diff < minute_ms) return "just now";
    const n, const unit: []const u8 = if (diff < hour_ms)
        .{ @divFloor(diff, minute_ms), "m" }
    else if (diff < day_ms)
        .{ @divFloor(diff, hour_ms), "h" }
    else if (diff < 30 * day_ms)
        .{ @divFloor(diff, day_ms), "d" }
    else if (diff < 365 * day_ms)
        .{ @divFloor(diff, 30 * day_ms), "mo" }
    else
        .{ @divFloor(diff, 365 * day_ms), "y" };
    return a.print("{d}{s} ago", .{ n, unit }) catch "";
}

pub fn duration(a: Allocator, ms: i64) []const u8 {
    if (ms <= 0) return "—";
    const s = @divFloor(ms, 1000);
    const parts = [_]struct { v: i64, unit: []const u8 }{
        .{ .v = @divFloor(s, 86400), .unit = "d" },
        .{ .v = @divFloor(@mod(s, 86400), 3600), .unit = "h" },
        .{ .v = @divFloor(@mod(s, 3600), 60), .unit = "m" },
        .{ .v = @mod(s, 60), .unit = "s" },
    };
    var out: std.ArrayList(u8) = .empty;
    for (parts) |p| {
        if (p.v == 0) continue;
        if (out.items.len > 0) out.append(a, ' ') catch return "";
        out.appendSlice(a, a.print("{d}{s}", .{ p.v, p.unit }) catch return "") catch return "";
    }
    return if (out.items.len == 0) "0s" else out.items;
}

pub fn tokens(a: Allocator, n: i64) []const u8 {
    if (n <= 0) return "0";
    const v: f64 = @floatFromInt(n);
    if (n >= 1_000_000_000) return a.print("{d:.2}B", .{v / 1e9}) catch "";
    if (n >= 1_000_000) return a.print("{d:.1}M", .{v / 1e6}) catch "";
    if (n >= 1_000) return a.print("{d:.1}K", .{v / 1e3}) catch "";
    return a.print("{d}", .{n}) catch "";
}

pub const month_names = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };

pub fn tooltipDate(a: Allocator, year: i32, month: u8, day: u8, this_year: i32) []const u8 {
    const suffix = switch (day) {
        1, 21, 31 => "st",
        2, 22 => "nd",
        3, 23 => "rd",
        else => "th",
    };
    const name = month_names[month - 1];
    if (year == this_year) return a.print("{s} {d}{s}", .{ name, day, suffix }) catch "";
    return a.print("{s} {d}{s}, {d}", .{ name, day, suffix, @as(u32, @intCast(@max(0, year))) }) catch "";
}

pub fn baseName(path: []const u8) []const u8 {
    const i = std.mem.findScalarLast(u8, path, '/') orelse return path;
    return path[i + 1 ..];
}

pub fn projectLabel(slug: []const u8, project_path: ?[]const u8) []const u8 {
    if (slug.len == 0) return "(no project)";
    if (project_path) |p| if (p.len > 0) return baseName(p);
    return if (slug[0] == '-') slug[1..] else slug;
}

pub fn isNoiseProject(name: []const u8, count: u32) bool {
    if (count > 1) return false;
    if (std.ascii.startsWithIgnoreCase(name, "od-conn-test")) return true;
    if (name.len < 6) return false;
    for (name[0..6]) |ch| if (!std.ascii.isHex(ch)) return false;
    return true;
}

test "parseIso reads zulu, fractional and offset timestamps" {
    try std.testing.expectEqual(@as(?i64, 1_000), parseIso("1970-01-01T00:00:01Z"));
    try std.testing.expectEqual(@as(?i64, 1_250), parseIso("1970-01-01T00:00:01.250Z"));
    try std.testing.expectEqual(@as(?i64, 0), parseIso("1970-01-01T02:00:00+02:00"));
    try std.testing.expectEqual(@as(?i64, 1797498960000), parseIso("2026-12-17T09:16:00Z"));
    try std.testing.expectEqual(@as(?i64, null), parseIso("yesterday"));
}

test "relative, duration and token labels match the original formatters" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const now: i64 = 1_800_000_000_000;
    try std.testing.expectEqualStrings("in the future", relative(a, now + 1, now));
    try std.testing.expectEqualStrings("just now", relative(a, now - 59_000, now));
    try std.testing.expectEqualStrings("5m ago", relative(a, now - 5 * minute_ms, now));
    try std.testing.expectEqualStrings("3h ago", relative(a, now - 3 * hour_ms, now));
    try std.testing.expectEqualStrings("2d ago", relative(a, now - 2 * day_ms, now));
    try std.testing.expectEqualStrings("1mo ago", relative(a, now - 45 * day_ms, now));
    try std.testing.expectEqualStrings("1y ago", relative(a, now - 400 * day_ms, now));
    try std.testing.expectEqualStrings("1h 2m 3s", duration(a, 3_723_000));
    try std.testing.expectEqualStrings("0s", duration(a, 400));
    try std.testing.expectEqualStrings("—", duration(a, 0));
    try std.testing.expectEqualStrings("999", tokens(a, 999));
    try std.testing.expectEqualStrings("1.5K", tokens(a, 1_500));
    try std.testing.expectEqualStrings("2.3M", tokens(a, 2_300_000));
    try std.testing.expectEqualStrings("1.25B", tokens(a, 1_250_000_000));
    try std.testing.expectEqualStrings("December 3rd", tooltipDate(a, 2026, 12, 3, 2026));
    try std.testing.expectEqualStrings("December 11th, 2025", tooltipDate(a, 2025, 12, 11, 2026));
}

test "listTime shortens today and this year in local time" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const now = localMidnightMs(2026, 12, 19) + 13 * hour_ms;
    try std.testing.expectEqualStrings("09:05", listTime(a, localMidnightMs(2026, 12, 19) + 9 * hour_ms + 5 * minute_ms, now));
    try std.testing.expectEqualStrings("03/04 10:00", listTime(a, localMidnightMs(2026, 3, 4) + 10 * hour_ms, now));
    try std.testing.expectEqualStrings("2025/01/02 10:00", listTime(a, localMidnightMs(2025, 1, 2) + 10 * hour_ms, now));
}

test "project labels and noise projects follow the original sidebar" {
    try std.testing.expectEqualStrings("obelisk", projectLabel("-Users-me-obelisk", "/Users/me/obelisk"));
    try std.testing.expectEqualStrings("Users-me-obelisk", projectLabel("-Users-me-obelisk", null));
    try std.testing.expectEqualStrings("(no project)", projectLabel("", null));
    try std.testing.expect(isNoiseProject("od-conn-test-4", 1));
    try std.testing.expect(isNoiseProject("a1b2c3d4", 1));
    try std.testing.expect(!isNoiseProject("a1b2c3d4", 2));
    try std.testing.expect(!isNoiseProject("devv", 1));
}
