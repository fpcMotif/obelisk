// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const Value = std.json.Value;
const Allocator = std.mem.Allocator;

pub const max_file_bytes: usize = 16 * 1024 * 1024;
pub const card_count = 5;

pub const Period = struct {
    label: []const u8 = "",
    start: []const u8 = "",
    end: []const u8 = "",
};

pub const Entry = struct {
    filename: []const u8,
    kind: []const u8,
    period: Period,
    archetype: []const u8,
    title: []const u8,
    claim: []const u8,
    sessions: f64,
    tokens: f64,
};

pub const Cover = struct {
    badge: []const u8 = "",
    title: []const u8 = "",
    claim: []const u8 = "",
    activity: []const f64 = &.{},
    footer: []const u8 = "",
};

pub const PathItem = struct {
    day: []const u8 = "",
    prompt: []const u8 = "",
    outcome: []const u8 = "",
};

pub const PathCard = struct {
    title: []const u8 = "",
    items: []const PathItem = &.{},
};

pub const Voice = struct {
    text: []const u8 = "",
    label: []const u8 = "",
    time: []const u8 = "",
    count: f64 = 0,
};

pub const Meter = struct {
    value: f64 = 0,
    label: []const u8 = "",
    caption: []const u8 = "",
};

pub const Quote = struct {
    text: []const u8 = "",
    caption: []const u8 = "",
};

pub const Vibe = struct {
    title: []const u8 = "",
    voice_lines: []const Voice = &.{},
    meter: ?Meter = null,
    quote: ?Quote = null,
};

pub const WorkflowItem = struct {
    name: []const u8 = "",
    reaction: []const u8 = "",
};

pub const Workflow = struct {
    title: []const u8 = "",
    deck: []const u8 = "",
    stats: []const u8 = "",
    items: []const WorkflowItem = &.{},
    verdict: []const u8 = "",
};

pub const Closing = struct {
    headline: []const u8 = "",
    lines: ?[]const []const u8 = null,
    phrase: []const u8 = "",
    signoff: []const u8 = "",
};

pub const Recap = struct {
    kind: []const u8 = "",
    period: Period = .{},
    archetype: []const u8 = "architect",
    total: usize = 0,
    cover: Cover = .{},
    path: PathCard = .{},
    vibe: Vibe = .{},
    workflow: Workflow = .{},
    closing: Closing = .{},
};

pub fn truthy(v: ?Value) bool {
    const val = v orelse return false;
    return switch (val) {
        .null => false,
        .bool => |b| b,
        .integer => |i| i != 0,
        .float => |f| f != 0 and !std.math.isNan(f),
        .number_string => |s| blk: {
            const f = std.fmt.parseFloat(f64, s) catch break :blk true;
            break :blk f != 0 and !std.math.isNan(f);
        },
        .string => |s| s.len > 0,
        .array, .object => true,
    };
}

fn field(v: ?Value, key: []const u8) ?Value {
    const val = v orelse return null;
    return switch (val) {
        .object => |o| o.get(key),
        else => null,
    };
}

fn at(v: ?Value, index: usize) ?Value {
    const val = v orelse return null;
    return switch (val) {
        .array => |a| if (index < a.items.len) a.items[index] else null,
        else => null,
    };
}

fn text(arena: Allocator, v: ?Value) []const u8 {
    const val = v orelse return "";
    return switch (val) {
        .string => |s| s,
        .integer => |i| std.fmt.allocPrint(arena, "{d}", .{i}) catch "",
        .float => |f| if (std.math.isFinite(f)) std.fmt.allocPrint(arena, "{d}", .{f}) catch "" else "",
        .number_string => |s| s,
        else => "",
    };
}

fn number(v: ?Value) ?f64 {
    const val = v orelse return null;
    return switch (val) {
        .integer => |i| @floatFromInt(i),
        .float => |f| if (std.math.isNan(f)) null else f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

fn either(arena: Allocator, a: ?Value, b: ?Value) []const u8 {
    return text(arena, if (truthy(a)) a else b);
}

fn items(v: ?Value) []const Value {
    const val = v orelse return &.{};
    return switch (val) {
        .array => |a| a.items,
        else => &.{},
    };
}

fn parsePeriod(arena: Allocator, v: ?Value) Period {
    return .{
        .label = text(arena, field(v, "label")),
        .start = text(arena, field(v, "start")),
        .end = text(arena, field(v, "end")),
    };
}

pub fn parseJson(arena: Allocator, bytes: []const u8) ?Value {
    return std.json.parseFromSliceLeaky(Value, arena, bytes, .{}) catch null;
}

pub fn parseEntry(arena: Allocator, filename: []const u8, bytes: []const u8) ?Entry {
    const root = parseJson(arena, bytes) orelse return null;
    if (root != .object) return null;
    if (!truthy(root.object.get("cards"))) return null;
    const persona = root.object.get("persona");
    const metrics = root.object.get("metrics");
    return .{
        .filename = filename,
        .kind = text(arena, root.object.get("kind")),
        .period = parsePeriod(arena, root.object.get("period")),
        .archetype = text(arena, field(persona, "archetype")),
        .title = text(arena, field(persona, "title")),
        .claim = either(arena, field(persona, "claim"), field(persona, "subtitle")),
        .sessions = number(field(metrics, "sessions")) orelse 0,
        .tokens = number(field(metrics, "tokens")) orelse 0,
    };
}

fn parseCover(arena: Allocator, card: ?Value) Cover {
    const act = items(field(card, "activity"));
    const cells = arena.alloc(f64, act.len) catch return .{};
    for (act, cells) |a, *cell| cell.* = number(a) orelse 0;
    return .{
        .badge = text(arena, field(card, "badge")),
        .title = text(arena, field(card, "title")),
        .claim = either(arena, field(card, "claim"), field(card, "subtitle")),
        .activity = cells,
        .footer = text(arena, field(card, "footer")),
    };
}

fn parsePath(arena: Allocator, card: ?Value) PathCard {
    const src = items(field(card, "items"));
    const out = arena.alloc(PathItem, src.len) catch return .{};
    for (src, out) |s, *o| o.* = .{
        .day = text(arena, field(s, "day")),
        .prompt = text(arena, field(s, "prompt")),
        .outcome = either(arena, field(s, "turn"), field(s, "outcome")),
    };
    return .{ .title = text(arena, field(card, "title")), .items = out };
}

fn parseVibe(arena: Allocator, card: ?Value) Vibe {
    const lines_v = if (truthy(field(card, "voice_lines"))) field(card, "voice_lines") else field(card, "observations");
    const src = items(lines_v);
    const lines = arena.alloc(Voice, src.len) catch return .{};
    for (src, lines) |s, *o| o.* = .{
        .text = text(arena, field(s, "text")),
        .label = text(arena, field(s, "label")),
        .time = text(arena, field(s, "time")),
        .count = number(field(s, "count")) orelse 0,
    };
    const meter_v = field(card, "meter");
    const quote_v = field(card, "quote");
    return .{
        .title = text(arena, field(card, "title")),
        .voice_lines = lines,
        .meter = if (meter_v != null and meter_v.? == .object) .{
            .value = number(field(meter_v, "value")) orelse 0,
            .label = text(arena, field(meter_v, "label")),
            .caption = text(arena, field(meter_v, "caption")),
        } else null,
        .quote = if (quote_v != null and quote_v.? == .object) .{
            .text = text(arena, field(quote_v, "text")),
            .caption = text(arena, field(quote_v, "caption")),
        } else null,
    };
}

fn parseWorkflow(arena: Allocator, card: ?Value) Workflow {
    const src = items(field(card, "items"));
    const out = arena.alloc(WorkflowItem, src.len) catch return .{};
    for (src, out) |s, *o| o.* = .{
        .name = text(arena, field(s, "name")),
        .reaction = either(arena, field(s, "reaction"), field(s, "outcome")),
    };
    return .{
        .title = text(arena, field(card, "title")),
        .deck = either(arena, field(card, "deck"), field(card, "summary")),
        .stats = text(arena, field(card, "stats")),
        .items = out,
        .verdict = text(arena, field(card, "verdict")),
    };
}

fn parseClosing(arena: Allocator, card: ?Value) Closing {
    const pick = if (truthy(field(card, "receipts"))) field(card, "receipts") else if (truthy(field(card, "stats"))) field(card, "stats") else null;
    var lines: ?[]const []const u8 = null;
    if (pick) |p| {
        const src = items(p);
        if (arena.alloc([]const u8, src.len)) |out| {
            for (src, out) |s, *o| o.* = text(arena, s);
            lines = out;
        } else |_| {}
    }
    return .{
        .headline = text(arena, field(card, "headline")),
        .lines = lines,
        .phrase = text(arena, field(card, "most_said_phrase")),
        .signoff = text(arena, field(card, "signoff")),
    };
}

pub fn parseRecap(arena: Allocator, bytes: []const u8) ?Recap {
    const root = parseJson(arena, bytes) orelse return null;
    if (root != .object) return null;
    const cards = root.object.get("cards") orelse return null;
    if (cards != .array or cards.array.items.len == 0) return null;
    const persona = root.object.get("persona");
    const arch = text(arena, field(persona, "archetype"));
    return .{
        .kind = text(arena, root.object.get("kind")),
        .period = parsePeriod(arena, root.object.get("period")),
        .archetype = if (arch.len > 0) arch else "architect",
        .total = cards.array.items.len,
        .cover = parseCover(arena, at(cards, 0)),
        .path = parsePath(arena, at(cards, 1)),
        .vibe = parseVibe(arena, at(cards, 2)),
        .workflow = parseWorkflow(arena, at(cards, 3)),
        .closing = parseClosing(arena, at(cards, 4)),
    };
}

pub fn baseName(name: []const u8) []const u8 {
    var end = name.len;
    while (end > 1 and name[end - 1] == '/') end -= 1;
    const trimmed = name[0..end];
    if (std.mem.lastIndexOfScalar(u8, trimmed, '/')) |i| return trimmed[i + 1 ..];
    return trimmed;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub fn recapNames(arena: Allocator, io: std.Io, dir_path: []const u8) []const []const u8 {
    var dir = std.Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return &.{};
    defer dir.close(io);
    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch null) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
        const copy = arena.dupe(u8, entry.name) catch continue;
        names.append(arena, copy) catch continue;
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    std.mem.reverse([]const u8, names.items);
    return names.items;
}

fn readRecapFile(arena: Allocator, io: std.Io, dir_path: []const u8, filename: []const u8) ?[]u8 {
    const base = baseName(filename);
    if (base.len == 0) return null;
    const path = std.fs.path.join(arena, &.{ dir_path, base }) catch return null;
    return std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(max_file_bytes)) catch null;
}

pub fn loadEntries(arena: Allocator, io: std.Io, dir_path: []const u8) []const Entry {
    var out: std.ArrayList(Entry) = .empty;
    for (recapNames(arena, io, dir_path)) |name| {
        const bytes = readRecapFile(arena, io, dir_path, name) orelse continue;
        const entry = parseEntry(arena, name, bytes) orelse continue;
        out.append(arena, entry) catch break;
    }
    return out.items;
}

pub fn loadRecap(arena: Allocator, io: std.Io, dir_path: []const u8, filename: []const u8) ?Recap {
    const bytes = readRecapFile(arena, io, dir_path, filename) orelse return null;
    return parseRecap(arena, bytes);
}

pub const Group = struct {
    year: []const u8,
    entries: []const Entry,
};

fn yearOf(e: Entry) []const u8 {
    const s = e.period.start;
    var end: usize = 0;
    var n: usize = 0;
    while (end < s.len and n < 4) : (n += 1) {
        const len = std.unicode.utf8ByteSequenceLength(s[end]) catch 1;
        end = @min(s.len, end + len);
    }
    return if (end == 0) "?" else s[0..end];
}

fn yearNumber(year: []const u8) ?u64 {
    if (year.len == 0) return null;
    for (year) |ch| if (ch < '0' or ch > '9') return null;
    return std.fmt.parseInt(u64, year, 10) catch null;
}

fn yearBefore(_: void, a: Group, b: Group) bool {
    const na = yearNumber(a.year);
    const nb = yearNumber(b.year);
    if (na != null and nb != null) return na.? > nb.?;
    return na != null and nb == null;
}

pub fn groupByYear(arena: Allocator, entries: []const Entry, kind: []const u8) []const Group {
    var groups: std.ArrayList(Group) = .empty;
    var buckets: std.ArrayList(std.ArrayList(Entry)) = .empty;
    for (entries) |e| {
        if (!std.mem.eql(u8, e.kind, kind)) continue;
        const year = yearOf(e);
        var found: ?usize = null;
        for (groups.items, 0..) |g, i| {
            if (std.mem.eql(u8, g.year, year)) found = i;
        }
        const i = found orelse blk: {
            groups.append(arena, .{ .year = year, .entries = &.{} }) catch return &.{};
            buckets.append(arena, .empty) catch return &.{};
            break :blk groups.items.len - 1;
        };
        buckets.items[i].append(arena, e) catch return &.{};
    }
    for (groups.items, buckets.items) |*g, b| g.entries = b.items;
    std.mem.sort(Group, groups.items, {}, yearBefore);
    return groups.items;
}

const month_names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };

const Civil = struct { month: u8, day: u8 };

fn parseCivil(s: []const u8) ?Civil {
    if (s.len < 10 or s[4] != '-' or s[7] != '-') return null;
    const month = std.fmt.parseInt(u8, s[5..7], 10) catch return null;
    const day = std.fmt.parseInt(u8, s[8..10], 10) catch return null;
    if (month < 1 or month > 12 or day < 1 or day > 31) return null;
    return .{ .month = month, .day = day };
}

pub fn formatDateRange(buf: []u8, period: Period) []const u8 {
    const s = parseCivil(period.start) orelse return "";
    const e = parseCivil(period.end) orelse return "";
    return std.fmt.bufPrint(buf, "{s} {d} \u{2013} {d}", .{ month_names[s.month - 1], s.day, e.day }) catch "";
}

pub fn formatTokens(buf: []u8, n: f64) []const u8 {
    if (n == 0 or std.math.isNan(n)) return "";
    if (n >= 1_000_000) {
        const tenths = @floor(n / 100_000.0 + 0.5);
        if (tenths < 1e15) {
            const whole: u64 = @intFromFloat(@floor(tenths / 10));
            const frac: u64 = @intFromFloat(tenths - @floor(tenths / 10) * 10);
            return std.fmt.bufPrint(buf, "{d}.{d}M", .{ whole, frac }) catch "";
        }
        return std.fmt.bufPrint(buf, "{d}M", .{n / 1_000_000.0}) catch "";
    }
    if (n >= 1000) return std.fmt.bufPrint(buf, "{d}k", .{@as(u64, @intFromFloat(@floor(n / 1000.0 + 0.5)))}) catch "";
    return std.fmt.bufPrint(buf, "{d}", .{n}) catch "";
}

pub fn pad2(buf: *[2]u8, n: usize) []const u8 {
    if (n >= 100) return "99+";
    buf[0] = @intCast('0' + n / 10);
    buf[1] = @intCast('0' + n % 10);
    return buf[0..2];
}

test "the list shows a file only when it parses and has cards" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const good =
        \\{"kind":"weekly","period":{"label":"Week 51","start":"2026-12-14","end":"2026-12-20"},
        \\ "metrics":{"sessions":145,"tokens":1640513908},
        \\ "persona":{"archetype":"debugger","title":"The Debugger","subtitle":"fallback line"},"cards":[{}]}
    ;
    const e = parseEntry(arena, "recap-2026-W51.json", good).?;
    try std.testing.expectEqualStrings("weekly", e.kind);
    try std.testing.expectEqualStrings("fallback line", e.claim);
    try std.testing.expectEqual(@as(f64, 145), e.sessions);
    try std.testing.expect(parseEntry(arena, "a.json", "{\"kind\":\"weekly\"}") == null);
    try std.testing.expect(parseEntry(arena, "a.json", "{\"cards\":0}") == null);
    try std.testing.expect(parseEntry(arena, "a.json", "{\"cards\":[]}") != null);
    try std.testing.expect(parseEntry(arena, "a.json", "not json") == null);
    try std.testing.expect(parseEntry(arena, "a.json", "[1,2]") == null);
}

test "the claim prefers claim over subtitle only when claim is non-empty" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const e = parseEntry(arena, "a.json", "{\"persona\":{\"claim\":\"\",\"subtitle\":\"sub\"},\"cards\":[1]}").?;
    try std.testing.expectEqualStrings("sub", e.claim);
    const f = parseEntry(arena, "a.json", "{\"persona\":{\"claim\":\"c\",\"subtitle\":\"sub\"},\"cards\":[1]}").?;
    try std.testing.expectEqualStrings("c", f.claim);
}

test "the detail needs a non-empty cards array and falls back field by field" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expect(parseRecap(arena, "{\"cards\":[]}") == null);
    try std.testing.expect(parseRecap(arena, "{\"cards\":\"abc\"}") == null);
    try std.testing.expect(parseRecap(arena, "{}") == null);
    const json =
        \\{"persona":{"archetype":""},"cards":[
        \\ {"type":"cover","badge":"Week 1","title":"T","subtitle":"sub","activity":[0.5,"x",1],"footer":"f"},
        \\ {"type":"thinking_path","title":"P","items":[{"day":"Tue","prompt":"p","outcome":"o"},{"day":"Wed","prompt":"q","turn":"t","outcome":"o"}]},
        \\ {"type":"vibe","title":"V","observations":[{"text":"hi","label":"l","count":3}],"meter":{"value":0.5,"label":"m","caption":"c"},"quote":{"text":"q"}},
        \\ {"type":"workflow","title":"W","summary":"deck","items":[{"name":"n","outcome":"out"}],"verdict":"v"},
        \\ {"type":"closing","headline":"H","stats":["a",2],"most_said_phrase":"ph","signoff":"s"}]}
    ;
    const r = parseRecap(arena, json).?;
    try std.testing.expectEqualStrings("architect", r.archetype);
    try std.testing.expectEqual(@as(usize, 5), r.total);
    try std.testing.expectEqualStrings("sub", r.cover.claim);
    try std.testing.expectEqual(@as(usize, 3), r.cover.activity.len);
    try std.testing.expectEqual(@as(f64, 0), r.cover.activity[1]);
    try std.testing.expectEqualStrings("o", r.path.items[0].outcome);
    try std.testing.expectEqualStrings("t", r.path.items[1].outcome);
    try std.testing.expectEqual(@as(f64, 3), r.vibe.voice_lines[0].count);
    try std.testing.expectEqual(@as(f64, 0.5), r.vibe.meter.?.value);
    try std.testing.expectEqualStrings("q", r.vibe.quote.?.text);
    try std.testing.expectEqualStrings("deck", r.workflow.deck);
    try std.testing.expectEqualStrings("out", r.workflow.items[0].reaction);
    try std.testing.expectEqualStrings("2", r.closing.lines.?[1]);
}

test "missing cards become empty cards, not failures" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const r = parseRecap(arena_state.allocator(), "{\"cards\":[{\"type\":\"cover\"}]}").?;
    try std.testing.expectEqual(@as(usize, 1), r.total);
    try std.testing.expectEqual(@as(usize, 0), r.path.items.len);
    try std.testing.expect(r.vibe.meter == null);
    try std.testing.expect(r.closing.lines == null);
}

test "an empty voice_lines array hides observations, as the original does" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const r = parseRecap(arena_state.allocator(), "{\"cards\":[{},{},{\"voice_lines\":[],\"observations\":[{\"text\":\"x\"}]}]}").?;
    try std.testing.expectEqual(@as(usize, 0), r.vibe.voice_lines.len);
}

test "token and date formatting match the original list" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("1640.5M", formatTokens(&buf, 1640513908));
    try std.testing.expectEqualStrings("9345.8M", formatTokens(&buf, 9345807238));
    try std.testing.expectEqualStrings("1.3M", formatTokens(&buf, 1_250_000));
    try std.testing.expectEqualStrings("13k", formatTokens(&buf, 12_500));
    try std.testing.expectEqualStrings("999", formatTokens(&buf, 999));
    try std.testing.expectEqualStrings("", formatTokens(&buf, 0));
    try std.testing.expectEqualStrings("Dec 14 \u{2013} 20", formatDateRange(&buf, .{ .start = "2026-12-14", .end = "2026-12-20" }));
    try std.testing.expectEqualStrings("", formatDateRange(&buf, .{ .start = "garbage", .end = "2026-12-20" }));
    try std.testing.expectEqualStrings("Jan 1 \u{2013} 31", formatDateRange(&buf, .{ .start = "2026-01-01T00:00:00Z", .end = "2026-01-31" }));
}

test "entries group by start year, newest year first, unknown years last" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const mk = struct {
        fn e(kind: []const u8, start: []const u8, name: []const u8) Entry {
            return .{ .filename = name, .kind = kind, .period = .{ .start = start }, .archetype = "", .title = "", .claim = "", .sessions = 0, .tokens = 0 };
        }
    }.e;
    const all = [_]Entry{
        mk("weekly", "2025-12-01", "a"),
        mk("monthly", "2026-01-01", "m"),
        mk("weekly", "", "u"),
        mk("weekly", "2026-12-14", "b"),
        mk("weekly", "2026-12-07", "c"),
    };
    const groups = groupByYear(arena, &all, "weekly");
    try std.testing.expectEqual(@as(usize, 3), groups.len);
    try std.testing.expectEqualStrings("2026", groups[0].year);
    try std.testing.expectEqualStrings("b", groups[0].entries[0].filename);
    try std.testing.expectEqualStrings("c", groups[0].entries[1].filename);
    try std.testing.expectEqualStrings("2025", groups[1].year);
    try std.testing.expectEqualStrings("?", groups[2].year);
    try std.testing.expectEqual(@as(usize, 1), groupByYear(arena, &all, "monthly").len);
    try std.testing.expectEqual(@as(usize, 0), groupByYear(arena, &all, "other").len);
}

test "recap files list newest name first, json only, and read through basename" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "recap-2026-W50.json", .data = "{\"kind\":\"weekly\",\"cards\":[{}]}" });
    try tmp.dir.writeFile(io, .{ .sub_path = "recap-2026-W51.json", .data = "{\"kind\":\"weekly\",\"cards\":[{}]}" });
    try tmp.dir.writeFile(io, .{ .sub_path = "broken.json", .data = "{" });
    try tmp.dir.writeFile(io, .{ .sub_path = "nocards.json", .data = "{\"kind\":\"weekly\"}" });
    try tmp.dir.writeFile(io, .{ .sub_path = "notes.txt", .data = "x" });
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const len = try tmp.dir.realPath(io, &path_buf);
    const dir_path = path_buf[0..len];

    const names = recapNames(arena, io, dir_path);
    try std.testing.expectEqual(@as(usize, 4), names.len);
    try std.testing.expectEqualStrings("recap-2026-W51.json", names[0]);

    const entries = loadEntries(arena, io, dir_path);
    try std.testing.expectEqual(@as(usize, 2), entries.len);
    try std.testing.expectEqualStrings("recap-2026-W51.json", entries[0].filename);

    try std.testing.expect(loadRecap(arena, io, dir_path, "../../recap-2026-W50.json") != null);
    try std.testing.expect(loadRecap(arena, io, dir_path, "broken.json") == null);
    try std.testing.expect(loadRecap(arena, io, dir_path, "missing.json") == null);
    try std.testing.expect(loadRecap(arena, io, dir_path, "") == null);
    try std.testing.expectEqual(@as(usize, 0), recapNames(arena, io, "/nonexistent/obelisk/recap").len);
}

test "base names follow node's path.basename" {
    try std.testing.expectEqualStrings("a.json", baseName("a.json"));
    try std.testing.expectEqualStrings("a.json", baseName("x/y/a.json"));
    try std.testing.expectEqualStrings("a.json", baseName("x/a.json/"));
    try std.testing.expectEqualStrings("..", baseName(".."));
}
