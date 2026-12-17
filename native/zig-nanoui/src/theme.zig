// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Obelisk Stage 1 color tokens and NanoUI themes (`PRODUCT.md`: calm, exact,
//! auditable; WCAG AA contrast across dark and light appearances).

const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Color = ui.Color;

pub const Palette = struct {
    canvas: Color,
    sidebar: Color,
    surface: Color,
    elevated: Color,
    elevated_hover: Color,
    code_bg: Color,
    border: Color,
    border_strong: Color,
    text_primary: Color,
    text_muted: Color,
    accent: Color,
    accent_bright: Color,
    accent_tint: Color,
    diff_add_fg: Color,
    diff_add_bg: Color,
    diff_del_fg: Color,
    diff_del_bg: Color,
    warning: Color,
    warning_bg: Color,
    info: Color,
};

pub const dark_palette: Palette = .{
    .canvas = .hex(0x0a0b14),
    .sidebar = .hex(0x111320),
    .surface = .hex(0x111320),
    .elevated = .hex(0x181b2c),
    .elevated_hover = .hex(0x21253b),
    .code_bg = .hex(0x0d0e1a),
    .border = .hex(0x23273d),
    .border_strong = .hex(0x323856),
    .text_primary = .hex(0xe5e7ef),
    .text_muted = .hex(0x8e95ab),
    .accent = .hex(0x8b5cf6),
    .accent_bright = .hex(0xa78bfa),
    .accent_tint = .hex(0x1f1a3a),
    .diff_add_fg = .hex(0x34d399),
    .diff_add_bg = .hex(0x112922),
    .diff_del_fg = .hex(0xf87171),
    .diff_del_bg = .hex(0x2d1418),
    .warning = .hex(0xfbbf24),
    .warning_bg = .hex(0x272011),
    .info = .hex(0x60a5fa),
};

pub const light_palette: Palette = .{
    .canvas = .hex(0xf6f7fb),
    .sidebar = .hex(0xedeff6),
    .surface = .hex(0xffffff),
    .elevated = .hex(0xf3f5fa),
    .elevated_hover = .hex(0xe7eaf3),
    .code_bg = .hex(0xf0f2f8),
    .border = .hex(0xd8dce8),
    .border_strong = .hex(0xbec4d6),
    .text_primary = .hex(0x141724),
    .text_muted = .hex(0x555c72),
    .accent = .hex(0x6d28d9),
    .accent_bright = .hex(0x7c3aed),
    .accent_tint = .hex(0xede9fe),
    .diff_add_fg = .hex(0x047857),
    .diff_add_bg = .hex(0xe6f7f0),
    .diff_del_fg = .hex(0xb91c1c),
    .diff_del_bg = .hex(0xfdecec),
    .warning = .hex(0xb45309),
    .warning_bg = .hex(0xfef3c7),
    .info = .hex(0x1d4ed8),
};

pub fn dark() ui.Theme {
    const p = dark_palette;
    return .{
        .dark = true,
        .background = p.canvas,
        .surface = p.surface,
        .surface_hover = p.elevated,
        .text = p.text_primary,
        .muted = p.text_muted,
        .border = p.border,
        .accent = p.accent,
        .accent_hover = p.accent_bright,
        .accent_text = .white,
        .track = p.border,
        .knob = p.text_primary,
        .danger = p.diff_del_fg,
        .success = p.diff_add_fg,
        .shadow = .{ .a = 0.45 },
    };
}

pub fn light() ui.Theme {
    const p = light_palette;
    return .{
        .dark = false,
        .background = p.canvas,
        .surface = p.surface,
        .surface_hover = p.elevated_hover,
        .text = p.text_primary,
        .muted = p.text_muted,
        .border = p.border,
        .accent = p.accent,
        .accent_hover = p.accent_bright,
        .accent_text = .white,
        .track = p.border,
        .knob = .white,
        .danger = p.diff_del_fg,
        .success = p.diff_add_fg,
        .shadow = .{ .a = 0.12 },
    };
}

pub fn palette(is_dark: bool) Palette {
    return if (is_dark) dark_palette else light_palette;
}

pub fn paletteFor(c: *const ui.Context) Palette {
    return palette(c.theme.dark);
}

/// Deterministic, provider-agnostic badge hue derived solely from hashing the
/// source identifier string (zero hardcoded provider branching per ADR 0007).
pub fn sourceColor(is_dark: bool, source: []const u8) Color {
    const dark_ring = [_]Color{
        .hex(0xa78bfa),
        .hex(0x38bdf8),
        .hex(0x34d399),
        .hex(0xfbbf24),
        .hex(0xf472b6),
        .hex(0x818cf8),
    };
    const light_ring = [_]Color{
        .hex(0x6d28d9),
        .hex(0x0369a1),
        .hex(0x047857),
        .hex(0xb45309),
        .hex(0xbe185d),
        .hex(0x4338ca),
    };
    const idx: usize = @intCast(std.hash.Wyhash.hash(0x4f42454c, source) % dark_ring.len);
    return if (is_dark) dark_ring[idx] else light_ring[idx];
}

/// Semantic accent for canonical transcript message roles.
pub fn roleColor(p: Palette, role_or_type: ?[]const u8) Color {
    const r = role_or_type orelse return p.text_muted;
    if (std.mem.eql(u8, r, "user")) return p.info;
    if (std.mem.eql(u8, r, "assistant")) return p.accent_bright;
    if (std.mem.eql(u8, r, "system")) return p.warning;
    return p.text_muted;
}

test "dark and light themes preserve Stage 1 Obelisk palette tokens" {
    const d = dark();
    const l = light();
    try std.testing.expect(d.dark);
    try std.testing.expect(!l.dark);
    try std.testing.expectEqual(Color.hex(0x0a0b14), d.background);
    try std.testing.expectEqual(Color.hex(0x111320), d.surface);
    try std.testing.expectEqual(Color.hex(0x181b2c), d.surface_hover);
    try std.testing.expectEqual(Color.hex(0x8b5cf6), d.accent);

    // Deterministic source hashing works for any arbitrary future provider name.
    const c1 = sourceColor(true, "future_provider_alpha");
    const c2 = sourceColor(true, "future_provider_alpha");
    try std.testing.expectEqual(c1, c2);
}
