// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const store = @import("store");
const theme = @import("theme.zig");
const kit = @import("kit.zig");
const format = @import("format.zig");
const ui_app = @import("ui_app.zig");
const markdown_view = @import("markdown_view.zig");
const ui = nanoui.ui;
const types = store.types;
const ViewerApp = ui_app.ViewerApp;

const row_min_h: f32 = 88;
const actions_w: f32 = 79;
const detail_max_w: f32 = 720;

pub const Anchor = struct {
    path: []const u8,
    line: ?i64 = null,
};

const Cache = struct {
    key: u64,
    doc: markdown_view.Doc,
    anchors: []const Anchor,
};

pub const State = struct {
    cursor: std.ArrayList(u8) = .empty,
    show_source: bool = false,
    prov_open: bool = false,
    shown_id: std.ArrayList(u8) = .empty,
    cache: ?Cache = null,
    inner_id: u64 = 0,

    pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
        self.cursor.deinit(gpa);
        self.shown_id.deinit(gpa);
        if (self.cache) |*cache| cache.doc.deinit();
        self.cache = null;
    }

    fn setCursor(self: *State, gpa: std.mem.Allocator, id: []const u8) void {
        if (std.mem.eql(u8, self.cursor.items, id)) return;
        self.cursor.clearRetainingCapacity();
        self.cursor.appendSlice(gpa, id) catch {};
    }

    fn syncDetail(self: *State, gpa: std.mem.Allocator, id: []const u8) void {
        if (std.mem.eql(u8, self.shown_id.items, id)) return;
        self.shown_id.clearRetainingCapacity();
        self.shown_id.appendSlice(gpa, id) catch {};
        self.show_source = false;
    }
};

pub fn render(app: *ViewerApp, c: *ui.Context) void {
    if (app.route == .memory_detail) return detail(app, c);
    list(app, c);
}

pub fn createdMs(m: types.MemoryRecord) i64 {
    if (ui_app.nonEmpty(m.created_at)) |s| if (format.parseIso(s)) |ms| return ms;
    if (ui_app.nonEmpty(m.updated_at)) |s| if (format.parseIso(s)) |ms| return ms;
    return 0;
}

pub fn relativePath(path: []const u8, project: ?[]const u8, scratch: std.mem.Allocator) []const u8 {
    const p = project orelse return path;
    if (p.len == 0) return path;
    const stem = if (p[0] == '-') p[1..] else p;
    const dir = scratch.alloc(u8, stem.len + 1) catch return path;
    dir[0] = '/';
    for (stem, 0..) |ch, i| dir[i + 1] = if (ch == '-') '/' else ch;
    if (std.mem.startsWith(u8, path, dir)) {
        const cut = dir.len + 1;
        return if (cut >= path.len) "" else path[cut..];
    }
    return lastSegments(path, 3);
}

pub fn lastSegments(path: []const u8, n: usize) []const u8 {
    var seen: usize = 0;
    var i = path.len;
    while (i > 0) {
        i -= 1;
        if (path[i] == '/') {
            seen += 1;
            if (seen == n) return path[i + 1 ..];
        }
    }
    return path;
}

pub fn parseAnchors(a: std.mem.Allocator, json: ?[]const u8) []const Anchor {
    const text = ui_app.nonEmpty(json) orelse return &.{};
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch return &.{};
    if (root != .array) return &.{};
    var out: std.ArrayList(Anchor) = .empty;
    for (root.array.items) |item| {
        if (item != .object) continue;
        const path_v = item.object.get("path") orelse continue;
        if (path_v != .string or path_v.string.len == 0) continue;
        var line: ?i64 = null;
        if (item.object.get("line")) |lv| switch (lv) {
            .integer => |n| if (n > 0) {
                line = n;
            },
            .float => |f| if (f >= 1 and f < 1e12) {
                line = @intFromFloat(f);
            },
            .string => |s| line = std.fmt.parseInt(i64, s, 10) catch null,
            else => {},
        };
        out.append(a, .{ .path = path_v.string, .line = line }) catch break;
    }
    return out.items;
}

pub fn rangeLabel(a: std.mem.Allocator, start: []const u8, end: ?[]const u8) []const u8 {
    return std.fmt.allocPrint(a, "{s}…→ {s}…", .{ ui_app.utf8Prefix(start, 8), ui_app.utf8Prefix(end orelse "", 8) }) catch "";
}

fn moveCursor(app: *ViewerApp, direction: i32) void {
    const st = &app.memory_view;
    const items = app.memories;
    if (items.len == 0) return;
    var next: usize = 0;
    for (items, 0..) |m, i| {
        if (std.mem.eql(u8, m.id, st.cursor.items)) {
            const cur: i64 = @intCast(i);
            next = @intCast(std.math.clamp(cur + direction, 0, @as(i64, @intCast(items.len - 1))));
            break;
        }
    }
    st.setCursor(app.gpa, items[next].id);
}

fn listKeys(app: *ViewerApp, c: *ui.Context) bool {
    if (c.focus_is_text or c.focused_text != null) return false;
    if (c.input.cmd or c.input.ctrl or c.input.alt) return false;
    var moved = false;
    if (c.input.key) |k| switch (k) {
        .down => {
            moveCursor(app, 1);
            moved = true;
        },
        .up => {
            moveCursor(app, -1);
            moved = true;
        },
        .enter => if (app.memory_view.cursor.items.len > 0) {
            for (app.memories) |m| if (std.mem.eql(u8, m.id, app.memory_view.cursor.items)) {
                app.openMemory(c, m.id);
                break;
            };
        },
        .escape => if (app.applied_query.items.len > 0) {
            app.clearQuery();
            c.changed = true;
        },
        else => {},
    };
    if (c.input.chars.len == 1) switch (c.input.chars[0]) {
        'j' => {
            moveCursor(app, 1);
            moved = true;
        },
        'k' => {
            moveCursor(app, -1);
            moved = true;
        },
        else => {},
    };
    if (moved) c.changed = true;
    return moved;
}

fn list(app: *ViewerApp, c: *ui.Context) void {
    const moved = listKeys(app, c);
    if (app.memories.len == 0) {
        const title: []const u8 = if (app.show_archived) "No memories archived here." else "No memories here.";
        const hint: []const u8 = if (app.applied_query.items.len > 0) "Try a different search term." else "Press / to search.";
        return kit.empty(c, title, hint);
    }
    const scroll_id = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, "memory-scroll");
    defer ui.end(c);
    const view_h = if (c.rects.get(scroll_id)) |r| r.h else c.size.h;
    const content_h = if (c.rects.get(app.memory_view.inner_id)) |r| r.h else 0;
    const gutter: f32 = if (content_h > view_h) 8 else 0;
    const inner = ui.div(c).column().wFull().pr(gutter);
    defer inner.end();
    app.memory_view.inner_id = inner.id();

    const now = format.nowMs();
    const query = app.applied_query.items;
    const show_prefix = app.selected_project.items.len == 0;
    for (app.memories, 0..) |m, i| {
        const is_cursor = std.mem.eql(u8, m.id, app.memory_view.cursor.items);
        const row_id = memoryRow(app, c, m, is_cursor, show_prefix, query, now, i + 1 == app.memories.len);
        if (is_cursor and moved) ensureVisible(c, scroll_id, row_id);
    }
}

fn ensureVisible(c: *ui.Context, scroll_id: u64, row_id: u64) void {
    const wrap = c.rects.get(scroll_id) orelse return;
    const row = c.rects.get(row_id) orelse return;
    const offset = ui.scrollOffset(c, scroll_id, .y);
    if (row.y < wrap.y + 30) {
        ui.setScrollOffset(c, scroll_id, .y, offset - (wrap.y + 30 - row.y));
    } else if (row.y + row.h > wrap.y + wrap.h - 10) {
        ui.setScrollOffset(c, scroll_id, .y, offset + (row.y + row.h - (wrap.y + wrap.h) + 10));
    }
}

fn memoryRow(app: *ViewerApp, c: *ui.Context, m: types.MemoryRecord, is_cursor: bool, show_prefix: bool, query: []const u8, now: i64, last: bool) u64 {
    const archived = m.deleted_at != null;
    ui.key(c, c.print("memory:{s}", .{m.id}));
    const outer = ui.div(c).column().wFull().control().bg(if (is_cursor) theme.surface else theme.clear).hover(if (is_cursor) theme.surface else theme.white(0.025));
    defer outer.end();
    const name = ui_app.memoryFileName(m);
    c.addA11y(outer.index, .button, name, "", is_cursor, true);
    if (outer.clicked()) {
        app.memory_view.setCursor(app.gpa, m.id);
        app.openMemory(c, m.id);
    }
    if (is_cursor) {
        _ = c.leaf(.{ .absolute = true, .offset = .{ .x = 0, .y = 0 }, .width = .{ .px = 2 }, .height = .fill, .background = theme.muted }, .none, "cursor-bar");
    }
    {
        const row = ui.div(c).row().wFull().pl(14).pr(16).pt(14).pb(14).gap(12);
        defer row.end();
        _ = c.leaf(.{ .width = .{ .px = 22 }, .height = .{ .px = row_min_h - 1 - 28 } }, .none, null);
        {
            const body = ui.div(c).column().grow().gap(6).clip();
            defer body.end();
            {
                const path_row = ui.div(c).row().wFull().gap(6).itemsCenter().clip();
                defer path_row.end();
                if (archived) {
                    const glyph = ui.div(c).size(14, 14).center();
                    defer glyph.end();
                    kit.dot(c, 5, theme.muted_2);
                }
                if (show_prefix) {
                    ui.text(c, app.projectLabel(m.project orelse ""), .{ .size = 14, .mono = true, .color = theme.muted, .line_height = 19.6 });
                    const sep = ui.div(c).row().px(2);
                    defer sep.end();
                    ui.text(c, "/", .{ .size = 14, .mono = true, .color = theme.muted_2, .line_height = 19.6 });
                }
                const fill = ui.div(c).row().grow().clip();
                defer fill.end();
                ui.richText(c, name, kit.highlighted(c, name, query), .{
                    .size = 14,
                    .mono = true,
                    .weight = .medium,
                    .color = if (archived) theme.muted else theme.fg,
                    .line_height = 19.6,
                    .truncate = .ellipsis,
                });
            }
            ui.richText(c, m.summary, kit.highlighted(c, m.summary, query), .{
                .size = 13,
                .color = if (archived) theme.muted else theme.fg_2,
                .line_height = 19.5,
                .wrap = true,
                .max_lines = 2,
            });
        }
        {
            const right = ui.div(c).column().w(actions_w).itemsEnd().pt(1);
            defer right.end();
            const ms = createdMs(m);
            ui.text(c, if (ms > 0) format.listTime(c.alloc(), ms, now) else "", .{ .size = 10.5, .mono = true, .tabular = true, .tracking = 0.21, .color = theme.muted });
        }
    }
    if (!last) kit.hline(c, theme.hairline);
    return outer.id();
}

fn cacheFor(app: *ViewerApp, m: types.MemoryRecord) *const Cache {
    const st = &app.memory_view;
    var h = std.hash.Wyhash.init(0x6d656d6f);
    h.update(m.id);
    h.update(std.mem.asBytes(&m.body.len));
    h.update(std.mem.asBytes(&app.data_version));
    const key = h.final();
    if (st.cache) |*existing| {
        if (existing.key == key) return existing;
        existing.doc.deinit();
        st.cache = null;
    }
    var doc = markdown_view.parseDoc(app.gpa, m.body);
    const anchors = parseAnchors(doc.arena.allocator(), m.anchors);
    st.cache = .{ .key = key, .doc = doc, .anchors = anchors };
    return &st.cache.?;
}

fn detail(app: *ViewerApp, c: *ui.Context) void {
    const m = app.selected_memory orelse {
        kit.empty(c, "Memory not found.", "");
        return;
    };
    const st = &app.memory_view;
    st.syncDetail(app.gpa, m.id);

    if (c.focus_is_text == false and c.focused_text == null and !c.input.cmd and !c.input.ctrl and !c.input.alt) {
        if (c.input.key) |k| if (k == .escape) app.go(c, .memory);
    }

    const scroll_id = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, "memory-detail-scroll");
    defer ui.end(c);
    const vw = if (c.rects.get(scroll_id)) |r| r.w else c.size.w - 220;
    const col_w = @max(280, @min(detail_max_w, vw - 8) - 64);
    const outer = ui.div(c).row().wFull().pr(8).justifyCenter();
    defer outer.end();
    const page = ui.div(c).column().w(col_w).pt(32).pb(60);
    defer page.end();

    const now = format.nowMs();
    const a = c.alloc();
    const created = createdMs(m);
    header(app, c, m, col_w, created, now);

    kit.vspace(c, 28);
    const body_present = m.body.len > 0;
    {
        const bar = ui.div(c).row().wFull().h(22).gap(10).itemsCenter();
        defer bar.end();
        {
            const label = ui.div(c).row().grow();
            defer label.end();
            ui.text(c, "Body", .{ .size = 10.5, .weight = .medium, .tracking = 0.42, .color = theme.muted });
        }
        sourceToggle(c, st, body_present);
    }
    if (!body_present) {
        kit.vspace(c, 12);
        const box = ui.div(c).column().wFull().p(20).center().rounded(6).border(theme.hairline).dashed();
        defer box.end();
        ui.text(c, "File not found or empty.", .{ .size = 14, .italic = true, .color = theme.muted });
        kit.vspace(c, 8);
    } else if (st.show_source) {
        kit.vspace(c, 12);
        const box = ui.div(c).column().wFull().px(16).py(14).rounded(6).bg(theme.black(0.3)).border(theme.hairline);
        defer box.end();
        ui.text(c, m.body, .{ .size = 12, .mono = true, .color = theme.fg_2, .line_height = 18.6, .wrap = true });
        kit.vspace(c, 8);
    } else {
        const cache = cacheFor(app, m);
        markdown_view.renderDoc(c, &cache.doc, .{ .variant = .body, .key = "memory-body", .margin_before = 12, .margin_after = 8 });
    }

    const anchors = (cacheFor(app, m)).anchors;
    if (anchors.len > 0) {
        kit.vspace(c, 32);
        {
            const head = ui.div(c).row().wFull().gap(10).itemsCenter();
            defer head.end();
            ui.text(c, "Anchors", .{ .size = 10.5, .weight = .medium, .tracking = 0.42, .color = theme.muted });
            ui.textf(c, .{ .size = 10.5, .mono = true, .weight = .medium, .tracking = 0.42, .color = theme.fg_2 }, "{d}", .{anchors.len});
            const rule = ui.div(c).column().grow();
            defer rule.end();
            kit.hline(c, theme.hairline);
        }
        kit.vspace(c, 14);
        const list_box = ui.div(c).column().wFull().gap(4);
        defer list_box.end();
        for (anchors, 0..) |anchor, i| anchorRow(c, anchor, i);
    }

    kit.vspace(c, 32);
    provenance(app, c, m, created, a);

    kit.vspace(c, 32);
    {
        const actions = ui.div(c).row().wFull().justifyEnd().gap(8);
        defer actions.end();
        if (backButton(c)) app.go(c, .memory);
    }
}

fn header(app: *ViewerApp, c: *ui.Context, m: types.MemoryRecord, col_w: f32, created: i64, now: i64) void {
    const archived = m.deleted_at != null;
    {
        const eyebrow = ui.div(c).row().wFull().h(15.4).gap(6).itemsCenter();
        defer eyebrow.end();
        kit.icon(c, .folder_small, 13, theme.muted);
        ui.text(c, app.projectLabel(m.project orelse ""), .{ .size = 11, .weight = .medium, .color = theme.fg_2 });
        if (archived) {
            ui.spacer(c);
            kit.glowDot(c, 6, theme.accent, 6);
            ui.text(c, "archived", .{ .size = 11, .color = theme.accent_2 });
        }
    }
    kit.vspace(c, 14);
    const scratch = c.alloc();
    const rel = relativePath(m.path orelse "", m.project, scratch);
    ui.text(c, rel, .{ .size = 17, .mono = true, .weight = .medium, .color = theme.fg, .line_height = 25.5, .wrap = true });
    kit.vspace(c, 16);
    ui.text(c, m.summary, .{ .size = 14, .color = theme.fg_2, .line_height = 22.4, .wrap = true });
    kit.vspace(c, 16);
    _ = col_w;
    {
        const meta = ui.div(c).row().wFull().h(16.8).gap(8).itemsCenter();
        defer meta.end();
        if (ui_app.nonEmpty(m.session_id)) |sid| {
            const title = ui_app.nonEmpty(m.session_title) orelse ui_app.utf8Prefix(sid, 8);
            sessionLink(app, c, sid, title);
            kit.dot(c, 2, theme.muted_2);
        }
        ui.text(c, if (created > 0) format.relative(c.alloc(), created, now) else "", .{ .size = 12, .mono = true, .tabular = true, .color = theme.muted });
        if (ui_app.nonEmpty(m.message_start)) |start| {
            kit.dot(c, 2, theme.muted_2);
            ui.text(c, rangeLabel(c.alloc(), start, m.message_end), .{ .size = 11, .mono = true, .tabular = true, .color = theme.muted });
        }
    }
    kit.vspace(c, 16);
    kit.hline(c, theme.hairline);
}

fn sessionLink(app: *ViewerApp, c: *ui.Context, sid: []const u8, title: []const u8) void {
    ui.key(c, "memory-session-link");
    const link = ui.div(c).row().h(20.8).px(5).gap(5).itemsCenter().rounded(3).control().bg(theme.clear).hover(theme.accent_soft);
    defer link.end();
    const label = ui_app.compactSingleLine(c.alloc(), title, 200);
    c.addA11y(link.index, .link, label, "Open source session", false, true);
    kit.icon(c, .sessions, 11, theme.accent_2);
    {
        const col = ui.div(c).column();
        defer col.end();
        ui.text(c, label, .{ .size = 12, .mono = true, .color = theme.accent_2, .line_height = 16.8 });
        _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .offset = .{ .x = 0, .y = -3 }, .background = theme.accent_soft }, .none, null);
    }
    if (link.clicked()) app.openSession(c, sid);
}

fn sourceToggle(c: *ui.Context, st: *State, enabled: bool) void {
    ui.key(c, "memory-source-toggle");
    const on = st.show_source;
    const b = ui.div(c).row().h(22).px(8).itemsCenter().rounded(4).control()
        .bg(if (on) theme.accent_soft else theme.surface)
        .hover(if (on) theme.accent_soft else theme.surface_strong)
        .border(if (on) theme.accent_soft else theme.hairline_strong)
        .opacity(if (enabled) 1 else 0.4);
    defer b.end();
    const it = b.interaction();
    const label: []const u8 = if (on) "Show rendered" else "Show source";
    c.addA11y(b.index, .button, label, "", on, enabled);
    ui.text(c, label, .{ .size = 12, .color = if (on) theme.accent_2 else if (it.hovered) theme.fg_2 else theme.muted });
    if (it.clicked and enabled) {
        st.show_source = !on;
        c.changed = true;
    }
}

fn anchorRow(c: *ui.Context, anchor: Anchor, index: usize) void {
    ui.key(c, c.print("anchor:{d}", .{index}));
    const row = ui.div(c).row().wFull().px(10).py(6).gap(8).itemsCenter().rounded(4).bg(theme.clear).hover(theme.surface_strong);
    defer row.end();
    const it = row.interaction();
    kit.icon(c, .file, 12, if (it.hovered) theme.accent_2 else theme.muted);
    kit.fillText(c, anchor.path, .{ .size = 12, .mono = true, .color = if (it.hovered) theme.fg else theme.fg_2, .line_height = 16.8 });
    if (anchor.line) |n| ui.textf(c, .{ .size = 11, .mono = true, .tabular = true, .color = theme.muted }, ":{d}", .{n});
}

fn provenance(app: *ViewerApp, c: *ui.Context, m: types.MemoryRecord, created: i64, a: std.mem.Allocator) void {
    _ = created;
    const st = &app.memory_view;
    {
        ui.key(c, "memory-provenance-toggle");
        const head = ui.div(c).row().wFull().gap(8).itemsCenter().control();
        defer head.end();
        const it = head.interaction();
        c.addA11y(head.index, .button, "Provenance", "", st.prov_open, true);
        kit.icon(c, if (st.prov_open) .chevron_down else .chevron, 9, if (st.prov_open) theme.accent_2 else if (it.hovered) theme.fg_2 else theme.muted);
        ui.text(c, "Provenance", .{ .size = 10.5, .weight = .medium, .tracking = 0.42, .color = if (it.hovered) theme.fg_2 else theme.muted });
        const rule = ui.div(c).column().grow();
        defer rule.end();
        kit.hline(c, theme.hairline);
        if (it.clicked) {
            st.prov_open = !st.prov_open;
            c.changed = true;
        }
    }
    if (!st.prov_open) return;
    kit.vspace(c, 12);
    const box = ui.div(c).column().wFull().gap(6);
    defer box.end();
    provRow(c, "id", m.id);
    provRow(c, "updated_at", if (m.updated_at.len > 0) m.updated_at else "—");
    provRow(c, "created_at", ui_app.nonEmpty(m.created_at) orelse "—");
    provRow(c, "deleted_at", ui_app.nonEmpty(m.deleted_at) orelse "—");
    provRow(c, "deleted_reason", ui_app.nonEmpty(m.deleted_reason) orelse "—");
    provRow(c, "content_hash", ui_app.nonEmpty(m.content_hash) orelse "—");
    provRow(c, "body source", m.body_source.label());
    provRow(c, "path", ui_app.nonEmpty(m.path) orelse "—");
    provRow(c, "session", ui_app.nonEmpty(m.session_id) orelse "—");
    _ = a;
}

fn provRow(c: *ui.Context, key: []const u8, value: []const u8) void {
    const row = ui.div(c).row().wFull().gap(12);
    defer row.end();
    {
        const k = ui.div(c).row().w(110);
        defer k.end();
        ui.text(c, key, .{ .size = 11, .mono = true, .color = theme.muted, .line_height = 16.5 });
    }
    const v = ui.div(c).row().grow();
    defer v.end();
    ui.text(c, value, .{ .size = 11, .mono = true, .color = theme.fg_2, .line_height = 16.5, .wrap = true });
}

fn backButton(c: *ui.Context) bool {
    ui.key(c, "memory-back");
    const b = ui.div(c).row().h(30).px(14).gap(8).itemsCenter().rounded(6).control().bg(theme.surface).hover(theme.surface_strong).border(theme.hairline_strong);
    defer b.end();
    const it = b.interaction();
    c.addA11y(b.index, .button, "Back", "", false, true);
    ui.text(c, "Back", .{ .size = 13, .weight = .medium, .color = if (it.hovered) theme.fg else theme.fg_2 });
    {
        const kbd = ui.div(c).row().px(4).itemsCenter().rounded(3).border(theme.hairline);
        defer kbd.end();
        ui.text(c, "Esc", .{ .size = 10, .mono = true, .color = theme.muted, .line_height = 14 });
    }
    if (it.clicked) c.changed = true;
    return it.clicked;
}

test "relative path follows the original's project-dir stripping" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(
        ".obelisk/memories/backend-invariants.md",
        relativePath("/Users/dev/devv/freight-tracker/.obelisk/memories/backend-invariants.md", "-Users-dev-devv-freight-tracker", a),
    );
    try std.testing.expectEqualStrings("docs/adr/0005-x.md", relativePath("/Users/dev/nix-config/docs/adr/0005-x.md", "-Users-dev-nix-config", a));
    try std.testing.expectEqualStrings("src/a.md", relativePath("/Users/me/proj/src/a.md", "-Users-me-proj", a));
    try std.testing.expectEqualStrings("/x/y.md", relativePath("/x/y.md", null, a));
    try std.testing.expectEqualStrings("/y.md", lastSegments("/y.md", 3));
    try std.testing.expectEqualStrings("b/c/d", lastSegments("/a/b/c/d", 3));
}

test "anchors parse path and optional line, ignoring junk" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = parseAnchors(a, "[{\"kind\":\"file\",\"path\":\"a/b.ts\",\"line\":12},{\"path\":\"c.ts\",\"line\":\"7\"},{\"path\":\"\"},{\"nope\":1},3,{\"path\":\"d\",\"line\":-1}]");
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqualStrings("a/b.ts", got[0].path);
    try std.testing.expectEqual(@as(?i64, 12), got[0].line);
    try std.testing.expectEqual(@as(?i64, 7), got[1].line);
    try std.testing.expectEqual(@as(?i64, null), got[2].line);
    try std.testing.expectEqual(@as(usize, 0), parseAnchors(a, "not json").len);
    try std.testing.expectEqual(@as(usize, 0), parseAnchors(a, null).len);
    try std.testing.expectEqual(@as(usize, 0), parseAnchors(a, "{\"path\":\"x\"}").len);
}

test "message range label shortens both ids to eight bytes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("53906ee3…→ 9ec022cd…", rangeLabel(a, "53906ee3-adfb-495b", "9ec022cd-4ed6"));
    try std.testing.expectEqualStrings("abc…→ …", rangeLabel(a, "abc", null));
}

test "created time falls back to updated time" {
    const base: types.MemoryRecord = .{ .id = "m", .body = "", .updated_at = "2026-12-18T11:21:21.000Z" };
    try std.testing.expect(createdMs(base) > 0);
    var with_created = base;
    with_created.created_at = "2026-12-18T11:23:37.602Z";
    try std.testing.expect(createdMs(with_created) > createdMs(base));
    var none = base;
    none.updated_at = "";
    try std.testing.expectEqual(@as(i64, 0), createdMs(none));
}
