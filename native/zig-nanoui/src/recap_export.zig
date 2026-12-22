// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const theme = @import("theme.zig");
const recap = @import("recap_data.zig");
const cards = @import("recap_cards.zig");
const st = @import("recap_style.zig");
const ui = nanoui.ui;

const Scene = struct {
    gpa: std.mem.Allocator,
    assets: *cards.Assets,
    data: recap.Recap,
    arch: []const u8,
    index: usize,

    fn view(self: *Scene, c: *ui.Context) void {
        c.theme = theme.dark();
        const root = ui.div(c).column().sizeFull().bg(st.bg).clip();
        defer root.end();
        const frame: cards.Frame = .{
            .gpa = self.gpa,
            .assets = self.assets,
            .w = cards.export_w,
            .h = cards.export_h,
            .arch = self.arch,
            .total = self.data.total,
        };
        cards.draw(c, frame, self.data, self.index);
    }
};

pub fn writeCard(gpa: std.mem.Allocator, assets: *cards.Assets, data: recap.Recap, arch: []const u8, index: usize, path: []const u8) !void {
    var scene: Scene = .{ .gpa = gpa, .assets = assets, .data = data, .arch = arch, .index = index };
    var tester: ui.Tester = undefined;
    try tester.init(gpa, ui.View.init(&scene, Scene.view), .{
        .width = cards.export_w,
        .height = cards.export_h,
        .scale = 2,
        .theme = theme.dark(),
    });
    defer tester.deinit();
    tester.settle(0.3);
    try tester.screenshot(path);
}

const sample =
    \\{"kind":"weekly","archetype":"debugger","period":{"start":"2026-12-14","end":"2026-12-20"},
    \\ "cards":[{"type":"cover"}],
    \\ "cover":{"title":"The Debugger","claim":"Kept digging."},
    \\ "path":{"title":"Five turns","items":[{"day":"Tue","prompt":"why?","outcome":"fixed"}]},
    \\ "vibe":{"title":"Early","voice_lines":[{"text":"Rebuild now"}],"meter":{"value":0.5,"label":"curiosity","word":"deep"}},
    \\ "workflow":{"title":"Subagents","items":[{"name":"loop","reaction":"stop"}],"verdict":"Short leash."},
    \\ "closing":{"headline":"21 days","phrase":"Land it","signoff":"See you."}}
;

test "every card renders to a png of the export size" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const data = recap.parseRecap(arena_state.allocator(), sample) orelse return error.TestUnexpectedResult;
    var assets: cards.Assets = .{};
    defer assets.deinit(std.testing.allocator);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    var path_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &path_buf);
    const dir_path = path_buf[0..dir_len];
    for (0..recap.card_count) |index| {
        var name_buf: [std.Io.Dir.max_path_bytes + 32]u8 = undefined;
        const out = try std.fmt.bufPrint(&name_buf, "{s}/card-{d}.png", .{ dir_path, index });
        try writeCard(std.testing.allocator, &assets, data, data.archetype, index, out);
        const bytes = try std.Io.Dir.cwd().readFileAlloc(io, out, std.testing.allocator, .limited(64 * 1024 * 1024));
        defer std.testing.allocator.free(bytes);
        try std.testing.expect(bytes.len > 1000);
        try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", bytes[0..8]);
        try std.testing.expectEqual(@as(u32, 1080), std.mem.readInt(u32, bytes[16..20], .big));
        try std.testing.expectEqual(@as(u32, 1350), std.mem.readInt(u32, bytes[20..24], .big));
    }
}
