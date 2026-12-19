// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const format = @import("format.zig");

const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;

pub const SaveError = error{
    BackupFailed,
    MultipleRoots,
    WriteFailed,
    OutOfMemory,
};

pub const Saved = struct {
    backup_path: ?[]const u8 = null,
};

pub fn setKey(arena: std.mem.Allocator, root: *ObjectMap, key: []const u8, value: Value) std.mem.Allocator.Error!void {
    if (editionId(key)) |edition| {
        var editions: ObjectMap = if (root.get("copilotEditions")) |v| (if (v == .object) v.object else .empty) else .empty;
        if (value == .bool and !value.bool) {
            try editions.put(arena, edition, .{ .bool = false });
        } else {
            _ = editions.orderedRemove(edition);
        }
        if (editions.count() == 0) {
            _ = root.orderedRemove("copilotEditions");
        } else {
            try root.put(arena, "copilotEditions", .{ .object = editions });
        }
        return;
    }
    const prefix = "providerRoots.";
    if (!std.mem.startsWith(u8, key, prefix) or key.len == prefix.len) {
        if (value == .null) {
            _ = root.orderedRemove(key);
        } else {
            try root.put(arena, key, value);
        }
        return;
    }
    const provider = key[prefix.len..];
    var roots: ObjectMap = if (root.get("providerRoots")) |v| (if (v == .object) v.object else .empty) else .empty;
    if (value == .null) {
        _ = roots.orderedRemove(provider);
    } else {
        try roots.put(arena, provider, value);
    }
    if (value == .null and std.mem.eql(u8, provider, "copilot")) _ = root.orderedRemove("copilotDir");
    if (roots.count() == 0) {
        _ = root.orderedRemove("providerRoots");
    } else {
        try root.put(arena, "providerRoots", .{ .object = roots });
    }
}

fn editionId(key: []const u8) ?[]const u8 {
    const prefix = "copilotEditions.";
    if (!std.mem.startsWith(u8, key, prefix)) return null;
    const id = key[prefix.len..];
    if (std.mem.eql(u8, id, "stable") or std.mem.eql(u8, id, "insiders")) return id;
    return null;
}

pub fn rootIsArray(root: ObjectMap, provider: []const u8) bool {
    const roots = root.get("providerRoots") orelse return false;
    if (roots != .object) return false;
    const v = roots.object.get(provider) orelse return false;
    return v == .array;
}

pub fn serialize(arena: std.mem.Allocator, root: ObjectMap) std.mem.Allocator.Error![]u8 {
    return std.json.Stringify.valueAlloc(arena, Value{ .object = root }, .{ .whitespace = .indent_2 });
}

const Loaded = struct { root: ObjectMap, rejected: bool };

fn loadExisting(arena: std.mem.Allocator, io: std.Io, path: []const u8) Loaded {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return .{ .root = .empty, .rejected = false },
        else => return .{ .root = .empty, .rejected = true },
    };
    const parsed = std.json.parseFromSliceLeaky(Value, arena, bytes, .{}) catch return .{ .root = .empty, .rejected = true };
    if (parsed != .object) return .{ .root = .empty, .rejected = true };
    if (parsed.object.get("providerRoots")) |roots| {
        if (roots != .null and roots != .object) return .{ .root = .empty, .rejected = true };
    }
    return .{ .root = parsed.object, .rejected = false };
}

fn preserve(arena: std.mem.Allocator, io: std.Io, path: []const u8) SaveError![]const u8 {
    const backup = try std.fmt.allocPrint(arena, "{s}.corrupt-{d}", .{ path, format.nowMs() });
    const cwd = std.Io.Dir.cwd();
    cwd.rename(path, cwd, backup, io) catch {
        cwd.copyFile(path, cwd, backup, io, .{}) catch return error.BackupFailed;
    };
    return backup;
}

pub fn writeAtomic(arena: std.mem.Allocator, io: std.Io, path: []const u8, bytes: []const u8) SaveError!void {
    const cwd = std.Io.Dir.cwd();
    if (std.fs.path.dirname(path)) |dir| cwd.createDirPath(io, dir) catch return error.WriteFailed;
    const tmp = try std.fmt.allocPrint(arena, "{s}.{d}.tmp", .{ path, format.nowMs() });
    cwd.writeFile(io, .{ .sub_path = tmp, .data = bytes }) catch {
        cwd.deleteFile(io, tmp) catch {};
        return error.WriteFailed;
    };
    cwd.rename(tmp, cwd, path, io) catch {
        cwd.deleteFile(io, tmp) catch {};
        return error.WriteFailed;
    };
}

pub fn save(arena: std.mem.Allocator, io: std.Io, path: []const u8, key: []const u8, value: Value) SaveError!Saved {
    var loaded = loadExisting(arena, io, path);
    var saved: Saved = .{};
    if (loaded.rejected) {
        const exists = if (std.Io.Dir.cwd().access(io, path, .{})) |_| true else |_| false;
        if (exists) saved.backup_path = try preserve(arena, io, path);
    }
    if (value == .string and (std.mem.eql(u8, key, "providerRoots.claude") or std.mem.eql(u8, key, "providerRoots.codex"))) {
        if (rootIsArray(loaded.root, key["providerRoots.".len..])) return error.MultipleRoots;
    }
    try setKey(arena, &loaded.root, key, value);
    const bytes = try serialize(arena, loaded.root);
    try writeAtomic(arena, io, path, bytes);
    return saved;
}

pub fn errorMessage(arena: std.mem.Allocator, err: SaveError, path: []const u8, key: []const u8) []const u8 {
    return switch (err) {
        error.BackupFailed => std.fmt.allocPrint(arena, "Obelisk could not back up {s} before replacing it, so it was left unchanged and the setting was not saved.", .{path}) catch "Settings were not saved.",
        error.MultipleRoots => std.fmt.allocPrint(arena, "Multiple roots are configured in settings.json; edit settings.json to update or remove them ({s})", .{key}) catch "Multiple roots are configured in settings.json.",
        error.WriteFailed => std.fmt.allocPrint(arena, "Could not write {s}; the setting was not saved.", .{path}) catch "Settings were not saved.",
        error.OutOfMemory => "Out of memory; the setting was not saved.",
    };
}

fn parseObject(arena: std.mem.Allocator, text: []const u8) !ObjectMap {
    const v = try std.json.parseFromSliceLeaky(Value, arena, text, .{});
    return v.object;
}

test "setKey keeps unknown keys and prunes empty provider roots" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try parseObject(arena,
        \\{"editorScheme":"zed","extra":{"a":[1,2]},"providerRoots":{"codex":"/c"}}
    );
    try setKey(arena, &root, "providerRoots.claude", .{ .string = "/x" });
    try std.testing.expectEqualStrings("/x", root.get("providerRoots").?.object.get("claude").?.string);
    try std.testing.expectEqualStrings("/c", root.get("providerRoots").?.object.get("codex").?.string);
    try setKey(arena, &root, "providerRoots.claude", .null);
    try setKey(arena, &root, "providerRoots.codex", .null);
    try std.testing.expect(root.get("providerRoots") == null);
    try std.testing.expectEqualStrings("zed", root.get("editorScheme").?.string);
    try std.testing.expect(root.get("extra").? == .object);
}

test "setKey handles plain keys, null deletion, copilot defaults and editions" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var root = try parseObject(arena,
        \\{"copilotDir":"/old","providerRoots":{"copilot":"/v"},"recapDir":"/r"}
    );
    try setKey(arena, &root, "providerRoots.copilot", .null);
    try std.testing.expect(root.get("copilotDir") == null);
    try std.testing.expect(root.get("providerRoots") == null);
    try setKey(arena, &root, "recapDir", .null);
    try std.testing.expect(root.get("recapDir") == null);
    try setKey(arena, &root, "autoRefresh", .{ .bool = false });
    try std.testing.expect(!root.get("autoRefresh").?.bool);
    try setKey(arena, &root, "copilotEditions.stable", .{ .bool = false });
    try std.testing.expect(!root.get("copilotEditions").?.object.get("stable").?.bool);
    try setKey(arena, &root, "copilotEditions.stable", .{ .bool = true });
    try std.testing.expect(root.get("copilotEditions") == null);
}

test "save writes atomically, keeps unknown keys and leaves no temp file" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "settings.json", .data = "{\"keep\":[1,{\"deep\":true}]}" });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const path = try std.fs.path.join(arena, &.{ dir, "settings.json" });
    const saved = try save(arena, io, path, "editorScheme", .{ .string = "cursor" });
    try std.testing.expect(saved.backup_path == null);
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4096));
    const back = try parseObject(arena, text);
    try std.testing.expectEqualStrings("cursor", back.get("editorScheme").?.string);
    try std.testing.expect(back.get("keep").?.array.items.len == 2);
    var it = tmp.dir.iterate();
    var count: usize = 0;
    while (try it.next(io)) |_| count += 1;
    try std.testing.expectEqual(@as(usize, 1), count);
}

test "save moves a rejected file aside before replacing it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "settings.json", .data = "[1,2" });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const path = try std.fs.path.join(arena, &.{ dir, "settings.json" });
    const saved = try save(arena, io, path, "autoRefresh", .{ .bool = false });
    const backup = saved.backup_path orelse return error.TestUnexpectedResult;
    const old = try std.Io.Dir.cwd().readFileAlloc(io, backup, arena, .limited(64));
    try std.testing.expectEqualStrings("[1,2", old);
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4096));
    try std.testing.expect(std.mem.indexOf(u8, text, "autoRefresh") != null);
}

test "save refuses to overwrite a multi-root array with a single path" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "settings.json", .data = "{\"providerRoots\":{\"claude\":[\"/a\",\"/b\"]}}" });
    const dir = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const path = try std.fs.path.join(arena, &.{ dir, "settings.json" });
    try std.testing.expectError(error.MultipleRoots, save(arena, io, path, "providerRoots.claude", .{ .string = "/z" }));
    const text = try std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(4096));
    try std.testing.expect(std.mem.indexOf(u8, text, "\"/b\"") != null);
}
