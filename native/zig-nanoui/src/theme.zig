// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
pub const Color = ui.Color;

pub fn white(a: f32) Color {
    return .{ .r = 1, .g = 1, .b = 1, .a = a };
}

pub fn black(a: f32) Color {
    return .{ .r = 0, .g = 0, .b = 0, .a = a };
}

pub const clear: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

pub const bg: Color = .hex(0x0a0b14);
pub const bg_2: Color = .hex(0x11131f);
pub const surface: Color = white(0.03);
pub const surface_strong: Color = white(0.06);
pub const surface_hi: Color = white(0.09);
pub const fg: Color = white(0.92);
pub const fg_2: Color = white(0.72);
pub const muted: Color = white(0.48);
pub const muted_2: Color = white(0.28);
pub const hairline: Color = white(0.05);
pub const hairline_strong: Color = white(0.08);
pub const accent: Color = .hex(0xa78bfa);
pub const accent_2: Color = .hex(0xc4b5fd);
pub const accent_glow: Color = accent.alpha(0.35);
pub const accent_soft: Color = accent.alpha(0.12);
pub const danger: Color = .hex(0xf87171);
pub const danger_soft: Color = danger.alpha(0.12);
pub const warn: Color = .hex(0xfbbf24);
pub const warn_soft: Color = warn.alpha(0.14);
pub const success: Color = .hex(0x4ade80);
pub const workflow: Color = .hex(0xf59e0b);
pub const workflow_soft: Color = workflow.alpha(0.12);
pub const workflow_strong: Color = workflow.alpha(0.28);
pub const user_bubble: Color = accent.alpha(0.08);
pub const user_bubble_border: Color = accent.alpha(0.18);
pub const asst_bubble: Color = white(0.025);
pub const asst_bubble_border: Color = white(0.06);
pub const popover: Color = .hex(0x141626);

pub const mono_family = "JetBrains Mono, IBM Plex Mono, SF Mono, Menlo, ui-monospace";
pub const message_family = "Helvetica Neue, system-ui";

pub fn dark() ui.Theme {
    return .{
        .dark = true,
        .background = bg,
        .surface = bg_2,
        .surface_hover = .hex(0x1a1c2b),
        .text = fg,
        .muted = white(0.16),
        .border = hairline_strong,
        .accent = accent,
        .accent_hover = accent_2,
        .accent_text = bg,
        .track = hairline_strong,
        .knob = white(0.16),
        .danger = danger,
        .success = success,
        .shadow = .{ .a = 0.6 },
        .mono_font = "JetBrains Mono",
    };
}

test "dark theme carries the original Obelisk tokens" {
    const d = dark();
    try std.testing.expect(d.dark);
    try std.testing.expectEqual(Color.hex(0x0a0b14), d.background);
    try std.testing.expectEqual(Color.hex(0x11131f), d.surface);
    try std.testing.expectEqual(Color.hex(0xa78bfa), d.accent);
    try std.testing.expectEqual(Color.hex(0xc4b5fd), d.accent_hover);
    try std.testing.expectEqual(Color.hex(0xf87171), d.danger);
    try std.testing.expectApproxEqAbs(@as(f32, 0.92), d.text.a, 0.0001);
}
