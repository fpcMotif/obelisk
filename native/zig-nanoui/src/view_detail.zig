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
const markdown_view = @import("markdown_view.zig");
const ui = nanoui.ui;
const types = store.types;
const ViewerApp = ui_app.ViewerApp;
const Color = ui.Color;
const Json = std.json.Value;
const Allocator = std.mem.Allocator;
const Set = std.AutoHashMapUnmanaged(u64, void);

const font_sizes = [_]f32{ 12, 13, 14, 15, 16, 18 };
const row_gap: f32 = 14;
const estimate: f32 = 134;
const overscan: f32 = 600;
const nav_h: f32 = 56;
const text_cap: usize = 96 * 1024;
const line_cap: usize = 3000;
const mono_lh: f32 = 17.825;

const cyan: Color = .hex(0x06b6d4);
const cyan_text: Color = .hex(0x67e8f9);
const diff_add_text: Color = (Color.hex(0xa5b4fc)).alpha(0.85);
const diff_del_text: Color = (Color.hex(0xf9a8d4)).alpha(0.6);
const diff_add_bg: Color = (Color.hex(0x6366f1)).alpha(0.06);
const diff_del_bg: Color = (Color.hex(0xec4899)).alpha(0.06);
const act_bg: Color = .hex(0x080912);
const act_head: Color = .hex(0x10111a);
const act_frame: Color = .hex(0x04050a);
const act_gutter: Color = .hex(0x06070d);
const act_result: Color = .hex(0x05060c);
const tok_keyword: Color = .hex(0xc4a9fe);
const tok_string: Color = .hex(0x87ca97);
const tok_number: Color = .hex(0xe3b56d);
const tok_global: Color = .hex(0x76c6ec);
const tok_comment: Color = .hex(0x888b9c);

const chevron_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 8' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round'><path d='M2.5 1.5l3 2.5-3 2.5'/></svg>";
const chevron_open_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 8' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round'><path d='M6.5 2.5l-2.5 3-2.5-3'/></svg>";
const skill_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.4' stroke-linejoin='round' stroke-linecap='round'><rect x='2' y='3' width='12' height='10' rx='1.5'/><path d='M5 6.5h6M5 9h4'/></svg>";
const nav_first_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'><path d='M4 4v8M7 8l4-4v8z'/></svg>";
const nav_prev_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'><path d='M10 4l-4 4 4 4'/></svg>";
const nav_next_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'><path d='M6 4l4 4-4 4'/></svg>";
const nav_last_svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round' stroke-linejoin='round'><path d='M12 4v8M9 8l-4-4v8z'/></svg>";

const Kind = enum { summary, meta, workflow, workflow_tools, skill, thinking, message };
const Item = struct { kind: Kind, index: u32 };

pub const State = struct {
    open: Set = .empty,
    raw: Set = .empty,
    expanded: Set = .empty,
    items: std.ArrayList(Item) = .empty,
    heights: std.ArrayList(f32) = .empty,
    built_ptr: usize = 0,
    built_len: usize = 0,
    built_summaries: usize = 0,
    font_index: u8 = 2,
    current: usize = 0,
    header_h: f32 = 0,
    scroll_to: ?usize = null,
    reset_scroll: bool = false,

    pub fn deinit(self: *State, gpa: Allocator) void {
        self.open.deinit(gpa);
        self.raw.deinit(gpa);
        self.expanded.deinit(gpa);
        self.items.deinit(gpa);
        self.heights.deinit(gpa);
    }

    pub fn reset(self: *State) void {
        self.open.clearRetainingCapacity();
        self.raw.clearRetainingCapacity();
        self.expanded.clearRetainingCapacity();
        self.items.clearRetainingCapacity();
        self.heights.clearRetainingCapacity();
        self.built_ptr = 0;
        self.built_len = 0;
        self.current = 0;
        self.scroll_to = null;
        self.reset_scroll = true;
    }
};

fn isUser(msg: types.AssembledMessage) bool {
    return std.mem.eql(u8, msg.type orelse "", "user");
}

fn isAssistant(msg: types.AssembledMessage) bool {
    return std.mem.eql(u8, msg.type orelse "", "assistant");
}

fn isSkill(call: types.AssembledToolCall) bool {
    return call.presentation == .skill or std.mem.eql(u8, call.name, "Skill");
}

fn workflowCallIndex(msg: types.AssembledMessage) ?usize {
    if (isUser(msg)) return null;
    for (msg.tool_calls, 0..) |call, i| {
        if (call.workflow != null) return i;
    }
    return null;
}

fn buildItems(gpa: Allocator, out: *std.ArrayList(Item), summaries: usize, messages: []const types.AssembledMessage) !void {
    out.clearRetainingCapacity();
    for (0..summaries) |i| try out.append(gpa, .{ .kind = .summary, .index = @intCast(i) });
    for (messages, 0..) |msg, i| {
        const index: u32 = @intCast(i);
        if (msg.is_meta) {
            try out.append(gpa, .{ .kind = .meta, .index = index });
            continue;
        }
        if (workflowCallIndex(msg) != null) {
            try out.append(gpa, .{ .kind = .workflow, .index = index });
            if (msg.tool_calls.len > 1) try out.append(gpa, .{ .kind = .workflow_tools, .index = index });
            continue;
        }
        const no_text = ui_app.nonEmpty(msg.text) == null;
        if (isAssistant(msg) and msg.tool_calls.len == 1 and no_text and isSkill(msg.tool_calls[0])) {
            try out.append(gpa, .{ .kind = .skill, .index = index });
            continue;
        }
        if (isAssistant(msg) and std.mem.eql(u8, msg.content_type orelse "", "thinking")) {
            try out.append(gpa, .{ .kind = .thinking, .index = index });
            continue;
        }
        try out.append(gpa, .{ .kind = .message, .index = index });
    }
}

const Frame = struct {
    app: *ViewerApp,
    st: *State,
    c: *ui.Context,
    size: f32,
    messages: []const types.AssembledMessage,
    summaries: []const types.SessionSummaryRecord,
};

pub fn render(app: *ViewerApp, c: *ui.Context) void {
    const st = &app.detail_view;
    const sub = app.route == .subagent;
    var messages: []const types.AssembledMessage = &.{};
    var summaries: []const types.SessionSummaryRecord = &.{};
    var session: ?types.SessionSummary = null;
    if (sub) {
        messages = app.ensureSubagentLoaded(app.subagent_id.items) orelse &.{};
    } else {
        const snap = app.detail orelse return kit.empty(c, "Session not found.", "");
        session = snap.session orelse return kit.empty(c, "Session not found.", "");
        messages = snap.messages;
        summaries = snap.summaries;
    }

    if (st.built_ptr != @intFromPtr(messages.ptr) or st.built_len != messages.len or st.built_summaries != summaries.len) {
        buildItems(app.gpa, &st.items, summaries.len, messages) catch {};
        st.heights.clearRetainingCapacity();
        st.heights.appendNTimes(app.gpa, estimate, st.items.items.len) catch st.items.clearRetainingCapacity();
        st.built_ptr = @intFromPtr(messages.ptr);
        st.built_len = messages.len;
        st.built_summaries = summaries.len;
        st.current = 0;
    }

    if (c.shortcut(.{ .key = '=', .cmd = true }) or c.shortcut(.{ .key = '+', .cmd = true })) {
        if (st.font_index + 1 < font_sizes.len) st.font_index += 1;
        c.changed = true;
    } else if (c.shortcut(.{ .key = '-', .cmd = true })) {
        st.font_index -|= 1;
        c.changed = true;
    } else if (c.shortcut(.{ .key = '0', .cmd = true })) {
        st.font_index = 2;
        c.changed = true;
    }

    const f: Frame = .{ .app = app, .st = st, .c = c, .size = font_sizes[st.font_index], .messages = messages, .summaries = summaries };
    const items = st.items.items;
    const heights = st.heights.items;

    const pane = ui.div(c).column().wFull().grow().clip();
    defer pane.end();
    const pane_rect = c.rects.get(c.node(pane.index).id);
    const pane_w = if (pane_rect) |r| r.w else c.size.w - 221;
    const pane_h = if (pane_rect) |r| r.h else c.size.h - 76;
    const box_w: f32 = @max(240, @min(@as(f32, if (sub) 860 else 720), pane_w - 8));
    const pad_top: f32 = if (sub) 28 else 34;
    const pane_x = if (pane_rect) |r| r.x else 221;

    var offset: f32 = 0;
    {
        const id = ui.scrollBox(c, .{ .width = .fill, .height = .fill, .grow = 1 }, if (sub) "detail-scroll-sub" else "detail-scroll");
        defer ui.end(c);
        if (st.reset_scroll) {
            st.reset_scroll = false;
            ui.setScrollOffset(c, id, .y, 0);
        }
        const view_h = if (c.rects.get(id)) |r| r.h else pane_h;
        offset = @max(0, ui.scrollOffset(c, id, .y));
        const top = pad_top + st.header_h;

        const tops = c.alloc().alloc(f32, items.len + 1) catch return;
        var acc: f32 = 0;
        for (heights, 0..) |h, i| {
            tops[i] = acc;
            acc += h;
        }
        tops[items.len] = acc;

        if (st.scroll_to) |target| {
            st.scroll_to = null;
            if (target < items.len) {
                const want: f32 = if (target == 0) 0 else top + tops[target + 1] - row_gap - view_h + nav_h + 8;
                offset = @max(0, want);
                ui.setScrollOffset(c, id, .y, offset);
                c.changed = true;
            }
        }
        const rel = offset - top;

        const centre = ui.div(c).row().wFull().justifyCenter().pr(8);
        defer centre.end();
        const col = ui.div(c).column().w(box_w).pt(pad_top).px(32).pb(60 - row_gap);
        defer col.end();

        {
            const head = ui.div(c).column().wFull();
            defer head.end();
            if (c.rects.get(c.node(head.index).id)) |r| {
                if (r.h != st.header_h) {
                    st.header_h = r.h;
                    c.changed = true;
                }
            }
            if (session) |s| sessionHeader(f, s) else subagentHeader(f);
        }

        if (items.len == 0) {
            const none = ui.div(c).row().wFull().justifyCenter().py(40);
            defer none.end();
            ui.text(c, "No messages in this session.", .{ .size = 12, .color = theme.muted });
        }

        var first: usize = 0;
        while (first < items.len and tops[first + 1] <= rel - overscan) first += 1;
        if (first > 0) kit.vspace(c, tops[first]);
        var i = first;
        var shift: f32 = 0;
        while (i < items.len and tops[i] <= rel + view_h + overscan) : (i += 1) {
            ui.key(c, c.print("tl:{d}", .{i}));
            const row = ui.div(c).column().wFull().pb(row_gap);
            defer row.end();
            if (c.rects.get(c.node(row.index).id)) |r| {
                if (r.h > 0 and @abs(r.h - heights[i]) > 0.5) {
                    if (tops[i + 1] <= rel) shift += r.h - heights[i];
                    heights[i] = r.h;
                    c.changed = true;
                }
            }
            timelineItem(f, items[i]);
        }
        if (i < items.len) kit.vspace(c, tops[items.len] - tops[i]);
        if (shift != 0) ui.setScrollOffset(c, id, .y, @max(0, offset + shift));

        var current: usize = 0;
        while (current + 1 < items.len and tops[current + 1] < rel + view_h - nav_h) current += 1;
        st.current = current;
    }

    const total = items.len;
    const share: f32 = if (total == 0) 0 else if (total == 1) 1 else @as(f32, @floatFromInt(st.current)) / @as(f32, @floatFromInt(total - 1));
    {
        const track = ui.div(c).absolute().offset(@max(0, (pane_w - 8 - box_w) / 2), @max(0, pad_top - 2 - offset)).w(box_w).h(2).bg(if (sub) theme.clear else theme.hairline);
        defer track.end();
        _ = c.leaf(.{
            .width = .{ .px = if (sub) 0 else @round(box_w * share) },
            .height = .{ .px = 2 },
            .background = theme.accent,
            .shadow = .{ .color = theme.accent_glow, .blur = 6, .y = 0 },
        }, .none, "progress-fill");
    }
    if (total > 0) pager(f, pane_x, pane_h, total);
}

fn pager(f: Frame, pane_x: f32, pane_h: f32, total: usize) void {
    const c = f.c;
    const st = f.st;
    const holder = ui.div(c).absolute().offset(-pane_x, pane_h - nav_h).w(c.size.w).row().justifyCenter();
    defer holder.end();
    const bar = ui.div(c).row().itemsCenter().gap(4).px(9).py(6).rounded(8).bg(theme.bg.alpha(0.85)).border(theme.hairline_strong).occlude();
    defer bar.end();
    const at_start = st.current == 0;
    const at_end = st.current + 1 >= total;
    if (navButton(c, "nav-first", "First", nav_first_svg, at_start)) st.scroll_to = 0;
    if (navButton(c, "nav-prev", "Previous", nav_prev_svg, at_start)) st.scroll_to = st.current -| 1;
    {
        const pos = ui.div(c).row().px(8);
        defer pos.end();
        const now = c.print("{d}", .{st.current + 1});
        const place = c.print("{s} / {d}", .{ now, total });
        const spans = c.alloc().dupe(ui.Span, &.{.{ .start = 0, .end = @intCast(now.len), .color = theme.fg_2, .weight = .medium }}) catch &.{};
        ui.richText(c, place, spans, .{ .size = 11, .mono = true, .tabular = true, .color = theme.muted });
    }
    if (navButton(c, "nav-next", "Next", nav_next_svg, at_end)) st.scroll_to = @min(total - 1, st.current + 1);
    if (navButton(c, "nav-last", "Last", nav_last_svg, at_end)) st.scroll_to = total - 1;
}

fn navButton(c: *ui.Context, key: []const u8, name: []const u8, bytes: []const u8, disabled: bool) bool {
    ui.key(c, key);
    var b = ui.div(c).size(28, 28).center().rounded(5);
    if (disabled) b = b.opacity(0.25) else b = b.control().hover(theme.surface_strong);
    defer b.end();
    c.addA11y(b.index, .button, name, "", false, !disabled);
    const it = b.interaction();
    _ = ui.svg(c, .{ .key = key, .bytes = bytes, .size = 13, .color = if (it.hovered and !disabled) theme.fg else theme.muted });
    if (disabled) return false;
    if (it.clicked) c.changed = true;
    return it.clicked;
}

fn sessionHeader(f: Frame, s: types.SessionSummary) void {
    const c = f.c;
    const a = c.alloc();
    const now = format.nowMs();
    {
        const eyebrow = ui.div(c).row().wFull().h(18.7).gap(6).itemsCenter().clip();
        defer eyebrow.end();
        kit.icon(c, .folder, 13, theme.muted);
        ui.text(c, f.app.projectLabel(s.project orelse ""), .{ .size = 11, .weight = .medium, .color = theme.fg_2 });
        {
            const sep = ui.div(c).row().px(2);
            defer sep.end();
            ui.text(c, "·", .{ .size = 11, .color = theme.muted_2 });
        }
        ui.text(c, ui_app.nonEmpty(s.project_path) orelse "", .{ .size = 11, .mono = true, .color = theme.muted, .truncate = .ellipsis });
        const push = ui.div(c).row().w(0);
        push.end();
        const via = ui.div(c).row().gap(5).itemsCenter().px(8).py(2).rounded(3).bg(theme.white(0.04)).border(theme.hairline);
        defer via.end();
        kit.glowDot(c, 4, source_catalog.color(s.source), 4);
        ui.textf(c, .{ .size = 10.5, .mono = true, .tracking = 0.21, .color = theme.muted }, "via {s}", .{f.app.sourceName(s.source)});
    }
    kit.vspace(c, 12);
    ui.text(c, ui_app.nonEmpty(s.title) orelse "(untitled)", .{ .size = 22, .weight = .semibold, .line_height = 28.6, .tracking = -0.22, .wrap = true, .color = theme.fg });
    kit.vspace(c, 14);
    {
        const meta = ui.div(c).row().wFull().gap(10).itemsCenter().wrapRows(4);
        defer meta.end();
        const started = if (ui_app.nonEmpty(s.started_at)) |t| format.parseIso(t) orelse 0 else 0;
        const ended = if (ui_app.nonEmpty(s.ended_at)) |t| format.parseIso(t) orelse started else started;
        metaText(c, c.print("created {s}", .{format.relative(a, started, now)}));
        kit.dot(c, 2, theme.muted_2);
        metaText(c, c.print("last active {s}", .{format.relative(a, ended, now)}));
        kit.dot(c, 2, theme.muted_2);
        metaText(c, c.print("{d} messages", .{s.message_count}));
        if (ui_app.nonEmpty(s.git_branch)) |branch| {
            kit.dot(c, 2, theme.muted_2);
            metaText(c, branch);
        }
    }
    kit.vspace(c, 20);
    kit.hline(c, theme.hairline);
    kit.vspace(c, 28);
}

fn metaText(c: *ui.Context, text: []const u8) void {
    ui.text(c, text, .{ .size = 12, .mono = true, .tabular = true, .line_height = 16.8, .color = theme.muted });
}

fn subagentHeader(f: Frame) void {
    const c = f.c;
    {
        const line = ui.div(c).row().wFull();
        defer line.end();
        ui.key(c, "back-to-session");
        const back = ui.div(c).row().gap(6).itemsCenter().py(4).control();
        defer back.end();
        const it = back.interaction();
        c.addA11y(back.index, .button, "Back to session", "", false, true);
        ui.text(c, "← Back to session", .{ .size = 12, .mono = true, .color = if (it.hovered) theme.fg else theme.accent_2 });
        if (it.clicked) f.app.go(c, .session_detail);
    }
    kit.vspace(c, 12);
    ui.text(c, "SUBAGENT", .{ .size = 11, .tracking = 0.55, .color = theme.muted });
    kit.vspace(c, 12);
    ui.text(c, f.app.subagent_id.items, .{ .size = 22, .weight = .semibold, .line_height = 28.6, .tracking = -0.22, .wrap = true, .color = theme.fg });
    kit.vspace(c, 14);
    metaText(c, c.print("{d} messages", .{f.messages.len}));
    kit.vspace(c, 20);
    kit.hline(c, theme.hairline);
    kit.vspace(c, 28);
}

fn timelineItem(f: Frame, item: Item) void {
    switch (item.kind) {
        .summary => summaryItem(f, f.summaries[item.index]),
        .meta => metaItem(f, f.messages[item.index]),
        .workflow => {
            const msg = f.messages[item.index];
            const at = workflowCallIndex(msg) orelse return;
            workflowCard(f, msg.tool_calls[at].workflow.?);
        },
        .workflow_tools => {
            const msg = f.messages[item.index];
            const skip = workflowCallIndex(msg);
            const card = bubble(f.c, false);
            defer card.end();
            const list = ui.div(f.c).column().wFull().gap(5);
            defer list.end();
            for (msg.tool_calls, 0..) |call, i| {
                if (skip != null and skip.? == i) continue;
                genericTool(f, call);
            }
        },
        .skill => skillCard(f, f.messages[item.index]),
        .thinking => {
            const msg = f.messages[item.index];
            const card = bubble(f.c, false);
            defer card.end();
            thinkingBox(f, msg.uuid, msg.text orelse "");
        },
        .message => messageItem(f, f.messages[item.index]),
    }
}

fn bubble(c: *ui.Context, user: bool) ui.Div {
    return ui.div(c).column().wFull().px(15).py(13).rounded(8)
        .bg(if (user) theme.user_bubble else theme.asst_bubble)
        .border(if (user) theme.user_bubble_border else theme.asst_bubble_border);
}

fn chevron(c: *ui.Context, open: bool, closed: Color, opened: Color) void {
    _ = ui.svg(c, .{
        .key = if (open) "chevron-open" else "chevron-closed",
        .bytes = if (open) chevron_open_svg else chevron_svg,
        .size = 8,
        .color = if (open) opened else closed,
    });
}

fn leftBar(c: *ui.Context, width: f32, color: Color) void {
    _ = c.leaf(.{ .absolute = true, .offset = .{ .x = -1, .y = -1 }, .width = .{ .px = width }, .height = .{ .px = 6000 }, .background = color }, .none, "left-bar");
}

fn toggle(f: Frame, set: *Set, hash: u64) void {
    ui_app.toggleSet(set, f.app.gpa, hash);
    f.c.changed = true;
}

const Variant = markdown_view.Variant;

fn markdown(f: Frame, text: []const u8, variant: Variant) void {
    const c = f.c;
    const box = ui.div(c).column().wFull();
    c.node(box.index).style.selectable = true;
    defer box.end();
    const source = ui_app.utf8Prefix(std.mem.trim(u8, text, "\r\n"), text_cap);
    markdown_view.render(c, source, .{
        .variant = variant,
        .size = if (variant == .msg) f.size else 0,
    });
}

fn caps(c: *ui.Context, text: []const u8, size: f32, tracking: f32, weight: ui.Weight, color: Color) void {
    const upper = std.ascii.allocUpperString(c.alloc(), text) catch text;
    ui.text(c, upper, .{ .size = size, .mono = true, .tracking = tracking, .weight = weight, .color = color });
}

fn section(c: *ui.Context, text: []const u8) void {
    const box = ui.div(c).row().pb(5);
    defer box.end();
    caps(c, text, 10, 0.5, .medium, theme.muted);
}

fn messageItem(f: Frame, msg: types.AssembledMessage) void {
    const c = f.c;
    const user = isUser(msg);
    const card = bubble(c, user);
    defer card.end();
    {
        const head = ui.div(c).row().wFull().h(23.4).pb(8).gap(8).itemsCenter();
        defer head.end();
        ui.text(c, if (user) "YOU" else "ASSISTANT", .{ .size = 10, .mono = true, .weight = .semibold, .tracking = 0.6, .color = if (user) theme.accent_2 else theme.fg_2 });
        const gap = ui.div(c).row().grow();
        gap.end();
        if (ui_app.nonEmpty(msg.timestamp)) |stamp| {
            ui.text(c, format.clockTime(c.alloc(), stamp), .{ .size = 11, .mono = true, .tabular = true, .color = theme.muted });
        }
    }
    if (ui_app.nonEmpty(msg.thinking)) |thinking| {
        thinkingBox(f, msg.uuid, thinking);
        if (ui_app.nonEmpty(msg.text) != null) kit.vspace(c, 8);
    }
    if (ui_app.nonEmpty(msg.text)) |text| {
        markdown(f, text, .msg);
    } else if (msg.tool_calls.len == 0) {
        ui.text(c, "(no text content)", .{ .size = f.size, .italic = true, .color = theme.muted });
    }
    if (msg.tool_calls.len > 0) {
        const lead = ui_app.nonEmpty(msg.text) != null or ui_app.nonEmpty(msg.thinking) != null;
        const list = ui.div(c).column().wFull().gap(5).pt(if (lead) 10 else 2);
        defer list.end();
        for (msg.tool_calls) |call| toolCall(f, call);
    }
}

fn thinkingBox(f: Frame, uuid: []const u8, text: []const u8) void {
    const c = f.c;
    const hash = ui_app.hashKey("thinking:", uuid);
    const open = ui_app.inSet(&f.st.open, hash);
    const box = ui.div(c).column().wFull().p(1).rounded(5).bg(theme.black(0.15)).border(theme.hairline).clip();
    defer box.end();
    {
        ui.key(c, c.print("thinking:{s}", .{uuid}));
        const row = ui.div(c).row().wFull().h(28.7).px(10).gap(8).itemsCenter().control().hover(theme.white(0.03));
        defer row.end();
        c.addA11y(row.index, .button, "Thinking", "", open, true);
        chevron(c, open, theme.muted, theme.accent_2);
        ui.text(c, "THINKING", .{ .size = 10.5, .mono = true, .weight = .semibold, .tracking = 0.525, .color = theme.muted });
        if (row.clicked()) toggle(f, &f.st.open, hash);
    }
    if (open) {
        kit.hline(c, theme.hairline);
        const body = ui.div(c).column().wFull().px(14).pt(8).pb(12);
        defer body.end();
        markdown(f, text, .msg);
    }
}

fn charPrefix(text: []const u8, limit: usize) []const u8 {
    var i: usize = 0;
    var chars: usize = 0;
    while (i < text.len and chars < limit) : (chars += 1) {
        i = @min(text.len, i + (std.unicode.utf8ByteSequenceLength(text[i]) catch 1));
    }
    return text[0..i];
}

fn stripTags(a: Allocator, text: []const u8, limit: usize) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    var chars: usize = 0;
    while (i < text.len and chars < limit) {
        if (text[i] == '<') {
            if (std.mem.indexOfScalarPos(u8, text, i + 1, '>')) |end| {
                if (end > i + 1) {
                    i = end + 1;
                    continue;
                }
            }
        }
        const n = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        const stop = @min(text.len, i + n);
        out.appendSlice(a, text[i..stop]) catch break;
        i = stop;
        chars += 1;
    }
    return out.items;
}

fn metaItem(f: Frame, msg: types.AssembledMessage) void {
    const c = f.c;
    const hash = ui_app.hashKey("meta:", msg.uuid);
    const open = ui_app.inSet(&f.st.open, hash);
    const card = ui.div(c).column().wFull().px(11).py(5).rounded(8).border(theme.hairline);
    defer card.end();
    const box = ui.div(c).column().wFull().p(1).rounded(4).bg(theme.black(0.1)).border(theme.hairline).clip();
    defer box.end();
    {
        ui.key(c, c.print("meta:{s}", .{msg.uuid}));
        const row = ui.div(c).row().wFull().h(25.4).px(10).gap(8).itemsCenter().control().hover(theme.white(0.03));
        defer row.end();
        c.addA11y(row.index, .button, "System", "", open, true);
        chevron(c, open, theme.muted, theme.muted);
        ui.text(c, "SYSTEM", .{ .size = 10, .mono = true, .weight = .semibold, .tracking = 0.5, .color = theme.muted });
        const preview = ui_app.compactSingleLine(c.alloc(), stripTags(c.alloc(), ui_app.utf8Prefix(msg.text orelse "", 2048), 80), 400);
        kit.fillText(c, preview, .{ .size = 11, .color = theme.muted });
        if (row.clicked()) toggle(f, &f.st.open, hash);
    }
    if (open) {
        kit.hline(c, theme.hairline);
        const body = ui.div(c).column().wFull().px(12).pt(6).pb(10);
        defer body.end();
        markdown(f, msg.text orelse "", .compact);
    }
}

fn summaryItem(f: Frame, sum: types.SessionSummaryRecord) void {
    const c = f.c;
    const hash = ui_app.hashKey("summary:", sum.id);
    const open = ui_app.inSet(&f.st.open, hash);
    const box = ui.div(c).column().wFull().p(1).rounded(5).bg(theme.accent.alpha(0.04)).border(theme.hairline).clip();
    defer box.end();
    leftBar(c, 3, theme.accent_soft);
    {
        ui.key(c, c.print("summary:{s}", .{sum.id}));
        const row = ui.div(c).row().wFull().h(28.7).px(12).gap(8).itemsCenter().control().hover(theme.accent.alpha(0.06));
        defer row.end();
        c.addA11y(row.index, .button, "Summary", "", open, true);
        chevron(c, open, theme.muted, theme.accent_2);
        ui.text(c, "SUMMARY", .{ .size = 10.5, .mono = true, .weight = .semibold, .tracking = 0.525, .color = theme.accent_2 });
        if (ui_app.nonEmpty(sum.source)) |source| ui.text(c, f.app.sourceName(source), .{ .size = 10.5, .mono = true, .color = theme.muted });
        if (row.clicked()) toggle(f, &f.st.open, hash);
    }
    if (open) {
        kit.hline(c, theme.hairline);
        const body = ui.div(c).column().wFull().px(14).pt(8).pb(12);
        defer body.end();
        markdown(f, sum.content, .compact);
    }
}

fn parseInput(c: *ui.Context, call: types.AssembledToolCall) Json {
    if (call.input_json.len == 0) return .null;
    return std.json.parseFromSliceLeaky(Json, c.alloc(), call.input_json, .{}) catch .null;
}

fn field(value: Json, key: []const u8) ?[]const u8 {
    if (value != .object) return null;
    const found = value.object.get(key) orelse return null;
    if (found != .string or found.string.len == 0) return null;
    return found.string;
}

fn skillCard(f: Frame, msg: types.AssembledMessage) void {
    const c = f.c;
    const input = parseInput(c, msg.tool_calls[0]);
    const hash = ui_app.hashKey("skill:", msg.uuid);
    const open = ui_app.inSet(&f.st.open, hash);
    const card = ui.div(c).row().wFull().itemsStart().gap(12).px(15).py(13).rounded(8).bg(cyan.alpha(0.04)).border(cyan.alpha(0.15)).clip();
    defer card.end();
    _ = c.leaf(.{ .absolute = true, .offset = .{ .x = -15, .y = -13 }, .width = .{ .px = 3 }, .height = .{ .px = 6000 }, .background = cyan.alpha(0.5) }, .none, "left-bar");
    {
        const tile = ui.div(c).size(28, 28).center().rounded(6).bg(cyan.alpha(0.1));
        defer tile.end();
        _ = ui.svg(c, .{ .key = "skill-card", .bytes = skill_svg, .size = 14, .color = cyan_text });
    }
    const body = ui.div(c).column().grow().clip();
    defer body.end();
    {
        const head = ui.div(c).row().gap(8).itemsCenter().pb(4);
        defer head.end();
        const badge = ui.div(c).row().px(6).py(1).rounded(3).bg(cyan.alpha(0.15));
        ui.text(c, "SKILL", .{ .size = 10, .mono = true, .weight = .semibold, .tracking = 0.4, .color = cyan_text });
        badge.end();
        ui.text(c, field(input, "skill") orelse "?", .{ .size = 14, .weight = .medium, .color = theme.fg });
    }
    if (field(input, "args")) |args| {
        ui.text(c, ui_app.utf8Prefix(args, 600), .{ .size = 12, .line_height = 18, .wrap = true, .max_lines = 2, .color = theme.fg_2 });
    }
    if (ui_app.nonEmpty(msg.skill_md)) |skill_md| {
        kit.vspace(c, 8);
        {
            const line = ui.div(c).row().wFull();
            defer line.end();
            ui.key(c, c.print("skill:{s}", .{msg.uuid}));
            const row = ui.div(c).row().gap(6).itemsCenter().py(2).control();
            defer row.end();
            const it = row.interaction();
            c.addA11y(row.index, .button, "SKILL.md", "", open, true);
            chevron(c, open, theme.muted, theme.muted);
            ui.text(c, "SKILL.md", .{ .size = 10.5, .mono = true, .color = if (it.hovered) theme.fg_2 else theme.muted });
            if (it.clicked) toggle(f, &f.st.open, hash);
        }
        if (open) {
            kit.vspace(c, 8);
            ui.key(c, c.print("skill-md:{s}", .{msg.uuid}));
            const md = ui.div(c).column().wFull().p(13).maxH(400).scrollY().rounded(5).bg(theme.black(0.3)).border(theme.hairline);
            defer md.end();
            markdown(f, skill_md, .compact);
        }
    }
}

fn toolCall(f: Frame, call: types.AssembledToolCall) void {
    if (isSkill(call)) return skillBadge(f, call);
    if (call.subagent != null or std.mem.eql(u8, call.name, "Agent") or std.mem.eql(u8, call.name, "Task")) return agentCall(f, call);
    if (call.workflow != null or std.mem.eql(u8, call.name, "Workflow")) return workflowCall(f, call);
    genericTool(f, call);
}

fn skillBadge(f: Frame, call: types.AssembledToolCall) void {
    const c = f.c;
    const line = ui.div(c).row().wFull();
    defer line.end();
    const badge = ui.div(c).row().gap(6).itemsCenter().px(11).py(5).rounded(4).bg(theme.surface).border(theme.hairline);
    defer badge.end();
    ui.text(c, "skill", .{ .size = 11, .mono = true, .color = theme.muted });
    ui.text(c, field(parseInput(c, call), "skill") orelse "?", .{ .size = 11, .mono = true, .weight = .medium, .color = theme.accent_2 });
}

fn errorChip(c: *ui.Context) void {
    const chip = ui.div(c).row().px(6).py(1).rounded(3).bg(theme.danger.alpha(0.18));
    defer chip.end();
    ui.text(c, "ERROR", .{ .size = 10, .weight = .medium, .tracking = 0.4, .color = theme.danger });
}

fn statusChip(c: *ui.Context, status: []const u8, upper: bool, pad_x: f32, pad_y: f32) void {
    const done = std.mem.eql(u8, status, "completed") or std.mem.eql(u8, status, "done");
    const failed = std.mem.eql(u8, status, "failed") or std.mem.eql(u8, status, "error");
    const chip = ui.div(c).row().px(pad_x).py(pad_y).rounded(3).bg(if (done) theme.success.alpha(0.14) else if (failed) theme.danger_soft else theme.clear);
    defer chip.end();
    const text = if (upper) std.ascii.allocUpperString(c.alloc(), status) catch status else status;
    ui.text(c, text, .{ .size = 10, .mono = true, .weight = if (upper) .medium else .regular, .tracking = if (upper) 0.4 else 0, .color = if (done) theme.success else if (failed) theme.danger else theme.fg_2 });
}

fn toolIcon(name: []const u8) ?kit.Icon {
    if (std.mem.eql(u8, name, "Bash") or std.mem.eql(u8, name, "exec")) return .terminal;
    if (std.mem.eql(u8, name, "Read")) return .file;
    if (std.mem.eql(u8, name, "Edit")) return .file_edit;
    if (std.mem.eql(u8, name, "Write")) return .file_write;
    return null;
}

fn isError(call: types.AssembledToolCall) bool {
    return if (call.result) |r| r.is_error else false;
}

fn output(call: types.AssembledToolCall) []const u8 {
    return if (call.result) |r| ui_app.utf8Prefix(r.content, text_cap) else "";
}

fn genericTool(f: Frame, call: types.AssembledToolCall) void {
    const c = f.c;
    const hash = ui_app.hashKey("tool:", call.id);
    const open = ui_app.inSet(&f.st.open, hash);
    const failed = isError(call);
    const box = ui.div(c).column().wFull().p(1).rounded(5).clip()
        .bg(if (failed) theme.danger_soft else theme.black(0.2))
        .border(if (failed) theme.danger.alpha(0.3) else theme.hairline);
    defer box.end();
    {
        ui.key(c, c.print("tool:{s}", .{call.id}));
        const row = ui.div(c).row().wFull().h(27.4).px(10).gap(8).itemsCenter().control().hover(theme.white(0.03));
        defer row.end();
        c.addA11y(row.index, .button, call.name, "", open, true);
        chevron(c, open, theme.muted, theme.accent_2);
        const tint = if (failed) theme.danger else theme.accent_2;
        if (toolIcon(call.name)) |which| kit.icon(c, which, 14, tint);
        ui.text(c, call.name, .{ .size = 11, .mono = true, .weight = .semibold, .color = tint });
        kit.fillText(c, ui_app.compactSingleLine(c.alloc(), call.arg_preview, 240), .{ .size = 11, .mono = true, .color = theme.fg_2 });
        if (failed) errorChip(c);
        if (row.clicked()) toggle(f, &f.st.open, hash);
    }
    if (!open) return;
    kit.hline(c, theme.hairline);
    const body = ui.div(c).column().wFull().bg(theme.black(0.32));
    defer body.end();
    const raw_hash = ui_app.hashKey("raw:", call.id);
    const raw = ui_app.inSet(&f.st.raw, raw_hash);
    {
        const strip = ui.div(c).row().wFull().h(32).px(10).gap(8).itemsCenter().bg(theme.black(0.18));
        defer strip.end();
        caps(c, call.name, 10, 0.5, .regular, theme.muted);
        const gap = ui.div(c).row().grow();
        gap.end();
        ui.key(c, c.print("raw:{s}", .{call.id}));
        const b = ui.div(c).row().px(8).py(3).rounded(3).control()
            .bg(if (raw) theme.accent_soft else theme.clear)
            .hover(if (raw) theme.accent_soft else theme.surface_strong)
            .border(if (raw) theme.accent_soft else theme.hairline);
        defer b.end();
        const it = b.interaction();
        c.addA11y(b.index, .button, "Raw", "", raw, true);
        ui.text(c, "{ } Raw", .{ .size = 10, .mono = true, .color = if (raw) theme.accent_2 else if (it.hovered) theme.fg_2 else theme.muted });
        if (it.clicked) toggle(f, &f.st.raw, raw_hash);
    }
    kit.hline(c, theme.hairline);
    const input = parseInput(c, call);
    if (raw) {
        ui.key(c, c.print("rawbody:{s}", .{call.id}));
        const dump = ui.div(c).column().wFull().px(14).py(12).maxH(400).scrollY();
        c.node(dump.index).style.selectable = true;
        defer dump.end();
        section(c, "Input");
        const pretty = if (input == .null) call.input_json else std.json.Stringify.valueAlloc(c.alloc(), input, .{ .whitespace = .indent_2 }) catch call.input_json;
        pre(c, ui_app.utf8Prefix(pretty, text_cap));
        if (call.result) |result| {
            kit.vspace(c, 12);
            section(c, if (result.is_error) "Error" else "Output");
            pre(c, if (result.content.len == 0) "(empty)" else output(call));
        }
        return;
    }
    const pane = ui.div(c).column().wFull().px(12).py(10);
    defer pane.end();
    prettyTool(f, call, input, hash);
}

fn pre(c: *ui.Context, text: []const u8) void {
    ui.text(c, text, .{ .size = 11.5, .mono = true, .line_height = mono_lh, .wrap = true, .color = theme.fg_2 });
}

fn hint(c: *ui.Context, text: []const u8) void {
    ui.text(c, text, .{ .size = 11, .italic = true, .color = theme.muted });
}

fn resultChip(c: *ui.Context, text: []const u8, failed: bool, margin: f32) void {
    if (text.len == 0) return;
    const line = ui.div(c).row().wFull().pt(margin);
    defer line.end();
    const chip = ui.div(c).row().px(11).py(6).rounded(4)
        .bg((if (failed) theme.danger else theme.success).alpha(0.12))
        .border((if (failed) theme.danger.alpha(0.25) else theme.success.alpha(0.18)));
    c.node(chip.index).style.selectable = true;
    defer chip.end();
    ui.text(c, text, .{ .size = 11.5, .line_height = 15, .wrap = true, .color = theme.fg_2 });
}

fn prettyTool(f: Frame, call: types.AssembledToolCall, input: Json, hash: u64) void {
    const c = f.c;
    const failed = isError(call);
    const out = output(call);
    if (std.mem.eql(u8, call.name, "Read")) {
        if (out.len == 0) return hint(c, "No content returned.");
        return fileContent(f, hash, out, "File contents", true, 12, true);
    }
    if (std.mem.eql(u8, call.name, "Write")) {
        {
            const head = ui.div(c).row().wFull().gap(8).itemsCenter().pb(6);
            defer head.end();
            ui.text(c, "WRITING", .{ .size = 10, .mono = true, .tracking = 0.5, .color = theme.muted });
            const chip = ui.div(c).row().px(9).py(4).rounded(4).bg(theme.white(0.04)).border(theme.hairline).clip();
            defer chip.end();
            ui.text(c, field(input, "file_path") orelse field(input, "path") orelse "?", .{ .size = 11.5, .mono = true, .color = theme.fg, .truncate = .middle });
        }
        if (field(input, "content")) |content| fileContent(f, hash, ui_app.utf8Prefix(content, text_cap), "New file", false, 0, false);
        return resultChip(c, out, failed, 10);
    }
    if (std.mem.eql(u8, call.name, "Edit")) {
        if (call.diff) |diff| diffView(f, hash, diff);
        return resultChip(c, out, failed, 10);
    }
    if (std.mem.eql(u8, call.name, "Bash")) {
        if (field(input, "description")) |description| {
            ui.text(c, description, .{ .size = 11.5, .wrap = true, .color = theme.muted });
            kit.vspace(c, 8);
        }
        return terminal(f, hash, field(input, "command") orelse call.command orelse "", out, failed);
    }
    if (std.mem.eql(u8, call.name, "exec")) {
        return codeAct(f, hash, if (input == .string) input.string else "", if (call.result) |r| r.content else "", failed);
    }
    if (input == .string) {
        fileContent(f, hash, ui_app.utf8Prefix(input.string, text_cap), "Input", false, 12, true);
    } else {
        bodyLabel(c, "Input");
        if (input == .object) fieldGrid(f, hash, input.object.keys(), input.object.values(), &.{});
    }
    if (out.len > 0) {
        kit.vspace(c, 12);
        bodyLabel(c, "Output");
        renderOutput(f, ui_app.hashKey("out:", call.id), out, failed);
    }
}

fn bodyLabel(c: *ui.Context, text: []const u8) void {
    const box = ui.div(c).row().pb(6);
    defer box.end();
    caps(c, text, 9.5, 0.76, .semibold, theme.muted);
}

const FileText = struct { gutter: []const u8, code: []const u8, total: usize };
const Numbered = struct { num: []const u8, code: []const u8 };

fn lineNumber(line: []const u8) ?Numbered {
    const start = line.len - std.mem.trimStart(u8, line, " ").len;
    var end = start;
    while (end < line.len and std.ascii.isDigit(line[end])) end += 1;
    if (end == start or end >= line.len or line[end] != '\t') return null;
    return .{ .num = line[start..end], .code = line[end + 1 ..] };
}

fn digits(n: usize) usize {
    var v = n;
    var count: usize = 1;
    while (v >= 10) : (v /= 10) count += 1;
    return count;
}

fn fileText(a: Allocator, text: []const u8, strip: bool) !FileText {
    const total = 1 + std.mem.count(u8, text, "\n");
    var numbered = strip and total > 1;
    if (numbered) {
        var probe = std.mem.splitScalar(u8, text, '\n');
        var seen: usize = 0;
        while (probe.next()) |line| : (seen += 1) {
            if (seen == 5) break;
            if (line.len > 0 and lineNumber(line) == null) {
                numbered = false;
                break;
            }
        }
    }
    var width = digits(@min(total, line_cap));
    if (numbered) {
        var probe = std.mem.splitScalar(u8, text, '\n');
        var seen: usize = 0;
        while (probe.next()) |line| : (seen += 1) {
            if (seen == line_cap) break;
            if (lineNumber(line)) |found| width = @max(width, found.num.len);
        }
    }
    var gutter: std.ArrayList(u8) = .empty;
    var code: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var index: usize = 0;
    while (lines.next()) |raw| : (index += 1) {
        if (index == line_cap) break;
        const line = std.mem.trimEnd(u8, raw, "\r");
        if (index > 0) {
            try gutter.append(a, '\n');
            try code.append(a, '\n');
        }
        var buffer: [24]u8 = undefined;
        var num: []const u8 = "";
        var shown = line;
        if (numbered) {
            if (lineNumber(line)) |found| {
                num = found.num;
                shown = found.code;
            }
        } else {
            num = std.fmt.bufPrint(&buffer, "{d}", .{index + 1}) catch "";
        }
        try gutter.appendNTimes(a, ' ', width -| num.len);
        try gutter.appendSlice(a, num);
        try code.appendSlice(a, shown);
    }
    return .{ .gutter = gutter.items, .code = code.items, .total = total };
}

fn fileContent(f: Frame, hash: u64, text: []const u8, title: ?[]const u8, strip: bool, threshold: usize, expandable: bool) void {
    const c = f.c;
    const parts = fileText(c.alloc(), text, strip) catch return;
    const more_hash = hash ^ 0x5bd1e995;
    const can_expand = expandable and parts.total > threshold;
    const collapsed = if (expandable) can_expand and !ui_app.inSet(&f.st.expanded, more_hash) else true;
    const box = ui.div(c).column().wFull().p(1).rounded(5).bg(theme.black(0.4)).border(theme.hairline).clip();
    defer box.end();
    if (title) |name| {
        const head = ui.div(c).row().wFull().px(10).py(6).gap(10).itemsCenter().bg(theme.white(0.02));
        caps(c, name, 10, 0.4, .medium, theme.fg_2);
        const gap = ui.div(c).row().grow();
        gap.end();
        ui.textf(c, .{ .size = 10.5, .mono = true, .color = theme.muted }, "{d} lines", .{parts.total});
        head.end();
        kit.hline(c, theme.hairline);
    }
    codeFrame(c, c.print("file:{x}", .{hash}), parts.gutter, parts.code, &.{}, if (collapsed) 180 else 320, .{
        .gutter_bg = theme.white(0.015),
        .gutter_pad = .{ 12, 10 },
        .pad_y = 6,
        .color = theme.fg_2,
    });
    if (can_expand) {
        kit.hline(c, theme.hairline);
        ui.key(c, c.print("more:{x}", .{hash}));
        const b = ui.div(c).row().wFull().py(6).justifyCenter().control().bg(theme.white(0.02)).hover(theme.surface_strong);
        defer b.end();
        const it = b.interaction();
        const caption = if (collapsed) c.print("Show all {d} lines", .{parts.total}) else "Collapse";
        c.addA11y(b.index, .button, caption, "", !collapsed, true);
        ui.text(c, caption, .{ .size = 10.5, .mono = true, .color = if (it.hovered) theme.fg_2 else theme.muted });
        if (it.clicked) toggle(f, &f.st.expanded, more_hash);
    }
}

const FrameLook = struct {
    gutter_bg: Color,
    gutter_pad: [2]f32,
    pad_y: f32,
    color: Color,
    bg: Color = theme.clear,
};

fn codeFrame(c: *ui.Context, key: []const u8, gutter: []const u8, code: []const u8, spans: []const ui.Span, max_h: f32, look: FrameLook) void {
    ui.key(c, key);
    const scroller = ui.div(c).row().wFull().maxH(max_h).scrollY().bg(look.bg);
    defer scroller.end();
    const style: ui.TextStyle = .{ .size = 11.5, .mono = true, .line_height = mono_lh, .color = look.color };
    {
        const side = ui.div(c).column().pl(look.gutter_pad[0]).pr(look.gutter_pad[1]).py(look.pad_y).bg(look.gutter_bg);
        defer side.end();
        var numbers = style;
        numbers.color = theme.muted;
        ui.text(c, gutter, numbers);
    }
    kit.vline(c, theme.hairline);
    const body = ui.div(c).column().grow().px(12).py(look.pad_y).clip();
    c.node(body.index).style.selectable = true;
    defer body.end();
    ui.richText(c, code, spans, style);
}

fn diffView(f: Frame, hash: u64, diff: types.ToolDiff) void {
    const c = f.c;
    const box = ui.div(c).column().wFull().p(1).rounded(5).bg(theme.black(0.4)).border(theme.hairline).clip();
    defer box.end();
    {
        const head = ui.div(c).row().wFull().px(10).py(6).gap(8).itemsCenter().bg(theme.white(0.02));
        defer head.end();
        ui.text(c, "DIFF", .{ .size = 10, .mono = true, .weight = .medium, .tracking = 0.4, .color = theme.fg_2 });
        const gap = ui.div(c).row().grow();
        gap.end();
        ui.textf(c, .{ .size = 10.5, .mono = true, .color = diff_add_text }, "+{d}", .{diff.adds});
        ui.textf(c, .{ .size = 10.5, .mono = true, .color = (Color.hex(0xf9a8d4)).alpha(0.7) }, "−{d}", .{diff.dels});
    }
    kit.hline(c, theme.hairline);
    ui.key(c, c.print("diff:{x}", .{hash}));
    const scroller = ui.div(c).column().wFull().maxH(380).scrollY();
    c.node(scroller.index).style.selectable = true;
    defer scroller.end();
    const shown = diff.lines[0..@min(diff.lines.len, 600)];
    var width: usize = 3;
    for (shown) |line| width = @max(width, digits(@max(line.old_line orelse 0, line.new_line orelse 0)));
    const a = c.alloc();
    for (shown) |line| {
        const row = ui.div(c).row().wFull();
        defer row.end();
        const gutter_bg: Color, const gutter_fg: Color, const line_bg: Color, const line_fg: Color = switch (line.kind) {
            .add => .{ (Color.hex(0x6366f1)).alpha(0.04), (Color.hex(0x6366f1)).alpha(0.55), diff_add_bg, diff_add_text },
            .del => .{ (Color.hex(0xec4899)).alpha(0.04), (Color.hex(0xec4899)).alpha(0.45), diff_del_bg, diff_del_text },
            .context => .{ theme.white(0.015), theme.muted, theme.clear, theme.fg_2 },
        };
        {
            const side = ui.div(c).row().pl(12).pr(10).bg(gutter_bg);
            defer side.end();
            var numbers: std.ArrayList(u8) = .empty;
            padNumber(a, &numbers, line.old_line, width);
            numbers.append(a, ' ') catch {};
            padNumber(a, &numbers, line.new_line, width);
            ui.text(c, numbers.items, .{ .size = 11.5, .mono = true, .line_height = mono_lh, .color = gutter_fg });
        }
        kit.vline(c, theme.hairline);
        const body = ui.div(c).row().grow().px(12).bg(line_bg).clip();
        defer body.end();
        const text = c.print("  {s}", .{ui_app.utf8Prefix(line.text, 2000)});
        const spans: []const ui.Span = if (line.kind == .del) a.dupe(ui.Span, &.{.{ .start = 2, .end = @intCast(text.len), .strike = true }}) catch &.{} else &.{};
        ui.richText(c, text, spans, .{ .size = 11.5, .mono = true, .line_height = mono_lh, .color = line_fg });
    }
}

fn padNumber(a: Allocator, out: *std.ArrayList(u8), value: ?u32, width: usize) void {
    var buffer: [16]u8 = undefined;
    const text = if (value) |n| std.fmt.bufPrint(&buffer, "{d}", .{n}) catch "" else "";
    out.appendNTimes(a, ' ', width -| text.len) catch {};
    out.appendSlice(a, text) catch {};
}

fn lineEnd(text: []const u8, from: usize) usize {
    return std.mem.indexOfScalarPos(u8, text, from, '\n') orelse text.len;
}

const Mark = struct { needle: []const u8, color: Color };

fn terminalSpans(a: Allocator, text: []const u8) []const ui.Span {
    var spans: std.ArrayList(ui.Span) = .empty;
    const marks = [_]Mark{
        .{ .needle = "✓", .color = theme.success },
        .{ .needle = "✗", .color = theme.danger },
        .{ .needle = "FAIL", .color = theme.danger },
        .{ .needle = "Error:", .color = theme.danger },
    };
    var start: usize = 0;
    while (start < text.len) {
        const end = lineEnd(text, start);
        const line = text[start..end];
        var best: ?usize = null;
        var color: Color = theme.success;
        for (marks) |mark| {
            if (std.mem.indexOf(u8, line, mark.needle)) |at| {
                if (best == null or at < best.?) {
                    best = at;
                    color = mark.color;
                }
            }
        }
        if (best) |at| spans.append(a, .{ .start = @intCast(start + at), .end = @intCast(end), .color = color }) catch break;
        start = end + 1;
    }
    return spans.items;
}

fn terminal(f: Frame, hash: u64, command: []const u8, out: []const u8, failed: bool) void {
    const c = f.c;
    const box = ui.div(c).column().wFull().p(1).rounded(5).bg(.hex(0x07090f)).border(theme.hairline).clip();
    c.node(box.index).style.selectable = true;
    defer box.end();
    {
        const line = ui.div(c).row().wFull().gap(8).px(12).py(8).bg(theme.white(0.03));
        defer line.end();
        ui.text(c, "$", .{ .size = 11.5, .mono = true, .weight = .semibold, .line_height = mono_lh, .color = theme.success });
        const cmd = ui.div(c).column().grow();
        defer cmd.end();
        ui.text(c, ui_app.utf8Prefix(command, 16 * 1024), .{ .size = 11.5, .mono = true, .line_height = mono_lh, .wrap = true, .color = theme.fg });
    }
    if (out.len == 0) return;
    kit.hline(c, theme.white(0.06));
    const area = ui.div(c).row().wFull().pl(10);
    defer area.end();
    _ = c.leaf(.{ .width = .{ .px = 2 }, .height = .fill, .background = if (failed) theme.danger.alpha(0.3) else theme.white(0.06) }, .none, null);
    ui.key(c, c.print("term:{x}", .{hash}));
    const scroller = ui.div(c).column().grow().px(12).py(8).maxH(300).scrollY();
    defer scroller.end();
    ui.richText(c, out, terminalSpans(c.alloc(), out), .{
        .size = 11.5,
        .mono = true,
        .line_height = mono_lh,
        .wrap = true,
        .color = if (failed) .hex(0xfca5a5) else theme.white(0.68),
    });
}

const js_keywords = [_][]const u8{
    "as",       "async",    "await",  "break",   "case",       "catch",     "class",   "const",      "continue",
    "debugger", "default",  "delete", "do",      "else",       "export",    "extends", "finally",    "for",
    "from",     "function", "get",    "if",      "implements", "import",    "in",      "instanceof", "interface",
    "let",      "new",      "of",     "package", "private",    "protected", "public",  "return",     "set",
    "static",   "super",    "switch", "throw",   "try",        "typeof",    "var",     "void",       "while",
    "with",     "yield",
};
const js_literals = [_][]const u8{ "false", "Infinity", "NaN", "null", "true", "undefined" };
const js_globals = [_][]const u8{
    "ALL_TOOLS", "Array",      "Boolean", "Date", "Error",  "JSON",          "Map",            "Math",  "Number",
    "Object",    "Promise",    "RegExp",  "Set",  "String", "clearTimeout",  "generatedImage", "image", "load",
    "notify",    "setTimeout", "store",   "text", "tools",  "yield_control",
};

fn oneOf(list: []const []const u8, word: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, word)) return true;
    }
    return false;
}

fn identStart(ch: u8) bool {
    return std.ascii.isAlphabetic(ch) or ch == '_' or ch == '$';
}

fn identPart(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '$';
}

fn stringEnd(code: []const u8, from: usize, quote: u8) usize {
    var i = from + 1;
    while (i < code.len) {
        if (code[i] == '\\') {
            i = @min(i + 2, code.len);
            continue;
        }
        if (code[i] == quote) return i + 1;
        i += 1;
    }
    return code.len;
}

fn jsSpans(a: Allocator, code: []const u8) []const ui.Span {
    var spans: std.ArrayList(ui.Span) = .empty;
    var i: usize = 0;
    while (i < code.len) {
        const ch = code[i];
        const next: u8 = if (i + 1 < code.len) code[i + 1] else 0;
        const start = i;
        var color: ?Color = null;
        var italic = false;
        if (ch == '/' and next == '/') {
            i = lineEnd(code, i);
            color = tok_comment;
            italic = true;
        } else if (ch == '/' and next == '*') {
            i = if (std.mem.indexOfPos(u8, code, i + 2, "*/")) |end| end + 2 else code.len;
            color = tok_comment;
            italic = true;
        } else if (ch == '"' or ch == '\'' or ch == 96) {
            i = stringEnd(code, i, ch);
            color = tok_string;
        } else if (std.ascii.isDigit(ch) or (ch == '.' and std.ascii.isDigit(next))) {
            i += 1;
            while (i < code.len and (std.ascii.isAlphanumeric(code[i]) or code[i] == '_' or code[i] == '.')) i += 1;
            color = tok_number;
        } else if (identStart(ch)) {
            i += 1;
            while (i < code.len and identPart(code[i])) i += 1;
            const word = code[start..i];
            if (oneOf(&js_keywords, word)) color = tok_keyword else if (oneOf(&js_literals, word)) color = tok_number else if (oneOf(&js_globals, word)) color = tok_global;
        } else {
            i += 1;
        }
        if (color) |tint| spans.append(a, .{ .start = @intCast(start), .end = @intCast(i), .color = tint, .italic = italic }) catch break;
    }
    return spans.items;
}

fn jsonSpans(a: Allocator, json: []const u8, spans: *std.ArrayList(ui.Span)) void {
    var i: usize = 0;
    while (i < json.len) {
        const ch = json[i];
        const start = i;
        var color: ?Color = null;
        if (ch == '"') {
            i = stringEnd(json, i, '"');
            var ahead = i;
            while (ahead < json.len and std.ascii.isWhitespace(json[ahead])) ahead += 1;
            color = if (ahead < json.len and json[ahead] == ':') tok_global else tok_string;
        } else if (ch == '-' or std.ascii.isDigit(ch)) {
            i += 1;
            while (i < json.len and (std.ascii.isDigit(json[i]) or json[i] == '.' or json[i] == 'e' or json[i] == 'E' or json[i] == '+' or json[i] == '-')) i += 1;
            color = tok_number;
        } else if (std.mem.startsWith(u8, json[i..], "true") or std.mem.startsWith(u8, json[i..], "null")) {
            i += 4;
            color = tok_keyword;
        } else if (std.mem.startsWith(u8, json[i..], "false")) {
            i += 5;
            color = tok_keyword;
        } else {
            i += 1;
        }
        if (color) |tint| spans.append(a, .{ .start = @intCast(start), .end = @intCast(i), .color = tint }) catch return;
    }
}

const Status = enum { complete, failed, running };
const Header = struct { status: Status, cell: ?[]const u8 = null, rest: []const u8, matched: bool = false };
const StatusWord = struct { word: []const u8, status: Status };

fn scriptHeader(text: []const u8, failed: bool) Header {
    const fallback: Header = .{ .status = if (failed) .failed else .complete, .rest = text };
    if (!std.mem.startsWith(u8, text, "Script ")) return fallback;
    var rest = text["Script ".len..];
    const words = [_]StatusWord{
        .{ .word = "completed", .status = .complete },
        .{ .word = "failed", .status = .failed },
        .{ .word = "running", .status = .running },
    };
    var status: ?Status = null;
    for (words) |entry| {
        if (std.mem.startsWith(u8, rest, entry.word)) {
            status = entry.status;
            rest = rest[entry.word.len..];
            break;
        }
    }
    const found = status orelse return fallback;
    var cell: ?[]const u8 = null;
    if (std.mem.startsWith(u8, rest, " with cell ID ")) {
        rest = rest[" with cell ID ".len..];
        const end = std.mem.indexOfScalar(u8, rest, '\n') orelse return fallback;
        if (end == 0) return fallback;
        cell = rest[0..end];
        rest = rest[end..];
    }
    if (!std.mem.startsWith(u8, rest, "\nWall time ")) return fallback;
    rest = rest["\nWall time ".len..];
    const end = std.mem.indexOfScalar(u8, rest, '\n') orelse return fallback;
    if (end == 0) return fallback;
    rest = rest[end..];
    if (!std.mem.startsWith(u8, rest, "\nOutput:")) return fallback;
    rest = rest["\nOutput:".len..];
    if (std.mem.startsWith(u8, rest, "\n")) rest = rest[1..];
    return .{ .status = found, .cell = cell, .rest = rest, .matched = true };
}

const Prefix = struct { value: []const u8, next: usize, complete: bool };

fn jsonStringPrefix(a: Allocator, source: []const u8, from: usize) Prefix {
    var out: std.ArrayList(u8) = .empty;
    var i = from;
    var complete = false;
    while (i < source.len) {
        const ch = source[i];
        i += 1;
        if (ch == '"') {
            complete = true;
            break;
        }
        if (ch != '\\') {
            out.append(a, ch) catch break;
            continue;
        }
        if (i >= source.len) break;
        const escaped = source[i];
        i += 1;
        switch (escaped) {
            'n' => out.append(a, '\n') catch break,
            'r' => out.append(a, '\r') catch break,
            't' => out.append(a, '\t') catch break,
            'b' => out.append(a, 8) catch break,
            'f' => out.append(a, 12) catch break,
            'u' => {
                if (i + 4 > source.len) continue;
                const unit = std.fmt.parseInt(u16, source[i .. i + 4], 16) catch continue;
                i += 4;
                var buffer: [4]u8 = undefined;
                const point: u21 = if (unit >= 0xd800 and unit <= 0xdfff) 0xfffd else unit;
                const n = std.unicode.utf8Encode(point, &buffer) catch continue;
                out.appendSlice(a, buffer[0..n]) catch break;
            },
            else => out.append(a, escaped) catch break,
        }
    }
    return .{ .value = out.items, .next = i, .complete = complete };
}

const Blocks = struct { texts: []const []const u8, truncated: bool = false, other: bool = false };

fn inputTextBlocks(a: Allocator, raw: []const u8) Blocks {
    var texts: std.ArrayList([]const u8) = .empty;
    if (std.json.parseFromSliceLeaky(Json, a, raw, .{})) |parsed| {
        if (parsed == .array) {
            for (parsed.array.items) |entry| {
                if (entry != .object) continue;
                const kind = entry.object.get("type") orelse continue;
                const text = entry.object.get("text") orelse continue;
                if (kind != .string or text != .string or !std.mem.eql(u8, kind.string, "input_text")) continue;
                texts.append(a, text.string) catch break;
            }
            if (texts.items.len > 0) return .{ .texts = texts.items, .other = texts.items.len != parsed.array.items.len };
        }
    } else |_| {}
    const marker = "\"text\":\"";
    var cursor: usize = 0;
    while (std.mem.indexOfPos(u8, raw, cursor, "\"type\":\"input_text\"") != null) {
        const at = std.mem.indexOfPos(u8, raw, cursor, marker) orelse break;
        const decoded = jsonStringPrefix(a, raw, at + marker.len);
        texts.append(a, decoded.value) catch break;
        cursor = @max(decoded.next, at + marker.len);
        if (!decoded.complete) break;
    }
    if (texts.items.len > 0) return .{ .texts = texts.items, .truncated = true };
    texts.append(a, raw) catch {};
    return .{ .texts = texts.items };
}

fn prettyJson(a: Allocator, text: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, text, " \t\r\n");
    if (trimmed.len == 0) return null;
    const parsed = std.json.parseFromSliceLeaky(Json, a, trimmed, .{}) catch return null;
    return std.json.Stringify.valueAlloc(a, parsed, .{ .whitespace = .indent_2 }) catch null;
}

fn actHead(c: *ui.Context, title: []const u8) ui.Div {
    const head = ui.div(c).row().wFull().h(32).pl(12).pr(10).gap(8).itemsCenter().bg(act_head);
    ui.text(c, title, .{ .size = 9.5, .mono = true, .weight = .semibold, .tracking = 0.855, .color = theme.fg_2 });
    return head;
}

fn codeAct(f: Frame, hash: u64, source: []const u8, raw: []const u8, failed: bool) void {
    const c = f.c;
    const a = c.alloc();
    const extracted = inputTextBlocks(a, ui_app.utf8Prefix(raw, text_cap));
    const header = scriptHeader(if (extracted.texts.len > 0) extracted.texts[0] else "", failed);
    const box = ui.div(c).column().wFull().p(1).rounded(6).bg(act_bg).border(theme.hairline_strong).clip();
    defer box.end();
    actHead(c, "SOURCE").end();
    const parts = fileText(a, ui_app.utf8Prefix(source, text_cap), false) catch return;
    codeFrame(c, c.print("act:{x}", .{hash}), parts.gutter, parts.code, jsSpans(a, parts.code), 220, .{
        .gutter_bg = act_gutter,
        .gutter_pad = .{ 12, 9 },
        .pad_y = 8,
        .color = theme.fg,
        .bg = act_frame,
    });
    kit.hline(c, theme.hairline_strong);
    {
        const head = actHead(c, "RESULT");
        defer head.end();
        const gap = ui.div(c).row().grow();
        gap.end();
        if (header.status != .complete) {
            const state = ui.div(c).row().gap(5).itemsCenter();
            defer state.end();
            kit.dot(c, 6, if (header.status == .failed) .hex(0xfa6863) else .hex(0xe7ac2a));
            ui.text(c, if (header.status == .failed) "Failed" else "Running", .{ .size = 10, .mono = true, .weight = .medium, .color = theme.fg_2 });
        }
        if (header.cell) |cell| {
            const pill = ui.div(c).row().px(7).py(2).rounded(999).border(theme.hairline_strong);
            defer pill.end();
            ui.textf(c, .{ .size = 9.5, .mono = true, .tracking = 0.19, .color = theme.muted }, "Cell {s}", .{ui_app.utf8Prefix(cell, 80)});
        }
    }
    {
        ui.key(c, c.print("actres:{x}", .{hash}));
        const result = ui.div(c).column().wFull().maxH(320).scrollY().bg(act_result);
        c.node(result.index).style.selectable = true;
        defer result.end();
        var shown: usize = 0;
        for (extracted.texts, 0..) |text, i| {
            const block = if (i == 0 and header.matched) header.rest else text;
            if (block.len == 0) continue;
            if (shown > 0) kit.hline(c, theme.hairline);
            shown += 1;
            const cell = ui.div(c).column().wFull().px(12).py(10);
            defer cell.end();
            var spans: std.ArrayList(ui.Span) = .empty;
            const pretty = prettyJson(a, block);
            if (pretty) |json| jsonSpans(a, json, &spans);
            ui.richText(c, pretty orelse block, spans.items, .{
                .size = 11.5,
                .mono = true,
                .line_height = mono_lh,
                .wrap = true,
                .color = if (header.status == .failed) .hex(0xf9aea7) else theme.fg_2,
            });
        }
        if (shown == 0) {
            const cell = ui.div(c).column().wFull().px(12).py(10);
            defer cell.end();
            ui.text(c, switch (header.status) {
                .running => "Execution was still running when this event was captured.",
                .failed => "No failure details were captured.",
                .complete => "No result returned.",
            }, .{ .size = 11.5, .mono = true, .italic = true, .wrap = true, .color = theme.muted });
        }
    }
    if (extracted.truncated or raw.len >= 10000) actNote(c, "Indexed output truncated. Open Raw to inspect the captured envelope.");
    if (extracted.other) actNote(c, "Additional structured blocks are available in Raw.");
}

fn actNote(c: *ui.Context, text: []const u8) void {
    kit.hline(c, theme.hairline);
    const row = ui.div(c).row().wFull().px(12).py(7).bg((Color.hex(0x1c1508)).alpha(0.45));
    defer row.end();
    ui.text(c, text, .{ .size = 10.5, .wrap = true, .color = .hex(0xe1bf80) });
}

const Shown = struct { text: []const u8, color: Color, italic: bool = false, long: bool = false };

fn showValue(c: *ui.Context, value: Json, nested: bool) Shown {
    switch (value) {
        .null => return .{ .text = "null", .color = theme.muted, .italic = true },
        .bool => |b| return .{ .text = if (b) "true" else "false", .color = theme.success },
        .integer => |n| return .{ .text = c.print("{d}", .{n}), .color = .hex(0xfcd34d) },
        .float => |n| return .{ .text = c.print("{d}", .{n}), .color = .hex(0xfcd34d) },
        .number_string => |s| return .{ .text = s, .color = .hex(0xfcd34d) },
        .string => |s| {
            if (std.mem.startsWith(u8, s, "http://") or std.mem.startsWith(u8, s, "https://")) return .{ .text = ui_app.utf8Prefix(s, 2000), .color = theme.accent_2 };
            return .{ .text = c.print("\"{s}\"", .{ui_app.utf8Prefix(s, text_cap)}), .color = theme.accent_2, .long = s.len > 120 };
        },
        .array => |list| {
            if (list.items.len == 0) return .{ .text = "[]", .color = theme.muted, .italic = true };
            var simple = list.items.len <= 4 and !nested;
            for (list.items) |entry| {
                if (entry == .object or entry == .array) simple = false;
            }
            if (!simple) return .{ .text = c.print("Array({d})", .{list.items.len}), .color = theme.muted, .italic = true };
            var out: std.ArrayList(u8) = .empty;
            out.append(c.alloc(), '[') catch {};
            for (list.items, 0..) |entry, i| {
                if (i > 0) out.appendSlice(c.alloc(), ", ") catch {};
                out.appendSlice(c.alloc(), ui_app.utf8Prefix(showValue(c, entry, true).text, 400)) catch {};
            }
            out.append(c.alloc(), ']') catch {};
            return .{ .text = out.items, .color = theme.accent_2 };
        },
        .object => |map| return .{ .text = c.print("Object({d})", .{map.count()}), .color = theme.muted, .italic = true },
    }
}

fn fieldGrid(f: Frame, hash: u64, keys: []const []const u8, values: []const Json, skip: []const []const u8) void {
    const c = f.c;
    var longest: usize = 0;
    for (keys) |key| {
        if (!oneOf(skip, key)) longest = @max(longest, @min(key.len, 34));
    }
    if (longest == 0) return;
    const key_w: f32 = @round(@as(f32, @floatFromInt(longest)) * 6.92);
    const grid = ui.div(c).column().wFull().gap(4);
    c.node(grid.index).style.selectable = true;
    defer grid.end();
    for (keys, values) |key, value| {
        if (oneOf(skip, key)) continue;
        const row = ui.div(c).row().wFull().gap(14).itemsStart();
        defer row.end();
        {
            const name = ui.div(c).row().w(key_w).clip();
            defer name.end();
            ui.text(c, key, .{ .size = 11.5, .mono = true, .weight = .medium, .line_height = 16.1, .color = theme.muted, .truncate = .ellipsis });
        }
        const cell = ui.div(c).row().grow().gap(6).itemsStart();
        defer cell.end();
        const shown = showValue(c, value, false);
        const more_hash = ui_app.hashKey("long:", key) ^ hash;
        const cut = shown.long and !ui_app.inSet(&f.st.expanded, more_hash);
        const whole = if (cut) c.print("{s}\"", .{ui_app.utf8Prefix(shown.text, 121)}) else shown.text;
        const text = ui_app.compactSingleLine(c.alloc(), whole, text_cap);
        {
            const body = ui.div(c).column().grow();
            defer body.end();
            ui.text(c, text, .{ .size = 11.5, .mono = true, .line_height = 16.1, .wrap = true, .italic = shown.italic, .color = shown.color });
        }
        if (shown.long) {
            ui.key(c, c.print("long:{x}", .{more_hash}));
            const b = ui.div(c).row().px(5).rounded(3).control().border(theme.hairline_strong).hover(theme.surface_strong);
            defer b.end();
            const it = b.interaction();
            c.addA11y(b.index, .button, "Show full value", "", !cut, true);
            ui.text(c, if (cut) c.print("+{d}", .{shown.text.len - 122}) else "less", .{ .size = 10, .mono = true, .color = if (it.hovered) theme.fg_2 else theme.muted });
            if (it.clicked) toggle(f, &f.st.expanded, more_hash);
        }
    }
}

fn firstString(map: std.json.ObjectMap, names: []const []const u8, web: bool) ?[]const u8 {
    for (names) |name| {
        const value = map.get(name) orelse continue;
        if (value != .string) continue;
        if (web and !std.mem.startsWith(u8, value.string, "http:") and !std.mem.startsWith(u8, value.string, "https:")) continue;
        return name;
    }
    return null;
}

fn objectOutput(f: Frame, hash: u64, map: std.json.ObjectMap) void {
    const c = f.c;
    const title = firstString(map, &.{ "title", "name", "summary" }, false);
    const url = firstString(map, &.{ "url", "permalink", "href", "link" }, true);
    const id = firstString(map, &.{ "id", "identifier", "uuid", "key" }, false);
    if (title != null or url != null or id != null) {
        const hero = ui.div(c).row().wFull().bg(theme.accent.alpha(0.04)).clip();
        c.node(hero.index).style.selectable = true;
        defer hero.end();
        _ = c.leaf(.{ .width = .{ .px = 2 }, .height = .fill, .background = theme.accent_soft }, .none, null);
        const body = ui.div(c).column().grow().px(12).py(8).gap(2);
        defer body.end();
        if (title) |name| ui.text(c, ui_app.utf8Prefix(map.get(name).?.string, 2000), .{ .size = 14, .weight = .semibold, .wrap = true, .color = theme.fg });
        if (id != null or url != null) {
            const first = if (id) |name| map.get(name).?.string else "";
            const second = if (url) |name| map.get(name).?.string else "";
            const joined = if (first.len > 0 and second.len > 0) c.print("{s} · {s}", .{ ui_app.utf8Prefix(first, 400), ui_app.utf8Prefix(second, 1200) }) else if (first.len > 0) first else second;
            ui.text(c, joined, .{ .size = 11, .mono = true, .wrap = true, .color = theme.muted });
        }
    }
    var skip: [3][]const u8 = undefined;
    var n: usize = 0;
    for ([_]?[]const u8{ title, url, id }) |name| {
        if (name) |value| {
            skip[n] = value;
            n += 1;
        }
    }
    if (n > 0 and map.count() > n) kit.vspace(c, 10);
    fieldGrid(f, hash, map.keys(), map.values(), skip[0..n]);
}

fn autoTable(f: Frame, hash: u64, rows: []const Json) void {
    const c = f.c;
    const a = c.alloc();
    var columns: std.ArrayList([]const u8) = .empty;
    for (rows[0..@min(rows.len, 5)]) |entry| {
        for (entry.object.keys()) |key| {
            if (!oneOf(columns.items, key)) columns.append(a, key) catch return;
        }
    }
    const shown = rows[0..@min(rows.len, 50)];
    const widths = a.alloc(f32, columns.items.len) catch return;
    const cells = a.alloc(Shown, columns.items.len * shown.len) catch return;
    var total_w: f32 = 0;
    for (columns.items, 0..) |column, x| {
        var longest: usize = column.len;
        for (shown, 0..) |entry, y| {
            const value = entry.object.get(column) orelse Json.null;
            var cell: Shown = switch (value) {
                .null => .{ .text = "—", .color = theme.muted, .italic = true },
                .string => |s| .{ .text = if (s.len > 60) c.print("{s}…", .{ui_app.utf8Prefix(s, 60)}) else s, .color = theme.fg_2 },
                else => showValue(c, value, false),
            };
            if (value == .integer or value == .float or value == .number_string or value == .bool) cell.color = theme.fg_2;
            cell.text = ui_app.compactSingleLine(a, cell.text, 400);
            cells[y * columns.items.len + x] = cell;
            longest = @max(longest, @min(cell.text.len, 62));
        }
        widths[x] = @ceil(@as(f32, @floatFromInt(longest)) * 6.92) + 21;
        total_w += widths[x];
    }
    const box = ui.div(c).column().wFull().p(1).rounded(5).bg(theme.black(0.32)).border(theme.hairline).clip();
    defer box.end();
    {
        const head = ui.div(c).row().wFull().px(10).py(6).gap(8).itemsCenter().bg(theme.white(0.02));
        defer head.end();
        ui.text(c, "RESULT", .{ .size = 10, .mono = true, .weight = .medium, .tracking = 0.4, .color = theme.fg_2 });
        const gap = ui.div(c).row().grow();
        gap.end();
        ui.textf(c, .{ .size = 10.5, .mono = true, .color = theme.muted }, "{d} items · {d} columns", .{ rows.len, columns.items.len });
    }
    kit.hline(c, theme.hairline);
    ui.key(c, c.print("table:{x}", .{hash}));
    const scroller = ui.div(c).column().wFull().maxH(360).scrollY();
    c.node(scroller.index).style.scroll_x = true;
    c.node(scroller.index).style.selectable = true;
    defer scroller.end();
    {
        const row = ui.div(c).row().w(total_w).bg(theme.white(0.025));
        defer row.end();
        for (columns.items, widths) |column, w| {
            const cell = ui.div(c).row().w(w).px(10).py(6).clip();
            defer cell.end();
            caps(c, column, 10, 0.4, .medium, theme.muted);
        }
    }
    for (0..shown.len) |y| {
        const rule = ui.div(c).row().w(total_w).h(1).bg(theme.hairline);
        rule.end();
        const row = ui.div(c).row().w(total_w).hover(theme.white(0.015));
        defer row.end();
        for (widths, 0..) |w, x| {
            const cell = ui.div(c).row().w(w).px(10).py(6).clip();
            defer cell.end();
            const value = cells[y * columns.items.len + x];
            ui.text(c, value.text, .{ .size = 11.5, .mono = true, .line_height = 16.7, .italic = value.italic, .color = value.color });
        }
    }
}

fn renderOutput(f: Frame, hash: u64, out: []const u8, failed: bool) void {
    const c = f.c;
    const trimmed = std.mem.trim(u8, out, " \t\r\n");
    if (trimmed.len > 0 and (trimmed[0] == '{' or trimmed[0] == '[')) {
        if (std.json.parseFromSliceLeaky(Json, c.alloc(), trimmed, .{})) |parsed| {
            switch (parsed) {
                .object => |map| return objectOutput(f, hash, map),
                .array => |list| {
                    var objects = list.items.len > 0;
                    for (list.items) |entry| {
                        if (entry != .object) objects = false;
                    }
                    if (objects) return autoTable(f, hash, list.items);
                    const count = @min(list.items.len, 200);
                    const keys = c.alloc().alloc([]const u8, count) catch return;
                    for (keys, 0..) |*key, i| key.* = c.print("{d}", .{i});
                    return fieldGrid(f, hash, keys, list.items[0..count], &.{});
                },
                else => {},
            }
        } else |_| {}
    }
    if (std.mem.indexOfScalar(u8, out, '\n') != null) return fileContent(f, hash, out, null, false, 10, true);
    resultChip(c, out, failed, 10);
}

fn agentCall(f: Frame, call: types.AssembledToolCall) void {
    const c = f.c;
    const input = parseInput(c, call);
    const hash = ui_app.hashKey("tool:", call.id);
    const open = ui_app.inSet(&f.st.open, hash);
    const prompt = field(input, "prompt") orelse "";
    const description = field(input, "description");
    const box = ui.div(c).column().wFull().p(1).rounded(5).bg(theme.black(0.2)).border(theme.workflow_soft).clip();
    defer box.end();
    leftBar(c, 2, theme.workflow);
    {
        ui.key(c, c.print("tool:{s}", .{call.id}));
        const row = ui.div(c).row().wFull().h(27.4).px(10).gap(8).itemsCenter().control().hover(theme.white(0.03));
        defer row.end();
        const it = row.interaction();
        const name = field(input, "subagent_type") orelse field(input, "agentType") orelse "Agent";
        c.addA11y(row.index, .button, name, "", open, true);
        chevron(c, open, theme.muted, theme.accent_2);
        ui.text(c, name, .{ .size = 11, .mono = true, .weight = .semibold, .color = theme.workflow });
        kit.fillText(c, ui_app.compactSingleLine(c.alloc(), description orelse charPrefix(prompt, 80), 400), .{ .size = 11, .mono = true, .color = theme.fg_2 });
        if (isError(call)) errorChip(c);
        var went = false;
        if (call.subagent) |subagent| {
            ui.key(c, c.print("agent-nav:{s}", .{call.id}));
            const b = ui.div(c).row().px(9).py(3).rounded(3).control().bg(theme.workflow_soft).hover(theme.workflow.alpha(0.25)).border(theme.workflow.alpha(0.25));
            defer b.end();
            c.addA11y(b.index, .button, "View conversation", "", false, true);
            ui.text(c, "View conversation →", .{ .size = 10.5, .mono = true, .color = theme.workflow });
            if (b.clicked()) {
                went = true;
                f.app.openSubagent(c, subagent.agent_id);
            }
        }
        if (it.clicked and !went) toggle(f, &f.st.open, hash);
    }
    if (!open) return;
    kit.hline(c, theme.hairline);
    const body = ui.div(c).column().wFull().px(12).py(10).bg(theme.black(0.32));
    defer body.end();
    if (prompt.len > 0) {
        section(c, "Prompt");
        const quote = ui.div(c).column().wFull().px(10).py(8).rounded(4).bg(theme.black(0.2));
        c.node(quote.index).style.selectable = true;
        const start = charPrefix(prompt, 500);
        ui.text(c, if (start.len < prompt.len) c.print("{s}...", .{start}) else start, .{ .size = 12, .line_height = 18, .wrap = true, .color = theme.fg_2 });
        quote.end();
        kit.vspace(c, 8);
    }
    const out = output(call);
    if (out.len > 0) {
        section(c, "Result");
        ui.key(c, c.print("agent-result:{s}", .{call.id}));
        const result = ui.div(c).column().wFull().maxH(400).scrollY();
        defer result.end();
        markdown(f, out, .compact);
    }
}

const Phase = struct { name: []const u8, agents: std.ArrayList(types.WorkflowAgent) = .empty };

fn groupPhases(a: Allocator, agents: []const types.WorkflowAgent) []Phase {
    var phases: std.ArrayList(Phase) = .empty;
    for (agents) |agent| {
        const name = ui_app.nonEmpty(agent.phase) orelse "Other";
        var slot: ?usize = null;
        for (phases.items, 0..) |phase, i| {
            if (std.mem.eql(u8, phase.name, name)) slot = i;
        }
        if (slot == null) {
            phases.append(a, .{ .name = name }) catch break;
            slot = phases.items.len - 1;
        }
        phases.items[slot.?].agents.append(a, agent) catch break;
    }
    return phases.items;
}

fn workflowCall(f: Frame, call: types.AssembledToolCall) void {
    const c = f.c;
    const input = parseInput(c, call);
    const hash = ui_app.hashKey("tool:", call.id);
    const open = ui_app.inSet(&f.st.open, hash);
    const attached: ?types.WorkflowInfo = call.workflow;
    const box = ui.div(c).column().wFull().p(1).rounded(5).bg(theme.black(0.2)).border(theme.workflow_soft).clip();
    defer box.end();
    leftBar(c, 2, theme.workflow);
    {
        ui.key(c, c.print("tool:{s}", .{call.id}));
        const row = ui.div(c).row().wFull().h(27.4).px(10).gap(8).itemsCenter().control().hover(theme.white(0.03));
        defer row.end();
        c.addA11y(row.index, .button, "Workflow", "", open, true);
        chevron(c, open, theme.muted, theme.accent_2);
        ui.text(c, "Workflow", .{ .size = 11, .mono = true, .weight = .semibold, .color = theme.workflow });
        const title = (if (attached) |w| ui_app.nonEmpty(w.workflow_name) else null) orelse field(input, "name") orelse "Workflow";
        kit.fillText(c, title, .{ .size = 11, .mono = true, .color = theme.fg_2 });
        if (attached) |w| {
            if (ui_app.nonEmpty(w.status)) |status| statusChip(c, status, false, 6, 1);
        }
        if (isError(call)) errorChip(c);
        if (row.clicked()) toggle(f, &f.st.open, hash);
    }
    if (!open) return;
    kit.hline(c, theme.hairline);
    const body = ui.div(c).column().wFull().px(12).py(10).bg(theme.black(0.32));
    defer body.end();
    const info = attached orelse return;
    if (info.agents.len == 0) return;
    section(c, c.print("Agents · {d}", .{info.agents.len}));
    const list = ui.div(c).column().wFull().gap(12);
    defer list.end();
    for (groupPhases(c.alloc(), info.agents)) |phase| {
        const group = ui.div(c).column().wFull();
        defer group.end();
        {
            const head = ui.div(c).row().wFull().py(4);
            defer head.end();
            caps(c, phase.name, 11, 0.44, .medium, theme.muted);
        }
        kit.hline(c, theme.hairline);
        kit.vspace(c, 2);
        const rows = ui.div(c).column().wFull().gap(1);
        defer rows.end();
        for (phase.agents.items) |agent| {
            ui.key(c, c.print("wf-agent:{s}:{s}", .{ call.id, agent.agent_id }));
            const row = ui.div(c).row().wFull().px(10).py(6).gap(10).itemsCenter().rounded(4).control().hover(theme.white(0.04));
            defer row.end();
            const it = row.interaction();
            const name = ui_app.nonEmpty(agent.label) orelse agent.agent_id;
            c.addA11y(row.index, .button, name, "", false, true);
            kit.fillText(c, name, .{ .size = 12, .color = if (it.hovered) theme.accent_2 else theme.fg_2 });
            if (ui_app.nonEmpty(agent.state)) |state| statusChip(c, state, false, 5, 1);
            if (it.clicked) f.app.openSubagent(c, agent.agent_id);
        }
    }
}

fn workflowCard(f: Frame, info: types.WorkflowInfo) void {
    const c = f.c;
    const card = ui.div(c).column().wFull().p(1).rounded(8).bg(theme.workflow.alpha(0.04)).border(theme.workflow_soft).clip();
    defer card.end();
    leftBar(c, 3, theme.workflow);
    {
        const head = ui.div(c).row().wFull().px(16).py(12).gap(10).itemsCenter().bg(theme.workflow.alpha(0.06));
        defer head.end();
        ui.text(c, "⚙", .{ .size = 14, .color = theme.fg });
        ui.text(c, ui_app.nonEmpty(info.workflow_name) orelse "Workflow", .{ .size = 14, .mono = true, .weight = .semibold, .color = theme.fg });
        ui.textf(c, .{ .size = 11, .mono = true, .color = theme.muted }, "{d} agents", .{info.agents.len});
        const gap = ui.div(c).row().grow();
        gap.end();
        if (ui_app.nonEmpty(info.status)) |status| statusChip(c, status, true, 8, 2);
    }
    kit.hline(c, theme.workflow_soft);
    const body = ui.div(c).column().wFull().px(16).py(12).gap(12);
    defer body.end();
    for (groupPhases(c.alloc(), info.agents)) |phase| {
        const group = ui.div(c).column().wFull();
        defer group.end();
        {
            const head = ui.div(c).row().wFull().pb(4);
            defer head.end();
            caps(c, phase.name, 11, 0.55, .semibold, theme.workflow);
        }
        kit.hline(c, theme.hairline);
        kit.vspace(c, 4);
        for (phase.agents.items) |agent| {
            ui.key(c, c.print("wf-card:{s}:{s}", .{ info.run_id, agent.agent_id }));
            const row = ui.div(c).row().wFull().px(10).py(7).gap(10).itemsCenter().rounded(4).control().hover(theme.workflow.alpha(0.08));
            defer row.end();
            const it = row.interaction();
            const name = ui_app.nonEmpty(agent.label) orelse agent.agent_id;
            c.addA11y(row.index, .button, name, "", false, true);
            kit.fillText(c, name, .{ .size = 13, .color = if (it.hovered) theme.accent_2 else theme.fg_2 });
            if (std.mem.eql(u8, agent.state orelse "", "error")) statusChip(c, "error", false, 6, 2);
            ui.text(c, "→", .{ .size = 12, .color = if (it.hovered) theme.accent_2 else theme.muted });
            if (it.clicked) f.app.openSubagent(c, agent.agent_id);
        }
    }
}

test "timeline items follow the original item rules" {
    const gpa = std.testing.allocator;
    var out: std.ArrayList(Item) = .empty;
    defer out.deinit(gpa);
    const skill_call = [_]types.AssembledToolCall{.{ .id = "t1", .name = "Skill" }};
    const wf_calls = [_]types.AssembledToolCall{
        .{ .id = "t2", .name = "Workflow", .workflow = .{ .run_id = "r" } },
        .{ .id = "t3", .name = "Bash" },
    };
    const messages = [_]types.AssembledMessage{
        .{ .uuid = "a", .type = "user", .text = "hi" },
        .{ .uuid = "b", .type = "user", .text = "<x>", .is_meta = true },
        .{ .uuid = "c", .type = "assistant", .tool_calls = &skill_call },
        .{ .uuid = "d", .type = "assistant", .text = "t", .content_type = "thinking" },
        .{ .uuid = "e", .type = "assistant", .tool_calls = &wf_calls },
        .{ .uuid = "f", .type = "assistant", .text = "with skill", .tool_calls = &skill_call },
    };
    try buildItems(gpa, &out, 1, &messages);
    const want = [_]Kind{ .summary, .message, .meta, .skill, .thinking, .workflow, .workflow_tools, .message };
    try std.testing.expectEqual(want.len, out.items.len);
    for (want, out.items) |kind, item| try std.testing.expectEqual(kind, item.kind);
    try std.testing.expectEqual(@as(u32, 4), out.items[6].index);
}

test "meta preview drops tags and stops at the character limit" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("run it now", stripTags(a, "<command-name>run</command-name> it <b>now</b>", 80));
    try std.testing.expectEqualStrings("a < b", stripTags(a, "a < b", 80));
    try std.testing.expectEqualStrings("héé", stripTags(a, "héééé", 3));
    try std.testing.expectEqualStrings("hé", charPrefix("héé", 2));
}

test "file text strips read line numbers and pads the gutter" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const read = try fileText(a, "     9\tconst a = 1;\n    10\tconst b = 2;", true);
    try std.testing.expectEqualStrings(" 9\n10", read.gutter);
    try std.testing.expectEqualStrings("const a = 1;\nconst b = 2;", read.code);
    try std.testing.expectEqual(@as(usize, 2), read.total);
    const plain = try fileText(a, "one\ntwo\tx", true);
    try std.testing.expectEqualStrings("1\n2", plain.gutter);
    try std.testing.expectEqualStrings("one\ntwo\tx", plain.code);
    const single = try fileText(a, "1\tonly", true);
    try std.testing.expectEqualStrings("1\tonly", single.code);
}

test "terminal output colours pass and fail lines" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "ok\n  ✓ passes\nFAIL src/a.test\nx Error: boom";
    const spans = terminalSpans(arena.allocator(), text);
    try std.testing.expectEqual(@as(usize, 3), spans.len);
    try std.testing.expectEqualStrings("✓ passes", text[spans[0].start..spans[0].end]);
    try std.testing.expectEqualStrings("FAIL src/a.test", text[spans[1].start..spans[1].end]);
    try std.testing.expectEqualStrings("Error: boom", text[spans[2].start..spans[2].end]);
}

test "script header and input text blocks decode like the original" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const done = scriptHeader("Script completed with cell ID 7\nWall time 1.2s\nOutput:\n{\"a\":1}", false);
    try std.testing.expect(done.matched);
    try std.testing.expectEqual(Status.complete, done.status);
    try std.testing.expectEqualStrings("7", done.cell.?);
    try std.testing.expectEqualStrings("{\"a\":1}", done.rest);
    const bad = scriptHeader("plain output", true);
    try std.testing.expect(!bad.matched);
    try std.testing.expectEqual(Status.failed, bad.status);

    const whole = inputTextBlocks(a, "[{\"type\":\"input_text\",\"text\":\"one\"},{\"type\":\"image\"}]");
    try std.testing.expectEqual(@as(usize, 1), whole.texts.len);
    try std.testing.expectEqualStrings("one", whole.texts[0]);
    try std.testing.expect(whole.other and !whole.truncated);
    const cut = inputTextBlocks(a, "[{\"type\":\"input_text\",\"text\":\"li\\nne \\u00e9 cut");
    try std.testing.expect(cut.truncated);
    try std.testing.expectEqualStrings("li\nne é cut", cut.texts[0]);
    const raw = inputTextBlocks(a, "not json");
    try std.testing.expectEqualStrings("not json", raw.texts[0]);
}

test "source highlighting marks keywords, strings, globals and comments" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const code = "const x = await tools.run('a'); // go";
    const spans = jsSpans(arena.allocator(), code);
    try std.testing.expectEqualStrings("const", code[spans[0].start..spans[0].end]);
    try std.testing.expectEqualStrings("await", code[spans[1].start..spans[1].end]);
    try std.testing.expectEqualStrings("tools", code[spans[2].start..spans[2].end]);
    try std.testing.expectEqualStrings("'a'", code[spans[3].start..spans[3].end]);
    try std.testing.expectEqualStrings("// go", code[spans[4].start..spans[4].end]);
    try std.testing.expect(spans[4].italic);
}

test "workflow agents group by phase in first seen order" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const agents = [_]types.WorkflowAgent{
        .{ .agent_id = "1", .phase = "plan" },
        .{ .agent_id = "2" },
        .{ .agent_id = "3", .phase = "plan" },
    };
    const phases = groupPhases(arena.allocator(), &agents);
    try std.testing.expectEqual(@as(usize, 2), phases.len);
    try std.testing.expectEqualStrings("plan", phases[0].name);
    try std.testing.expectEqual(@as(usize, 2), phases[0].agents.items.len);
    try std.testing.expectEqualStrings("Other", phases[1].name);
}
