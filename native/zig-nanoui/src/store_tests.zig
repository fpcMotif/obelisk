// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Requirement-named headless unit and SQLite WAL fixture contract tests for
//! Obelisk Stage 1 (`store` module: `paths.zig`, `store.zig`, `types.zig`).
//! Deliberately has zero `nanoui` dependency to verify strict storage/UI decoupling.

const std = @import("std");
const store = @import("store");
const types = store.types;
const paths = store.paths;
const Store = store.Store;
const fixture_sql = @import("fixture_sql.zig");

fn callBuildSafeFtsQuery(
    arena: std.mem.Allocator,
    raw_query: []const u8,
    join_or: bool,
) ![]const u8 {
    if (@hasDecl(Store, "buildSafeFtsQuery")) {
        return Store.buildSafeFtsQuery(arena, raw_query, join_or);
    }
    return store.buildSafeFtsQuery(arena, raw_query, join_or);
}

fn callExtractToolPresentation(
    arena: std.mem.Allocator,
    tool_name: []const u8,
    col_file_path: ?[]const u8,
    input_json: []const u8,
) @TypeOf(if (@hasDecl(store, "extractToolPresentation"))
    store.extractToolPresentation(arena, tool_name, col_file_path, input_json)
else
    Store.extractToolPresentation(arena, tool_name, col_file_path, input_json)) {
    if (@hasDecl(store, "extractToolPresentation")) {
        return store.extractToolPresentation(arena, tool_name, col_file_path, input_json);
    }
    return Store.extractToolPresentation(arena, tool_name, col_file_path, input_json);
}

const MockEnvEntry = struct {
    key: []const u8,
    value: []const u8,
};

const MockPathEnv = struct {
    vars: []const MockEnvEntry = &.{},
    existing_paths: []const []const u8 = &.{},

    fn lookup(self: *const MockPathEnv) paths.PathLookup {
        return .{
            .ctx = self,
            .getenv_fn = getenvFn,
            .exists_fn = existsFn,
        };
    }

    fn getenvFn(ctx: ?*const anyopaque, key: []const u8) ?[]const u8 {
        const self: *const MockPathEnv = @ptrCast(@alignCast(ctx.?));
        for (self.vars) |entry| {
            if (std.mem.eql(u8, entry.key, key)) return entry.value;
        }
        return null;
    }

    fn existsFn(ctx: ?*const anyopaque, path: []const u8) bool {
        const self: *const MockPathEnv = @ptrCast(@alignCast(ctx.?));
        for (self.existing_paths) |existing| {
            if (std.mem.eql(u8, existing, path)) return true;
        }
        return false;
    }
};

fn findSource(sources: []const types.SourceSummary, name: []const u8) ?types.SourceSummary {
    for (sources) |s| {
        if (std.mem.eql(u8, s.source, name)) return s;
    }
    return null;
}

fn findProject(projects: []const types.ProjectSummary, name: []const u8) ?types.ProjectSummary {
    for (projects) |p| {
        if (std.mem.eql(u8, p.project, name)) return p;
    }
    return null;
}

fn findMemory(memories: []const types.MemoryRecord, id: []const u8) ?types.MemoryRecord {
    for (memories) |m| {
        if (std.mem.eql(u8, m.id, id)) return m;
    }
    return null;
}

test "fixture_sql builder self-test suite passes" {
    std.testing.refAllDecls(fixture_sql);
}

// ============================================================================
// 1. Path Resolution Parity with `packages/core/src/paths.ts`
// ============================================================================

test "paths: defaults to legacy ~/.obelisk layout when no environment overrides are set" {
    const gpa = std.testing.allocator;
    const mock = MockPathEnv{
        .vars = &.{
            .{ .key = "HOME", .value = "/Users/alice" },
        },
    };

    var resolved = try paths.resolvePathsCustom(gpa, null, mock.lookup());
    defer resolved.deinit(gpa);

    try std.testing.expectEqual(types.StorageLayout.legacy, resolved.layout);
    try std.testing.expectEqualStrings("legacy", resolved.layout.label());
    try std.testing.expectEqualStrings("/Users/alice/.obelisk", resolved.config_dir);
    try std.testing.expectEqualStrings("/Users/alice/.obelisk", resolved.data_dir);
    try std.testing.expectEqualStrings("/Users/alice/.obelisk/settings.json", resolved.settings_path);
    try std.testing.expectEqualStrings("/Users/alice/.obelisk/obelisk.sqlite", resolved.db_path);
    try std.testing.expectEqualStrings("/Users/alice/.obelisk/writer.lock.sqlite", resolved.writer_lock_path);
    try std.testing.expectEqualStrings("/Users/alice/.obelisk/recap", resolved.recap_dir);
    try std.testing.expectEqualStrings("/Users/alice/.obelisk", resolved.legacy_dir);
    try std.testing.expectEqualStrings("/Users/alice/.claude/obelisk.sqlite", resolved.legacy_db_path);
    try std.testing.expectEqualStrings("/Users/alice/.obelisk/.metadata_never_index", resolved.metadata_never_index_path);
}

test "paths: OBELISK_HOME selects custom layout for absolute paths and tilde expansion" {
    const gpa = std.testing.allocator;

    // 1. Absolute OBELISK_HOME with parent traversal normalizes cleanly and overrides existing ~/.obelisk + XDG.
    {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "HOME", .value = "/Users/alice" },
                .{ .key = "OBELISK_HOME", .value = "/Volumes/FastSSD/obelisk/../obelisk-vault" },
                .{ .key = "OBELISK_USE_XDG", .value = "1" },
            },
            .existing_paths = &.{"/Users/alice/.obelisk"},
        };
        var resolved = try paths.resolvePathsCustom(gpa, null, mock.lookup());
        defer resolved.deinit(gpa);

        try std.testing.expectEqual(types.StorageLayout.custom, resolved.layout);
        try std.testing.expectEqualStrings("/Volumes/FastSSD/obelisk-vault", resolved.config_dir);
        try std.testing.expectEqualStrings("/Volumes/FastSSD/obelisk-vault", resolved.data_dir);
        try std.testing.expectEqualStrings("/Volumes/FastSSD/obelisk-vault/settings.json", resolved.settings_path);
        try std.testing.expectEqualStrings("/Volumes/FastSSD/obelisk-vault/obelisk.sqlite", resolved.db_path);
        try std.testing.expectEqualStrings("/Users/alice/.obelisk", resolved.legacy_dir);
        try std.testing.expectEqualStrings("/Users/alice/.claude/obelisk.sqlite", resolved.legacy_db_path);
    }

    // 2. Leading `~/custom-obelisk` expands against resolved home directory.
    {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "OBELISK_HOME", .value = "~/custom-obelisk" },
            },
        };
        var resolved = try paths.resolvePathsCustom(gpa, "/Users/bob", mock.lookup());
        defer resolved.deinit(gpa);

        try std.testing.expectEqual(types.StorageLayout.custom, resolved.layout);
        try std.testing.expectEqualStrings("/Users/bob/custom-obelisk", resolved.config_dir);
        try std.testing.expectEqualStrings("/Users/bob/custom-obelisk", resolved.data_dir);
        try std.testing.expectEqualStrings("/Users/bob/custom-obelisk/obelisk.sqlite", resolved.db_path);
    }

    // 3. Bare `~` expands directly to home directory.
    {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "OBELISK_HOME", .value = "~" },
            },
        };
        var resolved = try paths.resolvePathsCustom(gpa, "/Users/bob", mock.lookup());
        defer resolved.deinit(gpa);

        try std.testing.expectEqual(types.StorageLayout.custom, resolved.layout);
        try std.testing.expectEqualStrings("/Users/bob", resolved.data_dir);
    }

    // 4. Whitespace-only OBELISK_HOME is ignored like an unset variable.
    {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "OBELISK_HOME", .value = "   \t  " },
            },
        };
        var resolved = try paths.resolvePathsCustom(gpa, "/Users/bob", mock.lookup());
        defer resolved.deinit(gpa);

        try std.testing.expectEqual(types.StorageLayout.legacy, resolved.layout);
        try std.testing.expectEqualStrings("/Users/bob/.obelisk", resolved.data_dir);
    }
}

test "paths: relative OBELISK_HOME fails with InvalidObeliskHome and missing HOME fails with MissingHomeDir" {
    const gpa = std.testing.allocator;

    const rel_cases = [_][]const u8{
        "relative/dir",
        "./obelisk-local",
        "~otheruser/obelisk",
    };
    for (rel_cases) |bad_home| {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "HOME", .value = "/Users/alice" },
                .{ .key = "OBELISK_HOME", .value = bad_home },
            },
        };
        try std.testing.expectError(
            error.InvalidObeliskHome,
            paths.resolvePathsCustom(gpa, null, mock.lookup()),
        );
    }

    const no_home = MockPathEnv{};
    try std.testing.expectError(
        error.MissingHomeDir,
        paths.resolvePathsCustom(gpa, null, no_home.lookup()),
    );
}

test "paths: OBELISK_USE_XDG=1 selects XDG layout when ~/.obelisk is absent and ignores relative or tilde XDG dirs" {
    const gpa = std.testing.allocator;

    // 1. Default XDG directories when XDG_CONFIG_HOME / XDG_DATA_HOME are unset.
    {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "HOME", .value = "/Users/alice" },
                .{ .key = "OBELISK_USE_XDG", .value = "1" },
            },
        };
        var resolved = try paths.resolvePathsCustom(gpa, null, mock.lookup());
        defer resolved.deinit(gpa);

        try std.testing.expectEqual(types.StorageLayout.xdg, resolved.layout);
        try std.testing.expectEqualStrings("/Users/alice/.config/obelisk", resolved.config_dir);
        try std.testing.expectEqualStrings("/Users/alice/.local/share/obelisk", resolved.data_dir);
        try std.testing.expectEqualStrings("/Users/alice/.config/obelisk/settings.json", resolved.settings_path);
        try std.testing.expectEqualStrings("/Users/alice/.local/share/obelisk/obelisk.sqlite", resolved.db_path);
        try std.testing.expectEqualStrings("/Users/alice/.local/share/obelisk/writer.lock.sqlite", resolved.writer_lock_path);
        try std.testing.expectEqualStrings("/Users/alice/.local/share/obelisk/recap", resolved.recap_dir);
        try std.testing.expectEqualStrings("/Users/alice/.local/share/obelisk/.metadata_never_index", resolved.metadata_never_index_path);
    }

    // 2. Explicit absolute XDG_CONFIG_HOME and XDG_DATA_HOME are honored.
    {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "HOME", .value = "/Users/alice" },
                .{ .key = "OBELISK_USE_XDG", .value = "1" },
                .{ .key = "XDG_CONFIG_HOME", .value = "/etc/xdg-user/alice" },
                .{ .key = "XDG_DATA_HOME", .value = "/var/lib/xdg-data/alice" },
            },
        };
        var resolved = try paths.resolvePathsCustom(gpa, null, mock.lookup());
        defer resolved.deinit(gpa);

        try std.testing.expectEqual(types.StorageLayout.xdg, resolved.layout);
        try std.testing.expectEqualStrings("/etc/xdg-user/alice/obelisk", resolved.config_dir);
        try std.testing.expectEqualStrings("/var/lib/xdg-data/alice/obelisk", resolved.data_dir);
        try std.testing.expectEqualStrings("/etc/xdg-user/alice/obelisk/settings.json", resolved.settings_path);
        try std.testing.expectEqualStrings("/var/lib/xdg-data/alice/obelisk/obelisk.sqlite", resolved.db_path);
    }

    // 3. Relative or tilde XDG_CONFIG_HOME / XDG_DATA_HOME fall back to defaults (matching `paths.ts`).
    const fallback_vals = [_][]const u8{ "relative/xdg", "~/xdg-dir", "" };
    for (fallback_vals) |invalid_xdg| {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "HOME", .value = "/Users/alice" },
                .{ .key = "OBELISK_USE_XDG", .value = "1" },
                .{ .key = "XDG_CONFIG_HOME", .value = invalid_xdg },
                .{ .key = "XDG_DATA_HOME", .value = invalid_xdg },
            },
        };
        var resolved = try paths.resolvePathsCustom(gpa, null, mock.lookup());
        defer resolved.deinit(gpa);

        try std.testing.expectEqual(types.StorageLayout.xdg, resolved.layout);
        try std.testing.expectEqualStrings("/Users/alice/.config/obelisk", resolved.config_dir);
        try std.testing.expectEqualStrings("/Users/alice/.local/share/obelisk", resolved.data_dir);
    }
}

test "paths: existing ~/.obelisk takes precedence over OBELISK_USE_XDG=1 matching paths.ts:74" {
    const gpa = std.testing.allocator;

    // 1. Via custom PathLookup
    {
        const mock = MockPathEnv{
            .vars = &.{
                .{ .key = "HOME", .value = "/Users/alice" },
                .{ .key = "OBELISK_USE_XDG", .value = "1" },
                .{ .key = "XDG_CONFIG_HOME", .value = "/custom/config" },
                .{ .key = "XDG_DATA_HOME", .value = "/custom/data" },
            },
            .existing_paths = &.{"/Users/alice/.obelisk"},
        };
        var resolved = try paths.resolvePathsCustom(gpa, null, mock.lookup());
        defer resolved.deinit(gpa);

        try std.testing.expectEqual(types.StorageLayout.legacy, resolved.layout);
        try std.testing.expectEqualStrings("/Users/alice/.obelisk/obelisk.sqlite", resolved.db_path);
    }

    // 2. Via real filesystem + `resolvePathsFromEnvMap` inside `std.testing.tmpDir`
    {
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();

        const home_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
        defer gpa.free(home_abs);

        var env_map = std.process.Environ.Map.init(gpa);
        defer env_map.deinit();
        try env_map.put("HOME", home_abs);
        try env_map.put("OBELISK_USE_XDG", "1");

        // Before `~/.obelisk` exists on disk, `OBELISK_USE_XDG=1` selects `.xdg`.
        {
            var before = try paths.resolvePathsFromEnvMap(gpa, &env_map);
            defer before.deinit(gpa);
            try std.testing.expectEqual(types.StorageLayout.xdg, before.layout);
        }

        // Once `~/.obelisk` exists on disk, `OBELISK_USE_XDG=1` must select `.legacy`.
        try tmp.dir.createDirPath(std.testing.io, ".obelisk");
        {
            var after = try paths.resolvePathsFromEnvMap(gpa, &env_map);
            defer after.deinit(gpa);

            const expected_db = try std.fs.path.join(gpa, &.{ home_abs, ".obelisk", "obelisk.sqlite" });
            defer gpa.free(expected_db);

            try std.testing.expectEqual(types.StorageLayout.legacy, after.layout);
            try std.testing.expectEqualStrings(expected_db, after.db_path);
        }
    }
}

test "paths: ensureMetadataNeverIndex creates data directory and .metadata_never_index idempotently" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const root_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(root_abs);

    const nested_data_dir = try std.fs.path.join(gpa, &.{ root_abs, "nested", "obelisk-data" });
    defer gpa.free(nested_data_dir);

    try std.testing.expect(!paths.hasMetadataNeverIndex(nested_data_dir));

    try paths.ensureMetadataNeverIndex(nested_data_dir);
    try std.testing.expect(paths.hasMetadataNeverIndex(nested_data_dir));

    // Second invocation must converge idempotently without error.
    try paths.ensureMetadataNeverIndex(nested_data_dir);
    try std.testing.expect(paths.hasMetadataNeverIndex(nested_data_dir));
}

// ============================================================================
// 2. Read-Only WAL Open, Pragmas, & Reopen
// ============================================================================

test "store: openReadOnly returns DatabaseNotFound for missing path without creating a file on disk" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const missing_db = try std.fs.path.join(gpa, &.{ dir_abs, "does-not-exist.sqlite" });
    defer gpa.free(missing_db);

    try std.testing.expectError(
        error.DatabaseNotFound,
        Store.openReadOnly(gpa, missing_db, .{}),
    );

    // Ensure SQLite did NOT create an empty file on disk as a side effect.
    try std.testing.expectError(
        error.FileNotFound,
        tmp.dir.statFile(std.testing.io, "does-not-exist.sqlite", .{}),
    );
}

test "store: openReadOnly configures WAL read-only pragmas and reports index_state markers in diagnostics" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);

    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const diag_before = try store_inst.diagnostics(arena, dir_abs);
    try std.testing.expect(diag_before.db_exists);
    try std.testing.expect(diag_before.db_size_bytes > 0);
    try std.testing.expect(std.ascii.eqlIgnoreCase("wal", diag_before.journal_mode));
    try std.testing.expectEqual(@as(i64, 250), diag_before.busy_timeout_ms);
    try std.testing.expectEqual(@as(i64, -16000), diag_before.cache_size_kib);
    try std.testing.expectEqual(@as(i64, 2), diag_before.temp_store);
    try std.testing.expect(diag_before.mmap_size_bytes > 0);
    try std.testing.expect(diag_before.page_size_bytes > 0);
    try std.testing.expect(diag_before.read_only);
    try std.testing.expect(!diag_before.metadata_never_index_present);

    try std.testing.expectEqual(@as(u32, 9), diag_before.session_count);
    try std.testing.expectEqual(@as(u32, 2), diag_before.active_memory_count);
    try std.testing.expectEqual(@as(u32, 1), diag_before.archived_memory_count);

    try std.testing.expect(diag_before.daemon_heartbeat_mtime != null);
    try std.testing.expectApproxEqAbs(@as(f64, 1765972800.5), diag_before.daemon_heartbeat_mtime.?, 0.01);
    try std.testing.expect(diag_before.last_successful_build_mtime != null);
    try std.testing.expectApproxEqAbs(@as(f64, 1765972790.25), diag_before.last_successful_build_mtime.?, 0.01);
    try std.testing.expectEqual(@as(usize, 6), diag_before.sources.len);

    // Creating `.metadata_never_index` updates diagnostics immediately.
    try paths.ensureMetadataNeverIndex(dir_abs);
    const diag_after = try store_inst.diagnostics(arena, dir_abs);
    try std.testing.expect(diag_after.metadata_never_index_present);
}

test "store: reopen refreshes schema flags and observes external WAL commits" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);

    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    // Simulate the external Obelisk indexer daemon committing a new session & sync columns in WAL mode.
    {
        var writer = try fixture_sql.WritableDb.openWal(gpa, db_path);
        defer writer.close();
        try writer.exec(fixture_sql.sync_memories_alter_ddl);
        try writer.exec(
            \\INSERT INTO sessions (id, title, project, started_at, ended_at, source, message_count)
            \\VALUES ('sess-live-wal-append', 'Appended while viewer open', 'obelisk', '2026-12-17T12:00:00Z', '2026-12-17T12:01:00Z', 'claude', 1);
            \\INSERT INTO memories (id, project, summary, created_at, body, updated_at)
            \\VALUES ('mem-after-reopen', 'obelisk', 'Added after reopen', '2026-12-17T12:01:00Z', '# Live WAL Sync Body', '2026-12-17T12:02:00Z');
        );
    }

    try store_inst.reopen();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const page = try store_inst.listCatalogue(arena, .{ .limit = 5 });
    try std.testing.expect(page.rows.len >= 1);
    try std.testing.expectEqualStrings("sess-live-wal-append", page.rows[0].id);

    const mem = (try store_inst.getMemory(arena, "mem-after-reopen")).?;
    try std.testing.expectEqual(types.MemoryBodySource.inline_column, mem.body_source);
    try std.testing.expectEqualStrings("# Live WAL Sync Body", mem.body);
}

// ============================================================================
// 3. Session Catalogue Ordering, Source/Project Filters, & Quiet Toggle
// ============================================================================

test "catalogue: orders sessions by COALESCE(ended_at, started_at) DESC with id DESC tie-breaking and pagination" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "ordering.sqlite" });
    defer gpa.free(db_path);

    {
        var wdb = try fixture_sql.WritableDb.openWal(gpa, db_path);
        defer wdb.close();
        try wdb.installSchema(false);
        try wdb.exec(
            \\INSERT INTO sessions (id, title, project, started_at, ended_at, source) VALUES
            \\  ('sess-tie-alpha', 'Tie alpha via ended_at', 'proj', '2026-05-01T08:00:00Z', '2026-05-01T11:00:00Z', 'claude'),
            \\  ('sess-newest-ended', 'Newest via ended_at', 'proj', '2026-05-01T09:00:00Z', '2026-05-01T12:00:00Z', 'codex'),
            \\  ('sess-tie-zeta', 'Tie zeta via started_at with null ended_at', 'proj', '2026-05-01T11:00:00Z', NULL, 'pi'),
            \\  ('sess-mid-open', 'Active open session with null ended_at', 'proj', '2026-05-01T11:30:00Z', NULL, 'antigravity'),
            \\  ('sess-oldest', 'Oldest session', 'proj', '2026-05-01T07:00:00Z', '2026-05-01T07:15:00Z', 'omp');
        );
    }

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const desc_page = try store_inst.listCatalogue(arena, .{ .descending = true, .limit = 10 });
    try std.testing.expect(!desc_page.used_fts);
    try std.testing.expectEqual(@as(u32, 5), desc_page.total);
    try std.testing.expectEqual(@as(usize, 5), desc_page.rows.len);
    try std.testing.expectEqualStrings("sess-newest-ended", desc_page.rows[0].id);
    try std.testing.expectEqualStrings("sess-mid-open", desc_page.rows[1].id);
    try std.testing.expectEqualStrings("sess-tie-zeta", desc_page.rows[2].id);
    try std.testing.expectEqualStrings("sess-tie-alpha", desc_page.rows[3].id);
    try std.testing.expectEqualStrings("sess-oldest", desc_page.rows[4].id);

    // Ascending order reverses both primary key and id tie-breaker.
    const asc_page = try store_inst.listCatalogue(arena, .{ .descending = false, .limit = 10 });
    try std.testing.expectEqual(@as(usize, 5), asc_page.rows.len);
    try std.testing.expectEqualStrings("sess-oldest", asc_page.rows[0].id);
    try std.testing.expectEqualStrings("sess-tie-alpha", asc_page.rows[1].id);
    try std.testing.expectEqualStrings("sess-tie-zeta", asc_page.rows[2].id);
    try std.testing.expectEqualStrings("sess-mid-open", asc_page.rows[3].id);
    try std.testing.expectEqualStrings("sess-newest-ended", asc_page.rows[4].id);

    // Offset/limit windowing keeps `total` equal to full matching count.
    const window = try store_inst.listCatalogue(arena, .{ .descending = true, .limit = 2, .offset = 2 });
    try std.testing.expectEqual(@as(u32, 5), window.total);
    try std.testing.expectEqual(@as(usize, 2), window.rows.len);
    try std.testing.expectEqualStrings("sess-tie-zeta", window.rows[0].id);
    try std.testing.expectEqualStrings("sess-tie-alpha", window.rows[1].id);
}

test "catalogue: hides untitled and empty-title sessions unless include_quiet is true" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const default_page = try store_inst.listCatalogue(arena, .{ .include_quiet = false });
    try std.testing.expectEqual(@as(u32, 7), default_page.total);
    for (default_page.rows) |row| {
        try std.testing.expect(row.title != null and row.title.?.len > 0);
        try std.testing.expect(!std.mem.eql(u8, row.id, "sess-claude-quiet-empty"));
        try std.testing.expect(!std.mem.eql(u8, row.id, "sess-codex-quiet-null"));
    }

    const with_quiet = try store_inst.listCatalogue(arena, .{ .include_quiet = true });
    try std.testing.expectEqual(@as(u32, 9), with_quiet.total);
}

test "catalogue: filters by source and project, normalizing null source to claude and aggregating sources and projects" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // `listSources()` folds `source IS NULL` into `'claude'` (3 claude sessions total: stage1, legacy-null, quiet-empty).
    const sources = try store_inst.listSources(arena);
    try std.testing.expectEqual(@as(usize, 6), sources.len);
    try std.testing.expectEqual(@as(u32, 3), findSource(sources, "claude").?.session_count);
    try std.testing.expectEqual(@as(u32, 2), findSource(sources, "codex").?.session_count);
    try std.testing.expectEqual(@as(u32, 1), findSource(sources, "pi").?.session_count);
    try std.testing.expectEqual(@as(u32, 1), findSource(sources, "antigravity").?.session_count);
    try std.testing.expectEqual(@as(u32, 1), findSource(sources, "omp").?.session_count);
    try std.testing.expectEqual(@as(u32, 1), findSource(sources, "opencode").?.session_count);

    // Filtering `source = "claude"` includes both explicit `'claude'` and `NULL` source rows.
    const claude_titled = try store_inst.listCatalogue(arena, .{ .source = "claude", .include_quiet = false });
    try std.testing.expectEqual(@as(u32, 2), claude_titled.total);
    try std.testing.expectEqualStrings("sess-claude-stage1", claude_titled.rows[0].id);
    try std.testing.expectEqualStrings("claude", claude_titled.rows[0].source);
    try std.testing.expectEqualStrings("sess-claude-legacy-null", claude_titled.rows[1].id);
    try std.testing.expectEqualStrings("claude", claude_titled.rows[1].source);

    // Filtering `source = "all"` returns all titled sessions across every provider.
    const all_titled = try store_inst.listCatalogue(arena, .{ .source = "all", .include_quiet = false });
    try std.testing.expectEqual(@as(u32, 7), all_titled.total);

    // Project filter + source filter compose cleanly.
    const obelisk_codex = try store_inst.listCatalogue(arena, .{
        .source = "codex",
        .project = "obelisk",
        .include_quiet = false,
    });
    try std.testing.expectEqual(@as(u32, 1), obelisk_codex.total);
    try std.testing.expectEqualStrings("sess-codex-fts", obelisk_codex.rows[0].id);

    // `listProjects` aggregates across all sources when `source == null`, and scopes when a source is named.
    const all_projects = try store_inst.listProjects(arena, null);
    try std.testing.expectEqual(@as(usize, 4), all_projects.len);
    try std.testing.expectEqualStrings("obelisk", all_projects[0].project);
    try std.testing.expectEqual(@as(u32, 6), findProject(all_projects, "obelisk").?.session_count);
    try std.testing.expectEqual(@as(u32, 1), findProject(all_projects, "pi-mono").?.session_count);

    const pi_projects = try store_inst.listProjects(arena, "pi");
    try std.testing.expectEqual(@as(usize, 1), pi_projects.len);
    try std.testing.expectEqualStrings("pi-mono", pi_projects[0].project);
    try std.testing.expectEqual(@as(u32, 1), pi_projects[0].session_count);
}

// ============================================================================
// 4. FTS5 Queries (`messages_fts`)
// ============================================================================

test "fts: listCatalogue query searches messages_fts, returns snippet and match counts, and excludes meta, inactive, and hidden messages" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const hit_page = try store_inst.listCatalogue(arena, .{ .query = "buildSafeFtsQuery" });
    try std.testing.expect(hit_page.used_fts);
    try std.testing.expectEqual(@as(u32, 1), hit_page.total);
    try std.testing.expectEqual(@as(usize, 1), hit_page.rows.len);
    try std.testing.expectEqualStrings("sess-codex-fts", hit_page.rows[0].id);
    try std.testing.expect(hit_page.rows[0].fts_match_count >= 1);
    try std.testing.expect(hit_page.rows[0].fts_hit_uuid != null);
    try std.testing.expectEqualStrings("msg-codex-2", hit_page.rows[0].fts_hit_uuid.?);
    try std.testing.expect(hit_page.rows[0].fts_snippet != null);
    try std.testing.expect(std.mem.indexOf(u8, hit_page.rows[0].fts_snippet.?, "buildSafeFtsQuery") != null);

    // `is_meta = 1`, `visibility = 'inactive'`, and `visibility = 'hidden'` messages MUST be excluded!
    const excluded_tokens = [_][]const u8{
        "META_ONLY_SENTINEL_TOKEN_Q71",
        "INACTIVE_SUPERSEDED_SENTINEL_TOKEN_P54",
        "HIDDEN_ONLY_SENTINEL_TOKEN_W82",
    };
    for (excluded_tokens) |sentinel| {
        const page = try store_inst.listCatalogue(arena, .{
            .query = sentinel,
            .include_quiet = true,
        });
        try std.testing.expect(page.used_fts);
        try std.testing.expectEqual(@as(u32, 0), page.total);
        try std.testing.expectEqual(@as(usize, 0), page.rows.len);
    }
}

test "fts: hyphen, colon, and unbalanced-quote queries succeed via safe quoted-token fallback without FTS5 syntax errors" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Direct unit check on safe FTS token builder
    const safe_and = try callBuildSafeFtsQuery(arena, "zig-nanoui foo:bar \"unclosed", false);
    try std.testing.expect(std.mem.indexOf(u8, safe_and, "\"zig\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, safe_and, "\"nanoui\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, safe_and, "\"foo\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, safe_and, "\"bar\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, safe_and, "\"unclosed\"") != null);

    const safe_or = try callBuildSafeFtsQuery(arena, "zig-nanoui日本語", true);
    try std.testing.expect(std.mem.indexOf(u8, safe_or, " OR ") != null);
    try std.testing.expect(std.mem.indexOf(u8, safe_or, "nanoui日本語") != null);

    // Hyphenated identifier (`-nanoui` would otherwise parse as FTS5 column negation).
    // Both `sess-claude-stage1` ("Updated native/zig-nanoui/src/store.zig") and
    // `sess-codex-fts` match; shorter document `sess-claude-stage1` ranks first by BM25.
    const hyphen_page = try store_inst.listCatalogue(arena, .{ .query = "zig-nanoui" });
    try std.testing.expect(hyphen_page.used_fts);
    try std.testing.expectEqual(@as(u32, 2), hyphen_page.total);
    try std.testing.expectEqualStrings("sess-claude-stage1", hyphen_page.rows[0].id);
    try std.testing.expectEqualStrings("sess-codex-fts", hyphen_page.rows[1].id);

    // Colon column syntax (`foo:bar` fails raw FTS5 with `no such column: foo`) + unbalanced quote
    const codex_only_hostile = [_][]const u8{
        "foo:bar",
        "foo:bar \"unclosed",
    };
    for (codex_only_hostile) |q| {
        const page = try store_inst.listCatalogue(arena, .{ .query = q });
        try std.testing.expect(page.used_fts);
        try std.testing.expectEqual(@as(u32, 1), page.total);
        try std.testing.expectEqualStrings("sess-codex-fts", page.rows[0].id);
    }

    const or_fallback_hostile = try store_inst.listCatalogue(arena, .{ .query = "\"zig-nanoui : (AND OR *" });
    try std.testing.expect(or_fallback_hostile.used_fts);
    try std.testing.expectEqual(@as(u32, 2), or_fallback_hostile.total);
    try std.testing.expectEqualStrings("sess-claude-stage1", or_fallback_hostile.rows[0].id);
    try std.testing.expectEqualStrings("sess-codex-fts", or_fallback_hostile.rows[1].id);

    // Pure punctuation query must not fail with an error; returns 0 hits cleanly.
    const punct_only = try store_inst.listCatalogue(arena, .{ .query = "--- ::: \" ( ) *" });
    try std.testing.expectEqual(@as(usize, 0), punct_only.rows.len);
}

test "fts: searchMessages scopes message hits by source, project, session_id, and include_meta while keeping inactive and hidden excluded" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Scoped by source + project + hostile punctuation query
    const codex_hits = try store_inst.searchMessages(arena, .{
        .query = "zig-nanoui foo:bar",
        .project = "obelisk",
        .source = "codex",
    });
    try std.testing.expect(codex_hits.len >= 1);
    for (codex_hits) |hit| {
        try std.testing.expectEqualStrings("sess-codex-fts", hit.session_id);
        try std.testing.expectEqualStrings("codex", hit.source);
        try std.testing.expectEqualStrings("obelisk", hit.project.?);
    }

    // Wrong source returns 0 hits
    const wrong_source = try store_inst.searchMessages(arena, .{
        .query = "buildSafeFtsQuery",
        .source = "pi",
    });
    try std.testing.expectEqual(@as(usize, 0), wrong_source.len);

    // `include_meta = false` hides `is_meta = 1`; `include_meta = true` surfaces visible meta rows
    const meta_excluded = try store_inst.searchMessages(arena, .{
        .query = "META_ONLY_SENTINEL_TOKEN_Q71",
        .include_meta = false,
    });
    try std.testing.expectEqual(@as(usize, 0), meta_excluded.len);

    const meta_included = try store_inst.searchMessages(arena, .{
        .query = "META_ONLY_SENTINEL_TOKEN_Q71",
        .session_id = "sess-claude-stage1",
        .include_meta = true,
    });
    try std.testing.expectEqual(@as(usize, 1), meta_included.len);
    try std.testing.expectEqualStrings("msg-claude-meta", meta_included[0].uuid);
    try std.testing.expect(meta_included[0].is_meta);

    // Even with `include_meta = true`, `inactive` and `hidden` rows remain strictly excluded!
    const inactive_hits = try store_inst.searchMessages(arena, .{
        .query = "INACTIVE_SUPERSEDED_SENTINEL_TOKEN_P54",
        .include_meta = true,
    });
    try std.testing.expectEqual(@as(usize, 0), inactive_hits.len);

    const hidden_hits = try store_inst.searchMessages(arena, .{
        .query = "HIDDEN_ONLY_SENTINEL_TOKEN_W82",
        .include_meta = true,
    });
    try std.testing.expectEqual(@as(usize, 0), hidden_hits.len);
}

// ============================================================================
// 5. Canonical Session Detail Projection (ADR 0007 — Zero Provider Branching)
// ============================================================================

test "session detail: excludes inactive branch-superseded and hidden messages and summaries while keeping visible meta evidence" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Pi branch supersession (`visibility = 'inactive'` message + summary omitted)
    const pi_detail = try store_inst.loadSessionDetail(arena, "sess-pi-branch");
    try std.testing.expect(pi_detail.session != null);
    try std.testing.expectEqualStrings("pi", pi_detail.session.?.source);
    try std.testing.expectEqual(@as(usize, 2), pi_detail.messages.len);
    try std.testing.expectEqualStrings("msg-pi-1", pi_detail.messages[0].uuid);
    try std.testing.expectEqualStrings("msg-pi-3", pi_detail.messages[1].uuid);

    try std.testing.expectEqual(@as(usize, 1), pi_detail.summaries.len);
    try std.testing.expectEqualStrings("sum-pi-active", pi_detail.summaries[0].id);

    // Claude hidden message + hidden summary omitted, while visible `is_meta = 1` card remains
    const claude_detail = try store_inst.loadSessionDetail(arena, "sess-claude-stage1");
    var saw_meta = false;
    for (claude_detail.messages) |m| {
        try std.testing.expect(!std.mem.eql(u8, m.uuid, "msg-claude-hidden"));
        if (std.mem.eql(u8, m.uuid, "msg-claude-meta")) {
            saw_meta = true;
            try std.testing.expect(m.is_meta);
            try std.testing.expectEqualStrings("compaction", m.harness_kind.?);
        }
    }
    try std.testing.expect(saw_meta);
    try std.testing.expectEqual(@as(usize, 1), claude_detail.summaries.len);
    try std.testing.expectEqualStrings("sum-claude-visible", claude_detail.summaries[0].id);
}

test "session detail: excludes sidechain subagent messages from parent session while including child session where agent_id equals session_id" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // Parent session must exclude sidechain rows (`agent_id = 'agent-claude-verifier' != 'sess-claude-stage1'`)
    const parent_detail = try store_inst.loadSessionDetail(arena, "sess-claude-stage1");
    for (parent_detail.messages) |m| {
        try std.testing.expect(!std.mem.startsWith(u8, m.uuid, "msg-sa-"));
    }

    // First-class child session (`session.id == 'agent-omp-child-1'` and `m.agent_id == 'agent-omp-child-1'`)
    // MUST include its messages (`packages/core/src/session-detail.ts:432`).
    const child_detail = try store_inst.loadSessionDetail(arena, "agent-omp-child-1");
    try std.testing.expect(child_detail.session != null);
    try std.testing.expectEqualStrings("agent", child_detail.session.?.started_by.?);
    try std.testing.expectEqual(@as(usize, 2), child_detail.messages.len);
    try std.testing.expectEqualStrings("msg-omp-1", child_detail.messages[0].uuid);
    try std.testing.expectEqualStrings("msg-omp-2", child_detail.messages[1].uuid);
}

test "session detail: preserves tool_calls insertion order by rowid instead of alphabetical (session_id, name) index order" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const oc_detail = try store_inst.loadSessionDetail(arena, "sess-opencode-audit");
    try std.testing.expectEqual(@as(usize, 2), oc_detail.messages.len);

    const assistant_msg = oc_detail.messages[1];
    try std.testing.expectEqual(@as(usize, 3), assistant_msg.tool_calls.len);

    // Inserted as ZebraProfiler -> AlphaSampler -> MiddleReport (`idx_tc_session_name` would sort Alpha -> Middle -> Zebra!)
    try std.testing.expectEqualStrings("tc-oc-first", assistant_msg.tool_calls[0].id);
    try std.testing.expectEqualStrings("ZebraProfiler", assistant_msg.tool_calls[0].name);
    try std.testing.expect(!assistant_msg.tool_calls[0].result.?.is_error);

    try std.testing.expectEqualStrings("tc-oc-second", assistant_msg.tool_calls[1].id);
    try std.testing.expectEqualStrings("AlphaSampler", assistant_msg.tool_calls[1].name);
    try std.testing.expect(!assistant_msg.tool_calls[1].result.?.is_error);

    try std.testing.expectEqualStrings("tc-oc-third", assistant_msg.tool_calls[2].id);
    try std.testing.expectEqualStrings("MiddleReport", assistant_msg.tool_calls[2].name);
    try std.testing.expect(assistant_msg.tool_calls[2].result.?.is_error);
}

test "session detail: attaches parent-linked thinking across equal timestamps and coalesces sequential thinking runs" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    // Also insert a session with a trailing standalone thinking run (not followed by an assistant response)
    {
        var wdb = try fixture_sql.WritableDb.openWal(gpa, db_path);
        defer wdb.close();
        try wdb.exec(
            \\INSERT INTO sessions (id, title, project, started_at, source) VALUES
            \\  ('sess-trailing-think', 'Aborted turn after thinking', 'obelisk', '2026-12-17T10:00:00Z', 'claude');
            \\INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, visibility) VALUES
            \\  ('m-tt-1', 'sess-trailing-think', 'user', '2026-12-17T10:00:01Z', 'user', 'Think step by step.', 'text', 'visible'),
            \\  ('m-tt-2', 'sess-trailing-think', 'assistant', '2026-12-17T10:00:02Z', 'assistant', 'Thought part A.', 'thinking', 'visible'),
            \\  ('m-tt-3', 'sess-trailing-think', 'assistant', '2026-12-17T10:00:03Z', 'assistant', 'Thought part B.', 'thinking', 'visible');
        );
    }

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 1. Parent-linked `<parent_uuid>:think-*` with identical timestamp (`msg-codex-2` sorts before `msg-codex-2:think-1`)
    const codex_detail = try store_inst.loadSessionDetail(arena, "sess-codex-fts");
    try std.testing.expectEqual(@as(usize, 2), codex_detail.messages.len);
    try std.testing.expectEqualStrings("msg-codex-1", codex_detail.messages[0].uuid);
    try std.testing.expectEqualStrings("msg-codex-2", codex_detail.messages[1].uuid);
    try std.testing.expectEqualStrings(
        "Raw FTS5 treats hyphens and colons as column operators.\n\nQuoting individual UTF-8 word tokens guarantees safe fallback.",
        codex_detail.messages[1].thinking.?,
    );

    // 2. Sequential `assistant` `thinking` run coalesced onto following `assistant` message (`msg-claude-3`)
    const claude_detail = try store_inst.loadSessionDetail(arena, "sess-claude-stage1");
    try std.testing.expectEqualStrings("msg-claude-3", claude_detail.messages[1].uuid);
    try std.testing.expectEqualStrings(
        "Checking read-only WAL connection pragmas first.\n\nNext I will patch store.zig and run the verification suite.",
        claude_detail.messages[1].thinking.?,
    );

    // 3. Trailing `thinking` run with no following `assistant` turn emits standalone coalesced `thinking` row
    const trailing_detail = try store_inst.loadSessionDetail(arena, "sess-trailing-think");
    try std.testing.expectEqual(@as(usize, 2), trailing_detail.messages.len);
    try std.testing.expectEqualStrings("thinking", trailing_detail.messages[1].content_type.?);
    try std.testing.expectEqualStrings("Thought part A.\n\nThought part B.", trailing_detail.messages[1].text.?);
}

test "session detail: merges consecutive tool_use turns, attaches skill_instructions without merging across skill-only call, merges trailing tool_use onto assistant text, and omits attached or empty tool_result rows" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    // Add a focused session covering pure consecutive `tool_use` merging (without preceding assistant text),
    // empty `tool_result` omission, and unattached non-empty `tool_result` retention.
    {
        var wdb = try fixture_sql.WritableDb.openWal(gpa, db_path);
        defer wdb.close();
        try wdb.exec(
            \\INSERT INTO sessions (id, title, project, started_at, source) VALUES
            \\  ('sess-tu-merge', 'Pure tool_use merge rules', 'obelisk', '2026-12-17T11:00:00Z', 'claude');
            \\INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, visibility) VALUES
            \\  ('tu-u1', 'sess-tu-merge', 'user', '2026-12-17T11:00:01Z', 'user', 'Run two tools.', 'text', 'visible'),
            \\  ('tu-a1', 'sess-tu-merge', 'assistant', '2026-12-17T11:00:02Z', 'assistant', NULL, 'tool_use', 'visible'),
            \\  ('tu-r1', 'sess-tu-merge', 'user', '2026-12-17T11:00:03Z', 'user', 'Result 1', 'tool_result', 'visible'),
            \\  ('tu-empty-orphan', 'sess-tu-merge', 'user', '2026-12-17T11:00:04Z', 'user', '', 'tool_result', 'visible'),
            \\  ('tu-a2', 'sess-tu-merge', 'assistant', '2026-12-17T11:00:05Z', 'assistant', 'Merged caption', 'tool_use', 'visible'),
            \\  ('tu-r2', 'sess-tu-merge', 'user', '2026-12-17T11:00:06Z', 'user', 'Result 2', 'tool_result', 'visible'),
            \\  ('tu-unattached-nonempty', 'sess-tu-merge', 'user', '2026-12-17T11:00:07Z', 'user', 'Standalone unattached tool_result evidence', 'tool_result', 'visible');
            \\INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json) VALUES
            \\  ('call-m1', 'tu-a1', 'sess-tu-merge', 'Read', 'default', '{"file_path":"a.zig"}'),
            \\  ('call-m2', 'tu-a2', 'sess-tu-merge', 'Read', 'default', '{"file_path":"b.zig"}');
            \\INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, is_error) VALUES
            \\  ('call-m1', 'tu-r1', 'sess-tu-merge', 'a.zig contents', 0),
            \\  ('call-m2', 'tu-r2', 'sess-tu-merge', 'b.zig contents', 0),
            \\  ('missing-call-id', 'tu-unattached-nonempty', 'sess-tu-merge', 'orphan content', 0);
        );
    }

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 1. Verify `sess-claude-stage1` full assembled timeline:
    //    [0] msg-claude-1 (user)
    //    [1] msg-claude-3 (assistant text + coalesced thinking + 3 merged trailing tool calls: Edit, Bash, Agent)
    //    [2] msg-claude-user-2 (user)
    //    [3] msg-claude-skill-call (single `.skill` call with attached `skill_md`, NOT merged with following tool_use!)
    //    [4] msg-claude-after-skill-tu (separate `tool_use` with `tc-claude-workflow`)
    //    [5] msg-claude-meta (`is_meta == true`)
    //    [6] msg-claude-6 (final assistant summary)
    const detail = try store_inst.loadSessionDetail(arena, "sess-claude-stage1");
    try std.testing.expectEqual(@as(usize, 7), detail.messages.len);

    try std.testing.expectEqualStrings("msg-claude-1", detail.messages[0].uuid);

    try std.testing.expectEqualStrings("msg-claude-3", detail.messages[1].uuid);
    try std.testing.expectEqual(@as(usize, 3), detail.messages[1].tool_calls.len);
    try std.testing.expectEqualStrings("tc-claude-edit", detail.messages[1].tool_calls[0].id);
    try std.testing.expectEqualStrings("tc-claude-bash", detail.messages[1].tool_calls[1].id);
    try std.testing.expectEqualStrings("tc-claude-agent", detail.messages[1].tool_calls[2].id);

    try std.testing.expectEqualStrings("msg-claude-user-2", detail.messages[2].uuid);

    try std.testing.expectEqualStrings("msg-claude-skill-call", detail.messages[3].uuid);
    try std.testing.expectEqual(@as(usize, 1), detail.messages[3].tool_calls.len);
    try std.testing.expectEqual(types.ToolPresentation.skill, detail.messages[3].tool_calls[0].presentation);
    try std.testing.expectEqualStrings(
        "# Adapter Review Skill\nVerify ADR 0007 canonical round-trip invariants.",
        detail.messages[3].skill_md.?,
    );

    try std.testing.expectEqualStrings("msg-claude-after-skill-tu", detail.messages[4].uuid);
    try std.testing.expectEqual(@as(usize, 1), detail.messages[4].tool_calls.len);
    try std.testing.expectEqualStrings("tc-claude-workflow", detail.messages[4].tool_calls[0].id);

    try std.testing.expectEqualStrings("msg-claude-meta", detail.messages[5].uuid);
    try std.testing.expectEqualStrings("msg-claude-6", detail.messages[6].uuid);

    // 2. Verify pure consecutive `tool_use` merging + empty vs unattached `tool_result` rules
    const tu_detail = try store_inst.loadSessionDetail(arena, "sess-tu-merge");
    try std.testing.expectEqual(@as(usize, 3), tu_detail.messages.len);
    try std.testing.expectEqualStrings("tu-u1", tu_detail.messages[0].uuid);

    try std.testing.expectEqualStrings("tu-a1", tu_detail.messages[1].uuid);
    try std.testing.expectEqualStrings("Merged caption", tu_detail.messages[1].text.?);
    try std.testing.expectEqual(@as(usize, 2), tu_detail.messages[1].tool_calls.len);
    try std.testing.expectEqualStrings("a.zig contents", tu_detail.messages[1].tool_calls[0].result.?.content);
    try std.testing.expectEqualStrings("b.zig contents", tu_detail.messages[1].tool_calls[1].result.?.content);

    try std.testing.expectEqualStrings("tu-unattached-nonempty", tu_detail.messages[2].uuid);
}

test "session detail: extracts Edit line diffs and Bash commands and attaches subagents (including ADR 0010 derived total_tokens) and workflow agents" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const claude_detail = try store_inst.loadSessionDetail(arena, "sess-claude-stage1");
    const turn1_calls = claude_detail.messages[1].tool_calls;

    // 1. `Edit` diff extraction (`old_string` -> `new_string` with common suffix `return ok;`)
    const edit_call = turn1_calls[0];
    try std.testing.expectEqualStrings("native/zig-nanoui/src/store.zig", edit_call.file_path.?);
    const diff = edit_call.diff.?;
    try std.testing.expectEqual(@as(u32, 3), diff.adds);
    try std.testing.expectEqual(@as(u32, 2), diff.dels);
    try std.testing.expectEqual(@as(usize, 6), diff.lines.len);

    // Deleted lines 1..2
    try std.testing.expectEqual(types.DiffLineKind.del, diff.lines[0].kind);
    try std.testing.expectEqual(@as(?u32, 1), diff.lines[0].old_line);
    try std.testing.expectEqual(@as(?u32, null), diff.lines[0].new_line);
    try std.testing.expectEqualStrings("const busy_ms = 0;", diff.lines[0].text);

    try std.testing.expectEqual(types.DiffLineKind.del, diff.lines[1].kind);
    try std.testing.expectEqual(@as(?u32, 2), diff.lines[1].old_line);
    try std.testing.expectEqual(@as(?u32, null), diff.lines[1].new_line);
    try std.testing.expectEqualStrings("const cache_kib = -2000;", diff.lines[1].text);

    // Added lines 1..3
    try std.testing.expectEqual(types.DiffLineKind.add, diff.lines[2].kind);
    try std.testing.expectEqual(@as(?u32, null), diff.lines[2].old_line);
    try std.testing.expectEqual(@as(?u32, 1), diff.lines[2].new_line);
    try std.testing.expectEqualStrings("const busy_ms = 250;", diff.lines[2].text);

    try std.testing.expectEqual(types.DiffLineKind.add, diff.lines[3].kind);
    try std.testing.expectEqual(@as(?u32, 2), diff.lines[3].new_line);

    try std.testing.expectEqual(types.DiffLineKind.add, diff.lines[4].kind);
    try std.testing.expectEqual(@as(?u32, 3), diff.lines[4].new_line);
    try std.testing.expectEqualStrings("const temp_mem = true;", diff.lines[4].text);

    // Trailing context line (`old_line = 3`, `new_line = 4`)
    try std.testing.expectEqual(types.DiffLineKind.context, diff.lines[5].kind);
    try std.testing.expectEqual(@as(?u32, 3), diff.lines[5].old_line);
    try std.testing.expectEqual(@as(?u32, 4), diff.lines[5].new_line);
    try std.testing.expectEqualStrings("return ok;", diff.lines[5].text);

    // Direct `extractToolPresentation` check for `TargetContent`/`ReplacementContent` + truncated JSON safety
    const alt_pres = try callExtractToolPresentation(
        arena,
        "replace_file_content",
        null,
        "{\"TargetFile\":\"src/paths.zig\",\"TargetContent\":\"keep\\nold\",\"ReplacementContent\":\"keep\\nnew\"}",
    );
    try std.testing.expectEqualStrings("src/paths.zig", alt_pres.file_path.?);
    try std.testing.expectEqual(@as(u32, 1), alt_pres.diff.?.adds);
    try std.testing.expectEqual(@as(u32, 1), alt_pres.diff.?.dels);
    try std.testing.expectEqual(types.DiffLineKind.context, alt_pres.diff.?.lines[0].kind);

    const broken_pres = try callExtractToolPresentation(arena, "Custom", null, "{truncated json");
    try std.testing.expect(broken_pres.diff == null);

    // 2. `Bash` command extraction
    const bash_call = turn1_calls[1];
    try std.testing.expectEqualStrings("zig build test --summary all", bash_call.command.?);
    try std.testing.expect(bash_call.arg_preview.len > 0);

    // 3. Subagent attachment with stored `total_tokens` priority (ADR 0010: stored 1450 wins over sidechain 650)
    const agent_call = turn1_calls[2];
    try std.testing.expect(agent_call.subagent != null);
    try std.testing.expectEqualStrings("agent-claude-verifier", agent_call.subagent.?.agent_id);
    try std.testing.expectEqualStrings("verifier", agent_call.subagent.?.agent_type.?);
    try std.testing.expectEqual(@as(?i64, 1450), agent_call.subagent.?.total_tokens);
    try std.testing.expectEqual(@as(usize, 1), claude_detail.subagents.len);
    try std.testing.expectEqual(@as(?i64, 1450), claude_detail.subagents[0].total_tokens);

    // 4. ADR 0010 query-time subagent `total_tokens` derivation when `subagents.total_tokens IS NULL`
    const agy_detail = try store_inst.loadSessionDetail(arena, "sess-antigravity-subagent");
    try std.testing.expectEqual(@as(usize, 1), agy_detail.subagents.len);
    try std.testing.expectEqual(@as(?i64, 600), agy_detail.subagents[0].total_tokens);
    const agy_call = agy_detail.messages[1].tool_calls[0];
    try std.testing.expect(agy_call.subagent != null);
    try std.testing.expectEqual(@as(?i64, 600), agy_call.subagent.?.total_tokens);

    // 5. Workflow + `workflow_agents` attachment
    const wf_call = claude_detail.messages[4].tool_calls[0];
    try std.testing.expect(wf_call.workflow != null);
    const wf = wf_call.workflow.?;
    try std.testing.expectEqualStrings("wf-stage1-gate", wf.run_id);
    try std.testing.expectEqualStrings("stage1-gate", wf.workflow_name.?);
    try std.testing.expectEqualStrings("completed", wf.status.?);
    try std.testing.expectEqual(@as(u32, 2), wf.agent_count);
    try std.testing.expectEqual(@as(?i64, 2980), wf.total_tokens);
    try std.testing.expectEqual(@as(usize, 2), wf.agents.len);
}

test "session detail: loadSubagentMessages projects nested visible timeline and tool calls for a subagent" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "obelisk.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const sa_messages = try store_inst.loadSubagentMessages(arena, "agent-claude-verifier");
    // `msg-sa-claude-1` (user), `msg-sa-claude-2` (assistant text merged with `msg-sa-claude-3` tool_use);
    // `msg-sa-claude-3r` is omitted as attached tool_result and `msg-sa-claude-hidden` is excluded!
    try std.testing.expectEqual(@as(usize, 2), sa_messages.len);
    try std.testing.expectEqualStrings("msg-sa-claude-1", sa_messages[0].uuid);
    try std.testing.expectEqualStrings("msg-sa-claude-2", sa_messages[1].uuid);
    try std.testing.expectEqual(@as(usize, 1), sa_messages[1].tool_calls.len);
    try std.testing.expectEqualStrings("tc-sa-claude-bash", sa_messages[1].tool_calls[0].id);
    try std.testing.expectEqualStrings("wal", sa_messages[1].tool_calls[0].result.?.content);
}

test "session detail: identical canonical records across claude, codex, antigravity, and unknown future provider produce identical assembled timelines" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "provider-parity.sqlite" });
    defer gpa.free(db_path);

    const providers = [_][]const u8{
        "claude",
        "codex",
        "antigravity",
        "future_unknown_provider",
    };

    {
        var wdb = try fixture_sql.WritableDb.openWal(gpa, db_path);
        defer wdb.close();
        try wdb.installSchema(false);

        for (providers) |prov| {
            const sql = try std.fmt.allocPrint(
                gpa,
                \\INSERT INTO sessions (id, title, project, started_at, ended_at, source, message_count) VALUES
                \\  ('s-{0s}', 'Canonical Seam Parity', 'obelisk', '2026-12-17T10:00:00Z', '2026-12-17T10:05:00Z', '{0s}', 3);
                \\INSERT INTO messages (uuid, session_id, type, parent_uuid, timestamp, role, text, content_type, is_meta, visibility, model, input_tokens, output_tokens, source) VALUES
                \\  ('s-{0s}:m1', 's-{0s}', 'user', NULL, '2026-12-17T10:00:01Z', 'user', 'Verify ADR 0007 provider independence.', 'text', 0, 'visible', NULL, NULL, NULL, '{0s}'),
                \\  ('s-{0s}:m2', 's-{0s}', 'assistant', 's-{0s}:m1', '2026-12-17T10:00:02Z', 'assistant', 'Executing canonical patch and check.', 'text', 0, 'visible', 'model-x', 500, 120, '{0s}'),
                \\  ('s-{0s}:m2:think-1', 's-{0s}', 'assistant', 's-{0s}:m2', '2026-12-17T10:00:02Z', 'assistant', 'Canonical reasoning block.', 'thinking', 0, 'visible', 'model-x', NULL, NULL, '{0s}'),
                \\  ('s-{0s}:m3', 's-{0s}', 'assistant', 's-{0s}:m2', '2026-12-17T10:00:03Z', 'assistant', NULL, 'tool_use', 0, 'visible', 'model-x', 200, 50, '{0s}'),
                \\  ('s-{0s}:m3r', 's-{0s}', 'user', 's-{0s}:m3', '2026-12-17T10:00:04Z', 'user', 'Applied patch', 'tool_result', 0, 'visible', NULL, NULL, NULL, '{0s}'),
                \\  ('s-{0s}:m-inactive', 's-{0s}', 'assistant', 's-{0s}:m1', '2026-12-17T10:00:01Z', 'assistant', 'Superseded branch', 'text', 0, 'inactive', 'model-x', 100, 10, '{0s}');
                \\INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json, file_path) VALUES
                \\  ('s-{0s}:tc1', 's-{0s}:m3', 's-{0s}', 'Edit', 'default', '{{"file_path":"src/x.zig","old_string":"a = 1;","new_string":"a = 2;"}}', 'src/x.zig'),
                \\  ('s-{0s}:tc2', 's-{0s}:m3', 's-{0s}', 'Bash', 'default', '{{"command":"zig test src/x.zig"}}', NULL);
                \\INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, is_error) VALUES
                \\  ('s-{0s}:tc1', 's-{0s}:m3r', 's-{0s}', 'Edited src/x.zig', 0),
                \\  ('s-{0s}:tc2', 's-{0s}:m3r', 's-{0s}', 'All tests passed', 0);
                \\INSERT INTO summaries (id, session_id, timestamp, source, content, visibility, input_tokens, output_tokens) VALUES
                \\  ('s-{0s}:sum1', 's-{0s}', '2026-12-17T10:05:00Z', '{0s}', 'Canonical summary.', 'visible', 100, 25);
            ,
                .{prov},
            );
            defer gpa.free(sql);
            try wdb.execDynamic(gpa, sql);
        }
    }

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const baseline = try store_inst.loadSessionDetail(arena, "s-claude");
    try std.testing.expectEqual(@as(usize, 2), baseline.messages.len);

    for (providers[1..]) |prov| {
        const sid = try std.fmt.allocPrint(arena, "s-{s}", .{prov});
        const snap = try store_inst.loadSessionDetail(arena, sid);

        try std.testing.expectEqual(baseline.messages.len, snap.messages.len);
        try std.testing.expectEqual(baseline.summaries.len, snap.summaries.len);
        try std.testing.expectEqualStrings(baseline.summaries[0].content, snap.summaries[0].content);

        for (baseline.messages, snap.messages) |bm, sm| {
            try std.testing.expectEqualStrings(bm.type orelse "", sm.type orelse "");
            try std.testing.expectEqualStrings(bm.role orelse "", sm.role orelse "");
            try std.testing.expectEqualStrings(bm.text orelse "", sm.text orelse "");
            try std.testing.expectEqualStrings(bm.thinking orelse "", sm.thinking orelse "");
            try std.testing.expectEqual(bm.is_meta, sm.is_meta);
            try std.testing.expectEqual(bm.input_tokens, sm.input_tokens);
            try std.testing.expectEqual(bm.output_tokens, sm.output_tokens);
            try std.testing.expectEqual(bm.tool_calls.len, sm.tool_calls.len);

            for (bm.tool_calls, sm.tool_calls) |btc, stc| {
                try std.testing.expectEqualStrings(btc.name, stc.name);
                try std.testing.expectEqual(btc.presentation, stc.presentation);
                try std.testing.expectEqualStrings(btc.command orelse "", stc.command orelse "");
                try std.testing.expectEqualStrings(btc.file_path orelse "", stc.file_path orelse "");
                try std.testing.expectEqualStrings(btc.result.?.content, stc.result.?.content);
                try std.testing.expectEqual(btc.diff != null, stc.diff != null);
                if (btc.diff) |bdiff| {
                    try std.testing.expectEqual(bdiff.adds, stc.diff.?.adds);
                    try std.testing.expectEqual(bdiff.dels, stc.diff.?.dels);
                    try std.testing.expectEqual(bdiff.lines.len, stc.diff.?.lines.len);
                }
            }
        }
    }
}

// ============================================================================
// 6. Memories Reads (Both Stock `schema.sql` and Sync-Ready Columns)
// ============================================================================

test "memories (stock schema.sql): reads body from local markdown path, falls back to summary on missing remote path, filters tombstones, and searches memories_fts" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "stock-memories.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{ .sync_memory_columns = false });

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    // 1. Default `include_deleted = false` omits tombstoned `mem-tombstoned-draft`
    const active = try store_inst.listMemories(arena, .{ .include_deleted = false });
    try std.testing.expectEqual(@as(usize, 2), active.len);
    try std.testing.expect(findMemory(active, "mem-tombstoned-draft") == null);

    // Local file markdown body resolution
    const local_mem = findMemory(active, "mem-local-wal").?;
    try std.testing.expectEqual(types.MemoryBodySource.local_file, local_mem.body_source);
    try std.testing.expectEqualStrings(fixture_sql.local_memory_markdown, local_mem.body);
    try std.testing.expectEqualStrings("2026-12-17T09:16:00Z", local_mem.updated_at);
    try std.testing.expectEqualStrings("Audit SQLite WAL pragmas and ADR 0007 projection", local_mem.session_title.?);

    // Missing remote path gracefully falls back to `summary`
    const remote_mem = findMemory(active, "mem-remote-adr0007").?;
    try std.testing.expectEqual(types.MemoryBodySource.summary_fallback, remote_mem.body_source);
    try std.testing.expectEqualStrings(
        "ADR 0007 canonical transcript seam forbids provider switches in session detail",
        remote_mem.body,
    );
    try std.testing.expectEqualStrings("2026-12-17T08:35:00Z", remote_mem.updated_at);

    // 2. `include_deleted = true` includes tombstoned memory with `deleted_at` and `deleted_reason`
    const all_memories = try store_inst.listMemories(arena, .{ .include_deleted = true });
    try std.testing.expectEqual(@as(usize, 3), all_memories.len);
    const tomb = findMemory(all_memories, "mem-tombstoned-draft").?;
    try std.testing.expectEqualStrings("2026-12-17T09:45:00Z", tomb.deleted_at.?);
    try std.testing.expectEqualStrings("Superseded by ADR 0007 visibility contract", tomb.deleted_reason.?);
    try std.testing.expect(tomb.updated_at.len > 0);

    // 3. `memories_fts` search (including hostile punctuation query) + `project` filter
    const fts_hits = try store_inst.listMemories(arena, .{
        .query = "ADR:0007 \"canonical",
        .project = "obelisk",
    });
    try std.testing.expectEqual(@as(usize, 1), fts_hits.len);
    try std.testing.expectEqualStrings("mem-remote-adr0007", fts_hits[0].id);

    // 4. `getMemory` retrieves active, tombstoned, and returns null for unknown ID
    try std.testing.expect((try store_inst.getMemory(arena, "mem-local-wal")) != null);
    const got_tomb = (try store_inst.getMemory(arena, "mem-tombstoned-draft")).?;
    try std.testing.expect(got_tomb.deleted_at != null);
    try std.testing.expect((try store_inst.getMemory(arena, "mem-does-not-exist")) == null);
}

test "memories (sync-ready columns): prefers inline body even when path is null or missing, preserves monotonic updated_at and content_hash, and getMemory retrieves active and tombstoned rows" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "sync-memories.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{ .sync_memory_columns = true });

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const active = try store_inst.listMemories(arena, .{ .include_deleted = false });
    try std.testing.expectEqual(@as(usize, 3), active.len);

    // 1. Pathless synced memory (`path IS NULL`, inline `body` populated)
    const pathless = findMemory(active, "mem-sync-pathless").?;
    try std.testing.expect(pathless.path == null);
    try std.testing.expectEqual(types.MemoryBodySource.inline_column, pathless.body_source);
    try std.testing.expect(std.mem.startsWith(u8, pathless.body, "# Cross-Device Synced Memory\n"));
    try std.testing.expectEqualStrings("2026-12-17T11:00:00Z", pathless.updated_at);
    try std.testing.expectEqualStrings("sha256:4b227777d4dd1fc61c6f884f48641d02", pathless.content_hash.?);

    // 2. Missing-remote-path memory prefers inline `body` over `.summary_fallback`
    const remote_synced = findMemory(active, "mem-remote-adr0007").?;
    try std.testing.expectEqual(types.MemoryBodySource.inline_column, remote_synced.body_source);
    try std.testing.expect(std.mem.startsWith(u8, remote_synced.body, "# Synced ADR 0007 Seam Contract\n"));
    try std.testing.expectEqualStrings("2026-12-17T10:30:00Z", remote_synced.updated_at);
    try std.testing.expectEqualStrings("sha256:9f86d081884c7d659a2feaa0c55ad015", remote_synced.content_hash.?);

    // 3. Memory with `body IS NULL` still falls back seamlessly to `.local_file` while keeping sync `updated_at`
    const local_fallback = findMemory(active, "mem-local-wal").?;
    try std.testing.expectEqual(types.MemoryBodySource.local_file, local_fallback.body_source);
    try std.testing.expectEqualStrings(fixture_sql.local_memory_markdown, local_fallback.body);
    try std.testing.expectEqualStrings("2026-12-17T09:20:00Z", local_fallback.updated_at);

    // 4. `getMemory` retrieves both active and tombstoned sync-ready records
    const got_active = (try store_inst.getMemory(arena, "mem-sync-pathless")).?;
    try std.testing.expectEqual(types.MemoryBodySource.inline_column, got_active.body_source);
    try std.testing.expectEqualStrings("2026-12-17T11:00:00Z", got_active.updated_at);

    const got_tomb = (try store_inst.getMemory(arena, "mem-tombstoned-draft")).?;
    try std.testing.expectEqual(types.MemoryBodySource.inline_column, got_tomb.body_source);
    try std.testing.expectEqualStrings("2026-12-17T09:45:00Z", got_tomb.deleted_at.?);
    try std.testing.expectEqualStrings("2026-12-17T09:45:00Z", got_tomb.updated_at);
}

test "catalogue and memories: quiet_only, metadata_only and deleted_only narrow reads, and memory projects count active and archived rows" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    const db_path = try std.fs.path.join(gpa, &.{ dir_abs, "filters.sqlite" });
    defer gpa.free(db_path);
    try fixture_sql.createSeededFixtureDb(gpa, db_path, .{});

    var store_inst = try Store.openReadOnly(gpa, db_path, .{});
    defer store_inst.close();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const quiet = try store_inst.listCatalogue(arena, .{ .quiet_only = true });
    try std.testing.expectEqual(@as(u32, 2), quiet.total);
    for (quiet.rows) |row| try std.testing.expectEqualStrings("", row.title orelse "");

    const body_hit = try store_inst.listCatalogue(arena, .{ .query = "buildSafeFtsQuery" });
    try std.testing.expect(body_hit.used_fts);
    try std.testing.expectEqual(@as(u32, 1), body_hit.total);
    const body_only = try store_inst.listCatalogue(arena, .{ .query = "buildSafeFtsQuery", .metadata_only = true });
    try std.testing.expect(!body_only.used_fts);
    try std.testing.expectEqual(@as(u32, 0), body_only.total);
    const title_hit = try store_inst.listCatalogue(arena, .{ .query = "FTS5 safe token", .metadata_only = true });
    try std.testing.expect(!title_hit.used_fts);
    try std.testing.expectEqual(@as(u32, 1), title_hit.total);
    try std.testing.expectEqualStrings("sess-codex-fts", title_hit.rows[0].id);

    const archived = try store_inst.listMemories(arena, .{ .deleted_only = true });
    try std.testing.expectEqual(@as(usize, 1), archived.len);
    try std.testing.expectEqualStrings("mem-tombstoned-draft", archived[0].id);
    const archived_search = try store_inst.listMemories(arena, .{ .deleted_only = true, .query = "forbids" });
    try std.testing.expectEqual(@as(usize, 0), archived_search.len);
    try std.testing.expectEqual(@as(u32, 1), try store_inst.countArchivedMemories());

    const projects = try store_inst.listMemoryProjects(arena);
    var active_total: u32 = 0;
    var archived_total: u32 = 0;
    for (projects) |p| {
        active_total += p.active;
        archived_total += p.archived;
        if (std.mem.eql(u8, p.project, "pi-mono")) {
            try std.testing.expectEqual(@as(u32, 0), p.active);
            try std.testing.expectEqual(@as(u32, 1), p.archived);
        }
    }
    try std.testing.expectEqual(@as(u32, 2), active_total);
    try std.testing.expectEqual(@as(u32, 1), archived_total);
}
