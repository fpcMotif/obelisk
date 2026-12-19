// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const seals = @import("recap_seals.zig");
const Color = nanoui.ui.Color;

pub const raster_w = 135;
pub const raster_h = 154;
pub const raster_bytes = raster_w * raster_h * 4;
pub const line_w = 270;
pub const line_bytes = line_w * 4;
pub const meter_w = 128;
pub const meter_bytes = meter_w * 4;
pub const nominal_w: f32 = 540;
pub const nominal_h: f32 = 616;

pub const Kind = enum { cover, closing, themed };
pub const kind_count = 3;

const Px = struct {
    r: f32 = 0,
    g: f32 = 0,
    b: f32 = 0,
    a: f32 = 0,

    fn of(c: Color) Px {
        return .{ .r = c.r * c.a, .g = c.g * c.a, .b = c.b * c.a, .a = c.a };
    }

    fn scaled(p: Px, k: f32) Px {
        return .{ .r = p.r * k, .g = p.g * k, .b = p.b * k, .a = p.a * k };
    }

    fn over(top: Px, below: Px) Px {
        const k = 1 - top.a;
        return .{ .r = top.r + below.r * k, .g = top.g + below.g * k, .b = top.b + below.b * k, .a = top.a + below.a * k };
    }
};

const night: Color = .{ .r = 10.0 / 255.0, .g = 11.0 / 255.0, .b = 20.0 / 255.0 };

fn radial(color: Color, u: f32, v: f32, cx: f32, cy: f32, rx: f32, ry: f32, end: f32) Px {
    const dx = (u - cx) / rx;
    const dy = (v - cy) / ry;
    const t = @sqrt(dx * dx + dy * dy) / end;
    if (t >= 1) return .{};
    return Px.of(color).scaled(1 - t);
}

fn nightBase(a0: f32, a1: f32, stop: f32, v: f32) Px {
    const t = std.math.clamp(v / stop, 0, 1);
    return Px.of(night.alpha(a0 + (a1 - a0) * t));
}

pub fn coverPixel(pal: *const seals.Palette, u: f32, v: f32) Px {
    var px = nightBase(0.4, 0.85, 0.7, v);
    px = radial(pal.soft, u, v, 0.5, 0.6, 0.8, 0.5, 0.65).over(px);
    px = radial(pal.mid, u, v, 0.5, 0.8, 1.0, 0.7, 0.65).over(px);
    px = radial(pal.glow, u, v, 0.5, 1.0, 1.2, 0.8, 0.55).over(px);
    return px;
}

pub fn closingPixel(pal: *const seals.Palette, u: f32, v: f32) Px {
    var px = nightBase(0.6, 0.95, 1.0, v);
    px = radial(pal.mid, u, v, 0.5, 0.5, 0.6, 0.5, 0.7).over(px);
    px = radial(pal.soft, u, v, 0.5, 0.3, 0.8, 0.7, 0.6).over(px);
    return px;
}

pub fn themedPixel(pal: *const seals.Palette, u: f32, v: f32) Px {
    const angle = std.math.degreesToRadians(165.0);
    const dx = @sin(angle);
    const dy = -@cos(angle);
    const len = @abs(nominal_w * dx) + @abs(nominal_h * dy);
    const t = std.math.clamp(((u - 0.5) * nominal_w * dx + (v - 0.5) * nominal_h * dy) / len + 0.5, 0, 1);
    var px = Px.of(.{ .r = 1, .g = 1, .b = 1, .a = 0.04 + (0.015 - 0.04) * t });
    if (u >= 0.4 and v >= 0.5) {
        const sqrt2: f32 = @sqrt(2.0);
        const glow = radial(pal.mid, u, v, 1.0, 1.0, 0.6 * sqrt2, 0.5 * sqrt2, 0.7).scaled(0.6);
        px = glow.over(px);
    }
    return px;
}

fn store(out: []u8, i: usize, px: Px) void {
    const a = std.math.clamp(px.a, 0, 1);
    const r = std.math.clamp(px.r, 0, a);
    const g = std.math.clamp(px.g, 0, a);
    const b = std.math.clamp(px.b, 0, a);
    out[i] = @intFromFloat(@round(b * 255));
    out[i + 1] = @intFromFloat(@round(g * 255));
    out[i + 2] = @intFromFloat(@round(r * 255));
    out[i + 3] = @intFromFloat(@round(a * 255));
}

pub fn renderCard(out: []u8, kind: Kind, pal: *const seals.Palette) void {
    std.debug.assert(out.len >= raster_bytes);
    for (0..raster_h) |y| for (0..raster_w) |x| {
        const u = (@as(f32, @floatFromInt(x)) + 0.5) / raster_w;
        const v = (@as(f32, @floatFromInt(y)) + 0.5) / raster_h;
        const px = switch (kind) {
            .cover => coverPixel(pal, u, v),
            .closing => closingPixel(pal, u, v),
            .themed => themedPixel(pal, u, v),
        };
        store(out, (y * raster_w + x) * 4, px);
    };
}

pub fn renderLine(out: []u8, pal: *const seals.Palette) void {
    std.debug.assert(out.len >= line_bytes);
    for (0..line_w) |x| {
        const u = (@as(f32, @floatFromInt(x)) + 0.5) / line_w;
        const k = 1 - @abs(u - 0.5) * 2;
        store(out, x * 4, Px.of(pal.glow).scaled(k * 0.6));
    }
}

pub fn renderMeter(out: []u8, pal: *const seals.Palette) void {
    std.debug.assert(out.len >= meter_bytes);
    for (0..meter_w) |x| {
        const t = (@as(f32, @floatFromInt(x)) + 0.5) / meter_w;
        store(out, x * 4, Px.of(Color.mix(pal.tc, pal.tc2, t)));
    }
}

pub fn alphaAt(out: []const u8, x: usize, y: usize) u8 {
    return out[(y * raster_w + x) * 4 + 3];
}

test "cover glow rises from the bottom and the sky stays dim" {
    const pal = seals.palette("debugger");
    const top = coverPixel(pal, 0.5, 0.02);
    const bottom = coverPixel(pal, 0.5, 0.98);
    try std.testing.expect(bottom.r > top.r + 0.15);
    try std.testing.expect(bottom.r > bottom.b * 2);
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), top.a, 0.02);
    try std.testing.expect(bottom.a > 0.85);
}

test "closing glow centres on the card" {
    const pal = seals.palette("architect");
    const centre = closingPixel(pal, 0.5, 0.45);
    const edge = closingPixel(pal, 0.02, 0.98);
    try std.testing.expect(centre.b > edge.b + 0.02);
}

test "themed card keeps a faint sheen and a corner glow at the bottom right" {
    const pal = seals.palette("shipper");
    const corner = themedPixel(pal, 0.98, 0.98);
    const away = themedPixel(pal, 0.2, 0.2);
    try std.testing.expect(corner.r > away.r + 0.04);
    try std.testing.expect(away.a < 0.05);
    try std.testing.expect(away.a > 0.03);
    const quiet = themedPixel(pal, 0.3, 0.9).a;
    try std.testing.expect(quiet > 0.015 and quiet < 0.04);
}

test "raster is premultiplied BGRA with no channel above alpha" {
    var buf: [raster_bytes]u8 = undefined;
    for (&seals.palettes) |*pal| {
        inline for (.{ Kind.cover, Kind.closing, Kind.themed }) |kind| {
            renderCard(&buf, kind, pal);
            var i: usize = 0;
            while (i < raster_bytes) : (i += 4) {
                try std.testing.expect(buf[i] <= buf[i + 3]);
                try std.testing.expect(buf[i + 1] <= buf[i + 3]);
                try std.testing.expect(buf[i + 2] <= buf[i + 3]);
            }
        }
    }
}

test "bottom line fades out toward both ends" {
    var line: [line_bytes]u8 = undefined;
    renderLine(&line, seals.palette("curator"));
    try std.testing.expect(line[(line_w / 2) * 4 + 3] > 50);
    try std.testing.expect(line[3] < 3);
    try std.testing.expect(line[(line_w - 1) * 4 + 3] < 3);
}
