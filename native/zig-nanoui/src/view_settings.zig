// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const store = @import("store");
const theme = @import("theme.zig");
const kit = @import("kit.zig");
const format = @import("format.zig");
const rebuild = @import("rebuild.zig");
const source_catalog = @import("source_catalog.zig");
const settings_io = @import("settings_io.zig");
const ui_app = @import("ui_app.zig");
const ui = nanoui.ui;
const types = store.types;
const ViewerApp = ui_app.ViewerApp;
const Color = theme.Color;

pub const app_version = "0.2.5";

const ok_color: Color = .hex(0x34d399);
const hairline_vivid: Color = theme.white(0.14);
const field_fill: Color = theme.black(0.3);
const menu_fill: Color = .{ .r = 20.0 / 255.0, .g = 22.0 / 255.0, .b = 38.0 / 255.0, .a = 0.98 };

pub const EditorScheme = struct { id: []const u8, label: []const u8 };

pub const editor_schemes = [_]EditorScheme{
    .{ .id = "vscode", .label = "VS Code" },
    .{ .id = "vscode-insiders", .label = "VS Code Insiders" },
    .{ .id = "cursor", .label = "Cursor" },
    .{ .id = "windsurf", .label = "Windsurf" },
    .{ .id = "zed", .label = "Zed" },
};

pub fn editorLabel(id: []const u8) []const u8 {
    for (editor_schemes) |e| {
        if (std.mem.eql(u8, e.id, id)) return e.label;
    }
    return "VS Code";
}

pub const MultiRoot = struct { id: []const u8, paths: []const []const u8 };

pub const Parsed = struct {
    editor_scheme: []const u8 = "vscode",
    auto_refresh: bool = true,
    recap_dir: []const u8 = "",
    multi_roots: []const MultiRoot = &.{},
};

pub fn parseSettings(arena: std.mem.Allocator, root: ?std.json.Value, default_recap: []const u8) std.mem.Allocator.Error!Parsed {
    var out: Parsed = .{ .recap_dir = default_recap };
    const value = root orelse return out;
    if (value != .object) return out;
    if (value.object.get("editorScheme")) |v| {
        if (v == .string and v.string.len > 0) out.editor_scheme = v.string;
    }
    if (value.object.get("autoRefresh")) |v| {
        if (v == .bool and !v.bool) out.auto_refresh = false;
    }
    if (value.object.get("recapDir")) |v| {
        if (v == .string and v.string.len > 0) out.recap_dir = v.string;
    }
    const roots = value.object.get("providerRoots") orelse return out;
    if (roots != .object) return out;
    var list: std.ArrayList(MultiRoot) = .empty;
    var it = roots.object.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.* != .array) continue;
        var paths: std.ArrayList([]const u8) = .empty;
        for (entry.value_ptr.array.items) |item| {
            if (item == .string) try paths.append(arena, item.string);
        }
        try list.append(arena, .{ .id = entry.key_ptr.*, .paths = try paths.toOwnedSlice(arena) });
    }
    out.multi_roots = try list.toOwnedSlice(arena);
    return out;
}

pub fn multiRootFor(parsed: Parsed, id: []const u8) ?MultiRoot {
    for (parsed.multi_roots) |m| {
        if (std.mem.eql(u8, m.id, id)) return m;
    }
    return null;
}

pub fn lastReadLabel(a: std.mem.Allocator, iso: []const u8, now_ms: i64) []const u8 {
    const then = format.parseIso(iso) orelse return "";
    const diff = now_ms - then;
    const min = @divFloor(diff, format.minute_ms);
    if (min < 1) return "just now";
    if (min < 60) return a.print("{d}m ago", .{min}) catch "";
    const hr = @divFloor(min, 60);
    if (hr < 24) return a.print("{d}h ago", .{hr}) catch "";
    return a.print("{d}d ago", .{@divFloor(hr, 24)}) catch "";
}

pub const Joined = struct { text: []const u8, spans: []const ui.Span };

pub fn joinHint(a: std.mem.Allocator, parts: []const []const u8, code_color: Color, code_fill: Color) std.mem.Allocator.Error!Joined {
    var text: std.ArrayList(u8) = .empty;
    var spans: std.ArrayList(ui.Span) = .empty;
    for (parts, 0..) |part, i| {
        const start = text.items.len;
        try text.appendSlice(a, part);
        if (i % 2 == 1 and part.len > 0) try spans.append(a, .{
            .start = @intCast(start),
            .end = @intCast(text.items.len),
            .mono = true,
            .color = code_color,
            .background = code_fill,
        });
    }
    return .{ .text = text.items, .spans = spans.items };
}

pub const Browse = enum { none, source, recap };

pub const State = struct {
    arena: ?std.heap.ArenaAllocator = null,
    loaded_version: ?u64 = null,
    parsed: Parsed = .{},
    recap_buf: ui.TextBuffer = .{},
    recap_saved: []const u8 = "",
    recap_was_focused: bool = false,
    editor_open: bool = false,
    editor_anchor: ui.Rect = .{},
    save_error: ?[]u8 = null,
    recovery: ?[]u8 = null,
    browse_gpa: ?std.mem.Allocator = null,
    browse_key: ?[]u8 = null,
    browse_result: ?[]u8 = null,
    browse_open: bool = false,
    waker: ?rebuild.Waker = null,

    pub fn deinit(self: *State, gpa: std.mem.Allocator) void {
        if (self.arena) |*a| a.deinit();
        self.recap_buf.deinit();
        if (self.save_error) |m| gpa.free(m);
        if (self.recovery) |m| gpa.free(m);
        if (self.browse_key) |m| gpa.free(m);
        if (self.browse_result) |m| gpa.free(m);
        self.* = .{};
    }

    fn replaceOwned(slot: *?[]u8, gpa: std.mem.Allocator, text: ?[]const u8) void {
        if (slot.*) |old| gpa.free(old);
        slot.* = if (text) |t| gpa.dupe(u8, t) catch null else null;
    }
};

fn refresh(app: *ViewerApp, st: *State) void {
    if (st.loaded_version) |v| {
        if (v == app.data_version and st.arena != null) return;
    }
    if (st.arena) |*a| _ = a.reset(.free_all) else st.arena = .init(app.gpa);
    const arena = st.arena.?.allocator();
    st.loaded_version = app.data_version;
    const root = ui_app.readSettings(arena, app.io, app.paths.settings_path);
    st.parsed = parseSettings(arena, root, app.paths.recap_dir) catch .{ .recap_dir = app.paths.recap_dir };
    st.recap_saved = st.parsed.recap_dir;
    const focused = st.recap_buf.last_id != 0 and st.recap_was_focused;
    if (!focused) st.recap_buf.set(st.recap_saved);
}

fn commit(app: *ViewerApp, st: *State, key: []const u8, value: std.json.Value) void {
    var arena_state: std.heap.ArenaAllocator = .init(app.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    if (settings_io.save(arena, app.io, app.paths.settings_path, key, value)) |saved| {
        State.replaceOwned(&st.save_error, app.gpa, null);
        if (saved.backup_path) |backup| {
            const msg = std.fmt.allocPrint(arena, "Previous settings could not be read. They were preserved at {s}", .{backup}) catch "Previous settings could not be read.";
            State.replaceOwned(&st.recovery, app.gpa, msg);
        }
        app.setNotice("Saved {s} to {s}", .{ key, app.paths.settings_path });
        app.reload_requested = true;
    } else |err| {
        State.replaceOwned(&st.save_error, app.gpa, settings_io.errorMessage(arena, err, app.paths.settings_path, key));
    }
}

fn applyBrowseResult(app: *ViewerApp, st: *State) void {
    const path = st.browse_result orelse return;
    const key = st.browse_key orelse return;
    commit(app, st, key, .{ .string = path });
    app.gpa.free(path);
    st.browse_result = null;
    app.gpa.free(key);
    st.browse_key = null;
}

fn browseCallback(ctx: ?*anyopaque) callconv(.c) void {
    const st: *State = @ptrCast(@alignCast(ctx.?));
    defer st.browse_open = false;
    const gpa = st.browse_gpa orelse return;
    const picked = nanoui.dialog.open(gpa, .{
        .title = "Select session data folder",
        .files = false,
        .directories = true,
    }) catch null;
    if (picked) |paths| {
        defer nanoui.dialog.freePaths(gpa, paths);
        if (paths.len > 0) State.replaceOwned(&st.browse_result, gpa, paths[0]);
    } else if (st.browse_key) |key| {
        gpa.free(key);
        st.browse_key = null;
    }
    if (st.waker) |w| w.wake(w.ctx);
}

fn requestBrowse(app: *ViewerApp, c: *ui.Context, st: *State, key: []const u8) void {
    if (st.browse_open) return;
    st.browse_open = true;
    st.browse_gpa = app.gpa;
    State.replaceOwned(&st.browse_key, app.gpa, key);
    if (c.waker) |w| st.waker = .{ .ctx = w.ctx, .wake = w.wake };
    if (@hasDecl(nanoui.App, "soon")) nanoui.App.soon(st, browseCallback) else nanoui.App.after(0, st, browseCallback);
    c.changed = true;
}

const BtnKind = enum { normal, primary, subtle };

fn btn(c: *ui.Context, key: []const u8, label: []const u8, kind: BtnKind, icon: ?kit.Icon, disabled: bool) bool {
    ui.key(c, key);
    const base: Color, const over: Color, const line: Color, const fg: Color = switch (kind) {
        .normal => .{ theme.surface, theme.surface_strong, theme.hairline_strong, theme.fg_2 },
        .primary => .{ theme.accent_soft, theme.accent.alpha(0.18), theme.accent.alpha(0.35), theme.accent_2 },
        .subtle => .{ theme.clear, theme.surface, theme.clear, theme.muted },
    };
    const b = ui.div(c).row().h(28).px(12).gap(6).itemsCenter().rounded(5).control().bg(base).hover(over).border(if (kind == .subtle) theme.clear else line);
    defer b.end();
    if (disabled) _ = b.opacity(0.4);
    const it = b.interaction();
    c.addA11y(b.index, .button, label, "", false, !disabled);
    const text_color = if (it.hovered and !disabled) (if (kind == .subtle) theme.fg_2 else theme.fg) else fg;
    if (icon) |i| kit.icon(c, i, 13, text_color);
    ui.text(c, label, .{ .size = 12, .weight = .medium, .color = text_color });
    if (it.clicked and !disabled) {
        c.changed = true;
        return true;
    }
    return false;
}

fn sectionHead(c: *ui.Context, title: []const u8, sub: []const u8) void {
    {
        const head = ui.div(c).column().wFull().gap(2).pb(10);
        defer head.end();
        ui.text(c, title, .{ .size = 18, .weight = .semibold, .color = theme.fg, .line_height = 25.2, .tracking = -0.18 });
        ui.text(c, sub, .{ .size = 13, .color = theme.muted, .line_height = 18.2 });
    }
    kit.hline(c, theme.hairline);
    kit.vspace(c, 16);
}

fn hintText(c: *ui.Context, parts: []const []const u8) void {
    const joined = joinHint(c.alloc(), parts, theme.muted, theme.black(0.3)) catch return;
    ui.richText(c, joined.text, joined.spans, .{
        .size = 11.5,
        .color = theme.muted,
        .wrap = true,
        .line_height = 16.1,
        .mono_scale = 0.913,
        .span_box = .{ .pad_x = 4, .inset_y = 0, .radius = 3 },
    });
}

const FormRow = struct {
    row: ui.Div,
    control: ui.Div,

    fn end(self: FormRow) void {
        self.control.end();
        self.row.end();
    }
};

fn formRow(c: *ui.Context, first: bool, label: []const u8, hint: ?[]const []const u8) FormRow {
    if (!first) kit.hline(c, theme.hairline);
    const row = ui.div(c).row().wFull().py(14).gap(24).itemsStart();
    {
        const col = ui.div(c).column().w(180);
        defer col.end();
        {
            const pad = ui.div(c).row().pt(6);
            defer pad.end();
            ui.text(c, label, .{ .size = 13, .weight = .medium, .color = theme.fg_2, .line_height = 18.2 });
        }
        if (hint) |parts| {
            const box = ui.div(c).column().wFull().pt(4);
            defer box.end();
            hintText(c, parts);
        }
    }
    const control = ui.div(c).column().grow().gap(8);
    return .{ .row = row, .control = control };
}

fn pathField(c: *ui.Context, text: []const u8, err: bool) void {
    const box = ui.div(c).row().grow().h(28).px(10).itemsCenter().clip().rounded(5).bg(field_fill)
        .border(if (err) theme.danger.alpha(0.4) else theme.hairline_strong);
    defer box.end();
    ui.text(c, text, .{ .size = 12, .mono = true, .color = theme.fg });
}

fn statusColor(s: source_catalog.Status) Color {
    return switch (s) {
        .ok => ok_color,
        .warn => theme.warn,
        .err => theme.danger,
    };
}

fn strongText(c: *ui.Context, prefix: []const u8, strong: []const u8, suffix: []const u8) void {
    const text = c.print("{s}{s}{s}", .{ prefix, strong, suffix });
    const spans = c.alloc().dupe(ui.Span, &.{.{
        .start = @intCast(prefix.len),
        .end = @intCast(prefix.len + strong.len),
        .weight = .medium,
        .color = theme.fg_2,
    }}) catch &.{};
    ui.richText(c, text, spans, .{ .size = 10.5, .mono = true, .color = theme.muted, .line_height = 14.7 });
}

fn noticeRow(c: *ui.Context, key: []const u8, text: []const u8, color: Color) void {
    ui.key(c, key);
    const row = ui.div(c).row().wFull().px(12).py(8).gap(14).itemsCenter().rounded(5)
        .bg(color.alpha(0.04)).border(color.alpha(0.2));
    defer row.end();
    kit.glowDot(c, 7, color, 6);
    const box = ui.div(c).column().grow();
    defer box.end();
    ui.text(c, text, .{ .size = 11.5, .mono = true, .wrap = true, .color = theme.fg });
}

fn sourceCard(app: *ViewerApp, c: *ui.Context, st: *State, src: source_catalog.Source, now: i64) void {
    const line = switch (src.status) {
        .err => theme.danger.alpha(0.25),
        .warn => theme.warn.alpha(0.2),
        .ok => theme.hairline,
    };
    const card = ui.div(c).column().wFull().p(19).gap(14).rounded(8).bg(theme.black(0.18)).border(line);
    defer card.end();
    {
        const head = ui.div(c).row().wFull().gap(10).itemsCenter();
        defer head.end();
        {
            const mark = ui.div(c).size(28, 28).center().rounded(6).bg(theme.black(0.4)).border(theme.hairline_strong);
            defer mark.end();
            _ = c.leaf(.{
                .width = .{ .px = 8 },
                .height = .{ .px = 8 },
                .radius = 4,
                .corner_circular = true,
                .background = src.color,
                .shadow = .{ .color = src.color.alpha(0.5), .blur = 6, .y = 0 },
            }, .none, null);
        }
        const info = ui.div(c).column().grow().gap(3);
        defer info.end();
        {
            const name = ui.div(c).row().h(19.6).gap(8).itemsEnd();
            defer name.end();
            ui.text(c, src.name, .{ .size = 14, .weight = .semibold, .color = theme.fg, .line_height = 19.6 });
            if (src.vendor.len > 0) ui.text(c, c.print("by {s}", .{src.vendor}), .{ .size = 11.5, .color = theme.muted, .line_height = 16.1 });
        }
        {
            const stat = ui.div(c).row().wFull().h(14.7).gap(8).itemsCenter();
            defer stat.end();
            kit.glowDot(c, 6, statusColor(src.status), 5);
            ui.text(c, src.status_text, .{ .size = 10.5, .mono = true, .color = statusColor(src.status), .line_height = 14.7 });
            if (src.last_indexed) |iso| {
                const rel = lastReadLabel(c.alloc(), iso, now);
                if (rel.len > 0) {
                    ui.text(c, "·", .{ .size = 10.5, .mono = true, .color = theme.muted_2 });
                    strongText(c, "last read ", rel, "");
                }
            }
            if (src.session_count > 0) {
                ui.text(c, "·", .{ .size = 10.5, .mono = true, .color = theme.muted_2 });
                strongText(c, "", c.print("{d}", .{src.session_count}), " sessions");
            }
        }
    }
    if (multiRootFor(st.parsed, src.id)) |multi| {
        const list = ui.div(c).column().wFull().gap(6);
        defer list.end();
        for (multi.paths) |p| {
            const row = ui.div(c).row().wFull().gap(6);
            defer row.end();
            pathField(c, p, src.status == .err);
        }
        hintText(c, &.{ "Configured via ", "settings.json", " (", c.print("providerRoots.{s}", .{src.id}), ")." });
        return;
    }
    const row = ui.div(c).row().wFull().gap(6);
    defer row.end();
    pathField(c, src.path, src.status == .err);
    if (btn(c, c.print("source-browse:{s}", .{src.id}), "Browse…", .normal, .folder_small, false)) {
        requestBrowse(app, c, st, c.print("providerRoots.{s}", .{src.id}));
    }
    if (src.configured) {
        if (btn(c, c.print("source-reset:{s}", .{src.id}), "Reset to default", .subtle, null, false)) {
            commit(app, st, c.print("providerRoots.{s}", .{src.id}), .null);
        }
    }
}

fn toggleRow(c: *ui.Context, key: []const u8, label: []const u8, on: bool) bool {
    ui.key(c, key);
    const row = ui.div(c).row().h(21).gap(8).itemsCenter().control();
    defer row.end();
    const it = row.interaction();
    c.addA11y(row.index, .switch_toggle, label, "", on, true);
    {
        const track = ui.div(c).size(30, 16).rounded(8)
            .bg(if (on) theme.accent_soft else theme.surface_strong)
            .border(if (on) theme.accent.alpha(0.5) else theme.hairline_strong);
        defer track.end();
        _ = c.leaf(.{
            .absolute = true,
            .offset = .{ .x = if (on) 15 else 1, .y = 1 },
            .width = .{ .px = 10 },
            .height = .{ .px = 10 },
            .radius = 5,
            .corner_circular = true,
            .background = if (on) theme.accent_2 else theme.muted,
            .shadow = if (on) .{ .color = theme.accent.alpha(0.5), .blur = 6, .y = 0 } else null,
        }, .none, "thumb");
    }
    ui.text(c, label, .{ .size = 12.5, .color = theme.fg_2 });
    if (it.clicked) c.changed = true;
    return it.clicked;
}

fn editorPicker(app: *ViewerApp, c: *ui.Context, st: *State) void {
    ui.key(c, "editor-picker");
    const trigger = ui.div(c).row().w(180).h(28).pl(10).pr(9).gap(12).itemsCenter().rounded(5).control()
        .bg(if (st.editor_open) theme.surface_strong else theme.surface)
        .hover(theme.surface_strong)
        .border(if (st.editor_open) hairline_vivid else theme.hairline_strong);
    defer trigger.end();
    const it = trigger.interaction();
    const label = editorLabel(st.parsed.editor_scheme);
    c.addA11y(trigger.index, .button, "Editor URL scheme", label, st.editor_open, true);
    const color = if (it.hovered or st.editor_open) theme.fg else theme.fg_2;
    {
        const text = ui.div(c).row().grow();
        defer text.end();
        ui.text(c, label, .{ .size = 12, .weight = .medium, .color = color });
    }
    {
        const chevron = ui.div(c).size(12, 12);
        defer chevron.end();
        if (st.editor_open) _ = chevron.rotate(std.math.pi);
        kit.icon(c, .chevron_down, 12, if (st.editor_open) theme.fg_2 else theme.muted);
    }
    if (c.rects.get(trigger.id())) |r| st.editor_anchor = r;
    if (it.clicked) {
        st.editor_open = !st.editor_open;
        c.changed = true;
    }
    _ = app;
}

fn editorMenu(app: *ViewerApp, c: *ui.Context, st: *State) void {
    {
        ui.key(c, "editor-scrim");
        const back = ui.div(c).fixed().sizeFull().layer(8).occlude();
        defer back.end();
        if (back.clicked()) st.editor_open = false;
    }
    const r = st.editor_anchor;
    ui.key(c, "editor-menu");
    const menu = ui.div(c).column().fixed().offset(r.x, r.y + r.h + 6).w(180).p(4).layer(9).occlude().rounded(7)
        .bg(menu_fill).border(theme.hairline_strong)
        .shadow(.{ .color = theme.black(0.55), .blur = 32, .y = 12 });
    defer menu.end();
    for (editor_schemes) |e| {
        const selected = std.mem.eql(u8, e.id, st.parsed.editor_scheme) or (std.mem.eql(u8, e.id, "vscode") and std.mem.eql(u8, editorLabel(st.parsed.editor_scheme), "VS Code") and !isKnown(st.parsed.editor_scheme));
        ui.key(c, c.print("editor:{s}", .{e.id}));
        const row = ui.div(c).row().wFull().h(29).px(8).gap(10).itemsCenter().rounded(4).control().bg(theme.clear).hover(theme.white(0.04));
        defer row.end();
        const it = row.interaction();
        c.addA11y(row.index, .option, e.label, "", selected, true);
        {
            const text = ui.div(c).row().grow();
            defer text.end();
            ui.text(c, e.label, .{ .size = 12, .color = if (it.hovered) theme.fg else if (selected) theme.fg_2 else theme.muted });
        }
        if (selected) kit.icon(c, .check, 12, theme.accent_2) else kit.vspace(c, 12);
        if (it.clicked) {
            st.editor_open = false;
            commit(app, st, "editorScheme", .{ .string = e.id });
            c.changed = true;
        }
    }
}

fn isKnown(id: []const u8) bool {
    for (editor_schemes) |e| {
        if (std.mem.eql(u8, e.id, id)) return true;
    }
    return false;
}

fn recapRow(app: *ViewerApp, c: *ui.Context, st: *State) void {
    const row = ui.div(c).row().wFull().gap(6);
    defer row.end();
    var focused = false;
    var submitted = false;
    {
        const box = ui.div(c).row().grow().h(28).px(10).itemsCenter().clip().rounded(5).bg(field_fill)
            .border(if (st.recap_was_focused) theme.accent else theme.hairline_strong);
        defer box.end();
        ui.key(c, "recap-dir");
        const res = ui.textField(c, &st.recap_buf, .{
            .label = "Recap output directory",
            .width = .fill,
            .size = 12,
            .mono = true,
            .bare = true,
            .color = theme.fg,
        });
        focused = res.focused;
        submitted = res.submitted;
    }
    if (btn(c, "recap-browse", "Browse…", .normal, null, false)) requestBrowse(app, c, st, "recapDir");
    const left = st.recap_was_focused and !focused;
    st.recap_was_focused = focused;
    if ((submitted or left) and !std.mem.eql(u8, st.recap_buf.text(), st.recap_saved)) {
        const text = app.gpa.dupe(u8, st.recap_buf.text()) catch return;
        defer app.gpa.free(text);
        commit(app, st, "recapDir", .{ .string = text });
    }
}

fn pathRow(c: *ui.Context, key: []const u8, label: []const u8, text: []const u8) void {
    _ = key;
    const row = formRow(c, false, label, null);
    defer row.end();
    const box = ui.div(c).row().wFull().pt(6);
    defer box.end();
    ui.text(c, text, .{ .size = 12, .mono = true, .color = theme.fg_2, .wrap = true, .line_height = 16 });
}

fn kv(c: *ui.Context, key: []const u8, value: []const u8) void {
    const row = ui.div(c).row().wFull().gap(12).py(2).itemsStart();
    defer row.end();
    {
        const kbox = ui.div(c).w(196);
        defer kbox.end();
        ui.text(c, key, .{ .size = 11.5, .mono = true, .color = theme.muted });
    }
    const vbox = ui.div(c).column().grow();
    defer vbox.end();
    ui.text(c, value, .{ .size = 11.5, .mono = true, .wrap = true, .color = theme.fg_2 });
}

fn pill(c: *ui.Context, label: []const u8, color: Color) void {
    const box = ui.div(c).row().px(8).py(3).gap(6).itemsCenter().rounded(4).bg(color.alpha(0.08)).border(color.alpha(0.25));
    defer box.end();
    kit.glowDot(c, 6, color, 5);
    ui.text(c, label, .{ .size = 11, .mono = true, .color = color });
}

fn diagnostics(app: *ViewerApp, c: *ui.Context) void {
    const diag = app.diagnostics orelse types.StoreDiagnostics{
        .db_path = app.paths.db_path,
        .db_exists = !app.db_missing,
        .metadata_never_index_present = false,
    };
    const running = app.rebuild_job.isRunning();
    {
        const row = formRow(c, true, "Index rebuild", &.{ "Runs ", "obelisk --build", " in the background, then reopens the read-only database." });
        defer row.end();
        {
            const line = ui.div(c).row().wFull().gap(10).itemsCenter();
            defer line.end();
            if (btn(c, "settings-rebuild-btn", "Rebuild Index (obelisk --build)", .primary, null, running)) app.startRebuildJob(c);
            if (running) {
                pill(c, "Rebuilding index…", theme.warn);
            } else if (app.last_rebuild_ok) |ok| {
                if (ok) pill(c, "Last Rebuild OK", ok_color) else pill(c, "Last Rebuild Failed", theme.danger);
            }
        }
        if (app.last_rebuild_display) |out| {
            const box = ui.div(c).column().wFull().p(10).rounded(5).bg(theme.black(0.2)).border(theme.hairline);
            defer box.end();
            ui.text(c, ui_app.utf8Prefix(out, 16 * 1024), .{ .size = 11.5, .mono = true, .wrap = true, .color = theme.fg_2, .line_height = 16 });
        }
    }
    {
        const row = formRow(c, false, "Spotlight guard", &.{ "Keeps macOS Spotlight away from the SQLite WAL files with ", ".metadata_never_index", "." });
        defer row.end();
        const present = diag.metadata_never_index_present;
        {
            const line = ui.div(c).row().wFull().gap(10).itemsCenter();
            defer line.end();
            if (btn(c, "create-metadata-never-index-btn", "Create .metadata_never_index", if (present) .normal else .primary, null, false)) {
                app.spotlight_guard_requested = true;
                c.changed = true;
            }
            if (present) pill(c, "Active — Spotlight excluded", ok_color) else pill(c, "Missing", theme.warn);
        }
        ui.text(c, app.paths.metadata_never_index_path, .{ .size = 11.5, .mono = true, .wrap = true, .color = theme.muted });
    }
    {
        const row = formRow(c, false, "SQLite", null);
        defer row.end();
        const box = ui.div(c).column().wFull().px(12).py(8).gap(0).rounded(5).bg(theme.black(0.2)).border(theme.hairline);
        defer box.end();
        kv(c, "layout", app.paths.layout.label());
        kv(c, "db_path", app.paths.db_path);
        kv(c, "db_exists", if (diag.db_exists) "true" else "false");
        kv(c, "db_size", c.print("{s} ({d} bytes)", .{ ui_app.formatBytes(c, diag.db_size_bytes), diag.db_size_bytes }));
        kv(c, "read_only", if (diag.read_only) "true" else "false");
        kv(c, "journal_mode", diag.journal_mode);
        kv(c, "busy_timeout", c.print("{d} ms", .{diag.busy_timeout_ms}));
        kv(c, "cache_size", c.print("{d} KiB", .{diag.cache_size_kib}));
        kv(c, "temp_store", if (diag.temp_store == 2) "2 (MEMORY)" else c.print("{d}", .{diag.temp_store}));
        kv(c, "mmap_size", c.print("{d} bytes", .{diag.mmap_size_bytes}));
        kv(c, "page_size", c.print("{d} bytes", .{diag.page_size_bytes}));
        kv(c, "session_count", c.print("{d}", .{diag.session_count}));
        kv(c, "active_memory_count", c.print("{d}", .{diag.active_memory_count}));
        kv(c, "archived_memory_count", c.print("{d}", .{diag.archived_memory_count}));
        kv(c, "daemon_heartbeat_mtime", if (diag.daemon_heartbeat_mtime) |hb| c.print("{d:.0}", .{hb}) else "none");
        kv(c, "last_successful_build_mtime", if (diag.last_successful_build_mtime) |lb| c.print("{d:.0}", .{lb}) else "none");
    }
    {
        const row = formRow(c, false, "Storage layout", null);
        defer row.end();
        const box = ui.div(c).column().wFull().px(12).py(8).rounded(5).bg(theme.black(0.2)).border(theme.hairline);
        defer box.end();
        kv(c, "data_dir", app.paths.data_dir);
        kv(c, "config_dir", app.paths.config_dir);
        kv(c, "settings_path", app.paths.settings_path);
        kv(c, "writer_lock_path", app.paths.writer_lock_path);
    }
}

pub fn render(app: *ViewerApp, c: *ui.Context) void {
    const st = &app.settings_view;
    refresh(app, st);
    applyBrowseResult(app, st);
    const now = format.nowMs();

    ui.key(c, "settings-scroll");
    const scroll = ui.div(c).column().wFull().grow().pr(8).itemsCenter().scrollY();
    defer scroll.end();
    const page = ui.div(c).column().wFull().maxW(720).px(32).pt(36).pb(80);
    defer page.end();

    {
        const section = ui.div(c).column().wFull();
        defer section.end();
        sectionHead(c, "Data Sources", "Where Obelisk reads your agent session history.");
        if (st.save_error) |msg| {
            noticeRow(c, "settings-save-error", msg, theme.danger);
            kit.vspace(c, 10);
        }
        if (st.recovery) |msg| {
            noticeRow(c, "settings-recovery", msg, theme.warn);
            kit.vspace(c, 10);
        }
        for (app.source_rows) |src| {
            ui.key(c, c.print("source:{s}", .{src.id}));
            sourceCard(app, c, st, src, now);
            kit.vspace(c, 12);
        }
    }
    kit.vspace(c, 32);
    {
        const section = ui.div(c).column().wFull();
        defer section.end();
        sectionHead(c, "Index location", "SQLite database where Obelisk caches the unified session index.");
        const line = ui.div(c).row().wFull().maxW(480).gap(6);
        defer line.end();
        pathField(c, app.paths.db_path, false);
        if (btn(c, "reveal-db", "Reveal", .normal, null, false)) nanoui.shell.showInFolder(app.paths.db_path);
    }
    kit.vspace(c, 44);
    {
        const section = ui.div(c).column().wFull();
        defer section.end();
        sectionHead(c, "Auto-refresh", "Obelisk re-reads when new session files appear.");
        if (toggleRow(c, "auto-refresh", "Watch data sources for changes", st.parsed.auto_refresh)) {
            commit(app, st, "autoRefresh", .{ .bool = !st.parsed.auto_refresh });
        }
    }
    kit.vspace(c, 44);
    {
        const section = ui.div(c).column().wFull();
        defer section.end();
        sectionHead(c, "Editor", "Which editor opens file references found in session transcripts.");
        const row = formRow(c, true, "Editor URL scheme", &.{ "Clicking ", "src/app.ts:42", " jumps to that line." });
        defer row.end();
        editorPicker(app, c, st);
    }
    kit.vspace(c, 44);
    {
        const section = ui.div(c).column().wFull();
        defer section.end();
        sectionHead(c, "Recap", "Where generated weekly and monthly recap files live.");
        const row = formRow(c, true, "Recap output directory", &.{ "Watched by Obelisk for new ", "recap-*.json", " files." });
        defer row.end();
        recapRow(app, c, st);
    }
    kit.vspace(c, 44);
    {
        const section = ui.div(c).column().wFull();
        defer section.end();
        sectionHead(c, "About", "The kind of details you don't usually need.");
        {
            const row = formRow(c, true, "Version", null);
            defer row.end();
            const box = ui.div(c).row().pt(6);
            defer box.end();
            ui.text(c, "Obelisk " ++ app_version, .{ .size = 12, .mono = true, .color = theme.fg_2, .line_height = 16 });
        }
        pathRow(c, "about-data", "Data directory", app.paths.data_dir);
        pathRow(c, "about-settings", "Settings file", app.paths.settings_path);
        {
            const row = formRow(c, false, "Reset", null);
            defer row.end();
            const running = app.rebuild_job.isRunning();
            if (btn(c, "about-rebuild", if (running) "Rebuilding…" else "Rebuild index", .normal, null, running)) app.startRebuildJob(c);
            const hint = ui.div(c).row().wFull().pt(0);
            defer hint.end();
            ui.text(c, "Rebuilding re-reads your coding agent session data. It does not delete memories or recaps.", .{ .size = 11.5, .color = theme.muted, .wrap = true, .line_height = 16.1 });
        }
    }
    kit.vspace(c, 44);
    {
        const section = ui.div(c).column().wFull();
        defer section.end();
        sectionHead(c, "Diagnostics", "SQLite connection state, the Spotlight guard, and index rebuilds.");
        diagnostics(app, c);
    }

    if (st.editor_open) editorMenu(app, c, st);
}

test "parseSettings reads known keys, defaults the rest and collects multi-root arrays" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const none = try parseSettings(arena, null, "/r");
    try std.testing.expectEqualStrings("vscode", none.editor_scheme);
    try std.testing.expect(none.auto_refresh);
    try std.testing.expectEqualStrings("/r", none.recap_dir);

    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena,
        \\{"editorScheme":"zed","autoRefresh":false,"recapDir":"/custom","providerRoots":{"claude":["/a",7,"/b"],"codex":"/c"}}
    , .{});
    const got = try parseSettings(arena, root, "/r");
    try std.testing.expectEqualStrings("zed", got.editor_scheme);
    try std.testing.expect(!got.auto_refresh);
    try std.testing.expectEqualStrings("/custom", got.recap_dir);
    try std.testing.expectEqual(@as(usize, 1), got.multi_roots.len);
    try std.testing.expectEqual(@as(usize, 2), multiRootFor(got, "claude").?.paths.len);
    try std.testing.expect(multiRootFor(got, "codex") == null);

    const odd = try std.json.parseFromSliceLeaky(std.json.Value, arena,
        \\{"editorScheme":5,"autoRefresh":"no","recapDir":"","providerRoots":3}
    , .{});
    const fallback = try parseSettings(arena, odd, "/r");
    try std.testing.expectEqualStrings("vscode", fallback.editor_scheme);
    try std.testing.expect(fallback.auto_refresh);
    try std.testing.expectEqualStrings("/r", fallback.recap_dir);
}

test "editorLabel falls back to VS Code for unknown schemes" {
    try std.testing.expectEqualStrings("Zed", editorLabel("zed"));
    try std.testing.expectEqualStrings("VS Code Insiders", editorLabel("vscode-insiders"));
    try std.testing.expectEqualStrings("VS Code", editorLabel("emacs"));
    try std.testing.expect(isKnown("cursor"));
    try std.testing.expect(!isKnown("emacs"));
}

test "lastReadLabel matches the original relative formatter" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const now = format.parseIso("2026-12-19T12:00:00Z").?;
    try std.testing.expectEqualStrings("just now", lastReadLabel(a, "2026-12-19T11:59:30Z", now));
    try std.testing.expectEqualStrings("just now", lastReadLabel(a, "2026-12-19T12:30:00Z", now));
    try std.testing.expectEqualStrings("28m ago", lastReadLabel(a, "2026-12-19T11:32:00Z", now));
    try std.testing.expectEqualStrings("2h ago", lastReadLabel(a, "2026-12-19T10:00:00Z", now));
    try std.testing.expectEqualStrings("3d ago", lastReadLabel(a, "2026-12-16T12:00:00Z", now));
    try std.testing.expectEqualStrings("", lastReadLabel(a, "garbage", now));
}

test "joinHint marks only the odd parts as code spans" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const a = arena_state.allocator();
    const joined = try joinHint(a, &.{ "Clicking ", "src/app.ts:42", " jumps." }, theme.muted, theme.black(0.3));
    try std.testing.expectEqualStrings("Clicking src/app.ts:42 jumps.", joined.text);
    try std.testing.expectEqual(@as(usize, 1), joined.spans.len);
    try std.testing.expectEqual(@as(u32, 9), joined.spans[0].start);
    try std.testing.expectEqual(@as(u32, 22), joined.spans[0].end);
    try std.testing.expect(joined.spans[0].mono);
}
