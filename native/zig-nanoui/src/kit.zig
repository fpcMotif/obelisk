// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const theme = @import("theme.zig");
const ui = nanoui.ui;
const Color = ui.Color;

pub const Icon = enum {
    sessions,
    memory,
    dot_filled,
    dot_ring,
    activity,
    recap,
    folder,
    folder_small,
    settings,
    lines,
    filter,
    search,
    chevron,
    chevron_down,
    check,
    arrow_up,
    arrow_down,
    terminal,
    file,
    file_edit,
    file_write,
    minimize,
    maximize,
    close,

    pub fn bytes(self: Icon) []const u8 {
        return switch (self) {
            .sessions => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' ><path d='M3 4h10v8a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1V4z' stroke-linejoin='round'/><path d='M5.5 7h5M5.5 9.5h3' stroke-linecap='round'/></svg>",
            .memory => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' ><rect x='2.5' y='2.5' width='11' height='11' rx='2'/><path d='M5 8h6M5 5.5h6M5 10.5h4' stroke-linecap='round'/></svg>",
            .dot_filled => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12' fill='none' stroke='#fff' stroke-width='1.5' ><circle cx='6' cy='6' r='2' fill='#fff'/></svg>",
            .dot_ring => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12' fill='none' stroke='#fff' stroke-width='1.5' ><circle cx='6' cy='6' r='2'/></svg>",
            .activity => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linejoin='round' stroke-linecap='round'><rect x='2' y='10' width='2.5' height='4'/><rect x='6' y='6' width='2.5' height='8'/><rect x='10' y='3' width='2.5' height='11'/></svg>",
            .recap => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linejoin='round' stroke-linecap='round'><path d='M3 2h10v12H3z'/><path d='M6 5h4M6 8h4M6 11h2'/></svg>",
            .folder => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linejoin='round'><path d='M2 5.5V12a1.5 1.5 0 0 0 1.5 1.5h9A1.5 1.5 0 0 0 14 12V6.5A1.5 1.5 0 0 0 12.5 5H8.3L7 3.5H3.5A1.5 1.5 0 0 0 2 5z'/></svg>",
            .folder_small => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.4' stroke-linejoin='round'><path d='M2.5 4h4l1.5 1.5h5.5v7a1 1 0 0 1-1 1h-10a1 1 0 0 1-1-1v-8z'/></svg>",
            .settings => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linecap='round'><path d='M3 4h4.8M11.2 4H13M3 8h.8M7.2 8H13M3 12h6.3M12.7 12h.3'/><circle cx='9.5' cy='4' r='1.7'/><circle cx='5.5' cy='8' r='1.7'/><circle cx='11' cy='12' r='1.7'/></svg>",
            .lines => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12' fill='none' stroke='#fff' stroke-width='1.5' stroke-linecap='round'><path d='M2 6h8M2 3h8M2 9h5'/></svg>",
            .filter => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12' fill='none' stroke='#fff' stroke-width='1.5' stroke-linecap='round'><path d='M2 3h8M3.5 6h5M5 9h2'/></svg>",
            .search => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.6' ><circle cx='7' cy='7' r='5'/><path d='M11 11l3 3' stroke-linecap='round'/></svg>",
            .chevron => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round'><path d='M4 2.5l3 3.5-3 3.5'/></svg>",
            .chevron_down => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12' fill='none' stroke='#fff' stroke-width='1.8' stroke-linecap='round'><path d='M2.5 4l3.5 3 3.5-3'/></svg>",
            .check => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 12 12' fill='none' stroke='#fff' stroke-width='2' stroke-linejoin='round' stroke-linecap='round'><path d='M2.5 6l2.5 2.5 4.5-5'/></svg>",
            .arrow_up => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.8' stroke-linejoin='round' stroke-linecap='round'><path d='M5 6l3-3 3 3'/></svg>",
            .arrow_down => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.8' stroke-linejoin='round' stroke-linecap='round'><path d='M5 10l3 3 3-3'/></svg>",
            .terminal => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linejoin='round' stroke-linecap='round'><rect x='2' y='3' width='12' height='10' rx='1.2'/><path d='M5 7l2 1.5-2 1.5M8.5 10.5h2.5'/></svg>",
            .file => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linejoin='round' stroke-linecap='round'><path d='M3.5 2h6l3 3v9a1 1 0 0 1-1 1h-8a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1z'/><path d='M9.5 2v3h3'/></svg>",
            .file_edit => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linejoin='round' stroke-linecap='round'><path d='M3.5 2h6l3 3v9a1 1 0 0 1-1 1h-8a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1z'/><path d='M9.5 2v3h3'/><path d='M6 10l4-4M6.5 10.5l-1.2 1.4 1.4-1.2'/></svg>",
            .file_write => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.5' stroke-linejoin='round' stroke-linecap='round'><path d='M3.5 2h6l3 3v9a1 1 0 0 1-1 1h-8a1 1 0 0 1-1-1V3a1 1 0 0 1 1-1z'/><path d='M9.5 2v3h3'/><path d='M6 9.5h4M6 11.5h2.5'/></svg>",
            .minimize => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.4' stroke-linecap='round'><path d='M4 8h8'/></svg>",
            .maximize => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.4' stroke-linejoin='round'><rect x='4' y='4' width='8' height='8' rx='1.2'/></svg>",
            .close => "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16' fill='none' stroke='#fff' stroke-width='1.4' stroke-linecap='round'><path d='M4.5 4.5l7 7M11.5 4.5l-7 7'/></svg>",
        };
    }
};

pub const obelisk_mark = "<svg viewBox='0 0 40 40' xmlns='http://www.w3.org/2000/svg'><defs><radialGradient id='icon-aurora' cx='50%' cy='62%' r='55%'><stop offset='0%'  stop-color='#ec4899' stop-opacity='0.8'/><stop offset='45%' stop-color='#a855f7' stop-opacity='0.7'/><stop offset='100%' stop-color='#6366f1' stop-opacity='0'/></radialGradient><linearGradient id='icon-stone-lit' x1='0' y1='0' x2='0' y2='1'><stop offset='0%'  stop-color='#cbd5e1'/><stop offset='100%' stop-color='#475569'/></linearGradient></defs><ellipse cx='20' cy='22' rx='15' ry='11' fill='url(#icon-aurora)'/><ellipse cx='20' cy='21' rx='9'  ry='7'  fill='url(#icon-aurora)' opacity='0.7'/><circle cx='8'  cy='13' r='0.7' fill='#fff' opacity='0.9'/><circle cx='32' cy='11' r='0.9' fill='#fff' opacity='0.95'/><circle cx='34' cy='22' r='0.5' fill='#fff' opacity='0.7'/><polygon points='20,7 16.5,12 23.5,12' fill='url(#icon-stone-lit)'/><polygon points='20,12 16.5,12 17.5,33 20,33' fill='url(#icon-stone-lit)'/><polygon points='20,12 23.5,12 22.5,33 20,33' fill='#1e293b'/><rect x='15.5' y='33' width='9' height='1.6' rx='0.3' fill='#0f172a'/></svg>";

pub fn icon(c: *ui.Context, which: Icon, size: f32, color: Color) void {
    _ = ui.svg(c, .{ .key = @tagName(which), .bytes = which.bytes(), .size = size, .color = color });
}

pub fn hline(c: *ui.Context, color: Color) void {
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = color }, .none, null);
}

pub fn vline(c: *ui.Context, color: Color) void {
    _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .fill, .background = color }, .none, null);
}

pub fn vspace(c: *ui.Context, h: f32) void {
    _ = c.leaf(.{ .width = .{ .px = 0 }, .height = .{ .px = h } }, .none, null);
}

pub fn dot(c: *ui.Context, size: f32, color: Color) void {
    _ = c.leaf(.{ .width = .{ .px = size }, .height = .{ .px = size }, .radius = size / 2, .background = color, .corner_circular = true }, .none, null);
}

pub fn glowDot(c: *ui.Context, size: f32, color: Color, blur: f32) void {
    _ = c.leaf(.{
        .width = .{ .px = size },
        .height = .{ .px = size },
        .radius = size / 2,
        .corner_circular = true,
        .background = color,
        .shadow = .{ .color = color, .blur = blur, .y = 0 },
    }, .none, null);
}

pub fn mono(c: *ui.Context, text: []const u8, size: f32, color: Color) void {
    ui.text(c, text, .{ .size = size, .color = color, .mono = true });
}

pub fn fillText(c: *ui.Context, text: []const u8, style: ui.TextStyle) void {
    const box = ui.div(c).row().grow().clip().itemsCenter();
    defer box.end();
    var s = style;
    s.truncate = .ellipsis;
    ui.text(c, text, s);
}

pub const SidebarItem = struct {
    key: []const u8,
    icon: Icon,
    label: []const u8,
    count: ?u32 = null,
    active: bool = false,
    sub: bool = false,
    noise: bool = false,
};

pub fn sidebarItem(c: *ui.Context, item: SidebarItem) bool {
    ui.key(c, item.key);
    const pl: f32 = if (item.sub) 30 else 10;
    const row = ui.div(c)
        .row()
        .wFull()
        .h(if (item.sub) 26 else 28)
        .pl(pl)
        .pr(10)
        .gap(8)
        .itemsCenter()
        .rounded(5)
        .control()
        .bg(if (item.active) theme.accent_soft else theme.clear)
        .hover(if (item.active) theme.accent_soft else theme.surface_strong);
    defer row.end();
    const it = row.interaction();
    if (item.noise and !it.hovered) _ = row.opacity(0.6);
    c.addA11y(row.index, .radio_button, item.label, "", item.active, true);
    if (item.active) {
        const h: f32 = if (item.sub) 18 else 20;
        _ = c.leaf(.{
            .absolute = true,
            .offset = .{ .x = -(pl + 6), .y = 4 },
            .width = .{ .px = 2 },
            .height = .{ .px = h },
            .radius = 1,
            .background = theme.accent,
            .shadow = .{ .color = theme.accent_glow, .blur = 8, .y = 0 },
        }, .none, "active-bar");
    }
    icon(c, item.icon, if (item.sub) 12 else 14, if (item.active) theme.accent_2 else theme.muted);
    fillText(c, item.label, .{
        .size = if (item.noise) 11.5 else if (item.sub) 12 else 13,
        .mono = item.noise,
        .color = if (item.noise) theme.muted else if (item.active or it.hovered) theme.fg else theme.fg_2,
    });
    if (item.count) |n| {
        ui.textf(c, .{ .size = 10.5, .mono = true, .tabular = true, .color = if (item.active) theme.fg_2 else theme.muted }, "{d}", .{n});
    }
    if (it.clicked) c.changed = true;
    return it.clicked;
}

pub const ButtonKind = enum { normal, primary, danger };

pub fn button(c: *ui.Context, key: []const u8, label: []const u8, kind: ButtonKind, height: f32) bool {
    ui.key(c, key);
    const base: Color, const over: Color, const line: Color, const text_color: Color = switch (kind) {
        .normal => .{ theme.surface, theme.surface_strong, theme.hairline_strong, theme.fg_2 },
        .primary => .{ theme.accent_soft, theme.accent.alpha(0.18), theme.accent.alpha(0.35), theme.accent_2 },
        .danger => .{ theme.surface, theme.danger_soft, theme.hairline_strong, theme.danger },
    };
    const b = ui.div(c).row().h(height).px(12).gap(6).itemsCenter().rounded(5).control().bg(base).hover(over).border(line);
    defer b.end();
    const it = b.interaction();
    c.addA11y(b.index, .button, label, "", false, true);
    ui.text(c, label, .{ .size = 12, .weight = .medium, .color = if (it.hovered and kind != .danger) theme.fg else text_color });
    if (it.clicked) c.changed = true;
    return it.clicked;
}

pub fn chip(c: *ui.Context, label: []const u8, fill: Color, color: Color) void {
    const b = ui.div(c).row().px(6).py(1).itemsCenter().rounded(3).bg(fill);
    defer b.end();
    ui.text(c, label, .{ .size = 10, .mono = true, .color = color });
}

pub fn empty(c: *ui.Context, title: []const u8, hint: []const u8) void {
    const box = ui.div(c).column().wFull().grow().center().gap(8);
    defer box.end();
    ui.text(c, title, .{ .size = 12, .color = theme.muted });
    if (hint.len > 0) ui.text(c, hint, .{ .size = 11, .color = theme.muted });
}

pub fn highlighted(c: *ui.Context, text: []const u8, query: []const u8) []const ui.Span {
    if (query.len == 0) return &.{};
    const a = c.alloc();
    var spans: std.ArrayList(ui.Span) = .empty;
    var from: usize = 0;
    while (std.ascii.findIgnoreCasePos(text, from, query)) |at| {
        spans.append(a, .{
            .start = @intCast(at),
            .end = @intCast(at + query.len),
            .color = theme.accent_2,
            .background = theme.accent_soft,
        }) catch break;
        from = at + query.len;
    }
    return spans.items;
}

const backdrop_w = 310;
const backdrop_h = 205;
var backdrop_pixels: [backdrop_w * backdrop_h * 4]u8 = undefined;
var backdrop_ready = false;

const Glow = struct { cx: f32, cy: f32, rx: f32, ry: f32, stop: f32, color: Color };

const glows = [_]Glow{
    .{ .cx = 0, .cy = 1, .rx = 0.7, .ry = 0.6, .stop = 0.6, .color = (Color.hex(0x6366f1)).alpha(0.16) },
    .{ .cx = 0.5, .cy = 0.4, .rx = 0.6, .ry = 0.5, .stop = 0.6, .color = (Color.hex(0xa78bfa)).alpha(0.12) },
    .{ .cx = 1, .cy = 0, .rx = 0.8, .ry = 0.6, .stop = 0.55, .color = (Color.hex(0xec4899)).alpha(0.14) },
};

fn backdropColor(u: f32, v: f32) Color {
    var px = Color.mix(theme.bg, theme.bg_2, v);
    for (glows) |g| {
        const dx = (u - g.cx) / g.rx;
        const dy = (v - g.cy) / g.ry;
        const t = @sqrt(dx * dx + dy * dy) / g.stop;
        if (t >= 1) continue;
        const a = g.color.a * (1 - t);
        px = .{
            .r = px.r + (g.color.r - px.r) * a,
            .g = px.g + (g.color.g - px.g) * a,
            .b = px.b + (g.color.b - px.b) * a,
        };
    }
    return .{ .r = px.r * 0.87 + 0.0125, .g = px.g * 0.87 + 0.0125, .b = px.b * 0.87 + 0.0125 };
}

pub fn backdrop(c: *ui.Context) void {
    if (!backdrop_ready) {
        for (0..backdrop_h) |y| for (0..backdrop_w) |x| {
            const px = backdropColor(
                (@as(f32, @floatFromInt(x)) + 0.5) / backdrop_w,
                (@as(f32, @floatFromInt(y)) + 0.5) / backdrop_h,
            );
            const i = (y * backdrop_w + x) * 4;
            backdrop_pixels[i] = @intFromFloat(@round(px.b * 255));
            backdrop_pixels[i + 1] = @intFromFloat(@round(px.g * 255));
            backdrop_pixels[i + 2] = @intFromFloat(@round(px.r * 255));
            backdrop_pixels[i + 3] = 255;
        };
        backdrop_ready = true;
    }
    const holder = ui.div(c).absolute().sizeFull();
    defer holder.end();
    _ = ui.image(c, .{
        .key = "obelisk-backdrop",
        .source = .{ .pixels = .{ .bgra = &backdrop_pixels, .width = backdrop_w, .height = backdrop_h } },
        .box = c.size,
        .radius = 0,
    });
}

test "backdrop glows sit where the original radial gradients do" {
    const plain = backdropColor(0.95, 0.75);
    const corner = backdropColor(1, 0);
    try std.testing.expect(corner.r > plain.r + 0.08 and corner.r > corner.g + 0.06);
    const middle = backdropColor(0.5, 0.4);
    try std.testing.expect(middle.b > plain.b + 0.05 and middle.b > middle.r);
    const low_left = backdropColor(0, 1);
    try std.testing.expect(low_left.b > plain.b + 0.08 and low_left.b > low_left.r + 0.08);
}
