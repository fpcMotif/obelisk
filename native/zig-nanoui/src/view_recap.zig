// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const theme = @import("theme.zig");
const kit = @import("kit.zig");
const ui_app = @import("ui_app.zig");
const recap = @import("recap_data.zig");
const seals = @import("recap_seals.zig");
const cards = @import("recap_cards.zig");
const export_png = @import("recap_export.zig");
const st = @import("recap_style.zig");
const ui = nanoui.ui;
const Color = ui.Color;
const ViewerApp = ui_app.ViewerApp;

const row_h: f32 = 151.2;
const card_count = recap.card_count;
const card_labels = [card_count][]const u8{ "Cover", "Path", "Vibe", "Workflow", "Closing" };
const generate_labels = [4][]const u8{ "This week", "Last week", "This month", "Last month" };
const generate_cmds = [4][]const u8{
    "/obelisk recap this week",
    "/obelisk recap last week",
    "/obelisk recap this month",
    "/obelisk recap last month",
};

const chevron_right = "<svg viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.6' stroke-linecap='round' stroke-linejoin='round'><path d='M6 4l4 4-4 4'/></svg>";
const arrow_left = "<svg viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'><path d='M10 4l-4 4 4 4'/></svg>";
const arrow_right = "<svg viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'><path d='M6 4l4 4-4 4'/></svg>";
const download_icon = "<svg viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linecap='round' stroke-linejoin='round'><path d='M8 2v8M5 7l3 3 3-3'/><path d='M3 12v1.5a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1V12'/></svg>";
const close_icon = "<svg viewBox='0 0 12 12' fill='none' stroke='#fff' stroke-width='1.6' stroke-linecap='round'><path d='M3 3l6 6M9 3l-6 6'/></svg>";
const copy_icon = "<svg viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linejoin='round'><rect x='3' y='3' width='9' height='9' rx='1.5'/><path d='M5 3V2a1 1 0 0 1 1-1h6a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1h-1'/></svg>";
const check_icon = "<svg viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='2' stroke-linecap='round' stroke-linejoin='round'><path d='M3 8l3 3 7-7'/></svg>";

pub const State = struct {
    list_arena: ?std.heap.ArenaAllocator = null,
    detail_arena: ?std.heap.ArenaAllocator = null,
    stale_list: bool = true,
    stale_detail: bool = true,
    version: u64 = 0,
    loaded: bool = false,
    entries: []const recap.Entry = &.{},
    weekly: []const recap.Group = &.{},
    monthly: []const recap.Group = &.{},
    detail: ?recap.Recap = null,
    arch: []const u8 = "architect",
    card: usize = 0,
    gen_choice: usize = 0,
    copied_at: f64 = -100,
    assets: cards.Assets = .{},
    deck: ui.Size = .{ .w = cards.export_w, .h = 616 },

    pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
        if (self.list_arena) |*a| a.deinit();
        if (self.detail_arena) |*a| a.deinit();
        self.list_arena = null;
        self.detail_arena = null;
        self.assets.deinit(gpa);
    }

    pub fn markListStale(self: *State) void {
        self.stale_list = true;
    }

    pub fn markDetailStale(self: *State) void {
        self.stale_detail = true;
        self.card = 0;
    }

    fn freshArena(slot: *?std.heap.ArenaAllocator, gpa: std.mem.Allocator) std.mem.Allocator {
        if (slot.*) |*a| {
            _ = a.reset(.free_all);
        } else {
            slot.* = std.heap.ArenaAllocator.init(gpa);
        }
        return slot.*.?.allocator();
    }

    fn loadList(self: *State, app: *ViewerApp) void {
        self.stale_list = false;
        self.entries = &.{};
        self.weekly = &.{};
        self.monthly = &.{};
        const arena = freshArena(&self.list_arena, app.gpa);
        self.entries = recap.loadEntries(arena, app.io, app.paths.recap_dir);
        self.weekly = recap.groupByYear(arena, self.entries, "weekly");
        self.monthly = recap.groupByYear(arena, self.entries, "monthly");
        self.loaded = true;
    }

    fn loadDetail(self: *State, app: *ViewerApp) void {
        self.stale_detail = false;
        self.detail = null;
        self.arch = "architect";
        const arena = freshArena(&self.detail_arena, app.gpa);
        if (app.recap_id.items.len == 0) return;
        self.detail = recap.loadRecap(arena, app.io, app.paths.recap_dir, app.recap_id.items);
        if (self.detail) |d| self.arch = d.archetype;
    }
};

pub fn render(app: *ViewerApp, c: *ui.Context) void {
    const s = &app.recap_view;
    if (s.version != app.data_version) {
        s.version = app.data_version;
        s.stale_list = true;
        s.stale_detail = true;
    }
    switch (app.route) {
        .recap => {
            if (s.stale_list) s.loadList(app);
            renderList(app, c, s);
            if (app.recap_generate_open) generateDialog(app, c, s);
        },
        .recap_detail => {
            if (s.stale_detail) s.loadDetail(app);
            renderDetail(app, c, s);
        },
        else => {},
    }
}

fn serifStyle(size: f32, lh: f32, color: Color) ui.TextStyle {
    return st.serif(size, lh, color);
}

fn renderList(app: *ViewerApp, c: *ui.Context, s: *State) void {
    const kind: []const u8 = if (app.recap_monthly) "monthly" else "weekly";
    const groups = if (app.recap_monthly) s.monthly else s.weekly;
    const scroll_id = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, "recap-scroll");
    defer ui.end(c);
    const avail = if (c.rects.get(scroll_id)) |r| r.w else c.size.w - 221;
    const outer = ui.div(c).row().wFull().justifyCenter();
    defer outer.end();
    const content = ui.div(c).column().w(@min(720, avail)).px(32).pt(32).pb(80);
    defer content.end();
    if (groups.len == 0) {
        if (s.loaded) emptyTimeline(app, c, kind);
        return;
    }
    for (groups, 0..) |g, gi| {
        ui.key(c, c.print("year-{s}", .{g.year}));
        const section = ui.div(c).column().wFull().pb(if (gi + 1 == groups.len) 0 else 36);
        defer section.end();
        sectionHead(c, g.year, c.print("{d} {s}", .{ g.entries.len, if (g.entries.len == 1) "recap" else "recaps" }), true);
        timeline(app, c, g.entries);
    }
}

fn sectionHead(c: *ui.Context, year: []const u8, span: []const u8, mono_span: bool) void {
    _ = mono_span;
    {
        const row = ui.div(c).row().wFull().gap(12).pb(10);
        defer row.end();
        var y = serifStyle(22, 30.8, st.fg_2);
        y.weight = .medium;
        y.tracking = -0.11;
        ui.text(c, year, y);
        const pad = ui.div(c).row().pt(10.5);
        defer pad.end();
        ui.text(c, span, .{ .size = 12, .mono = true, .line_height = 16.8, .color = st.muted, .tracking = 0.24 });
    }
    kit.hline(c, st.hairline);
    kit.vspace(c, 20);
}

fn timeline(app: *ViewerApp, c: *ui.Context, entries: []const recap.Entry) void {
    const tl = ui.div(c).column().wFull().gap(14);
    defer tl.end();
    const stops = c.alloc().dupe(ui.GradientStop, &.{
        .{ .at = 0, .color = st.violet.alpha(0.55) },
        .{ .at = 0.08, .color = st.violet.alpha(0.35) },
        .{ .at = 0.3, .color = theme.white(0.12) },
        .{ .at = 1, .color = theme.white(0.06) },
    }) catch &.{};
    const total_h = (row_h + 14) * @as(f32, @floatFromInt(entries.len)) - 14;
    _ = c.leaf(.{
        .absolute = true,
        .offset = .{ .x = 31.5, .y = 32 },
        .width = .{ .px = 1 },
        .height = .{ .px = @max(0, total_h - 64) },
        .background = theme.white(0.1),
        .gradient_stops = stops,
    }, .none, "timeline-line");
    for (entries) |e| recapRow(app, c, e);
}

fn recapRow(app: *ViewerApp, c: *ui.Context, e: recap.Entry) void {
    ui.key(c, c.print("recap:{s}", .{e.filename}));
    const pal = seals.palette(e.archetype);
    const row = ui.div(c).row().wFull().h(row_h).py(12).gap(18).itemsCenter().control();
    defer row.end();
    const it = row.interaction();
    const t = c.animate(it.id, 0x7265, if (it.hovered) 1 else 0, 18);
    _ = row.offset(2 * t, 0);
    c.addA11y(row.index, .button, c.print("{s} {s}", .{ e.period.label, e.title }), "", false, true);
    if (it.clicked) {
        app.openRecap(c, e.filename);
        c.changed = true;
    }
    {
        const node = ui.div(c).size(64, 64);
        defer node.end();
        _ = c.leaf(.{
            .absolute = true,
            .offset = .{ .x = -2, .y = -2 },
            .width = .{ .px = 68 },
            .height = .{ .px = 68 },
            .radius = 34,
            .corner_circular = true,
            .background = st.bg,
        }, .none, null);
        _ = c.leaf(.{
            .absolute = true,
            .offset = .{ .x = 6, .y = 6 },
            .width = .{ .px = 52 },
            .height = .{ .px = 52 },
            .radius = 26,
            .corner_circular = true,
            .shadow = .{ .color = pal.glow.alpha(pal.glow.a * (0.75 + 0.25 * t)), .blur = 6 + 4 * t, .y = 0 },
        }, .none, null);
        _ = ui.svg(c, .{ .key = pal.key, .bytes = pal.seal, .size = 64 });
    }
    const card = ui.div(c).row().grow().px(17).py(15).gap(16).itemsCenter().rounded(8)
        .bg(theme.white(0.02 + 0.015 * t))
        .border(Color.mix(st.hairline, st.hairline_strong, t));
    defer card.end();
    {
        const body = ui.div(c).column().grow().gap(4).clip();
        defer body.end();
        {
            const period = ui.div(c).row().gap(8).itemsCenter();
            defer period.end();
            const mono_style: ui.TextStyle = .{ .size = 12, .mono = true, .line_height = 16.8, .color = st.muted, .tracking = 0.24 };
            ui.text(c, e.period.label, mono_style);
            kit.dot(c, 2, st.muted_2);
            var buf: [48]u8 = undefined;
            ui.text(c, c.alloc().dupe(u8, recap.formatDateRange(&buf, e.period)) catch "", mono_style);
        }
        var title = serifStyle(20, 28, st.fg);
        title.weight = .medium;
        title.tracking = -0.2;
        ui.text(c, e.title, title);
        var claim = serifStyle(14.5, 20.3, st.fg_3);
        claim.italic = true;
        claim.truncate = .ellipsis;
        ui.text(c, e.claim, claim);
        {
            const stats = ui.div(c).row().gap(10).pt(4);
            defer stats.end();
            const stat_style: ui.TextStyle = .{ .size = 11.5, .mono = true, .line_height = 16.1, .color = st.muted, .tabular = true, .tracking = 0.23 };
            ui.textf(c, stat_style, "{d} sessions", .{e.sessions});
            var sep = stat_style;
            sep.color = st.muted_3;
            ui.text(c, "\u{00B7}", sep);
            var buf: [32]u8 = undefined;
            ui.textf(c, stat_style, "{s} tokens", .{recap.formatTokens(&buf, e.tokens)});
        }
    }
    _ = ui.svg(c, .{ .key = "recap-chevron", .bytes = chevron_right, .size = 14, .color = Color.mix(st.muted_2, st.fg_3, t) });
}

fn emptyTimeline(app: *ViewerApp, c: *ui.Context, kind: []const u8) void {
    const section = ui.div(c).column().wFull();
    defer section.end();
    sectionHead(c, c.print("No {s} recaps yet", .{kind}), "the timeline is waiting", true);
    const tl = ui.div(c).column().wFull().pt(8);
    defer tl.end();
    {
        const stops = c.alloc().dupe(ui.GradientStop, &.{
            .{ .at = 0, .color = st.muted_3 },
            .{ .at = 1, .color = st.muted_3 },
        }) catch &.{};
        _ = stops;
        var y: f32 = 32;
        const line_h: f32 = 564.4 - 8 - 48;
        while (y < 32 + line_h) : (y += 7) {
            _ = c.leaf(.{
                .absolute = true,
                .offset = .{ .x = 14.5, .y = y },
                .width = .{ .px = 1 },
                .height = .{ .px = @min(3, 32 + line_h - y) },
                .background = st.muted_3.alpha(st.muted_3.a * 0.55),
            }, .none, null);
        }
    }
    for (0..5) |i| {
        const row = ui.div(c).row().wFull().py(14).gap(28).itemsCenter();
        defer row.end();
        {
            const node = ui.div(c).size(30, 30).center();
            defer node.end();
            _ = c.leaf(.{
                .absolute = true,
                .offset = .{ .x = -3, .y = -3 },
                .width = .{ .px = 36 },
                .height = .{ .px = 36 },
                .radius = 18,
                .corner_circular = true,
                .background = st.bg,
            }, .none, null);
            const dia = ui.div(c).size(10, 10).rotate(std.math.pi / 4.0).rounded(1).border(st.muted_2).borderW(1.5).dashed();
            dia.end();
        }
        if (i == 2) {
            emptyCta(app, c, kind);
        } else {
            const ph = ui.div(c).row().grow().h(12).rounded(6).border(st.muted_3).dashed().opacity(0.4);
            ph.end();
        }
    }
}

fn emptyCta(app: *ViewerApp, c: *ui.Context, kind: []const u8) void {
    const box = ui.div(c).column().grow().px(22).py(28).gap(16).rounded(10).bg(theme.white(0.015)).border(st.hairline_strong).dashed();
    defer box.end();
    {
        const row = ui.div(c).row().gap(8).itemsCenter();
        defer row.end();
        const d = ui.div(c).size(6, 6).rotate(std.math.pi / 4.0).bg(st.muted_2);
        d.end();
        ui.text(c, "Nothing carved yet", .{ .size = 12, .mono = true, .line_height = 16.8, .color = st.muted, .tracking = 0.72 });
    }
    {
        var s = serifStyle(26, 33.8, st.fg);
        s.weight = .medium;
        s.tracking = -0.39;
        const wrap = ui.div(c).column().wFull().maxW(460);
        defer wrap.end();
        ui.text(c, "A recap is something you carve at the end of a stretch of work.", st.wrapped(s));
    }
    {
        var s = serifStyle(15, 24, st.fg_3);
        s.italic = true;
        const text = "Obelisk doesn't generate one for you automatically \u{2014} it waits until you ask. Run /obelisk recap this week in Claude Code, and the result will land here as the first marker on this line.";
        const code = "/obelisk recap this week";
        const at = std.mem.indexOf(u8, text, code).?;
        const spans = c.alloc().dupe(ui.Span, &.{.{
            .start = @intCast(at),
            .end = @intCast(at + code.len),
            .mono = true,
            .color = theme.accent_2,
            .background = theme.accent_soft,
        }}) catch &.{};
        const wrap = ui.div(c).column().wFull().maxW(460);
        defer wrap.end();
        ui.richText(c, text, spans, st.wrapped(s));
    }
    {
        const actions = ui.div(c).row().gap(8).pt(4);
        defer actions.end();
        ui.key(c, "empty-generate");
        const b = ui.div(c).row().h(30).px(14).itemsCenter().control();
        defer b.end();
        c.addA11y(b.index, .button, c.print("Generate {s} recap", .{kind}), "", false, true);
        ui.text(c, c.print("+Generate {s} recap", .{kind}), .{ .size = 13, .color = st.fg });
        if (b.clicked()) app.recap_generate_open = true;
    }
}

fn renderDetail(app: *ViewerApp, c: *ui.Context, s: *State) void {
    const r = s.detail orelse return kit.empty(c, "This recap could not be read.", app.recap_id.items);
    const pal = seals.palette(s.arch);
    const last = @min(r.total, card_count);
    handleKeys(c, s, last);
    if (s.card >= last) s.card = last -| 1;

    const root = ui.div(c).column().wFull().grow().clip();
    defer root.end();
    {
        const stage = ui.div(c).row().wFull().grow().px(24).py(32).justifyCenter().clip();
        defer stage.end();
        const stage_w = if (c.rects.get(stage.id())) |sr| sr.w else c.size.w - 221;
        const deck = ui.div(c).column().w(@min(cards.export_w, stage_w - 48)).hFull();
        defer deck.end();
        if (c.rects.get(deck.id())) |rect| {
            if (@abs(rect.w - s.deck.w) > 0.5 or @abs(rect.h - s.deck.h) > 0.5) {
                s.deck = .{ .w = rect.w, .h = rect.h };
                c.changed = true;
            }
        }
        const frame: cards.Frame = .{ .gpa = app.gpa, .assets = &s.assets, .w = s.deck.w, .h = s.deck.h, .arch = s.arch, .total = r.total };
        for (0..card_count) |i| {
            const active = i == s.card;
            const a = c.animate(ui_app.hashKey("recap-slot", &.{@as(u8, @intCast(i))}), 0x7265, if (active) 1 else 0, 14);
            if (!active and a < 0.004) continue;
            ui.key(c, c.print("slot-{d}", .{i}));
            const before = i < s.card;
            const slot = ui.div(c).absolute().sizeFull()
                .opacity(a)
                .offset(0, (1 - a) * (if (before) @as(f32, -12) else 24))
                .scale(if (before) 1.02 - 0.02 * a else 0.97 + 0.03 * a);
            defer slot.end();
            cards.draw(c, frame, r, i);
        }
    }
    nav(app, c, s, r, pal, last);
}

fn handleKeys(c: *ui.Context, s: *State, last: usize) void {
    if (c.focus_is_text or c.focused_text != null) return;
    if (c.shortcut(.{ .key = ui.Shortcut.left }) or c.shortcut(.{ .key = ui.Shortcut.page_up })) goTo(c, s, last, @as(isize, @intCast(s.card)) - 1);
    if (c.shortcut(.{ .key = ui.Shortcut.right }) or c.shortcut(.{ .key = ui.Shortcut.page_down }) or c.shortcut(.{ .key = ' ' })) goTo(c, s, last, @as(isize, @intCast(s.card)) + 1);
    if (c.shortcut(.{ .key = ui.Shortcut.home })) goTo(c, s, last, 0);
    if (c.shortcut(.{ .key = ui.Shortcut.end })) goTo(c, s, last, @as(isize, @intCast(last)) - 1);
    if (c.shortcut(.{ .key = 'p' })) {
        s.arch = seals.nextKey(s.arch);
        c.changed = true;
    }
}

fn goTo(c: *ui.Context, s: *State, last: usize, idx: isize) void {
    if (idx < 0 or idx >= @as(isize, @intCast(last))) return;
    s.card = @intCast(idx);
    c.changed = true;
}

fn navArrow(c: *ui.Context, key: []const u8, label: []const u8, svg: []const u8, enabled: bool) bool {
    ui.key(c, key);
    const b = ui.div(c).size(36, 36).center().rounded(18).circular().bg(st.surface).border(st.hairline_strong).control();
    defer b.end();
    const it = b.interaction();
    if (enabled and it.hovered) {
        _ = b.bg(st.surface_strong).border(st.hairline_vivid);
    }
    if (!enabled) _ = b.opacity(0.3);
    c.addA11y(b.index, .button, label, "", false, enabled);
    _ = ui.svg(c, .{ .key = key, .bytes = svg, .size = 14, .color = if (enabled and it.hovered) st.fg else st.fg_2 });
    return enabled and it.clicked;
}

fn nav(app: *ViewerApp, c: *ui.Context, s: *State, r: recap.Recap, pal: *const seals.Palette, last: usize) void {
    const frame = ui.div(c).column().wFull().h(64).bg(theme.black(0.18));
    defer frame.end();
    kit.hline(c, st.hairline);
    const bar = ui.div(c).row().wFull().grow().px(22).gap(16).itemsCenter().justifyCenter();
    defer bar.end();
    if (navArrow(c, "recap-prev", "Previous card", arrow_left, s.card > 0)) goTo(c, s, last, @as(isize, @intCast(s.card)) - 1);
    {
        const dots = ui.div(c).row().gap(8).px(4);
        defer dots.end();
        for (card_labels, 0..) |label, i| {
            ui.key(c, c.print("dot-{d}", .{i}));
            const active = i == s.card;
            const b = ui.div(c).column().px(8).py(4).gap(4).itemsCenter().rounded(4).control().hover(st.surface);
            defer b.end();
            c.addA11y(b.index, .button, label, "", active, true);
            const glyph = ui.div(c).w(if (active) 28 else 24).h(3).rounded(2).bg(if (active) pal.tc else st.muted_3);
            if (active) _ = glyph.shadow(.{ .color = pal.glow, .blur = 8, .y = 0 });
            glyph.end();
            var ls = serifStyle(11, 15.95, if (active) st.fg_2 else st.muted);
            ls.italic = true;
            ui.text(c, label, ls);
            if (b.clicked()) goTo(c, s, last, @intCast(i));
        }
    }
    if (navArrow(c, "recap-next", "Next card", arrow_right, s.card + 1 < r.total)) goTo(c, s, last, @as(isize, @intCast(s.card)) + 1);
    {
        const overlay = ui.div(c).absolute().sizeFull().row().justifyEnd().itemsCenter().pr(38);
        defer overlay.end();
        ui.key(c, "recap-export");
        const b = ui.div(c).size(32, 32).center().rounded(6).bg(st.surface).border(st.hairline_strong).control();
        defer b.end();
        const it = b.interaction();
        if (it.hovered) _ = b.bg(st.surface_strong).border(st.hairline_vivid);
        c.addA11y(b.index, .button, "Export PNG", "", false, true);
        _ = ui.svg(c, .{ .key = "recap-export-icon", .bytes = download_icon, .size = 14, .color = if (it.hovered) st.fg else st.fg_2 });
        _ = b.tooltip("Export PNG", .{});
        if (it.clicked) exportCurrent(app, c, s, r);
    }
}

fn exportCurrent(app: *ViewerApp, c: *ui.Context, s: *State, r: recap.Recap) void {
    c.changed = true;
    var name_buf: [48]u8 = undefined;
    const name = std.fmt.bufPrint(&name_buf, "obelisk-recap-{d}.png", .{s.card + 1}) catch "obelisk-recap.png";
    const chosen = nanoui.dialog.save(app.gpa, .{
        .name = name,
        .filters = &.{.{ .name = "PNG", .extensions = &.{"png"} }},
    }) catch |err| {
        app.setError("Could not open the save dialog: {s}", .{@errorName(err)});
        return;
    };
    const path = chosen orelse return;
    defer app.gpa.free(path);
    export_png.writeCard(app.gpa, &s.assets, r, s.arch, s.card, path) catch |err| {
        app.setError("Could not export the card: {s}", .{@errorName(err)});
        return;
    };
    app.setNotice("Saved {s}", .{path});
}

fn generateDialog(app: *ViewerApp, c: *ui.Context, s: *State) void {
    _ = c.leaf(.{ .absolute = true, .fixed = true, .width = .fill, .height = .fill, .layer = 10, .glass = .{ .style = .frost, .blur = 8 } }, .none, "generate-frost");
    ui.key(c, "generate-scrim");
    const scrim = ui.div(c).fixed().sizeFull().layer(10).occlude().bg(Color.hex(0x05060c).alpha(0.65));
    const outside = scrim.clicked();
    scrim.end();
    if (outside) app.recap_generate_open = false;

    const wrap = ui.div(c).fixed().sizeFull().layer(11).center().p(24);
    defer wrap.end();
    const modal_stops = c.alloc().dupe(ui.GradientStop, &.{
        .{ .at = 0, .color = Color.hex(0x141626).alpha(0.95) },
        .{ .at = 1, .color = Color.hex(0x0d0f1c).alpha(0.95) },
    }) catch &.{};
    const box = ui.div(c).column().wFull().maxW(480).rounded(12).gradientStops(modal_stops, null).border(st.hairline_strong).clip().occlude()
        .shadow(.{ .color = theme.black(0.6), .blur = 80, .y = 30 })
        .shadows(&modal_shadows);
    defer box.end();
    _ = c.leaf(.{ .absolute = true, .offset = .{ .x = 8, .y = 0 }, .width = .fill, .height = .{ .px = 1 }, .background = theme.white(0.08) }, .none, null);
    {
        const head = ui.div(c).row().wFull().px(22).pt(18).pb(12).gap(10).itemsCenter();
        defer head.end();
        kit_diamond(c);
        var t = serifStyle(17, 23.8, st.fg);
        t.weight = .medium;
        const title_box = ui.div(c).row().grow();
        ui.text(c, "Generate a new recap", t);
        title_box.end();
        ui.key(c, "generate-close");
        const x = ui.div(c).size(24, 24).center().rounded(4).control().hover(st.surface);
        defer x.end();
        const it = x.interaction();
        c.addA11y(x.index, .button, "Close", "", false, true);
        _ = ui.svg(c, .{ .key = "generate-close-icon", .bytes = close_icon, .size = 12, .color = if (it.hovered) st.fg_2 else st.muted });
        if (it.clicked) app.recap_generate_open = false;
    }
    kit.hline(c, st.hairline);
    const body = ui.div(c).column().wFull().px(22).pt(18).pb(20);
    defer body.end();
    {
        var p = serifStyle(13.5, 21.6, st.fg_2);
        p.italic = true;
        const wrap_p = ui.div(c).column().wFull().pb(14);
        defer wrap_p.end();
        ui.text(c, "Recaps are generated by Claude Code. Run the command below in your terminal \u{2014} Obelisk will pick it up automatically.", st.wrapped(p));
    }
    {
        const options = ui.div(c).column().wFull().gap(1).p(1).rounded(6).bg(st.hairline).border(st.hairline).clip();
        defer options.end();
        for (generate_labels, 0..) |label, i| {
            ui.key(c, c.print("generate-opt-{d}", .{i}));
            const active = s.gen_choice == i;
            const o = ui.div(c).row().wFull().px(14).py(10).gap(10).itemsCenter().control()
                .bg(if (active) theme.accent_soft else theme.black(0.2))
                .hover(if (active) theme.accent_soft else theme.white(0.025));
            defer o.end();
            c.addA11y(o.index, .radio_button, label, "", active, true);
            {
                const radio = ui.div(c).size(12, 12).rounded(6).circular().borderW(1.5).border(if (active) st.violet else st.muted);
                defer radio.end();
                if (active) {
                    _ = c.leaf(.{
                        .absolute = true,
                        .offset = .{ .x = 1.5, .y = 1.5 },
                        .width = .{ .px = 6 },
                        .height = .{ .px = 6 },
                        .radius = 3,
                        .corner_circular = true,
                        .background = st.violet,
                        .shadow = .{ .color = st.violet.alpha(0.35), .blur = 6, .y = 0 },
                    }, .none, null);
                }
            }
            ui.text(c, label, .{ .size = 12, .mono = true, .line_height = 16.8, .color = if (active) st.violet_2 else st.fg_2 });
            if (o.clicked()) s.gen_choice = i;
        }
    }
    kit.vspace(c, 14);
    {
        const cmd = generate_cmds[s.gen_choice];
        const block = ui.div(c).row().wFull().pl(16).pr(50).py(14).itemsCenter().rounded(6).bg(theme.black(0.4)).border(st.hairline_strong);
        defer block.end();
        {
            const code = ui.div(c).row().gap(11.5);
            defer code.end();
            const code_style: ui.TextStyle = .{ .size = 12.5, .mono = true, .line_height = 17.5, .color = st.fg, .tracking = 0.0625 };
            var prompt = code_style;
            prompt.color = st.violet_2;
            ui.text(c, "$", prompt);
            ui.text(c, cmd, code_style);
        }
        const copied = c.time - s.copied_at < 1.6;
        if (copied) c.changed = true;
        const overlay = ui.div(c).absolute().offset(41, 0).wFull().hFull().row().justifyEnd().itemsCenter();
        defer overlay.end();
        ui.key(c, "generate-copy");
        const b = ui.div(c).size(32, 32).center().rounded(5).control()
            .bg(if (copied) theme.accent_soft else theme.clear)
            .hover(if (copied) theme.accent_soft else st.surface);
        defer b.end();
        const it = b.interaction();
        c.addA11y(b.index, .button, "Copy command", cmd, false, true);
        _ = ui.svg(c, .{
            .key = if (copied) "generate-check" else "generate-copy-icon",
            .bytes = if (copied) check_icon else copy_icon,
            .size = 14,
            .color = if (copied) st.violet_2 else if (it.hovered) st.fg else st.muted,
        });
        if (it.clicked) {
            c.clipboard.write(c.clipboard.ctx, cmd);
            s.copied_at = c.time;
            c.changed = true;
        }
    }
    kit.vspace(c, 14);
    var hint: ui.TextStyle = .{ .size = 10.5, .mono = true, .line_height = 15.75, .color = st.muted, .tracking = 0.21, .wrap = true };
    hint.wrap = true;
    ui.text(c, "Generation takes ~30s. New recaps appear in this list automatically.", hint);
}

const modal_shadows = [_]ui.Shadow{
    .{ .color = theme.black(0.4), .blur = 32, .y = 12 },
};

fn kit_diamond(c: *ui.Context) void {
    st.diamond(c, st.violet, st.violet.alpha(0.35), 8);
}
