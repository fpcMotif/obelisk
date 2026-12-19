// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const store = @import("store");
const nanoui = @import("nanoui");
const types = store.types;
const Color = nanoui.ui.Color;

pub const Descriptor = struct {
    id: []const u8,
    name: []const u8,
    vendor: []const u8,
    color: Color,
    root: []const u8,
};

const vscode_user_dir = if (@import("builtin").os.tag == .macos)
    "Library/Application Support/Code/User"
else
    ".config/Code/User";

pub const descriptors = [_]Descriptor{
    .{ .id = "antigravity", .name = "Antigravity", .vendor = "Google", .color = .hex(0x1a73e8), .root = ".gemini/antigravity" },
    .{ .id = "antigravity-cli", .name = "Antigravity CLI", .vendor = "Google", .color = .hex(0x4f8cff), .root = ".gemini/antigravity-cli" },
    .{ .id = "claude", .name = "Claude Code", .vendor = "Anthropic", .color = .hex(0xd97757), .root = ".claude" },
    .{ .id = "codex", .name = "Codex", .vendor = "OpenAI", .color = .hex(0x10a37f), .root = ".codex" },
    .{ .id = "codexhost-antigravity", .name = "CodexHost Antigravity", .vendor = "CodexHost", .color = .hex(0x6784ff), .root = ".codexhost" },
    .{ .id = "copilot", .name = "GitHub Copilot", .vendor = "GitHub", .color = .hex(0x8957e5), .root = vscode_user_dir },
    .{ .id = "deepseek", .name = "DeepSeek Harness", .vendor = "DeepSeek", .color = .hex(0x4d6bfe), .root = ".dsh/sessions" },
    .{ .id = "devin", .name = "Devin", .vendor = "Cognition", .color = .hex(0x14b8a6), .root = ".local/share/devin/cli" },
    .{ .id = "dsbot", .name = "DS Bot", .vendor = "Fei2411", .color = .hex(0x06b6d4), .root = ".ds-bot/sessions" },
    .{ .id = "hermes", .name = "Hermes Agent", .vendor = "Nous Research", .color = .hex(0xffd700), .root = ".hermes" },
    .{ .id = "kimi", .name = "Kimi Code", .vendor = "Moonshot AI", .color = .hex(0x6d6afc), .root = ".kimi-code" },
    .{ .id = "kiro", .name = "Kiro", .vendor = "AWS", .color = .hex(0x9046ff), .root = ".kiro" },
    .{ .id = "minimax", .name = "MiniMax Code", .vendor = "MiniMax", .color = .hex(0xf43f5e), .root = ".minimax" },
    .{ .id = "omp", .name = "OMP", .vendor = "Oh My Pi", .color = .hex(0x8b5cf6), .root = ".omp/agent/sessions" },
    .{ .id = "opencode", .name = "OpenCode", .vendor = "Anomaly", .color = .hex(0x0ea5e9), .root = ".local/share/opencode" },
    .{ .id = "pi", .name = "Pi", .vendor = "Pi", .color = .hex(0xf59e0b), .root = ".pi/agent/sessions" },
    .{ .id = "zcode", .name = "ZCode", .vendor = "Z.ai", .color = .hex(0x3b82f6), .root = ".zcode/cli" },
};

pub const unknown_color: Color = .hex(0x8b8b93);

pub const Status = enum { ok, warn, err };

pub const Source = struct {
    id: []const u8,
    name: []const u8,
    vendor: []const u8,
    color: Color,
    path: []const u8,
    configured: bool,
    session_count: u32,
    last_indexed: ?[]const u8,
    status: Status,
    status_text: []const u8,
};

pub fn find(id: []const u8) ?*const Descriptor {
    for (&descriptors) |*d| {
        if (std.mem.eql(u8, d.id, id)) return d;
    }
    return null;
}

pub fn color(id: []const u8) Color {
    return if (find(id)) |d| d.color else unknown_color;
}

pub fn label(arena: std.mem.Allocator, id: []const u8) []const u8 {
    if (find(id)) |d| return d.name;
    if (id.len == 0) return "Unknown";
    const out = arena.dupe(u8, id) catch return id;
    var start_of_word = true;
    for (out) |*ch| {
        if (ch.* == '-' or ch.* == '_') {
            ch.* = ' ';
            start_of_word = true;
            continue;
        }
        if (start_of_word) ch.* = std.ascii.toUpper(ch.*);
        start_of_word = false;
    }
    return out;
}

pub fn configuredRoot(settings: ?std.json.Value, id: []const u8) ?[]const u8 {
    const root = settings orelse return null;
    if (root != .object) return null;
    const roots = root.object.get("providerRoots") orelse return null;
    if (roots != .object) return null;
    const value = roots.object.get(id) orelse return null;
    return if (value == .string and value.string.len > 0) value.string else null;
}

pub fn resolve(
    arena: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    settings: ?std.json.Value,
    indexed: []const types.SourceSummary,
) std.mem.Allocator.Error![]const Source {
    var out: std.ArrayList(Source) = .empty;
    for (&descriptors) |*d| {
        const override = configuredRoot(settings, d.id);
        const path = if (override) |p| try arena.dupe(u8, p) else try std.fs.path.join(arena, &.{ home, d.root });
        const exists = if (std.Io.Dir.cwd().access(io, path, .{})) |_| true else |_| false;
        var count: u32 = 0;
        var last: ?[]const u8 = null;
        for (indexed) |s| {
            if (!std.mem.eql(u8, s.source, d.id)) continue;
            count = s.session_count;
            last = s.last_indexed;
        }
        try out.append(arena, .{
            .id = d.id,
            .name = d.name,
            .vendor = d.vendor,
            .color = d.color,
            .path = path,
            .configured = override != null,
            .session_count = count,
            .last_indexed = last,
            .status = if (!exists) .err else if (count == 0) .warn else .ok,
            .status_text = if (!exists) "Folder not found" else if (count == 0) "No sessions found" else "Connected",
        });
    }
    for (indexed) |s| {
        if (find(s.source) != null) continue;
        try out.append(arena, .{
            .id = s.source,
            .name = label(arena, s.source),
            .vendor = "",
            .color = unknown_color,
            .path = "",
            .configured = false,
            .session_count = s.session_count,
            .last_indexed = s.last_indexed,
            .status = .ok,
            .status_text = "Connected",
        });
    }
    return out.toOwnedSlice(arena);
}

test "unknown sources get a title-cased label and the neutral color" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("Future Agent", label(arena, "future-agent"));
    try std.testing.expectEqualStrings("Claude Code", label(arena, "claude"));
    try std.testing.expectEqual(unknown_color, color("future-agent"));
}

test "resolve reports configured roots, missing folders and unlisted sources" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const settings = try std.json.parseFromSliceLeaky(std.json.Value, arena,
        \\{"providerRoots":{"codex":"/"}}
    , .{});
    const rows = try resolve(arena, std.testing.io, "/nonexistent-home", settings, &.{
        .{ .source = "codex", .session_count = 3 },
        .{ .source = "future_agent", .session_count = 2 },
    });
    try std.testing.expectEqual(descriptors.len + 1, rows.len);
    for (rows) |row| {
        if (std.mem.eql(u8, row.id, "codex")) {
            try std.testing.expectEqualStrings("/", row.path);
            try std.testing.expectEqual(Status.ok, row.status);
            try std.testing.expectEqual(@as(u32, 3), row.session_count);
        }
        if (std.mem.eql(u8, row.id, "claude")) {
            try std.testing.expectEqualStrings("/nonexistent-home/.claude", row.path);
            try std.testing.expectEqual(Status.err, row.status);
            try std.testing.expectEqualStrings("Folder not found", row.status_text);
        }
    }
    try std.testing.expectEqualStrings("Future Agent", rows[rows.len - 1].name);
}
