// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const store = @import("store");
const theme = @import("theme.zig");
const kit = @import("kit.zig");
const format = @import("format.zig");
const source_catalog = @import("source_catalog.zig");
const ui_app = @import("ui_app.zig");
const calc = @import("activity_calc.zig");
const ledger = @import("activity_ledger.zig");
const store_activity = @import("store_activity.zig");
const ui = nanoui.ui;
const Color = ui.Color;
const ViewerApp = ui_app.ViewerApp;

const slot_count = 8;
const max_visible_months = 6;
const content_max_w: f32 = 860;
const content_pad_x: f32 = 32;
const scroll_gutter: f32 = 8;
const chart_max_h: f32 = 160;

pub const Tab = enum { daily, weekly, cumulative };

const PageRequest = struct {
    from: [24]u8 = undefined,
    from_len: u8 = 0,
    to: [24]u8 = undefined,
    to_len: u8 = 0,
    header: [40]u8 = undefined,
    header_len: u8 = 0,
    offset: u32 = 0,

    fn fromSlice(self: *const PageRequest) []const u8 {
        return self.from[0..self.from_len];
    }
    fn toSlice(self: *const PageRequest) []const u8 {
        return self.to[0..self.to_len];
    }
    fn headerSlice(self: *const PageRequest) []const u8 {
        return self.header[0..self.header_len];
    }
};

const Pending = union(enum) {
    none,
    select_day: calc.Key,
    page: PageRequest,
    show_next,
    back_recent,
};

const Slot = struct {
    arena: ?std.heap.ArenaAllocator = null,
    stamp: u64 = 0,
    block: ledger.Block = .{},

    fn holds(self: *const Slot, from: []const u8) bool {
        return self.arena != null and self.block.from.len > 0 and std.mem.eql(u8, self.block.from, from);
    }
};

pub const State = struct {
    tab: Tab = .daily,
    loaded: bool = false,
    version: u64 = 0,
    now_ms: i64 = 0,
    data_arena: ?std.heap.ArenaAllocator = null,
    usage: calc.Usage = .{},
    heatmap: calc.Heatmap = .{},
    weekly: calc.Weekly = .{},
    cumulative: ?calc.Cumulative = null,
    current_streak: u32 = 0,
    longest_streak: u32 = 0,
    selected_day: ?calc.Key = null,
    loaded_months: u32 = 0,
    slots: [slot_count]Slot = @splat(.{}),
    stamp: u64 = 0,
    pending: Pending = .none,
    expanded: std.AutoHashMapUnmanaged(u64, void) = .empty,
    tip: [160]u8 = undefined,
    tip_len: usize = 0,
    content_w: f32 = 0,
    content_h: f32 = 0,
    last_frame: u64 = 0,
    seen: bool = false,

    fn reset(self: *State) void {
        self.tab = .daily;
        self.loaded = false;
        self.loaded_months = 0;
        self.selected_day = null;
        self.pending = .none;
        self.expanded.clearRetainingCapacity();
        self.content_h = 0;
    }

    pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
        if (self.data_arena) |*arena| arena.deinit();
        self.data_arena = null;
        for (&self.slots) |*slot| {
            if (slot.arena) |*arena| arena.deinit();
            slot.arena = null;
        }
        self.expanded.deinit(gpa);
    }

    fn setTip(self: *State, text: []const u8) void {
        const n = @min(text.len, self.tip.len);
        @memcpy(self.tip[0..n], text[0..n]);
        self.tip_len = n;
    }

    fn clearPages(self: *State) void {
        for (&self.slots) |*slot| {
            if (slot.arena) |*arena| _ = arena.reset(.free_all);
            slot.block = .{};
        }
    }

    fn loadData(self: *State, app: *ViewerApp) void {
        if (self.data_arena) |*arena| {
            _ = arena.reset(.free_all);
        } else {
            self.data_arena = .init(app.gpa);
        }
        const a = self.data_arena.?.allocator();
        self.now_ms = format.nowMs();
        self.usage = .{};
        self.heatmap = .{};
        self.weekly = .{};
        self.cumulative = null;
        self.current_streak = 0;
        self.longest_streak = 0;
        if (app.store_handle) |*st| {
            self.usage = store_activity.loadUsage(st, a) catch .{};
        }
        const daily = self.usage.daily;
        self.heatmap = calc.buildHeatmap(a, daily, self.now_ms) catch .{};
        self.weekly = calc.buildWeekly(a, daily, self.now_ms) catch .{};
        self.cumulative = calc.buildCumulative(a, daily) catch null;
        self.current_streak = calc.currentStreak(a, daily, self.now_ms) catch 0;
        self.longest_streak = calc.longestStreak(daily);
        self.clearPages();
    }

    fn findSlot(self: *State, from: []const u8) ?*Slot {
        for (&self.slots) |*slot| if (slot.holds(from)) return slot;
        return null;
    }

    fn victim(self: *State) *Slot {
        var best = &self.slots[0];
        for (&self.slots) |*slot| {
            if (slot.arena == null or slot.block.from.len == 0) return slot;
            if (slot.stamp < best.stamp) best = slot;
        }
        return best;
    }

    fn loadPage(self: *State, app: *ViewerApp, from: []const u8, to: []const u8, header: []const u8, offset: u32) *const ledger.Block {
        const slot = self.findSlot(from) orelse self.victim();
        if (slot.arena) |*arena| {
            _ = arena.reset(.free_all);
        } else {
            slot.arena = .init(app.gpa);
        }
        slot.block = .{};
        self.stamp += 1;
        slot.stamp = self.stamp;
        const a = slot.arena.?.allocator();
        const from_dup = a.dupe(u8, from) catch "";
        const to_dup = a.dupe(u8, to) catch "";
        const header_dup = a.dupe(u8, header) catch "";
        var page: store_activity.Page = .{};
        if (app.store_handle) |*st| page = store_activity.loadSessions(st, a, from_dup, to_dup, offset) catch .{};
        slot.block = ledger.buildBlock(a, app, page.rows, page.total, offset, from_dup, to_dup, header_dup) catch .{
            .header = header_dup,
            .from = from_dup,
            .to = to_dup,
            .is_empty = true,
        };
        return &slot.block;
    }

    fn block(self: *State, app: *ViewerApp, from: []const u8, to: []const u8, header: []const u8) *const ledger.Block {
        if (self.findSlot(from)) |slot| {
            self.stamp += 1;
            slot.stamp = self.stamp;
            return &slot.block;
        }
        return self.loadPage(app, from, to, header, 0);
    }

    fn showNextMonth(self: *State, app: *ViewerApp) void {
        const m = monthAt(self.now_ms, self.loaded_months);
        var buf: MonthBuf = undefined;
        const r = m.range(&buf);
        _ = self.loadPage(app, r.from, r.to, r.header, 0);
        self.loaded_months += 1;
    }

    fn applyPending(self: *State, app: *ViewerApp) void {
        const action = self.pending;
        self.pending = .none;
        switch (action) {
            .none => {},
            .show_next => self.showNextMonth(app),
            .back_recent => {
                self.loaded_months = 0;
                self.showNextMonth(app);
            },
            .select_day => |key| {
                self.selected_day = key;
                var buf: DayBuf = undefined;
                const r = dayRange(&buf, key);
                _ = self.loadPage(app, r.from, r.to, r.header, 0);
            },
            .page => |req| _ = self.loadPage(app, req.fromSlice(), req.toSlice(), req.headerSlice(), req.offset),
        }
    }

    fn step(self: *State, app: *ViewerApp) void {
        if (!self.loaded) {
            self.loaded = true;
            self.version = app.data_version;
            self.loadData(app);
            self.loaded_months = 0;
            self.showNextMonth(app);
        } else if (self.version != app.data_version) {
            self.version = app.data_version;
            self.loadData(app);
        }
        if (self.pending != .none) self.applyPending(app);
    }
};

const MonthRef = struct {
    year: i32,
    month: u8,

    fn range(self: MonthRef, buf: *MonthBuf) struct { from: []const u8, to: []const u8, header: []const u8 } {
        const next_year: i32 = if (self.month == 12) self.year + 1 else self.year;
        const next_month: u8 = if (self.month == 12) 1 else self.month + 1;
        const from = std.fmt.bufPrint(&buf.from, "{d:0>4}-{d:0>2}-01", .{ @as(u32, @intCast(@max(0, self.year))), self.month }) catch "";
        const to = std.fmt.bufPrint(&buf.to, "{d:0>4}-{d:0>2}-01", .{ @as(u32, @intCast(@max(0, next_year))), next_month }) catch "";
        const header = std.fmt.bufPrint(&buf.header, "{s} {d}", .{ format.month_names[self.month - 1], self.year }) catch "";
        return .{ .from = from, .to = to, .header = header };
    }
};

const MonthBuf = struct { from: [16]u8, to: [16]u8, header: [40]u8 };

pub fn monthAt(now_ms: i64, back: u32) MonthRef {
    const l = format.toLocal(now_ms);
    const total: i64 = @as(i64, l.year) * 12 + (@as(i64, l.month) - 1) - back;
    return .{ .year = @intCast(@divFloor(total, 12)), .month = @intCast(@mod(total, 12) + 1) };
}

const DayBuf = struct { from: [24]u8, to: [24]u8, header: [40]u8 };

fn dayRange(buf: *DayBuf, key: calc.Key) struct { from: []const u8, to: []const u8, header: []const u8 } {
    const from = std.fmt.bufPrint(&buf.from, "{s}T00:00:00", .{&key}) catch "";
    const start = format.parseIso(&key) orelse 0;
    const next = calc.utcKey(start + calc.day_ms);
    const to = std.fmt.bufPrint(&buf.to, "{s}T00:00:00", .{&next}) catch "";
    const parts = calc.keyParts(key);
    const header = if (parts) |p|
        std.fmt.bufPrint(&buf.header, "{s} {d}", .{ format.month_names[p.month - 1], p.year }) catch ""
    else
        "";
    return .{ .from = from, .to = to, .header = header };
}

fn eventDate(a: std.mem.Allocator, key: calc.Key) []const u8 {
    const p = calc.keyParts(key) orelse return "";
    var short: [3]u8 = undefined;
    for (format.month_names[p.month - 1][0..3], 0..) |ch, i| short[i] = std.ascii.toUpper(ch);
    return std.fmt.allocPrint(a, "{s} {d}", .{ &short, p.day }) catch "";
}

fn box(c: *ui.Context, x: f32, y: f32, w: f32, h: f32, radius: f32, color: Color) void {
    _ = c.leaf(.{
        .absolute = true,
        .offset = .{ .x = x, .y = y },
        .width = .{ .px = w },
        .height = .{ .px = h },
        .radius = radius,
        .background = color,
    }, .none, null);
}

fn outline(c: *ui.Context, x: f32, y: f32, w: f32, h: f32, radius: f32, color: Color, width: f32) void {
    _ = c.leaf(.{
        .absolute = true,
        .offset = .{ .x = x, .y = y },
        .width = .{ .px = w },
        .height = .{ .px = h },
        .radius = radius,
        .border = color,
        .border_width = width,
    }, .none, null);
}

fn monoAt(c: *ui.Context, x: f32, y: f32, text: []const u8, size: f32, color: Color) void {
    const holder = ui.div(c).absolute().offset(x, y);
    defer holder.end();
    ui.text(c, text, .{ .size = size, .mono = true, .color = color, .line_height = size * 1.4 });
}

fn heatColor(level: u8) Color {
    return switch (level) {
        0 => theme.surface_strong,
        1 => Color.hex(0x6366f1).alpha(0.3),
        2 => Color.hex(0x6366f1).alpha(0.5),
        3 => Color.hex(0x8b5cf6).alpha(0.7),
        else => Color.hex(0xa855f7).alpha(0.9),
    };
}

pub fn cellAt(heatmap: calc.Heatmap, scale: f32, px: f32, py: f32) ?usize {
    if (px < 0 or py < 0) return null;
    const step = calc.cell_step * scale;
    const size = calc.cell_size * scale;
    const col: f32 = @floor(px / step);
    const row: f32 = @floor(py / step);
    if (row >= 7) return null;
    if (px - col * step > size or py - row * step > size) return null;
    for (heatmap.cells, 0..) |cell, i| {
        if (@as(f32, @floatFromInt(cell.col)) == col and @as(f32, @floatFromInt(cell.row)) == row) return i;
    }
    return null;
}

pub fn barAt(bars: []const calc.Bar, scale: f32, px: f32, py: f32) ?usize {
    for (bars, 0..) |b, i| {
        const x = b.x * scale;
        const y = b.y * scale;
        if (px >= x and px <= x + calc.bar_w * scale and py >= y and py <= y + b.h * scale) return i;
    }
    return null;
}

pub fn dotAt(dots: []const calc.Dot, scale: f32, px: f32, py: f32) ?usize {
    var i = dots.len;
    const reach = 6 * scale;
    while (i > 0) {
        i -= 1;
        const dx = px - dots[i].x * scale;
        const dy = py - dots[i].y * scale;
        if (dx * dx + dy * dy <= reach * reach) return i;
    }
    return null;
}

fn pointer(c: *ui.Context, id: u64) ?ui.Point {
    const r = c.rects.get(id) orelse return null;
    return .{ .x = c.input.mouse.x - r.x, .y = c.input.mouse.y - r.y };
}

pub fn render(app: *ViewerApp, c: *ui.Context) void {
    const st = &app.activity_view;
    if (st.seen and st.last_frame + 1 < c.frame) st.reset();
    st.seen = true;
    st.last_frame = c.frame;
    st.step(app);
    st.tip_len = 0;

    const scroll_id = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, "activity-scroll");
    defer ui.end(c);
    const view_h = if (c.rects.get(scroll_id)) |r| r.h else c.size.h;
    const gutter: f32 = if (st.content_h > view_h) scroll_gutter else 0;

    const wrap = ui.div(c).column().wFull().itemsCenter().pr(gutter);
    defer wrap.end();
    ui.key(c, "activity-content");
    const page = ui.div(c).column().wFull().maxW(content_max_w).px(content_pad_x).pt(28).pb(68.2);
    defer page.end();
    if (c.rects.get(page.id())) |r| {
        st.content_w = @max(0, r.w - 2 * content_pad_x);
        st.content_h = r.h;
    } else {
        st.content_w = @max(0, @min(content_max_w, c.size.w - 220 - gutter) - 2 * content_pad_x);
    }
    const w = st.content_w;

    titleRow(c, st);
    kit.vspace(c, 24);
    stats(c, st, w);
    kit.vspace(c, 32);
    switch (st.tab) {
        .daily => heatmapView(c, st, w),
        .weekly => weeklyView(c, st, w),
        .cumulative => cumulativeView(c, st, w),
    }
    kit.vspace(c, 28);
    sessions(app, c, st);

    if (st.tip_len > 0) tooltip(c, st.tip[0..st.tip_len]);
}

fn tabButton(c: *ui.Context, st: *State, tab: Tab, label: []const u8, first: bool, last: bool) void {
    ui.key(c, label);
    const active = st.tab == tab;
    const b = ui.div(c).column().control().bg(if (active) theme.accent_soft else theme.clear).hover(if (active) theme.accent_soft else theme.surface_strong);
    defer b.end();
    const it = b.interaction();
    c.addA11y(b.index, .radio_button, label, "", active, true);
    const line: Color = if (active) theme.accent_soft else theme.hairline;
    kit.hline(c, line);
    {
        const mid = ui.div(c).row().h(26.8).itemsCenter();
        defer mid.end();
        if (first) kit.vline(c, line);
        const body = ui.div(c).row().px(12).itemsCenter();
        ui.text(c, label, .{
            .size = 12,
            .mono = true,
            .line_height = 16.8,
            .color = if (active) theme.fg else if (it.hovered) theme.fg_2 else theme.muted,
        });
        body.end();
        _ = last;
        kit.vline(c, line);
    }
    kit.hline(c, line);
    if (it.clicked) {
        st.tab = tab;
        c.changed = true;
    }
}

fn titleRow(c: *ui.Context, st: *State) void {
    const row = ui.div(c).row().wFull().h(28.8).itemsCenter().justifyBetween();
    defer row.end();
    ui.text(c, "Token activity", .{ .size = 16, .weight = .semibold, .tracking = -0.16, .color = theme.fg, .line_height = 22.4 });
    const tabs = ui.div(c).row().rounded(4).clip();
    defer tabs.end();
    tabButton(c, st, .daily, "Daily", true, false);
    tabButton(c, st, .weekly, "Weekly", false, false);
    tabButton(c, st, .cumulative, "Cumulative", false, true);
}

fn stat(c: *ui.Context, key: []const u8, value: []const u8, label: []const u8, width: f32, last: bool) void {
    ui.key(c, key);
    const outer = ui.div(c).row().w(width).h(75.9);
    defer outer.end();
    {
        const col = ui.div(c).column().grow().itemsCenter().gap(4).py(16).px(12);
        defer col.end();
        ui.text(c, value, .{ .size = 18, .weight = .semibold, .tabular = true, .color = theme.fg, .line_height = 25.2 });
        ui.text(c, label, .{ .size = 10.5, .mono = true, .color = theme.muted, .line_height = 14.7 });
    }
    if (!last) kit.vline(c, theme.hairline);
}

fn stats(c: *ui.Context, st: *State, w: f32) void {
    const a = c.alloc();
    const row = ui.div(c).row().wFull().p(1).rounded(8).bg(theme.surface).border(theme.hairline).clip();
    defer row.end();
    const share = @max(0, (w - 2 - 124) / 5);
    const each = share + 25;
    stat(c, "stat-lifetime", calc.fmtTokens(a, st.usage.total_tokens), "Lifetime tokens", each, false);
    stat(c, "stat-peak", if (st.usage.peak_tokens) |p| calc.fmtTokens(a, p) else "—", "Peak tokens", each, false);
    stat(c, "stat-longest", if (st.usage.longest_turn_ms) |ms| (if (ms == 0) "—" else format.duration(a, ms)) else "—", "Longest task", each, false);
    stat(c, "stat-current", c.print("{d}d", .{st.current_streak}), "Current streak", each, false);
    stat(c, "stat-longest-streak", c.print("{d}d", .{st.longest_streak}), "Longest streak", share + 24, true);
}

fn heatmapView(c: *ui.Context, st: *State, w: f32) void {
    const hm = st.heatmap;
    const view_w = hm.grid_w;
    const view_h = hm.grid_h + 20;
    const s = if (view_w > 0) w / view_w else 1;
    const h = view_h * s;
    {
        ui.key(c, "heatmap");
        const area = ui.div(c).wFull().h(h).control();
        defer area.end();
        const it = area.interaction();
        c.addA11y(area.index, .button, "Token heatmap", "", false, true);
        var hover: ?usize = null;
        if (it.hovered) {
            c.wants_moves = true;
            if (pointer(c, area.id())) |p| hover = cellAt(hm, s, p.x, p.y);
        }
        if (it.clicked) {
            if (hover) |i| st.pending = .{ .select_day = hm.cells[i].key };
        }
        for (hm.cells, 0..) |cell, i| {
            var color = heatColor(cell.level);
            if (hover != null and hover.? == i) color = color.alpha(color.a * 0.7);
            box(c, @as(f32, @floatFromInt(cell.col)) * calc.cell_step * s, @as(f32, @floatFromInt(cell.row)) * calc.cell_step * s, calc.cell_size * s, calc.cell_size * s, 2 * s, color);
        }
        if (st.selected_day) |sel| {
            for (hm.cells) |cell| {
                if (!std.mem.eql(u8, &cell.key, &sel)) continue;
                const half = 0.75 * s;
                outline(c, @as(f32, @floatFromInt(cell.col)) * calc.cell_step * s - half, @as(f32, @floatFromInt(cell.row)) * calc.cell_step * s - half, calc.cell_size * s + 2 * half, calc.cell_size * s + 2 * half, 2 * s + half, theme.fg, 1.5 * s);
            }
        }
        for (hm.labels) |ml| {
            monoAt(c, @as(f32, @floatFromInt(ml.col)) * calc.cell_step * s, (hm.grid_h + 14) * s - label_ascent * s, ml.label, 10 * s, theme.muted);
        }
        if (hover) |i| {
            const cell = hm.cells[i];
            const date = calc.tooltipForKey(c.alloc(), cell.key, format.toLocal(st.now_ms).year);
            st.setTip(c.print("{s} tokens on {s}", .{ calc.fmtTokens(c.alloc(), cell.tokens), date }));
        }
    }
    kit.vspace(c, 12);
    legend(c);
}

const label_ascent: f32 = 10.5;

fn legend(c: *ui.Context) void {
    const row = ui.div(c).row().wFull().gap(6).itemsCenter().justifyEnd();
    defer row.end();
    ui.text(c, "Less", .{ .size = 10, .mono = true, .color = theme.muted, .line_height = 14 });
    {
        const squares = ui.div(c).size(70, 11);
        defer squares.end();
        var level: u8 = 0;
        while (level < 5) : (level += 1) {
            box(c, @as(f32, @floatFromInt(level)) * 14, 0, 11, 11, 2, heatColor(level));
        }
    }
    ui.text(c, "More", .{ .size = 10, .mono = true, .color = theme.muted, .line_height = 14 });
}

fn weeklyView(c: *ui.Context, st: *State, w: f32) void {
    const wk = st.weekly;
    const view_w = wk.chart_w + 20;
    const view_h = calc.weekly_h + 24;
    const fit = calc.fitMeet(w, view_w, view_h, chart_max_h);
    const s = fit.scale;
    ui.key(c, "weekly");
    const area = ui.div(c).wFull().h(fit.box_h);
    defer area.end();
    const it = area.interaction();
    var hover: ?usize = null;
    if (it.hovered) {
        c.wants_moves = true;
        if (pointer(c, area.id())) |p| hover = barAt(wk.bars, s, p.x - fit.ox, p.y - fit.oy);
    }
    for (wk.bars, 0..) |bar, i| {
        const color = theme.accent.alpha(if (hover != null and hover.? == i) 1.0 else 0.8);
        box(c, fit.ox + bar.x * s, fit.oy + bar.y * s, calc.bar_w * s, bar.h * s, 2 * s, color);
    }
    for (wk.labels) |l| {
        monoAt(c, fit.ox + @as(f32, @floatFromInt(l.index)) * (calc.bar_w + calc.bar_gap) * s, fit.oy + (calc.weekly_h + 16) * s - label_ascent * s, l.label, 10 * s, theme.muted);
    }
    if (hover) |i| {
        const bar = wk.bars[i];
        st.setTip(c.print("Week of {s}: {s}", .{ &bar.week_key, calc.fmtTokens(c.alloc(), bar.tokens) }));
    }
}

fn cumulativeView(c: *ui.Context, st: *State, w: f32) void {
    const cum = st.cumulative orelse {
        const box_ = ui.div(c).wFull().itemsCenter().py(16);
        defer box_.end();
        ui.text(c, "No data", .{ .size = 13, .color = theme.muted });
        return;
    };
    const fit = calc.fitMeet(w, calc.cum_w, calc.cum_h + 24, chart_max_h);
    const s = fit.scale;
    ui.key(c, "cumulative");
    const area = ui.div(c).wFull().h(fit.box_h);
    defer area.end();
    const it = area.interaction();
    var hover: ?usize = null;
    if (it.hovered) {
        c.wants_moves = true;
        if (pointer(c, area.id())) |p| hover = dotAt(cum.dots, s, p.x - fit.ox, p.y - fit.oy);
    }
    {
        const holder = ui.div(c).absolute().offset(fit.ox, fit.oy);
        defer holder.end();
        _ = ui.svg(c, .{
            .key = c.print("cumulative:{d}:{d}", .{ st.version, cum.dots.len }),
            .bytes = cum.svg,
            .width = calc.cum_w * s,
            .height = calc.cum_h * s,
        });
    }
    if (hover) |i| {
        const d = cum.dots[i];
        box(c, fit.ox + d.x * s - 6 * s, fit.oy + d.y * s - 6 * s, 12 * s, 12 * s, 6 * s, theme.accent);
        st.setTip(c.print("{s}: {s} total", .{ &d.day, calc.fmtTokens(c.alloc(), d.total) }));
    }
    for (cum.labels) |l| {
        monoAt(c, fit.ox + l.x * s, fit.oy + (calc.cum_h + 16) * s - label_ascent * s, l.label, 10 * s, theme.muted);
    }
}

fn tooltip(c: *ui.Context, text: []const u8) void {
    const m = c.input.mouse;
    var left = m.x + 12;
    if (left + 200 > c.size.w - 12) left = m.x - 200 - 12;
    const t = ui.div(c).row().fixed().offset(left, m.y - 28).layer(20).px(11).py(6).rounded(4)
        .bg(Color{ .r = 30.0 / 255.0, .g = 35.0 / 255.0, .b = 50.0 / 255.0, .a = 0.95 })
        .border(theme.hairline_strong);
    defer t.end();
    ui.text(c, text, .{ .size = 11, .mono = true, .color = theme.fg_2, .line_height = 15.4 });
}

fn sessions(app: *ViewerApp, c: *ui.Context, st: *State) void {
    if (st.selected_day) |key| {
        var buf: DayBuf = undefined;
        const r = dayRange(&buf, key);
        const block = st.block(app, r.from, r.to, r.header);
        const date = eventDate(c.alloc(), key);
        blockHeading(c, block.header, block.session_total);
        if (block.is_empty) {
            empty(c, c.print("No sessions on {s}.", .{date}));
        } else {
            ledgerView(app, c, st, block, "day", date);
        }
        pager(c, st, block);
        return;
    }
    const count = @min(st.loaded_months, max_visible_months);
    var index: u32 = 0;
    while (index < count) : (index += 1) {
        const back = st.loaded_months - count + index;
        var buf: MonthBuf = undefined;
        const r = monthAt(st.now_ms, back).range(&buf);
        const block = st.block(app, r.from, r.to, r.header);
        const section = ui.div(c).column().wFull().pb(if (index + 1 == count) 26 else 44);
        defer section.end();
        blockHeading(c, block.header, block.session_total);
        if (block.is_empty) {
            empty(c, "No sessions this month.");
        } else {
            ledgerView(app, c, st, block, block.from, "");
        }
        pager(c, st, block);
    }
    if (moreButton(c, "Show more activity", "show-more", false)) st.pending = .show_next;
    if (st.loaded_months > max_visible_months) {
        if (moreButton(c, "Back to recent activity", "back-recent", true)) st.pending = .back_recent;
    }
}

fn blockHeading(c: *ui.Context, header_text: []const u8, total: u32) void {
    const row = ui.div(c).row().wFull().h(19.6).gap(16).itemsCenter();
    defer row.end();
    ui.text(c, header_text, .{ .size = 14, .weight = .semibold, .tracking = -0.14, .color = theme.fg, .line_height = 19.6 });
    {
        const rule = ui.div(c).row().grow().minW(48).h(1).bg(theme.hairline);
        rule.end();
    }
    ui.text(c, c.print("{d} {s}", .{ total, ledger.plural(total, "session", "sessions") }), .{ .size = 10, .mono = true, .tracking = 0.4, .color = theme.muted, .line_height = 10 });
}

fn empty(c: *ui.Context, text: []const u8) void {
    kit.vspace(c, 22);
    const box_ = ui.div(c).row().pl(74).pt(4).pb(30);
    defer box_.end();
    ui.text(c, text, .{ .size = 12, .color = theme.muted, .line_height = 16.8 });
}

fn pager(c: *ui.Context, st: *State, block: *const ledger.Block) void {
    if (block.session_total <= store_activity.page_size) return;
    kit.vspace(c, 12);
    const row = ui.div(c).row().gap(12).itemsCenter();
    defer row.end();
    const has_prev = block.offset > 0;
    const has_next = block.offset + store_activity.page_size < block.session_total;
    if (pagerButton(c, "pager-prev", "Previous", has_prev)) st.pending = pageRequest(block, block.offset -| store_activity.page_size);
    ui.text(c, c.print("{d}–{d} of {d}", .{ block.offset + 1, @min(block.offset + store_activity.page_size, block.session_total), block.session_total }), .{ .size = 13, .color = theme.muted, .line_height = 18.2 });
    if (pagerButton(c, "pager-next", "Next", has_next)) st.pending = pageRequest(block, block.offset + store_activity.page_size);
}

fn pageRequest(block: *const ledger.Block, offset: u32) Pending {
    var req: PageRequest = .{ .offset = offset };
    const from = block.from[0..@min(block.from.len, req.from.len)];
    const to = block.to[0..@min(block.to.len, req.to.len)];
    const header_text = block.header[0..@min(block.header.len, req.header.len)];
    @memcpy(req.from[0..from.len], from);
    req.from_len = @intCast(from.len);
    @memcpy(req.to[0..to.len], to);
    req.to_len = @intCast(to.len);
    @memcpy(req.header[0..header_text.len], header_text);
    req.header_len = @intCast(header_text.len);
    return .{ .page = req };
}

fn pagerButton(c: *ui.Context, key: []const u8, label: []const u8, enabled: bool) bool {
    ui.key(c, c.print("{s}:{s}", .{ key, label }));
    const b = ui.div(c).row().control().opacity(if (enabled) 1 else 0.4);
    defer b.end();
    c.addA11y(b.index, .button, label, "", false, enabled);
    ui.text(c, label, .{ .size = 13, .color = theme.fg, .line_height = 18.2 });
    return b.clicked() and enabled;
}

fn moreButton(c: *ui.Context, label: []const u8, key: []const u8, overlap: bool) bool {
    const row = ui.div(c).row().wFull().justifyCenter().pb(16);
    defer row.end();
    ui.key(c, key);
    const b = ui.div(c).row().px(12).py(8).rounded(6).control().border(theme.hairline).bg(theme.clear).hover(theme.surface_strong);
    if (overlap) _ = b.offset(0, -2);
    defer b.end();
    const it = b.interaction();
    c.addA11y(b.index, .button, label, "", false, true);
    ui.text(c, label, .{ .size = 11, .mono = true, .color = if (it.hovered) theme.fg_2 else theme.muted, .line_height = 11 });
    return it.clicked;
}

const Tone = ledger.GroupKind;

fn nodeIcon(kind: Tone) []const u8 {
    return switch (kind) {
        .workspace => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='#fff' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'><path d='M20 20a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.9a2 2 0 0 1-1.69-.9L9.6 3.9A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13a2 2 0 0 0 2 2Z'/></svg>",
        .started => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='#fff' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'><path d='M21 15a4 4 0 0 1-4 4H8l-5 3V7a4 4 0 0 1 4-4h10a4 4 0 0 1 4 4Z'/></svg>",
        .continued => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24' fill='none' stroke='#fff' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'><path d='m17 2 4 4-4 4'/><path d='M3 11v-1a4 4 0 0 1 4-4h14'/><path d='m7 22-4-4 4-4'/><path d='M21 13v1a4 4 0 0 1-4 4H3'/></svg>",
    };
}

fn ledgerView(app: *ViewerApp, c: *ui.Context, st: *State, block: *const ledger.Block, scope: []const u8, event: []const u8) void {
    kit.vspace(c, 22);
    const outer = ui.div(c).column().wFull().pl(10);
    defer outer.end();
    const inner = ui.div(c).column().wFull().pl(44);
    defer inner.end();
    {
        const line = ui.div(c).absolute().offset(-32, 0).w(1).hFull().pt(2).pb(4);
        defer line.end();
        _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .fill, .background = theme.hairline }, .none, null);
    }
    for (block.groups, 0..) |group, gi| {
        const last = gi + 1 == block.groups.len;
        const g = ui.div(c).column().wFull().pb(if (last) 6 else 28);
        defer g.end();
        node(c, group.kind);
        {
            const head = ui.div(c).row().wFull().h(24).justifyBetween().gap(20);
            defer head.end();
            ui.text(c, group.title, .{ .size = 13, .weight = .medium, .color = theme.fg, .line_height = 18.2 });
            if (event.len > 0) {
                const t = ui.div(c).row().pt(5.5);
                defer t.end();
                ui.text(c, event, .{ .size = 10, .mono = true, .tracking = 0.5, .color = theme.muted, .line_height = 10 });
            }
        }
        kit.vspace(c, 9);
        const items = ui.div(c).column().wFull().gap(2);
        defer items.end();
        for (group.split.normal) |i| sessionRow(app, c, block.rows[i], group, false);
        if (group.split.noise.len > 0) {
            const fold_key = ui_app.hashKey(scope, c.print("{s}:{d}", .{ block.from, @backingInt(group.kind) }));
            const open = ui_app.inSet(&st.expanded, fold_key);
            {
                const wrap = ui.div(c).row().pt(4);
                defer wrap.end();
                ui.key(c, c.print("noise-fold:{d}", .{fold_key}));
                const b = ui.div(c).row().gap(8).px(8).py(6).itemsCenter().rounded(5).control().bg(theme.clear).hover(theme.surface_strong);
                _ = b.offset(-4, 0);
                defer b.end();
                const it = b.interaction();
                c.addA11y(b.index, .button, "Hidden test or throwaway runs", "", open, true);
                const tint = if (it.hovered) theme.fg_2 else theme.muted;
                kit.icon(c, if (open) .chevron_down else .chevron, 9, tint);
                ui.text(c, c.print("{d} hidden, likely test or throwaway runs", .{group.split.noise.len}), .{ .size = 11, .mono = true, .color = tint, .line_height = 13.75 });
                if (it.clicked) {
                    ui_app.toggleSet(&st.expanded, app.gpa, fold_key);
                    c.changed = true;
                }
            }
            if (open) {
                for (group.split.noise) |i| sessionRow(app, c, block.rows[i], group, true);
            }
        }
    }
}

fn node(c: *ui.Context, kind: Tone) void {
    const tint: Color, const ring: Color, const fill: Color = switch (kind) {
        .workspace => .{ theme.workflow, theme.workflow.alpha(0.28), theme.workflow.alpha(0.1) },
        .started => .{ theme.accent_2, theme.accent.alpha(0.28), theme.accent_soft },
        .continued => .{ theme.muted, theme.hairline_strong, theme.surface },
    };
    const n = ui.div(c).absolute().offset(-44, -2).size(26, 26).roundedFull().center().bg(fill).border(ring)
        .shadow(.{ .color = theme.bg, .blur = 0, .y = 0, .spread = 5, .knockout = true });
    defer n.end();
    _ = ui.svg(c, .{ .key = @tagName(kind), .bytes = nodeIcon(kind), .size = 14, .color = tint });
}

fn sourceText(app: *ViewerApp, c: *ui.Context, raw: ?[]const u8) []const u8 {
    const key = ledger.sourceKey(raw);
    const a = c.alloc();
    const lower = std.ascii.allocLowerString(a, key) catch return key;
    return for (app.source_rows) |s| {
        if (std.mem.eql(u8, s.id, lower)) break s.name;
    } else source_catalog.label(a, lower);
}

fn sessionRow(app: *ViewerApp, c: *ui.Context, session: ledger.Session, group: ledger.Group, noise: bool) void {
    ui.key(c, c.print("activity-session:{s}", .{session.id}));
    const row = ui.div(c).column().wFull().px(10).py(6).rounded(5).control().bg(theme.clear).hover(theme.surface_strong);
    _ = row.offset(-10, 0);
    if (noise) _ = row.opacity(0.7);
    defer row.end();
    const it = row.interaction();
    const title = ui_app.compactSingleLine(c.alloc(), ui_app.nonEmpty(session.title) orelse "(untitled)", 512);
    c.addA11y(row.index, .button, title, "", false, true);
    if (it.clicked) app.openSession(c, session.id);

    const title_color: Color = if (noise or group.kind == .continued) theme.fg_2 else theme.accent_2;
    const spans: []const ui.Span = if (it.hovered)
        c.alloc().dupe(ui.Span, &.{.{ .start = 0, .end = @intCast(title.len), .underline = true }}) catch &.{}
    else
        &.{};
    ui.richText(c, title, spans, .{
        .size = 13,
        .weight = if (noise) .regular else .medium,
        .line_height = 17.55,
        .color = title_color,
        .truncate = .ellipsis,
    });
    kit.vspace(c, 4);
    const meta = ui.div(c).row().wFull().h(15).gap(8).itemsCenter().clip();
    defer meta.end();
    var parts: usize = 0;
    if (group.mixed_sources) {
        metaText(c, sourceText(app, c, session.source), theme.fg_2, .medium);
        parts += 1;
    }
    if (group.include_project) {
        const label = app.projectLabel(session.project orelse "");
        if (label.len > 0) {
            if (parts > 0) metaText(c, "·", theme.muted.alpha(theme.muted.a * 0.82), .medium);
            metaText(c, label, theme.muted, .regular);
            parts += 1;
        }
    }
    if (parts > 0) metaText(c, "·", theme.muted.alpha(theme.muted.a * 0.82), .medium);
    metaText(c, c.print("{s} msg", .{ledger.commaCount(c.alloc(), session.message_count)}), theme.muted, .regular);
}

fn metaText(c: *ui.Context, text: []const u8, color: Color, weight: ui.Weight) void {
    ui.text(c, text, .{ .size = 11, .mono = true, .weight = weight, .color = color, .line_height = 14.85 });
}

test "heatmap hit testing finds the cell under the pointer and skips gaps" {
    const cells = [_]calc.Cell{
        .{ .key = "2026-12-01".*, .tokens = 1, .level = 1, .col = 0, .row = 0 },
        .{ .key = "2026-12-02".*, .tokens = 1, .level = 1, .col = 0, .row = 1 },
        .{ .key = "2026-12-08".*, .tokens = 1, .level = 1, .col = 1, .row = 0 },
    };
    const hm: calc.Heatmap = .{ .cells = &cells, .grid_w = 46, .grid_h = 91 };
    try std.testing.expectEqual(@as(?usize, 0), cellAt(hm, 1, 5, 5));
    try std.testing.expectEqual(@as(?usize, 1), cellAt(hm, 1, 5, 13 + 5));
    try std.testing.expectEqual(@as(?usize, 2), cellAt(hm, 1, 13 + 2, 2));
    try std.testing.expectEqual(@as(?usize, null), cellAt(hm, 1, 12, 5));
    try std.testing.expectEqual(@as(?usize, null), cellAt(hm, 1, -1, 5));
    try std.testing.expectEqual(@as(?usize, null), cellAt(hm, 1, 5, 7 * 13 + 1));
    try std.testing.expectEqual(@as(?usize, 2), cellAt(hm, 2, 26 + 4, 4));
}

test "bar and dot hit testing" {
    const bars = [_]calc.Bar{
        .{ .x = 0, .y = 20, .h = 100, .tokens = 5, .week_key = "2026-12-14".* },
        .{ .x = 13, .y = 119.5, .h = 0.5, .tokens = 0, .week_key = "2026-12-21".* },
    };
    try std.testing.expectEqual(@as(?usize, 0), barAt(&bars, 1, 5, 60));
    try std.testing.expectEqual(@as(?usize, null), barAt(&bars, 1, 11, 60));
    try std.testing.expectEqual(@as(?usize, 1), barAt(&bars, 1, 15, 119.8));
    try std.testing.expectEqual(@as(?usize, null), barAt(&bars, 1, 15, 100));
    const dots = [_]calc.Dot{
        .{ .x = 10, .y = 10, .day = "2026-12-01".*, .total = 1 },
        .{ .x = 12, .y = 10, .day = "2026-12-02".*, .total = 2 },
    };
    try std.testing.expectEqual(@as(?usize, 1), dotAt(&dots, 1, 11, 10));
    try std.testing.expectEqual(@as(?usize, 0), dotAt(&dots, 1, 5, 10));
    try std.testing.expectEqual(@as(?usize, null), dotAt(&dots, 1, 40, 10));
}

test "months step back from the current local month across years" {
    const now = format.localMidnightMs(2026, 2, 15);
    try std.testing.expectEqual(@as(i32, 2026), monthAt(now, 0).year);
    try std.testing.expectEqual(@as(u8, 2), monthAt(now, 0).month);
    try std.testing.expectEqual(@as(u8, 1), monthAt(now, 1).month);
    try std.testing.expectEqual(@as(i32, 2025), monthAt(now, 2).year);
    try std.testing.expectEqual(@as(u8, 12), monthAt(now, 2).month);
    var buf: MonthBuf = undefined;
    const r = monthAt(now, 2).range(&buf);
    try std.testing.expectEqualStrings("2025-12-01", r.from);
    try std.testing.expectEqualStrings("2026-01-01", r.to);
    try std.testing.expectEqualStrings("December 2025", r.header);
}

test "day ranges span one UTC day and event dates upper-case the month" {
    var buf: DayBuf = undefined;
    const r = dayRange(&buf, "2026-12-31".*);
    try std.testing.expectEqualStrings("2026-12-31T00:00:00", r.from);
    try std.testing.expectEqualStrings("2027-01-01T00:00:00", r.to);
    try std.testing.expectEqualStrings("December 2026", r.header);
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    try std.testing.expectEqualStrings("DEC 7", eventDate(arena_state.allocator(), "2026-12-07".*));
}
