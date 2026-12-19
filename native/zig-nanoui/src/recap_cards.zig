// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const theme = @import("theme.zig");
const recap = @import("recap_data.zig");
const seals = @import("recap_seals.zig");
const paint = @import("recap_paint.zig");
const st = @import("recap_style.zig");
const ui = nanoui.ui;
const Color = ui.Color;

pub const card_radius: f32 = 14;
pub const export_w: f32 = 540;
pub const export_h: f32 = 675;

pub const Assets = struct {
    card: [paint.kind_count][seals.palettes.len]?[]u8 = @splat(@splat(null)),
    line: [seals.palettes.len]?[]u8 = @splat(null),
    meter: [seals.palettes.len]?[]u8 = @splat(null),

    pub fn deinit(self: *Assets, gpa: std.mem.Allocator) void {
        for (&self.meter) |*slot| {
            if (slot.*) |px| gpa.free(px);
            slot.* = null;
        }
        for (&self.card) |*row| for (row) |*slot| {
            if (slot.*) |px| gpa.free(px);
            slot.* = null;
        };
        for (&self.line) |*slot| {
            if (slot.*) |px| gpa.free(px);
            slot.* = null;
        }
    }

    fn cardPixels(self: *Assets, gpa: std.mem.Allocator, kind: paint.Kind, pal: usize) ?[]const u8 {
        const slot = &self.card[@backingInt(kind)][pal];
        if (slot.* == null) {
            const px = gpa.alloc(u8, paint.raster_bytes) catch return null;
            paint.renderCard(px, kind, &seals.palettes[pal]);
            slot.* = px;
        }
        return slot.*;
    }

    fn meterPixels(self: *Assets, gpa: std.mem.Allocator, pal: usize) ?[]const u8 {
        const slot = &self.meter[pal];
        if (slot.* == null) {
            const px = gpa.alloc(u8, paint.meter_bytes) catch return null;
            paint.renderMeter(px, &seals.palettes[pal]);
            slot.* = px;
        }
        return slot.*;
    }

    fn linePixels(self: *Assets, gpa: std.mem.Allocator, pal: usize) ?[]const u8 {
        const slot = &self.line[pal];
        if (slot.* == null) {
            const px = gpa.alloc(u8, paint.line_bytes) catch return null;
            paint.renderLine(px, &seals.palettes[pal]);
            slot.* = px;
        }
        return slot.*;
    }
};

pub const Frame = struct {
    gpa: std.mem.Allocator,
    assets: *Assets,
    w: f32,
    h: f32,
    arch: []const u8,
    total: usize,

    fn pal(self: Frame) *const seals.Palette {
        return seals.palette(self.arch);
    }

    fn palIndex(self: Frame) usize {
        return seals.index(self.arch) orelse 0;
    }

    fn inner(self: Frame) f32 {
        return self.w - 2;
    }
};

const outer_shadows = [_]ui.Shadow{
    .{ .color = theme.black(0.3), .blur = 32, .y = 12 },
};

const node_ring = [_]ui.Shadow{
    .{ .color = st.bg, .blur = 0, .y = 0, .spread = 3 },
};

fn rasterPart(c: *ui.Context, key: []const u8, px: []const u8, x: f32, y: f32, w: f32, h: f32, part: [4]f32) void {
    const holder = ui.div(c).absolute().offset(x, y).size(w, h);
    defer holder.end();
    _ = ui.image(c, .{
        .key = key,
        .source = .{ .pixels = .{ .bgra = px, .width = paint.raster_w, .height = paint.raster_h } },
        .box = .{ .w = w, .h = h },
        .radius = 0,
        .part = part,
    });
}

fn backdropImage(c: *ui.Context, f: Frame, kind: paint.Kind) void {
    const px = f.assets.cardPixels(f.gpa, kind, f.palIndex()) orelse return;
    const key = c.print("recap-bg-{d}-{d}", .{ @backingInt(kind), f.palIndex() });
    const iw = f.w - 2;
    const ih = f.h - 2;
    const row = 1.0 / @as(f32, paint.raster_h);
    const col = 1.0 / @as(f32, paint.raster_w);
    rasterPart(c, key, px, 0, 0, iw, ih, .{ 0, 0, 1, 1 });
    rasterPart(c, key, px, -1, -1, f.w, 1, .{ 0, 1 - row, 1, 1 });
    rasterPart(c, key, px, -1, f.h - 2, f.w, 1, .{ 0, 0, 1, row });
    rasterPart(c, key, px, -1, 0, 1, ih, .{ 1 - col, 0, 1, 1 });
    rasterPart(c, key, px, iw, 0, 1, ih, .{ 0, 0, col, 1 });
}

fn bottomLine(c: *ui.Context, f: Frame) void {
    const px = f.assets.linePixels(f.gpa, f.palIndex()) orelse return;
    const holder = ui.div(c).absolute().offset(0, f.h - 3).size(f.inner(), 1);
    defer holder.end();
    _ = ui.image(c, .{
        .key = c.print("recap-line-{d}", .{f.palIndex()}),
        .source = .{ .pixels = .{ .bgra = px, .width = paint.line_w, .height = 1 } },
        .box = .{ .w = f.inner(), .h = 1 },
        .radius = 0,
    });
}

fn shell(c: *ui.Context, f: Frame, kind: paint.Kind, themed: bool) ui.Div {
    const box = ui.div(c).column().size(f.w, f.h).p(1).rounded(card_radius).clip()
        .shadow(.{ .color = theme.black(0.5), .blur = 80, .y = 30 })
        .shadows(&outer_shadows);
    backdropImage(c, f, kind);
    if (themed) bottomLine(c, f);
    return box;
}

fn finish(c: *ui.Context, f: Frame) void {
    _ = c.leaf(.{
        .absolute = true,
        .offset = .{ .x = -1, .y = -1 },
        .width = .{ .px = f.w },
        .height = .{ .px = f.h },
        .radius = card_radius,
        .border = st.hairline_strong,
    }, .none, "card-border");
    _ = c.leaf(.{
        .absolute = true,
        .offset = .{ .x = 14, .y = 0 },
        .width = .{ .px = f.w - 30 },
        .height = .{ .px = 1 },
        .background = theme.white(0.08),
    }, .none, "card-sheen");
}

fn eyebrow(c: *ui.Context, f: Frame, label: []const u8, idx: usize) void {
    const row = ui.div(c).row().wFull().px(28).pt(22).gap(10).itemsCenter();
    defer row.end();
    const pal = f.pal();
    st.diamond(c, pal.tc, pal.glow, 8);
    ui.text(c, label, .{ .size = 12, .mono = true, .line_height = 17.4, .color = st.muted, .tracking = 0.12 });
    if (idx == 0) return;
    _ = c.leaf(.{ .grow = 1 }, .none, null);
    var a: [2]u8 = undefined;
    var b: [2]u8 = undefined;
    ui.textf(c, .{ .size = 12, .mono = true, .line_height = 17.4, .color = st.muted, .tabular = true, .tracking = 0.12 }, "{s} \u{00B7} {s}", .{ recap.pad2(&a, idx), recap.pad2(&b, f.total) });
}

fn cardTitle(c: *ui.Context, title: []const u8) void {
    const box = ui.div(c).column().wFull().px(36).pt(18).pb(6);
    defer box.end();
    var s = st.serif(30, 36, st.fg);
    s.weight = .medium;
    s.tracking = -0.45;
    ui.text(c, title, st.wrapped(s));
}

fn glowBlob(c: *ui.Context, x: f32, y: f32, d: f32, color: Color, blur: f32) void {
    _ = c.leaf(.{
        .absolute = true,
        .offset = .{ .x = x, .y = y },
        .width = .{ .px = d },
        .height = .{ .px = d },
        .radius = d / 2,
        .corner_circular = true,
        .shadow = .{ .color = color, .blur = blur, .y = 0 },
    }, .none, null);
}

pub fn sealCorner(c: *ui.Context, pal: *const seals.Palette, svg: []const u8, x: f32, y: f32, size: f32) void {
    glowBlob(c, x + size * 0.1, y + size * 0.1, size * 0.8, pal.glow, 12);
    const holder = ui.div(c).absolute().offset(x, y).size(size, size);
    defer holder.end();
    _ = ui.svg(c, .{ .key = pal.key, .bytes = svg, .size = size });
}

const Star = struct { top: f32, left: f32, size: f32 = 1.5, alpha: f32 = 1 };
const stars = [_]Star{
    .{ .top = 0.12, .left = 0.18 },
    .{ .top = 0.08, .left = 0.78, .size = 2 },
    .{ .top = 0.22, .left = 0.88, .alpha = 0.6 },
    .{ .top = 0.32, .left = 0.08, .alpha = 0.5 },
    .{ .top = 0.18, .left = 0.52, .size = 1, .alpha = 0.7 },
};

pub fn cover(c: *ui.Context, f: Frame, d: recap.Cover) void {
    const box = shell(c, f, .cover, false);
    defer box.end();
    defer finish(c, f);
    const pal = f.pal();
    const iw = f.inner();
    const ih = f.h - 2;
    for (stars) |s| {
        _ = c.leaf(.{
            .absolute = true,
            .offset = .{ .x = iw * s.left, .y = ih * s.top },
            .width = .{ .px = s.size },
            .height = .{ .px = s.size },
            .radius = s.size / 2,
            .corner_circular = true,
            .background = theme.white(0.85 * s.alpha),
            .shadow = .{ .color = theme.white(0.6 * s.alpha), .blur = 4, .y = 0 },
        }, .none, null);
    }
    eyebrow(c, f, d.badge, 0);
    if (seals.sealFor(f.arch)) |svg| sealCorner(c, pal, svg, iw - 24 - 60, 22, 60);

    const body = ui.div(c).column().wFull().grow().px(36);
    defer body.end();
    _ = c.leaf(.{ .grow = 1 }, .none, null);
    {
        var s = st.serif(64, 67.2, st.fg);
        s.weight = .medium;
        s.tracking = -1.28;
        const wrap = ui.div(c).column().wFull().pb(18);
        defer wrap.end();
        ui.text(c, d.title, st.wrapped(s));
    }
    {
        var s = st.serif(19, 28.5, st.fg_2);
        s.italic = true;
        const wrap = ui.div(c).column().wFull().maxW((iw - 72) * 0.92).pb(36);
        defer wrap.end();
        ui.text(c, d.claim, st.wrapped(s));
    }
    {
        const act = ui.div(c).column().wFull().pb(28);
        defer act.end();
        {
            const row = ui.div(c).row().wFull().gap(6).pb(8);
            defer row.end();
            for (d.activity, 0..) |val, i| activityCell(c, pal, val, i);
        }
        const labels = ui.div(c).row().wFull().gap(6);
        defer labels.end();
        for (0..d.activity.len) |i| {
            const cell = ui.div(c).row().grow().justifyCenter();
            defer cell.end();
            const names = "MTWTFSS";
            ui.text(c, if (i < names.len) names[i .. i + 1] else "", .{ .size = 10.5, .mono = true, .line_height = 15.2, .color = st.muted });
        }
    }
    {
        const foot = ui.div(c).row().wFull().pb(28);
        defer foot.end();
        ui.text(c, d.footer, .{ .size = 13, .mono = true, .line_height = 18.85, .color = st.muted, .tabular = true });
    }
}

fn activityCell(c: *ui.Context, pal: *const seals.Palette, val: f64, index: usize) void {
    ui.key(c, c.print("act-{d}", .{index}));
    const cell = ui.div(c).column().grow().h(32).rounded(3).bg(theme.white(0.04)).border(st.hairline).clip();
    defer cell.end();
    const v: f32 = @floatCast(std.math.clamp(val, 0, 1));
    if (val <= 0) return;
    const dim = val < 0.4;
    const fill_h = v * 30;
    const stops_hot = [_]ui.GradientStop{ .{ .at = 0, .color = pal.tc2 }, .{ .at = 1, .color = pal.tc } };
    const stops_dim = [_]ui.GradientStop{ .{ .at = 0, .color = theme.white(0.06) }, .{ .at = 1, .color = theme.white(0.15) } };
    const stops = c.alloc().dupe(ui.GradientStop, if (dim) &stops_dim else &stops_hot) catch return;
    _ = c.leaf(.{
        .absolute = true,
        .offset = .{ .x = 0, .y = 30 - fill_h },
        .width = .fill,
        .height = .{ .px = fill_h },
        .background = if (dim) theme.white(0.1) else pal.tc,
        .gradient_stops = stops,
        .radius = 2,
        .clip_corners = 12,
    }, .none, null);
}

pub fn path(c: *ui.Context, f: Frame, d: recap.PathCard) void {
    const box = shell(c, f, .themed, true);
    defer box.end();
    defer finish(c, f);
    const pal = f.pal();
    eyebrow(c, f, "Your thinking path", 2);
    cardTitle(c, d.title);

    const scroll = ui.div(c).column().wFull().grow().px(36).pb(24).scrollY();
    defer scroll.end();
    const tl = ui.div(c).column().wFull().gap(14);
    defer tl.end();
    const th = if (c.rects.get(tl.id())) |r| r.h else 0;
    if (th > 28) {
        const stops = c.alloc().dupe(ui.GradientStop, &.{
            .{ .at = 0, .color = pal.glow },
            .{ .at = 0.3, .color = pal.mid },
            .{ .at = 0.7, .color = theme.white(0.12) },
            .{ .at = 1, .color = theme.white(0.06) },
        }) catch &.{};
        _ = c.leaf(.{
            .absolute = true,
            .offset = .{ .x = 6, .y = 14 },
            .width = .{ .px = 1 },
            .height = .{ .px = th - 28 },
            .background = pal.mid,
            .gradient_stops = stops,
        }, .none, "tl-line");
    }
    for (d.items, 0..) |item, i| {
        const first = i == 0;
        const last = i + 1 == d.items.len;
        ui.key(c, c.print("path-item-{d}", .{i}));
        const row = ui.div(c).column().wFull();
        defer row.end();
        {
            const node = ui.div(c).absolute().offset(0, if (first) 12 else 16).size(13, 13).center();
            defer node.end();
            const dia = ui.div(c).size(7, 7).rotate(std.math.pi / 4.0).bg(pal.tc)
                .shadow(.{ .color = pal.glow, .blur = 8, .y = 0 })
                .shadows(&node_ring);
            dia.end();
        }
        const body = ui.div(c).column().wFull().pl(28).pt(if (first) 4 else 8).pb(if (last) 0 else 10);
        defer body.end();
        {
            const day = ui.div(c).column().pb(4);
            defer day.end();
            ui.text(c, item.day, .{ .size = 12, .mono = true, .weight = .semibold, .line_height = 17.4, .color = pal.tc2, .tracking = 0.12 });
        }
        {
            var s = st.serif(16, 21.6, st.fg);
            s.italic = true;
            const q = st.quoted(c, item.prompt);
            const wrap = ui.div(c).column().wFull().pb(6);
            defer wrap.end();
            ui.richText(c, q.text, q.spans, st.wrapped(s));
        }
        {
            const out = ui.div(c).row().pl(12).pr(11).py(5).rounded(4).bg(theme.white(0.025)).border(st.hairline).maxW(f.inner() - 72 - 28);
            defer out.end();
            _ = c.leaf(.{
                .absolute = true,
                .offset = .{ .x = -12, .y = -5 },
                .width = .{ .px = 2 },
                .height = .{ .px = 28 },
                .background = pal.tc,
                .radius = 1,
                .shadow = .{ .color = pal.mid, .blur = 8, .x = -2, .y = 0 },
            }, .none, null);
            ui.text(c, item.outcome, st.wrapped(.{ .size = 12, .mono = true, .line_height = 17.4, .color = st.fg_2 }));
        }
    }
}

pub fn vibe(c: *ui.Context, f: Frame, d: recap.Vibe) void {
    const box = shell(c, f, .themed, true);
    defer box.end();
    defer finish(c, f);
    const pal = f.pal();
    eyebrow(c, f, "Your vibe this week", 3);
    cardTitle(c, d.title);

    const scroll = ui.div(c).column().wFull().grow().px(36).pb(32).gap(22).scrollY();
    defer scroll.end();
    {
        const section = ui.div(c).column().wFull().gap(12);
        defer section.end();
        var label = st.serif(13, 18.85, st.muted);
        label.italic = true;
        ui.text(c, "Things you kept saying", label);
        const list = ui.div(c).column().wFull().gap(10);
        defer list.end();
        for (d.voice_lines, 0..) |v, i| {
            ui.key(c, c.print("voice-{d}", .{i}));
            const outer = ui.div(c).row().wFull().rounded(4).bg(theme.white(0.025)).border(st.hairline).clip();
            defer outer.end();
            _ = c.leaf(.{
                .absolute = true,
                .width = .{ .px = 2 },
                .height = .fill,
                .background = pal.mid,
            }, .none, null);
            const row = ui.div(c).row().wFull().pl(16).pr(15).py(11).gap(12);
            defer row.end();
            {
                var s = st.serif(18, 25.2, st.fg);
                s.italic = true;
                const q = st.quoted(c, v.text);
                const wrap = ui.div(c).row().grow().clip();
                defer wrap.end();
                ui.richText(c, q.text, q.spans, st.wrapped(s));
            }
            const meta = voiceMeta(c, v);
            const wrap = ui.div(c).row().pt(6);
            defer wrap.end();
            ui.text(c, meta, .{ .size = 12, .mono = true, .line_height = 17.4, .color = st.muted, .tabular = true });
        }
    }
    if (d.meter) |m| {
        const section = ui.div(c).column().wFull().gap(8);
        defer section.end();
        {
            const track_w = f.inner() - 72;
            const track = ui.div(c).row().wFull().h(10).rounded(2).bg(theme.white(0.04)).border(st.hairline).clip();
            defer track.end();
            const v: f32 = @floatCast(std.math.clamp(m.value, 0, 1));
            if (v > 0) {
                if (f.assets.meterPixels(f.gpa, f.palIndex())) |px| {
                    const holder = ui.div(c).absolute().offset(1, 1).size((track_w - 2) * v, 8).rounded(1).clip();
                    defer holder.end();
                    _ = ui.image(c, .{
                        .key = c.print("recap-meter-{d}", .{f.palIndex()}),
                        .source = .{ .pixels = .{ .bgra = px, .width = paint.meter_w, .height = 1 } },
                        .box = .{ .w = (track_w - 2) * v, .h = 8 },
                        .radius = 0,
                    });
                }
            }
        }
        const row = ui.div(c).row().wFull().itemsCenter();
        defer row.end();
        var label = st.serif(14, 20.3, st.muted);
        label.italic = true;
        ui.text(c, m.label, label);
        _ = c.leaf(.{ .grow = 1 }, .none, null);
        ui.text(c, m.caption, .{ .size = 11.5, .mono = true, .weight = .semibold, .line_height = 16.7, .color = pal.tc2 });
    }
    if (d.quote) |q| {
        _ = c.leaf(.{ .grow = 1 }, .none, null);
        const block = ui.div(c).column().wFull().pt(19);
        defer block.end();
        _ = c.leaf(.{ .absolute = true, .width = .fill, .height = .{ .px = 1 }, .background = st.hairline }, .none, null);
        var s = st.serif(22, 30.8, st.fg);
        s.weight = .medium;
        s.tracking = -0.22;
        {
            const wrap = ui.div(c).column().wFull().pb(8);
            defer wrap.end();
            ui.text(c, q.text, st.wrapped(s));
        }
        if (q.caption.len > 0) {
            var cap = st.serif(13, 18.85, st.muted);
            cap.italic = true;
            ui.text(c, c.print("\u{2014} {s}", .{q.caption}), st.wrapped(cap));
        }
    }
}

fn voiceMeta(c: *ui.Context, v: recap.Voice) []const u8 {
    const has_count = v.count != 0;
    const has_time = v.time.len > 0;
    if (has_count and has_time) return c.print("\u{00D7}{d} \u{00B7} {s} \u{00B7} {s}", .{ v.count, v.label, v.time });
    if (has_count) return c.print("\u{00D7}{d} \u{00B7} {s}", .{ v.count, v.label });
    if (has_time) return c.print("{s} \u{00B7} {s}", .{ v.label, v.time });
    return v.label;
}

pub fn workflow(c: *ui.Context, f: Frame, d: recap.Workflow) void {
    const box = shell(c, f, .themed, true);
    defer box.end();
    defer finish(c, f);
    const pal = f.pal();
    eyebrow(c, f, "Workflows", 4);
    cardTitle(c, d.title);
    if (d.deck.len > 0) {
        var s = st.serif(15, 23.25, st.fg_3);
        s.italic = true;
        const wrap = ui.div(c).column().wFull().px(36).pb(22);
        defer wrap.end();
        ui.text(c, d.deck, st.wrapped(s));
    }

    const scroll = ui.div(c).column().wFull().grow().px(36).pb(32).gap(18).scrollY();
    defer scroll.end();
    if (d.stats.len > 0) {
        ui.text(c, d.stats, st.wrapped(.{ .size = 13, .mono = true, .line_height = 18.85, .color = st.muted, .tabular = true }));
    }
    {
        const list = ui.div(c).column().wFull().p(1).gap(1).rounded(6).bg(st.hairline).border(st.hairline).clip();
        defer list.end();
        for (d.items, 0..) |item, i| {
            ui.key(c, c.print("wf-{d}", .{i}));
            const row = ui.div(c).column().wFull().px(16).py(14).gap(6).bg(Color.hex(0x0a0b14).alpha(0.4));
            defer row.end();
            ui.text(c, item.name, st.wrapped(.{ .size = 13, .mono = true, .weight = .medium, .line_height = 18.85, .color = st.fg, .tracking = -0.065 }));
            var s = st.serif(16, 22.4, st.fg_2);
            s.italic = true;
            const q = st.quoted(c, item.reaction);
            ui.richText(c, q.text, q.spans, st.wrapped(s));
        }
    }
    if (d.verdict.len > 0) {
        _ = c.leaf(.{ .grow = 1 }, .none, null);
        const v = ui.div(c).column().wFull().rounded(6).bg(theme.white(0.025)).border(st.hairline_strong).clip();
        defer v.end();
        _ = c.leaf(.{
            .absolute = true,
            .width = .{ .px = 2 },
            .height = .fill,
            .background = pal.tc,
            .shadow = .{ .color = pal.glow, .blur = 8, .y = 0 },
        }, .none, null);
        const inner = ui.div(c).column().wFull().pl(20).pr(19).py(17).gap(6);
        defer inner.end();
        var label = st.serif(13, 18.85, st.muted);
        label.italic = true;
        ui.text(c, "Verdict \u{2014}", label);
        var s = st.serif(22, 31.9, st.fg);
        s.weight = .medium;
        s.tracking = -0.22;
        ui.text(c, d.verdict, st.wrapped(s));
    }
}

pub fn closing(c: *ui.Context, f: Frame, d: recap.Closing) void {
    const box = shell(c, f, .closing, false);
    defer box.end();
    defer finish(c, f);
    eyebrow(c, f, "The week, carved.", 5);

    const body = ui.div(c).column().wFull().grow().px(40).gap(32).center();
    defer body.end();
    {
        var s = st.serif(72, 72, st.fg);
        s.weight = .medium;
        s.tracking = -1.44;
        s.text_align = .center;
        const wrap = ui.div(c).column().wFull().itemsCenter();
        defer wrap.end();
        ui.text(c, d.headline, st.wrapped(s));
    }
    if (d.lines) |lines| {
        const col = ui.div(c).column().wFull().gap(4).itemsCenter();
        defer col.end();
        for (lines) |line| {
            var s: ui.TextStyle = .{ .size = 13, .mono = true, .line_height = 18.85, .color = st.muted, .tabular = true, .wrap = true };
            s.text_align = .center;
            ui.text(c, line, s);
        }
    }
    if (d.phrase.len > 0) {
        const col = ui.div(c).column().wFull().maxW(360).itemsCenter();
        defer col.end();
        var s = st.serif(19, 28.5, st.fg_2);
        s.italic = true;
        s.text_align = .center;
        ui.text(c, c.print("\"{s}\"", .{d.phrase}), st.wrapped(s));
        var v = st.serif(13, 18.85, st.muted);
        v.italic = true;
        v.text_align = .center;
        const gap = ui.div(c).column().wFull().pt(8).itemsCenter();
        defer gap.end();
        ui.text(c, "\u{2014} most-said phrase", st.wrapped(v));
    }
    {
        var s = st.serif(15, 21.75, st.muted);
        s.italic = true;
        s.text_align = .center;
        const wrap = ui.div(c).column().wFull().itemsCenter();
        defer wrap.end();
        ui.text(c, d.signoff, st.wrapped(s));
    }
}

pub fn draw(c: *ui.Context, f: Frame, r: recap.Recap, index: usize) void {
    switch (index) {
        0 => cover(c, f, r.cover),
        1 => path(c, f, r.path),
        2 => vibe(c, f, r.vibe),
        3 => workflow(c, f, r.workflow),
        else => closing(c, f, r.closing),
    }
}
