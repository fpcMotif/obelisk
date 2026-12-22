// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const store = @import("store");
const theme = @import("theme.zig");
const kit = @import("kit.zig");
const format = @import("format.zig");
const ui_app = @import("ui_app.zig");
const ui = nanoui.ui;
const types = store.types;
const ViewerApp = ui_app.ViewerApp;

const row_h: f32 = 72;
const banner_h: f32 = 56;
const head_h: f32 = 28;
const quiet_h: f32 = 64;
const collapse_h: f32 = 40;
const overscan: f32 = 8 * row_h;

const Kind = enum { normal, banner, head, quiet, collapse };
const Item = struct { kind: Kind, index: u32 = 0, top: f32, h: f32 };

const Layout = struct {
    normal: u32,
    quiet: u32,
    open: bool,

    fn count(l: Layout) u32 {
        if (l.quiet == 0) return l.normal;
        return l.normal + 1 + if (l.open) l.quiet + 2 else 0;
    }

    fn at(l: Layout, i: u32) Item {
        if (i < l.normal) return .{ .kind = .normal, .index = i, .top = f(i) * row_h, .h = row_h };
        const base = f(l.normal) * row_h;
        const k = i - l.normal;
        if (k == 0) return .{ .kind = .banner, .top = base, .h = banner_h };
        if (k == 1) return .{ .kind = .head, .top = base + banner_h, .h = head_h };
        const quiet_top = base + banner_h + head_h;
        if (k - 2 < l.quiet) return .{ .kind = .quiet, .index = k - 2, .top = quiet_top + f(k - 2) * quiet_h, .h = quiet_h };
        return .{ .kind = .collapse, .top = quiet_top + f(l.quiet) * quiet_h, .h = collapse_h };
    }

    fn height(l: Layout) f32 {
        const n = l.count();
        if (n == 0) return 0;
        const last = l.at(n - 1);
        return last.top + last.h;
    }

    fn firstAt(l: Layout, y: f32) u32 {
        var lo: u32 = 0;
        var hi: u32 = l.count();
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            const item = l.at(mid);
            if (item.top + item.h <= y) lo = mid + 1 else hi = mid;
        }
        return lo;
    }
};

fn f(v: u32) f32 {
    return @floatFromInt(v);
}

pub fn render(app: *ViewerApp, c: *ui.Context) void {
    const layout: Layout = .{ .normal = app.normal_total, .quiet = app.quiet_total, .open = app.show_quiet };
    const total = layout.count();
    if (total == 0) {
        if (app.applied_query.items.len == 0 and app.total_indexed_sessions == 0) return onboarding(app, c);
        const hint: []const u8 = if (app.applied_query.items.len > 0) "Try a different search term." else "Press / to search.";
        return kit.empty(c, "No sessions here.", hint);
    }

    const id = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, "sessions-scroll");
    defer ui.end(c);
    if (app.sessions_scroll_reset) {
        app.sessions_scroll_reset = false;
        ui.setScrollOffset(c, id, .y, 0);
    }
    const view_h = if (c.rects.get(id)) |r| r.h else c.size.h;
    const content_h = layout.height();
    const offset = std.math.clamp(ui.scrollOffset(c, id, .y), 0, @max(0, content_h - view_h));
    const gutter: f32 = if (content_h > view_h) 8 else 0;

    const inner = ui.div(c).column().wFull().pr(gutter);
    defer inner.end();

    const now = format.nowMs();
    const first = layout.firstAt(@max(0, offset - overscan));
    var i = first;
    if (first < total) kit.vspace(c, layout.at(first).top);
    var bottom: f32 = if (first < total) layout.at(first).top else 0;
    while (i < total) : (i += 1) {
        const item = layout.at(i);
        if (item.top > offset + view_h + overscan) break;
        bottom = item.top + item.h;
        switch (item.kind) {
            .normal => sessionRow(app, c, item, false, now),
            .quiet => sessionRow(app, c, item, true, now),
            .banner => foldBanner(app, c),
            .head => {
                const head = ui.div(c).column().wFull().h(head_h).bg(theme.black(0.1));
                defer head.end();
                const inside = ui.div(c).row().wFull().grow().px(22).itemsCenter();
                ui.textf(c, .{ .size = 10, .mono = true, .tracking = 0.6, .color = theme.muted }, "{d} SESSIONS · UNTITLED", .{app.quiet_total});
                inside.end();
                kit.hline(c, theme.hairline);
            },
            .collapse => {
                ui.key(c, "quiet-collapse");
                const b = ui.div(c).row().wFull().h(collapse_h).px(22).itemsCenter().control().bg(theme.black(0.2)).hover(theme.black(0.3));
                defer b.end();
                ui.text(c, "Collapse", .{ .size = 11, .mono = true, .color = theme.muted });
                if (b.clicked()) app.show_quiet = false;
            },
        }
    }
    if (content_h > bottom) kit.vspace(c, content_h - bottom);
}

fn ageBar(c: *ui.Context, started_at: ?[]const u8, now: i64) void {
    const created = if (started_at) |s| format.parseIso(s) orelse 0 else 0;
    const days = @as(f64, @floatFromInt(@max(0, now - created))) / @as(f64, @floatFromInt(format.day_ms));
    const share = @min(1, @log(1 + days) / @log(366.0));
    const h: f32 = @floatCast(@max(4, @round(share * 36)));
    const color: theme.Color = if (days < 7) .hex(0xa855f7) else if (days < 30) .hex(0x6366f1) else if (days < 90) .hex(0x64748b) else .hex(0x475569);
    _ = c.leaf(.{
        .absolute = true,
        .offset = .{ .x = 0, .y = row_h - 1 - h },
        .width = .{ .px = 3 },
        .height = .{ .px = h },
        .radius = 1.5,
        .background = color,
        .shadow = if (days < 7) .{ .color = color, .blur = 4, .y = 0 } else null,
    }, .none, "age");
}

fn sessionRow(app: *ViewerApp, c: *ui.Context, item: Item, quiet: bool, now: i64) void {
    const session = app.catalogueRow(quiet, item.index) orelse {
        kit.vspace(c, item.h);
        return;
    };
    ui.key(c, c.print("session:{s}", .{session.id}));
    const outer = ui.div(c).column().wFull().h(item.h).control().bg(theme.clear).hover(theme.white(0.025));
    defer outer.end();
    const title = ui_app.compactSingleLine(c.alloc(), ui_app.nonEmpty(session.title) orelse "(untitled)", 512);
    c.addA11y(outer.index, .button, title, "", false, true);
    if (outer.clicked()) app.openSession(c, session.id);
    if (!quiet) ageBar(c, session.started_at, now);

    {
        const row = ui.div(c).row().wFull().grow().pt(if (quiet) 8 else 12).pl(if (quiet) 18 else 16).pr(if (quiet) 22 else 16).gap(12);
        defer row.end();
        {
            const body = ui.div(c).column().grow().gap(4).clip();
            defer body.end();
            ui.richText(c, title, kit.highlighted(c, title, app.applied_query.items), .{
                .size = if (quiet) 13 else 14,
                .weight = if (quiet) .regular else .medium,
                .italic = quiet,
                .line_height = 19,
                .color = if (quiet) theme.muted else theme.fg,
                .truncate = .ellipsis,
            });
            const meta = ui.div(c).row().wFull().gap(8).itemsCenter().clip();
            defer meta.end();
            if (app.selected_project.items.len == 0) {
                ui.text(c, app.projectLabel(session.project orelse ""), .{
                    .size = 11,
                    .mono = true,
                    .weight = .medium,
                    .color = if (quiet) theme.muted else theme.fg_2,
                });
                kit.dot(c, 2, theme.muted_2);
            }
            ui.textf(c, .{ .size = 11, .mono = true, .color = theme.muted }, "{d} msg", .{session.message_count});
            if (ui_app.nonEmpty(session.fts_snippet)) |snippet| {
                kit.dot(c, 2, theme.muted_2);
                ui.text(c, ui_app.compactSingleLine(c.alloc(), snippet, 200), .{ .size = 11, .color = theme.muted, .truncate = .ellipsis });
            }
        }
        const stamp = ui_app.nonEmpty(session.ended_at) orelse ui_app.nonEmpty(session.started_at);
        const when = ui.div(c).row().pt(2);
        defer when.end();
        ui.text(c, if (stamp) |s| format.listTime(c.alloc(), format.parseIso(s) orelse 0, now) else "", .{
            .size = 11,
            .mono = true,
            .tabular = true,
            .color = theme.fg_2,
        });
    }
    kit.hline(c, theme.hairline);
}

fn foldBanner(app: *ViewerApp, c: *ui.Context) void {
    ui.key(c, "quiet-fold");
    const outer = ui.div(c).column().wFull().h(banner_h).control().bg(theme.white(if (app.show_quiet) 0.02 else 0.015)).hover(theme.white(0.03));
    defer outer.end();
    const it = outer.interaction();
    c.addA11y(outer.index, .button, "Quiet sessions", "", app.show_quiet, true);
    kit.hline(c, theme.hairline);
    {
        const row = ui.div(c).row().wFull().grow().px(22).gap(12).itemsCenter();
        defer row.end();
        kit.icon(c, if (app.show_quiet) .chevron_down else .chevron, 10, if (app.show_quiet) theme.accent_2 else theme.muted);
        const count = c.print("{d}", .{app.quiet_total});
        const text = c.print("{s} quiet sessions hidden — untitled, likely tests or incomplete runs.", .{count});
        const box = ui.div(c).row().grow().clip();
        const spans = c.alloc().dupe(ui.Span, &.{.{ .start = 0, .end = @intCast(count.len), .mono = true, .weight = .medium, .color = theme.fg_2 }}) catch &.{};
        ui.richText(c, text, spans, .{ .size = 12.5, .color = if (it.hovered) theme.fg_2 else theme.muted, .truncate = .ellipsis });
        box.end();
        if (!app.show_quiet) {
            const link = ui.div(c).column();
            defer link.end();
            ui.text(c, "Show all", .{ .size = 11.5, .color = if (it.hovered) theme.accent else theme.accent_2 });
            kit.hline(c, if (it.hovered) theme.accent else theme.accent.alpha(0.4));
        }
    }
    kit.hline(c, theme.hairline);
    if (it.clicked) {
        app.show_quiet = !app.show_quiet;
        c.changed = true;
    }
}

fn onboarding(app: *ViewerApp, c: *ui.Context) void {
    const wrap = ui.div(c).column().wFull().grow().center();
    defer wrap.end();
    const box = ui.div(c).column().w(520).p(40).gap(16);
    defer box.end();
    {
        const eyebrow = ui.div(c).row().gap(8).itemsCenter();
        defer eyebrow.end();
        const diamond = ui.div(c).size(6, 6).rotate(std.math.pi / 4.0).bg(theme.accent).shadow(.{ .color = theme.accent.alpha(0.4), .blur = 6, .y = 0 });
        diamond.end();
        kit.mono(c, if (app.db_missing) "No Obelisk SQLite database found yet" else "No sessions indexed yet", 11, theme.muted);
    }
    ui.text(c, "Obelisk reads your coding agents' session history.", .{ .size = 22, .weight = .medium, .serif = true, .wrap = true, .line_height = 27, .color = theme.fg });
    ui.textf(c, .{ .size = 14, .serif = true, .italic = true, .wrap = true, .line_height = 22, .color = theme.fg_2 }, "Nothing is indexed at {s}. Build the index from Settings, or run obelisk --build in a terminal.", .{app.paths.db_path});
    {
        const actions = ui.div(c).row().gap(8).pt(6);
        defer actions.end();
        if (kit.button(c, "onboarding-settings", "Open Settings", .primary, 32)) app.openScope(c, .settings);
    }
}

test "session layout places every row kind and finds rows by offset" {
    const closed: Layout = .{ .normal = 3, .quiet = 2, .open = false };
    try std.testing.expectEqual(@as(u32, 4), closed.count());
    try std.testing.expectEqual(Kind.banner, closed.at(3).kind);
    try std.testing.expectEqual(@as(f32, 3 * 72 + 56), closed.height());

    const open: Layout = .{ .normal = 3, .quiet = 2, .open = true };
    try std.testing.expectEqual(@as(u32, 8), open.count());
    try std.testing.expectEqual(Kind.head, open.at(4).kind);
    try std.testing.expectEqual(Kind.quiet, open.at(5).kind);
    try std.testing.expectEqual(@as(u32, 1), open.at(6).index);
    try std.testing.expectEqual(Kind.collapse, open.at(7).kind);
    try std.testing.expectEqual(@as(f32, 3 * 72 + 56 + 28 + 2 * 64 + 40), open.height());
    var i: u32 = 0;
    while (i < open.count()) : (i += 1) {
        try std.testing.expectEqual(i, open.firstAt(open.at(i).top));
    }
}
