// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");

pub const Session = struct {
    id: []const u8,
    title: ?[]const u8 = null,
    project: ?[]const u8 = null,
    started_at: []const u8 = "",
    source: ?[]const u8 = null,
    message_count: i64 = 0,
    has_earlier: bool = false,
};

pub const Kind = enum { new_workspace, new_session, continued };

pub const GroupKind = enum { workspace, started, continued };

pub const Split = struct {
    normal: []const u32 = &.{},
    noise: []const u32 = &.{},

    pub fn total(self: Split) usize {
        return self.normal.len + self.noise.len;
    }
};

pub const Group = struct {
    kind: GroupKind,
    title: []const u8,
    split: Split,
    mixed_sources: bool,
    include_project: bool,
};

pub const Block = struct {
    header: []const u8 = "",
    from: []const u8 = "",
    to: []const u8 = "",
    session_total: u32 = 0,
    offset: u32 = 0,
    rows: []const Session = &.{},
    groups: []const Group = &.{},
    is_empty: bool = false,
};

pub fn classify(session: Session, from: []const u8, to: []const u8) Kind {
    const inside = std.mem.order(u8, session.started_at, from) != .lt and std.mem.order(u8, session.started_at, to) == .lt;
    if (!inside) return .continued;
    return if (session.has_earlier) .new_session else .new_workspace;
}

pub fn isNoiseLabel(label: []const u8) bool {
    if (std.ascii.startsWithIgnoreCase(label, "od-conn-test")) return true;
    if (label.len < 6) return false;
    for (label[0..6]) |ch| if (!std.ascii.isHex(ch)) return false;
    return true;
}

pub fn sourceKey(raw: ?[]const u8) []const u8 {
    const trimmed = std.mem.trim(u8, raw orelse "", " \t\r\n");
    return if (trimmed.len == 0) "claude" else trimmed;
}

pub fn plural(count: usize, singular: []const u8, plural_form: []const u8) []const u8 {
    return if (count == 1) singular else plural_form;
}

pub fn commaCount(a: std.mem.Allocator, n: i64) []const u8 {
    const v: u64 = if (n < 0) 0 else @intCast(n);
    var digits_buf: [24]u8 = undefined;
    const digits = std.fmt.bufPrint(&digits_buf, "{d}", .{v}) catch return "0";
    const commas = (digits.len - 1) / 3;
    const out = a.alloc(u8, digits.len + commas) catch return "0";
    var src: usize = digits.len;
    var dst: usize = out.len;
    var run: usize = 0;
    while (src > 0) {
        src -= 1;
        dst -= 1;
        out[dst] = digits[src];
        run += 1;
        if (run == 3 and src > 0) {
            dst -= 1;
            out[dst] = ',';
            run = 0;
        }
    }
    return out;
}

fn splitNoise(arena: std.mem.Allocator, rows: []const Session, indices: []const u32, ctx: anytype) !Split {
    var normal: std.ArrayList(u32) = .empty;
    var noise: std.ArrayList(u32) = .empty;
    for (indices) |i| {
        const s = rows[i];
        const is_noise = if (s.title == null or s.title.?.len == 0) true else isNoiseLabel(ctx.projectLabel(s.project orelse ""));
        const list = if (is_noise) &noise else &normal;
        try list.append(arena, i);
    }
    return .{ .normal = try normal.toOwnedSlice(arena), .noise = try noise.toOwnedSlice(arena) };
}

fn hasMixedSources(rows: []const Session, split: Split) bool {
    var first: ?[]const u8 = null;
    for ([2][]const u32{ split.normal, split.noise }) |list| {
        for (list) |i| {
            const key = sourceKey(rows[i].source);
            if (first) |f| {
                if (!std.ascii.eqlIgnoreCase(f, key)) return true;
            } else first = key;
        }
    }
    return false;
}

fn projectCount(arena: std.mem.Allocator, rows: []const Session, split: Split) !usize {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for ([2][]const u32{ split.normal, split.noise }) |list| {
        for (list) |i| {
            const p = rows[i].project orelse "";
            try seen.put(arena, if (p.len == 0) "(none)" else p, {});
        }
    }
    return seen.count();
}

pub fn buildBlock(
    arena: std.mem.Allocator,
    ctx: anytype,
    rows: []const Session,
    total: u32,
    offset: u32,
    from: []const u8,
    to: []const u8,
    header: []const u8,
) !Block {
    var ws: std.ArrayList(u32) = .empty;
    var ss: std.ArrayList(u32) = .empty;
    var cs: std.ArrayList(u32) = .empty;
    for (rows, 0..) |s, i| {
        const idx: u32 = @intCast(i);
        try switch (classify(s, from, to)) {
            .new_workspace => ws.append(arena, idx),
            .new_session => ss.append(arena, idx),
            .continued => cs.append(arena, idx),
        };
    }
    const workspaces = try splitNoise(arena, rows, ws.items, ctx);
    const started = try splitNoise(arena, rows, ss.items, ctx);
    const continued = try splitNoise(arena, rows, cs.items, ctx);

    var groups: std.ArrayList(Group) = .empty;
    if (workspaces.total() > 0) {
        const n = workspaces.total();
        try groups.append(arena, .{
            .kind = .workspace,
            .title = try std.fmt.allocPrint(arena, "Created {d} new {s}", .{ n, plural(n, "workspace", "workspaces") }),
            .split = workspaces,
            .mixed_sources = hasMixedSources(rows, workspaces),
            .include_project = false,
        });
    }
    if (started.total() > 0) {
        const n = started.total();
        const pc = try projectCount(arena, rows, started);
        try groups.append(arena, .{
            .kind = .started,
            .title = try std.fmt.allocPrint(arena, "Started {d} {s} in {d} {s}", .{ n, plural(n, "session", "sessions"), pc, plural(pc, "project", "projects") }),
            .split = started,
            .mixed_sources = hasMixedSources(rows, started),
            .include_project = true,
        });
    }
    if (continued.total() > 0) {
        const n = continued.total();
        try groups.append(arena, .{
            .kind = .continued,
            .title = try std.fmt.allocPrint(arena, "Continued {d} {s}", .{ n, plural(n, "session", "sessions") }),
            .split = continued,
            .mixed_sources = hasMixedSources(rows, continued),
            .include_project = true,
        });
    }
    return .{
        .header = header,
        .from = from,
        .to = to,
        .session_total = total,
        .offset = offset,
        .rows = rows,
        .groups = try groups.toOwnedSlice(arena),
        .is_empty = total == 0,
    };
}

const TestCtx = struct {
    fn projectLabel(_: TestCtx, slug: []const u8) []const u8 {
        if (slug.len == 0) return "(no project)";
        return if (slug[0] == '-') slug[1..] else slug;
    }
};

test "classify follows started_at against the block range and has_earlier" {
    const s: Session = .{ .id = "a", .started_at = "2026-12-03T10:00:00Z", .has_earlier = false };
    try std.testing.expectEqual(Kind.new_workspace, classify(s, "2026-12-01", "2027-01-01"));
    var t = s;
    t.has_earlier = true;
    try std.testing.expectEqual(Kind.new_session, classify(t, "2026-12-01", "2027-01-01"));
    try std.testing.expectEqual(Kind.continued, classify(t, "2026-12-04", "2027-01-01"));
    try std.testing.expectEqual(Kind.continued, classify(t, "2026-11-01", "2026-12-03"));
    try std.testing.expectEqual(Kind.new_session, classify(t, "2026-12-03T00:00:00", "2026-12-04T00:00:00"));
}

test "noise labels match the original pattern" {
    try std.testing.expect(isNoiseLabel("od-conn-test-4"));
    try std.testing.expect(isNoiseLabel("OD-CONN-TEST"));
    try std.testing.expect(isNoiseLabel("a1b2c3d4"));
    try std.testing.expect(isNoiseLabel("ABCDEF-x"));
    try std.testing.expect(!isNoiseLabel("abcde"));
    try std.testing.expect(!isNoiseLabel("devv"));
    try std.testing.expect(!isNoiseLabel("(no project)"));
    try std.testing.expect(!isNoiseLabel("abcdeg1"));
}

test "comma counts and plurals" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    try std.testing.expectEqualStrings("0", commaCount(a, 0));
    try std.testing.expectEqualStrings("638", commaCount(a, 638));
    try std.testing.expectEqualStrings("1,000", commaCount(a, 1000));
    try std.testing.expectEqualStrings("12,345", commaCount(a, 12345));
    try std.testing.expectEqualStrings("1,234,567", commaCount(a, 1234567));
    try std.testing.expectEqualStrings("0", commaCount(a, -5));
    try std.testing.expectEqualStrings("session", plural(1, "session", "sessions"));
    try std.testing.expectEqualStrings("sessions", plural(0, "session", "sessions"));
}

test "blocks split groups, noise and mixed sources" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const rows = [_]Session{
        .{ .id = "1", .title = "one", .project = "-proj-a", .started_at = "2026-12-03T10:00:00Z", .source = "claude" },
        .{ .id = "2", .title = "two", .project = "-proj-a", .started_at = "2026-12-03T09:00:00Z", .source = "codex", .has_earlier = true },
        .{ .id = "3", .title = null, .project = "-proj-b", .started_at = "2026-12-02T09:00:00Z", .has_earlier = true },
        .{ .id = "4", .title = "four", .project = "-a1b2c3d4", .started_at = "2026-11-30T09:00:00Z", .has_earlier = true },
        .{ .id = "5", .title = "five", .project = null, .started_at = "2026-12-01T09:00:00Z", .source = " Claude " },
    };
    const block = try buildBlock(a, TestCtx{}, &rows, 5, 0, "2026-12-01", "2027-01-01", "December 2026");
    try std.testing.expectEqual(@as(usize, 3), block.groups.len);
    try std.testing.expectEqualStrings("Created 2 new workspaces", block.groups[0].title);
    try std.testing.expect(!block.groups[0].mixed_sources);
    try std.testing.expect(!block.groups[0].include_project);
    try std.testing.expectEqualStrings("Started 2 sessions in 2 projects", block.groups[1].title);
    try std.testing.expect(block.groups[1].mixed_sources);
    try std.testing.expectEqual(@as(usize, 1), block.groups[1].split.noise.len);
    try std.testing.expectEqualStrings("Continued 1 session", block.groups[2].title);
    try std.testing.expectEqual(@as(usize, 1), block.groups[2].split.noise.len);
    try std.testing.expect(!block.is_empty);
    const empty = try buildBlock(a, TestCtx{}, &.{}, 0, 0, "2026-12-01", "2027-01-01", "December 2026");
    try std.testing.expect(empty.is_empty);
    try std.testing.expectEqual(@as(usize, 0), empty.groups.len);
}
