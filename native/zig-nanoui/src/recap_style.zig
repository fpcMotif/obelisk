// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const nanoui = @import("nanoui");
const theme = @import("theme.zig");
const ui = nanoui.ui;
pub const Color = ui.Color;

pub const serif_family = "Iowan Old Style, Charter, Source Serif Pro, Georgia, serif";

pub const bg: Color = .hex(0x0a0b14);
pub const fg: Color = theme.white(0.94);
pub const fg_2: Color = theme.white(0.74);
pub const fg_3: Color = theme.white(0.55);
pub const muted: Color = theme.white(0.48);
pub const muted_2: Color = theme.white(0.28);
pub const muted_3: Color = theme.white(0.16);
pub const hairline: Color = theme.white(0.05);
pub const hairline_strong: Color = theme.white(0.10);
pub const hairline_vivid: Color = theme.white(0.16);
pub const surface: Color = theme.white(0.03);
pub const surface_strong: Color = theme.white(0.06);
pub const violet: Color = .hex(0xa78bfa);
pub const violet_2: Color = .hex(0xc4b5fd);

pub fn serif(size: f32, line_height: f32, color: Color) ui.TextStyle {
    return .{ .size = size, .line_height = line_height, .color = color, .family = serif_family };
}

pub fn wrapped(s: ui.TextStyle) ui.TextStyle {
    var out = s;
    out.wrap = true;
    return out;
}

pub fn mono(size: f32, line_height: f32, color: Color) ui.TextStyle {
    return .{ .size = size, .line_height = line_height, .color = color, .mono = true };
}

pub fn quoted(c: *ui.Context, str: []const u8) struct { text: []const u8, spans: []const ui.Span } {
    const out = c.print("\u{201C}{s}\u{201D}", .{str});
    const spans = c.alloc().dupe(ui.Span, &.{
        .{ .start = 0, .end = 3, .color = muted_2 },
        .{ .start = @intCast(out.len - 3), .end = @intCast(out.len), .color = muted_2 },
    }) catch &.{};
    return .{ .text = out, .spans = spans };
}

pub fn diamond(c: *ui.Context, color: Color, glow: Color, blur: f32) void {
    const box = ui.div(c).size(6, 6).rotate(@import("std").math.pi / 4.0).bg(color).shadow(.{ .color = glow, .blur = blur, .y = 0 });
    box.end();
}
