// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Obelisk storage layout and path resolution (`custom`, `legacy`, `xdg`),
//! plus Spotlight exclusion sentinel (`.metadata_never_index`) management.
//! Matches `packages/core/src/paths.ts` (`resolveObeliskPaths`) 100%.

const builtin = @import("builtin");
const std = @import("std");
const types = @import("types.zig");

pub const metadata_never_index_name = ".metadata_never_index";
pub const max_fs_path = 4096;

pub const PathStat = struct {
    mode: u32,
    size: u64,

    pub fn isDir(self: PathStat) bool {
        return (self.mode & std.c.S.IFMT) == std.c.S.IFDIR;
    }

    pub fn isRegularFile(self: PathStat) bool {
        return (self.mode & std.c.S.IFMT) == std.c.S.IFREG;
    }
};

pub const PathLookup = struct {
    ctx: ?*const anyopaque = null,
    getenv_fn: *const fn (ctx: ?*const anyopaque, key: []const u8) ?[]const u8,
    exists_fn: *const fn (ctx: ?*const anyopaque, path: []const u8) bool,
};

pub const ResolveError = error{
    OutOfMemory,
    InvalidObeliskHome,
    MissingHomeDir,
};

pub const MetadataSentinelError = error{
    InvalidPath,
    MakeDirFailed,
    CreateFileFailed,
};

fn isAllWhitespace(value: []const u8) bool {
    return std.mem.trim(u8, value, " \t\r\n").len == 0;
}

/// Cross-platform POSIX stat wrapper using `std.c.statx` on Linux and `std.c.stat`
/// on macOS/BSD so `struct stat` ABI differences never arise.
pub fn statPathZ(z_path: [*:0]const u8) ?PathStat {
    if (builtin.os.tag == .linux) {
        var stx = std.mem.zeroes(std.os.linux.Statx);
        const mask: std.os.linux.STATX = .{ .TYPE = true, .MODE = true, .SIZE = true };
        if (std.c.statx(std.c.AT.FDCWD, z_path, 0, mask, &stx) != 0) return null;
        return .{
            .mode = stx.mode,
            .size = stx.size,
        };
    } else {
        var st = std.mem.zeroes(std.c.Stat);
        if (std.c.stat(z_path, &st) != 0) return null;
        return .{
            .mode = @intCast(st.mode),
            .size = if (st.size > 0) @intCast(st.size) else 0,
        };
    }
}

pub fn statPath(path: []const u8) ?PathStat {
    var buf: [max_fs_path + 1]u8 = undefined;
    const z = toStackZ(&buf, path) orelse return null;
    return statPathZ(z.ptr);
}

/// Expands `"~"` -> `home_dir`, `"~/..."` or `"~\..."` -> `join(home_dir, rest)`.
/// Preserves non-tilde strings and any trailing whitespace verbatim, matching `paths.ts`.
fn expandTildeAlloc(gpa: std.mem.Allocator, value: []const u8, home_dir: []const u8) std.mem.Allocator.Error![]u8 {
    if (std.mem.eql(u8, value, "~")) {
        return gpa.dupe(u8, home_dir);
    }
    if (std.mem.startsWith(u8, value, "~/") or std.mem.startsWith(u8, value, "~\\")) {
        const rest = value[2..];
        if (rest.len == 0) return gpa.dupe(u8, home_dir);
        return std.fs.path.join(gpa, &.{ home_dir, rest });
    }
    return gpa.dupe(u8, value);
}

fn resolveAbsoluteEnvPath(
    gpa: std.mem.Allocator,
    raw_opt: ?[]const u8,
    home_dir: []const u8,
    comptime is_obelisk_home: bool,
) ResolveError!?[]u8 {
    const raw = raw_opt orelse return null;
    if (isAllWhitespace(raw)) return null;

    if (is_obelisk_home) {
        const expanded = try expandTildeAlloc(gpa, raw, home_dir);
        defer gpa.free(expanded);

        if (!std.fs.path.isAbsolute(expanded)) {
            return error.InvalidObeliskHome;
        }
        return try std.fs.path.resolveAlloc(gpa, &.{expanded});
    } else {
        if (!std.fs.path.isAbsolute(raw)) {
            return null;
        }
        return try std.fs.path.resolveAlloc(gpa, &.{raw});
    }
}

/// Resolves all Obelisk configuration, database, lock, recap, legacy, and Spotlight
/// sentinel paths with the exact precedence of `packages/core/src/paths.ts`:
///   1. `OBELISK_HOME` (expands leading `~`; relative path -> `error.InvalidObeliskHome`)
///   2. Existing `~/.obelisk` directory (`layout = .legacy`, wins BEFORE `OBELISK_USE_XDG == "1"`)
///   3. `OBELISK_USE_XDG == "1"` (`layout = .xdg`, using absolute `XDG_CONFIG_HOME` / `XDG_DATA_HOME` without `~` expansion, or `~/.config` / `~/.local/share` fallbacks + `/obelisk`)
///   4. Legacy default `~/.obelisk` (`layout = .legacy`)
///
/// Every slice in `types.ObeliskPaths` is independently allocated on `gpa` so
/// `ObeliskPaths.deinit(gpa)` frees all fields without aliasing or double-free.
pub fn resolvePathsCustom(
    gpa: std.mem.Allocator,
    home_override: ?[]const u8,
    lookup: PathLookup,
) ResolveError!types.ObeliskPaths {
    const home_raw: []const u8 = blk: {
        if (home_override) |ho| {
            if (!isAllWhitespace(ho)) break :blk ho;
        }
        const env_home = lookup.getenv_fn(lookup.ctx, "HOME") orelse return error.MissingHomeDir;
        const trimmed = std.mem.trim(u8, env_home, " \t\r\n");
        if (trimmed.len == 0) return error.MissingHomeDir;
        break :blk trimmed;
    };

    const home = try std.fs.path.resolveAlloc(gpa, &.{home_raw});
    defer gpa.free(home);

    const legacy_dir = try std.fs.path.join(gpa, &.{ home, ".obelisk" });
    errdefer gpa.free(legacy_dir);

    const legacy_db_path = try std.fs.path.join(gpa, &.{ home, ".claude", "obelisk.sqlite" });
    errdefer gpa.free(legacy_db_path);

    const configured_home = try resolveAbsoluteEnvPath(
        gpa,
        lookup.getenv_fn(lookup.ctx, "OBELISK_HOME"),
        home,
        true,
    );
    defer if (configured_home) |ch| gpa.free(ch);

    var layout: types.StorageLayout = .legacy;
    var config_dir: []u8 = undefined;
    var data_dir: []u8 = undefined;

    if (configured_home) |ch| {
        layout = .custom;
        config_dir = try gpa.dupe(u8, ch);
        errdefer gpa.free(config_dir);
        data_dir = try gpa.dupe(u8, ch);
    } else if (lookup.exists_fn(lookup.ctx, legacy_dir)) {
        layout = .legacy;
        config_dir = try gpa.dupe(u8, legacy_dir);
        errdefer gpa.free(config_dir);
        data_dir = try gpa.dupe(u8, legacy_dir);
    } else if (blk: {
        const flag = lookup.getenv_fn(lookup.ctx, "OBELISK_USE_XDG") orelse break :blk false;
        break :blk std.mem.eql(u8, flag, "1");
    }) {
        layout = .xdg;

        const xdg_cfg_base = (try resolveAbsoluteEnvPath(
            gpa,
            lookup.getenv_fn(lookup.ctx, "XDG_CONFIG_HOME"),
            home,
            false,
        )) orelse try std.fs.path.join(gpa, &.{ home, ".config" });
        defer gpa.free(xdg_cfg_base);

        config_dir = try std.fs.path.join(gpa, &.{ xdg_cfg_base, "obelisk" });
        errdefer gpa.free(config_dir);

        const xdg_data_base = (try resolveAbsoluteEnvPath(
            gpa,
            lookup.getenv_fn(lookup.ctx, "XDG_DATA_HOME"),
            home,
            false,
        )) orelse try std.fs.path.join(gpa, &.{ home, ".local", "share" });
        defer gpa.free(xdg_data_base);

        data_dir = try std.fs.path.join(gpa, &.{ xdg_data_base, "obelisk" });
    } else {
        layout = .legacy;
        config_dir = try gpa.dupe(u8, legacy_dir);
        errdefer gpa.free(config_dir);
        data_dir = try gpa.dupe(u8, legacy_dir);
    }
    errdefer gpa.free(config_dir);
    errdefer gpa.free(data_dir);

    const settings_path = try std.fs.path.join(gpa, &.{ config_dir, "settings.json" });
    errdefer gpa.free(settings_path);

    const db_path = try std.fs.path.join(gpa, &.{ data_dir, "obelisk.sqlite" });
    errdefer gpa.free(db_path);

    const writer_lock_path = try std.fs.path.join(gpa, &.{ data_dir, "writer.lock.sqlite" });
    errdefer gpa.free(writer_lock_path);

    const recap_dir = try std.fs.path.join(gpa, &.{ data_dir, "recap" });
    errdefer gpa.free(recap_dir);

    const metadata_never_index_path = try std.fs.path.join(gpa, &.{ data_dir, metadata_never_index_name });
    errdefer gpa.free(metadata_never_index_path);

    return .{
        .layout = layout,
        .config_dir = config_dir,
        .data_dir = data_dir,
        .settings_path = settings_path,
        .db_path = db_path,
        .writer_lock_path = writer_lock_path,
        .recap_dir = recap_dir,
        .legacy_dir = legacy_dir,
        .legacy_db_path = legacy_db_path,
        .metadata_never_index_path = metadata_never_index_path,
    };
}

pub fn toStackZ(buf: *[max_fs_path + 1]u8, slice: []const u8) ?[:0]const u8 {
    if (slice.len == 0 or slice.len > max_fs_path) return null;
    if (std.mem.indexOfScalar(u8, slice, 0) != null) return null;
    @memcpy(buf[0..slice.len], slice);
    buf[slice.len] = 0;
    return buf[0..slice.len :0];
}

pub fn systemExists(_: ?*const anyopaque, path: []const u8) bool {
    var buf: [max_fs_path + 1]u8 = undefined;
    const z = toStackZ(&buf, path) orelse return false;
    return std.c.access(z.ptr, std.c.F_OK) == 0;
}

fn systemGetenv(_: ?*const anyopaque, key: []const u8) ?[]const u8 {
    var buf: [256]u8 = undefined;
    if (key.len == 0 or key.len >= buf.len) return null;
    if (std.mem.indexOfScalar(u8, key, 0) != null) return null;
    @memcpy(buf[0..key.len], key);
    buf[key.len] = 0;
    const raw = std.c.getenv(@ptrCast(&buf)) orelse return null;
    return std.mem.span(raw);
}

fn envMapGetenv(ctx: ?*const anyopaque, key: []const u8) ?[]const u8 {
    const map: *const std.process.Environ.Map = @ptrCast(@alignCast(ctx.?));
    return map.get(key);
}

pub fn resolvePathsFromEnvMap(
    gpa: std.mem.Allocator,
    env_map: *const std.process.Environ.Map,
) ResolveError!types.ObeliskPaths {
    return resolvePathsCustom(gpa, null, .{
        .ctx = env_map,
        .getenv_fn = envMapGetenv,
        .exists_fn = systemExists,
    });
}

pub fn resolvePathsSystem(gpa: std.mem.Allocator) ResolveError!types.ObeliskPaths {
    var fallback_home: ?[]const u8 = null;
    if (systemGetenv(null, "HOME")) |h| {
        if (isAllWhitespace(h)) fallback_home = passwdHomeDir();
    } else {
        fallback_home = passwdHomeDir();
    }
    return resolvePathsCustom(gpa, fallback_home, .{
        .ctx = null,
        .getenv_fn = systemGetenv,
        .exists_fn = systemExists,
    });
}

fn passwdHomeDir() ?[]const u8 {
    const pw = std.c.getpwuid(std.c.getuid()) orelse return null;
    const dir_ptr = pw.dir orelse return null;
    const span = std.mem.span(dir_ptr);
    if (isAllWhitespace(span)) return null;
    return span;
}

fn formatSentinelPathZ(buf: *[max_fs_path + 1]u8, data_dir: []const u8) ?[:0]const u8 {
    if (data_dir.len == 0) return null;
    if (std.mem.indexOfScalar(u8, data_dir, 0) != null) return null;
    var trimmed = data_dir;
    while (trimmed.len > 1 and trimmed[trimmed.len - 1] == '/') {
        trimmed = trimmed[0 .. trimmed.len - 1];
    }
    const sep: []const u8 = if (std.mem.eql(u8, trimmed, "/")) "" else "/";
    return std.mem.printSentinel(buf, "{s}{s}{s}", .{ trimmed, sep, metadata_never_index_name }, 0) catch null;
}

fn isDirectoryZ(z_path: [*:0]const u8) bool {
    const st = statPathZ(z_path) orelse return false;
    return st.isDir();
}

pub fn hasMetadataNeverIndex(data_dir: []const u8) bool {
    var buf: [max_fs_path + 1]u8 = undefined;
    const sentinel_z = formatSentinelPathZ(&buf, data_dir) orelse return false;
    return std.c.access(sentinel_z.ptr, std.c.F_OK) == 0;
}

/// Ensures `data_dir` exists (creating missing parent directories recursively
/// with mode `0o755`) and creates `<data_dir>/.metadata_never_index` if missing.
pub fn ensureMetadataNeverIndex(data_dir: []const u8) MetadataSentinelError!void {
    if (data_dir.len == 0 or data_dir.len > max_fs_path) return error.InvalidPath;
    if (std.mem.indexOfScalar(u8, data_dir, 0) != null) return error.InvalidPath;

    var dir_buf: [max_fs_path + 1]u8 = undefined;
    var trimmed = data_dir;
    while (trimmed.len > 1 and trimmed[trimmed.len - 1] == '/') {
        trimmed = trimmed[0 .. trimmed.len - 1];
    }
    @memcpy(dir_buf[0..trimmed.len], trimmed);
    dir_buf[trimmed.len] = 0;

    if (!isDirectoryZ(@ptrCast(&dir_buf))) {
        var i: usize = if (dir_buf[0] == '/') 1 else 0;
        while (i < trimmed.len) : (i += 1) {
            if (dir_buf[i] == '/') {
                dir_buf[i] = 0;
                const prefix_ptr: [*:0]const u8 = @ptrCast(&dir_buf);
                if (!isDirectoryZ(prefix_ptr)) {
                    if (std.c.mkdir(prefix_ptr, 0o755) != 0 and !isDirectoryZ(prefix_ptr)) {
                        return error.MakeDirFailed;
                    }
                }
                dir_buf[i] = '/';
            }
        }
        const full_ptr: [*:0]const u8 = @ptrCast(&dir_buf);
        if (!isDirectoryZ(full_ptr)) {
            if (std.c.mkdir(full_ptr, 0o755) != 0 and !isDirectoryZ(full_ptr)) {
                return error.MakeDirFailed;
            }
        }
    }

    var sentinel_buf: [max_fs_path + 1]u8 = undefined;
    const sentinel_z = formatSentinelPathZ(&sentinel_buf, trimmed) orelse return error.InvalidPath;
    if (std.c.access(sentinel_z.ptr, std.c.F_OK) != 0) {
        const fp = std.c.fopen(sentinel_z.ptr, "ab") orelse {
            if (std.c.access(sentinel_z.ptr, std.c.F_OK) == 0) return;
            return error.CreateFileFailed;
        };
        _ = std.c.fclose(fp);
    }
}

// ---------------------------------------------------------------------------
// Internal Unit Tests
// ---------------------------------------------------------------------------

const MockLookup = struct {
    vars: []const [2][]const u8 = &.{},
    existing: []const []const u8 = &.{},

    fn lookup(self: *const MockLookup) PathLookup {
        return .{
            .ctx = self,
            .getenv_fn = getenv,
            .exists_fn = exists,
        };
    }

    fn getenv(ctx: ?*const anyopaque, key: []const u8) ?[]const u8 {
        const self: *const MockLookup = @ptrCast(@alignCast(ctx.?));
        for (self.vars) |kv| {
            if (std.mem.eql(u8, kv[0], key)) return kv[1];
        }
        return null;
    }

    fn exists(ctx: ?*const anyopaque, path: []const u8) bool {
        const self: *const MockLookup = @ptrCast(@alignCast(ctx.?));
        for (self.existing) |p| {
            if (std.mem.eql(u8, p, path)) return true;
        }
        return false;
    }
};

test "OBELISK_HOME has highest precedence and expands leading tilde" {
    const gpa = std.testing.allocator;
    const mock: MockLookup = .{
        .vars = &.{
            .{ "OBELISK_HOME", "~/portable/obelisk" },
            .{ "OBELISK_USE_XDG", "1" },
            .{ "XDG_CONFIG_HOME", "/xdg/config" },
            .{ "XDG_DATA_HOME", "/xdg/data" },
        },
        .existing = &.{"/home/probe/.obelisk"},
    };
    const p = try resolvePathsCustom(gpa, "/home/probe", mock.lookup());
    defer p.deinit(gpa);

    try std.testing.expectEqual(types.StorageLayout.custom, p.layout);
    try std.testing.expectEqualStrings("/home/probe/portable/obelisk", p.config_dir);
    try std.testing.expectEqualStrings("/home/probe/portable/obelisk", p.data_dir);
    try std.testing.expect(p.config_dir.ptr != p.data_dir.ptr);
    try std.testing.expectEqualStrings("/home/probe/portable/obelisk/settings.json", p.settings_path);
    try std.testing.expectEqualStrings("/home/probe/portable/obelisk/obelisk.sqlite", p.db_path);
    try std.testing.expectEqualStrings("/home/probe/portable/obelisk/writer.lock.sqlite", p.writer_lock_path);
    try std.testing.expectEqualStrings("/home/probe/portable/obelisk/recap", p.recap_dir);
    try std.testing.expectEqualStrings("/home/probe/.obelisk", p.legacy_dir);
    try std.testing.expectEqualStrings("/home/probe/.claude/obelisk.sqlite", p.legacy_db_path);
    try std.testing.expectEqualStrings("/home/probe/portable/obelisk/.metadata_never_index", p.metadata_never_index_path);
}

test "OBELISK_HOME bare tilde and relative path validation" {
    const gpa = std.testing.allocator;

    const bare_tilde: MockLookup = .{
        .vars = &.{.{ "OBELISK_HOME", "~" }},
    };
    const p = try resolvePathsCustom(gpa, "/Users/alice", bare_tilde.lookup());
    defer p.deinit(gpa);
    try std.testing.expectEqual(types.StorageLayout.custom, p.layout);
    try std.testing.expectEqualStrings("/Users/alice", p.data_dir);

    const rel_mock: MockLookup = .{
        .vars = &.{.{ "OBELISK_HOME", "portable/obelisk" }},
    };
    try std.testing.expectError(
        error.InvalidObeliskHome,
        resolvePathsCustom(gpa, "/home/probe", rel_mock.lookup()),
    );

    const tilde_user_mock: MockLookup = .{
        .vars = &.{.{ "OBELISK_HOME", "~bob/obelisk" }},
    };
    try std.testing.expectError(
        error.InvalidObeliskHome,
        resolvePathsCustom(gpa, "/home/probe", tilde_user_mock.lookup()),
    );
}

test "existing legacy directory wins over opt-in XDG paths" {
    const gpa = std.testing.allocator;
    const mock: MockLookup = .{
        .vars = &.{
            .{ "OBELISK_USE_XDG", "1" },
            .{ "XDG_CONFIG_HOME", "/xdg/config" },
            .{ "XDG_DATA_HOME", "/xdg/data" },
        },
        .existing = &.{"/home/probe/.obelisk"},
    };
    const p = try resolvePathsCustom(gpa, "/home/probe", mock.lookup());
    defer p.deinit(gpa);

    try std.testing.expectEqual(types.StorageLayout.legacy, p.layout);
    try std.testing.expectEqualStrings("/home/probe/.obelisk", p.config_dir);
    try std.testing.expectEqualStrings("/home/probe/.obelisk", p.data_dir);
    try std.testing.expect(p.config_dir.ptr != p.data_dir.ptr);
    try std.testing.expect(p.config_dir.ptr != p.legacy_dir.ptr);
}

test "OBELISK_USE_XDG splits settings from index data and falls back on missing or relative XDG vars" {
    const gpa = std.testing.allocator;
    const mock_explicit: MockLookup = .{
        .vars = &.{
            .{ "OBELISK_USE_XDG", "1" },
            .{ "XDG_CONFIG_HOME", "/xdg/config" },
            .{ "XDG_DATA_HOME", "/xdg/data" },
        },
    };
    const p1 = try resolvePathsCustom(gpa, "/home/probe", mock_explicit.lookup());
    defer p1.deinit(gpa);

    try std.testing.expectEqual(types.StorageLayout.xdg, p1.layout);
    try std.testing.expectEqualStrings("/xdg/config/obelisk", p1.config_dir);
    try std.testing.expectEqualStrings("/xdg/data/obelisk", p1.data_dir);
    try std.testing.expectEqualStrings("/xdg/config/obelisk/settings.json", p1.settings_path);
    try std.testing.expectEqualStrings("/xdg/data/obelisk/obelisk.sqlite", p1.db_path);
    try std.testing.expectEqualStrings("/xdg/data/obelisk/writer.lock.sqlite", p1.writer_lock_path);
    try std.testing.expectEqualStrings("/xdg/data/obelisk/recap", p1.recap_dir);

    // Relative or tilde XDG vars must NOT expand ~ and must fall back to ~/.config and ~/.local/share.
    const mock_fallback: MockLookup = .{
        .vars = &.{
            .{ "OBELISK_USE_XDG", "1" },
            .{ "XDG_CONFIG_HOME", "relative/config" },
            .{ "XDG_DATA_HOME", "~/not-expanded" },
        },
    };
    const p2 = try resolvePathsCustom(gpa, "/home/probe", mock_fallback.lookup());
    defer p2.deinit(gpa);

    try std.testing.expectEqual(types.StorageLayout.xdg, p2.layout);
    try std.testing.expectEqualStrings("/home/probe/.config/obelisk", p2.config_dir);
    try std.testing.expectEqualStrings("/home/probe/.local/share/obelisk", p2.data_dir);

    // Other OBELISK_USE_XDG values keep legacy default.
    const mock_non_one: MockLookup = .{
        .vars = &.{.{ "OBELISK_USE_XDG", "true" }},
    };
    const p3 = try resolvePathsCustom(gpa, "/home/probe", mock_non_one.lookup());
    defer p3.deinit(gpa);
    try std.testing.expectEqual(types.StorageLayout.legacy, p3.layout);
    try std.testing.expectEqualStrings("/home/probe/.obelisk", p3.data_dir);
}

test "storage environment paths preserve whitespace in actual directory names and check missing HOME" {
    const gpa = std.testing.allocator;

    const mock_ws: MockLookup = .{
        .vars = &.{.{ "OBELISK_HOME", "/portable/obelisk " }},
    };
    const p1 = try resolvePathsCustom(gpa, "/home/probe", mock_ws.lookup());
    defer p1.deinit(gpa);
    try std.testing.expectEqualStrings("/portable/obelisk ", p1.data_dir);

    const mock_xdg_ws: MockLookup = .{
        .vars = &.{
            .{ "OBELISK_USE_XDG", "1" },
            .{ "XDG_CONFIG_HOME", "/xdg/config " },
            .{ "XDG_DATA_HOME", "/xdg/data " },
        },
    };
    const p2 = try resolvePathsCustom(gpa, "/home/probe", mock_xdg_ws.lookup());
    defer p2.deinit(gpa);
    try std.testing.expectEqualStrings("/xdg/config /obelisk", p2.config_dir);
    try std.testing.expectEqualStrings("/xdg/data /obelisk", p2.data_dir);

    const mock_no_home: MockLookup = .{
        .vars = &.{.{ "HOME", "   " }},
    };
    try std.testing.expectError(
        error.MissingHomeDir,
        resolvePathsCustom(gpa, null, mock_no_home.lookup()),
    );
}

test "resolvePathsFromEnvMap, resolvePathsSystem, and ensureMetadataNeverIndex" {
    const gpa = std.testing.allocator;

    var env_map = std.process.Environ.Map.init(gpa);
    defer env_map.deinit();
    try env_map.put("HOME", "/home/envmap-user");
    try env_map.put("OBELISK_HOME", "~/custom-obelisk");

    const resolved = try resolvePathsFromEnvMap(gpa, &env_map);
    defer resolved.deinit(gpa);
    try std.testing.expectEqual(types.StorageLayout.custom, resolved.layout);
    try std.testing.expectEqualStrings("/home/envmap-user/custom-obelisk", resolved.data_dir);

    const sys_paths = try resolvePathsSystem(gpa);
    defer sys_paths.deinit(gpa);
    try std.testing.expect(sys_paths.db_path.len > 0);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var root_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const root_len = try tmp.dir.realPath(std.testing.io, &root_buf);
    const root_path = root_buf[0..root_len];

    const nested_dir = try std.fs.path.join(gpa, &.{ root_path, "nested", "data" });
    defer gpa.free(nested_dir);

    try std.testing.expect(!hasMetadataNeverIndex(nested_dir));
    try ensureMetadataNeverIndex(nested_dir);
    try std.testing.expect(hasMetadataNeverIndex(nested_dir));
    // Calling a second time is idempotent.
    try ensureMetadataNeverIndex(nested_dir);
    try std.testing.expect(hasMetadataNeverIndex(nested_dir));
}
