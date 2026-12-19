// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Requirement-named headless end-to-end NanoUI (`ui.Tester`) and CLI tests
//! for Obelisk Stage 1 (`main.zig`, `ui_app.zig`, `rebuild.zig`, `theme.zig`).
//! Uses real on-disk WAL SQLite fixture databases (`fixture_sql.zig`) inside
//! isolated `std.testing.tmpDir(.{})` directories and `std.testing.allocator`
//! leak checking without opening any OS window.

const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const store = @import("store");
const main_mod = @import("main.zig");
const theme = main_mod.theme;
const rebuild = main_mod.rebuild;
const ui_app = main_mod.ui_app;
const ViewerApp = ui_app.ViewerApp;
const fixture_sql = @import("fixture_sql.zig");

const window_w: f32 = 1240;
const window_h: f32 = 820;

fn resolveIsolatedObeliskPaths(
    gpa: std.mem.Allocator,
    dir_abs: []const u8,
) !store.types.ObeliskPaths {
    var env_map = std.process.Environ.Map.init(gpa);
    defer env_map.deinit();
    try env_map.put("HOME", dir_abs);
    try env_map.put("OBELISK_HOME", dir_abs);
    return store.paths.resolvePathsFromEnvMap(gpa, &env_map);
}

fn initTester(
    gpa: std.mem.Allocator,
    viewer: *ViewerApp,
    t: *ui.Tester,
) !void {
    try t.init(gpa, ui.View.init(viewer, ViewerApp.view), .{
        .width = window_w,
        .height = window_h,
        .theme = theme.dark(),
    });
    t.settle(0.2);
}

/// Clicks `label` anywhere in the window and advances one extra frame so
/// `ViewerApp.syncFrameState` flushes any deferred dirty flags set on `pointerUp`.
fn clickAndSync(t: *ui.Tester, label: []const u8) !void {
    try t.clickText(label);
    t.frame();
}

/// Finds a rendered text node inside the left master list (`x < 390`) whose
/// painted text starts with or contains `needle` (handling `.truncate = .ellipsis`).
fn findSidebarTextContaining(t: *ui.Tester, needle: []const u8) ?ui.Rect {
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (n.rect.x < 390 and std.mem.indexOf(u8, tx.str, needle) != null) return n.rect,
        .icon, .image, .texture, .hole, .canvas, .none => {},
    };
    return null;
}

/// Clicks the first text node containing `needle` (such as an ellipsized list
/// row title) and advances one extra frame to flush `syncFrameState`.
fn clickContainingAndSync(t: *ui.Tester, needle: []const u8) !void {
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, needle) != null) {
            t.click(n.rect.x + n.rect.w / 2, n.rect.y + n.rect.h / 2);
            t.frame();
            return;
        },
        .icon, .image, .texture, .hole, .canvas, .none => {},
    };
    return error.TextNotFound;
}

/// Scrolls the right-hand detail/settings `ui.scroll` pane until `label` sits
/// inside the visible viewport, clicks it, and flushes `syncFrameState`.
fn scrollDetailAndClick(t: *ui.Tester, label: []const u8) !void {
    var attempts: usize = 0;
    while (attempts < 12) : (attempts += 1) {
        const r = t.findText(label) orelse return error.TextNotFound;
        if (r.y >= 130 and r.y + r.h <= window_h - 24) {
            t.click(r.x + r.w / 2, r.y + r.h / 2);
            t.frame();
            return;
        }
        if (r.y + r.h > window_h - 24) {
            const delta = (r.y + r.h) - (window_h - 140);
            t.scroll(820, 460, -@max(80, delta));
        } else {
            const delta = 180 - r.y;
            t.scroll(820, 460, @max(80, delta));
        }
    }
    const final_r = t.findText(label) orelse return error.TextNotFound;
    t.click(final_r.x + final_r.w / 2, final_r.y + final_r.h / 2);
    t.frame();
}

test "embedded unit tests in main, theme, and rebuild modules pass" {
    std.testing.refAllDecls(main_mod);
    std.testing.refAllDecls(theme);
    std.testing.refAllDecls(rebuild);
}

// ============================================================================
// 1. CLI Flags & JSON Diagnostics (`main.zig`)
// ============================================================================

test "cli: parseCliFlag handles help, check-db/diagnostics aliases, passthrough flags, and unknown options" {
    try std.testing.expectEqual(main_mod.ParseCliResult{ .mode = .gui }, main_mod.parseCliFlag(&.{}));
    try std.testing.expectEqual(main_mod.ParseCliResult{ .mode = .help }, main_mod.parseCliFlag(&.{"-h"}));
    try std.testing.expectEqual(main_mod.ParseCliResult{ .mode = .help }, main_mod.parseCliFlag(&.{"--help"}));
    try std.testing.expectEqual(main_mod.ParseCliResult{ .mode = .diagnostics }, main_mod.parseCliFlag(&.{"--check-db"}));
    try std.testing.expectEqual(main_mod.ParseCliResult{ .mode = .diagnostics }, main_mod.parseCliFlag(&.{"--diagnostics"}));
    try std.testing.expectEqual(
        main_mod.ParseCliResult{ .mode = .gui },
        main_mod.parseCliFlag(&.{ "--nanoui-headless", "-psn_0_4242" }),
    );
    try std.testing.expectEqual(
        main_mod.ParseCliResult{ .unknown_flag = "--unknown-flag" },
        main_mod.parseCliFlag(&.{"--unknown-flag"}),
    );
}

test "cli: buildDiagnosticsJson emits read-only WAL pragmas, counts, and sources for seeded DB and db_exists=false when DB is missing" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    var resolved = try resolveIsolatedObeliskPaths(gpa, dir_abs);
    defer resolved.deinit(gpa);

    // 1. Missing database: must succeed cleanly with `db_exists: false` and leave no file on disk.
    {
        const missing_json = try main_mod.buildDiagnosticsJson(gpa, resolved, .{});
        defer gpa.free(missing_json);

        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, missing_json, .{});
        defer parsed.deinit();

        const obj = parsed.value.object;
        try std.testing.expectEqualStrings("custom", obj.get("layout").?.string);
        try std.testing.expectEqualStrings(resolved.db_path, obj.get("db_path").?.string);
        try std.testing.expect(!obj.get("db_exists").?.bool);
        try std.testing.expect(obj.get("read_only").?.bool);
        try std.testing.expectEqual(@as(i64, 0), obj.get("session_count").?.integer);
        try std.testing.expectError(
            error.FileNotFound,
            tmp.dir.statFile(std.testing.io, "obelisk.sqlite", .{}),
        );
    }

    // 2. Seeded WAL database + Spotlight sentinel: reports live WAL pragmas, counts, and 6 sources.
    try fixture_sql.createSeededFixtureDb(gpa, resolved.db_path, .{});
    try store.paths.ensureMetadataNeverIndex(resolved.data_dir);

    {
        const seeded_json = try main_mod.buildDiagnosticsJson(gpa, resolved, .{});
        defer gpa.free(seeded_json);

        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, seeded_json, .{});
        defer parsed.deinit();

        const obj = parsed.value.object;
        try std.testing.expect(obj.get("db_exists").?.bool);
        try std.testing.expect(obj.get("db_size_bytes").?.integer > 0);
        try std.testing.expect(std.ascii.eqlIgnoreCase("wal", obj.get("journal_mode").?.string));
        try std.testing.expectEqual(@as(i64, 250), obj.get("busy_timeout_ms").?.integer);
        try std.testing.expectEqual(@as(i64, -16000), obj.get("cache_size_kib").?.integer);
        try std.testing.expectEqual(@as(i64, 2), obj.get("temp_store").?.integer);
        try std.testing.expect(obj.get("mmap_size_bytes").?.integer > 0);
        try std.testing.expect(obj.get("read_only").?.bool);
        try std.testing.expect(obj.get("metadata_never_index_present").?.bool);
        try std.testing.expectEqual(@as(i64, 9), obj.get("session_count").?.integer);
        try std.testing.expectEqual(@as(i64, 2), obj.get("active_memory_count").?.integer);
        try std.testing.expectEqual(@as(i64, 1), obj.get("archived_memory_count").?.integer);
        try std.testing.expectEqual(@as(usize, 6), obj.get("sources").?.array.items.len);
    }
}

fn findMainTextContaining(t: *ui.Tester, needle: []const u8) ?ui.Rect {
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (n.rect.x >= 225 and n.rect.y > 60 and std.mem.indexOf(u8, tx.str, needle) != null) return n.rect,
        .icon, .image, .texture, .hole, .canvas, .none => {},
    };
    return null;
}

fn clickMainAndSync(t: *ui.Tester, needle: []const u8) !void {
    const r = findMainTextContaining(t, needle) orelse return error.TextNotFound;
    t.click(r.x + r.w / 2, r.y + r.h / 2);
    t.frame();
    t.settle(0.3);
}

fn openSessions(t: *ui.Tester, viewer: *ViewerApp) !void {
    try std.testing.expect(t.shortcut(.{ .key = '1', .cmd = true }));
    t.settle(0.3);
    try std.testing.expectEqual(ui_app.Route.sessions, viewer.route);
}

fn revealAndClick(t: *ui.Tester, label: []const u8) !void {
    try scrollDetailAndClick(t, label);
    t.settle(0.3);
}

test "ported screen modules run their embedded tests" {
    _ = @import("kit.zig");
    _ = @import("format.zig");
    _ = @import("source_catalog.zig");
    _ = @import("shell.zig");
    _ = @import("view_sessions.zig");
    _ = @import("view_detail.zig");
    _ = @import("markdown_parse.zig");
    _ = @import("markdown_view.zig");
    _ = @import("view_memory.zig");
    _ = @import("activity_calc.zig");
    _ = @import("activity_ledger.zig");
    _ = @import("store_activity.zig");
    _ = @import("view_activity.zig");
    _ = @import("recap_data.zig");
    _ = @import("recap_seals.zig");
    _ = @import("recap_paint.zig");
    _ = @import("recap_style.zig");
    _ = @import("recap_cards.zig");
    _ = @import("recap_export.zig");
    _ = @import("view_recap.zig");
    _ = @import("settings_io.zig");
    _ = @import("view_settings.zig");
}

test "ui sessions: lists the catalogue in order, filters by source and project, reveals quiet sessions, and shows full-text search snippets" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);
    var resolved = try resolveIsolatedObeliskPaths(gpa, dir_abs);
    defer resolved.deinit(gpa);
    try fixture_sql.createSeededFixtureDb(gpa, resolved.db_path, .{});

    var viewer = try ViewerApp.initWithPaths(gpa, std.testing.io, resolved, .{});
    defer viewer.deinit();

    var t: ui.Tester = undefined;
    try initTester(gpa, &viewer, &t);
    defer t.deinit();

    try std.testing.expectEqual(ui_app.Route.memory, viewer.route);
    try clickAndSync(&t, "Sessions");
    t.settle(0.3);
    try std.testing.expectEqual(ui_app.Route.sessions, viewer.route);
    try std.testing.expect(t.hasText("Obelisk"));
    try std.testing.expectEqual(@as(u32, 7), viewer.normal_total);
    try std.testing.expectEqual(@as(u32, 2), viewer.quiet_total);
    try std.testing.expect(t.hasText("2 quiet sessions hidden — untitled, likely tests or incomplete runs."));
    try std.testing.expect(!t.hasText("(untitled)"));

    const r_claude = findMainTextContaining(&t, "Audit SQLite WAL").?;
    const r_agy = findMainTextContaining(&t, "Design sync-ready").?;
    const r_codex = findMainTextContaining(&t, "Implement FTS5 safe").?;
    try std.testing.expect(r_claude.y < r_agy.y);
    try std.testing.expect(r_agy.y < r_codex.y);

    try clickAndSync(&t, "All sources");
    t.settle(0.3);
    try clickAndSync(&t, "Codex");
    t.settle(0.3);
    try std.testing.expectEqualStrings("codex", viewer.selected_source.items);
    try std.testing.expectEqual(@as(u32, 1), viewer.normal_total);
    try std.testing.expect(t.containsText("Implement FTS5 safe"));
    try std.testing.expect(findMainTextContaining(&t, "Audit SQLite WAL") == null);

    try clickAndSync(&t, "Codex");
    t.settle(0.3);
    try clickAndSync(&t, "All sources");
    t.settle(0.3);
    try std.testing.expectEqualStrings("", viewer.selected_source.items);
    try std.testing.expectEqual(@as(u32, 7), viewer.normal_total);

    try clickAndSync(&t, "pi-mono");
    t.settle(0.3);
    try std.testing.expectEqualStrings("pi-mono", viewer.selected_project.items);
    try std.testing.expectEqual(@as(u32, 1), viewer.normal_total);
    try std.testing.expect(t.containsText("Explore Pi tree branch"));

    try openSessions(&t, &viewer);
    try std.testing.expectEqualStrings("", viewer.selected_project.items);
    try std.testing.expectEqual(@as(u32, 7), viewer.normal_total);

    try clickAndSync(&t, "Show all");
    t.settle(0.3);
    try std.testing.expect(viewer.show_quiet);
    try std.testing.expect(t.hasText("2 SESSIONS · UNTITLED"));
    try std.testing.expect(t.hasText("(untitled)"));

    try clickAndSync(&t, "Collapse");
    t.settle(0.3);
    try std.testing.expect(!viewer.show_quiet);
    try std.testing.expect(!t.hasText("(untitled)"));

    try std.testing.expect(t.shortcut(.{ .key = 'f', .cmd = true }));
    t.typeText("buildSafeFtsQuery");
    t.settle(0.3);
    try std.testing.expect(viewer.search_is_fulltext);
    try std.testing.expectEqual(@as(u32, 1), viewer.normal_total);
    try std.testing.expect(t.containsText("«buildSafeFtsQuery»"));

    viewer.clearQuery();
    t.settle(0.3);
    try std.testing.expect(!viewer.search_is_fulltext);
    try std.testing.expectEqual(@as(u32, 7), viewer.normal_total);
}

test "ui session detail: expands thinking, skill instructions, tool cards and diffs, opens the subagent timeline, and shows workflow agents" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);
    var resolved = try resolveIsolatedObeliskPaths(gpa, dir_abs);
    defer resolved.deinit(gpa);
    try fixture_sql.createSeededFixtureDb(gpa, resolved.db_path, .{});

    var viewer = try ViewerApp.initWithPaths(gpa, std.testing.io, resolved, .{});
    defer viewer.deinit();

    var t: ui.Tester = undefined;
    try initTester(gpa, &viewer, &t);
    defer t.deinit();

    try openSessions(&t, &viewer);
    try clickMainAndSync(&t, "Audit SQLite WAL");
    try std.testing.expectEqual(ui_app.Route.session_detail, viewer.route);
    try std.testing.expectEqualStrings("sess-claude-stage1", viewer.selected_session_id.items);
    try std.testing.expect(t.containsText("Audit the Stage 1 SQLite WAL pragmas"));
    try std.testing.expect(t.containsText("I will update the WAL pragma configuration"));
    try std.testing.expect(!t.containsText("HIDDEN_ONLY_SENTINEL_TOKEN_W82"));
    try std.testing.expect(!t.containsText("SIDECHAIN_ONLY_TOKEN_S63"));

    try std.testing.expect(t.hasText("THINKING"));
    try std.testing.expect(!t.containsText("Checking read-only WAL connection pragmas first."));
    try revealAndClick(&t, "THINKING");
    try std.testing.expect(t.containsText("Checking read-only WAL connection pragmas first."));
    try std.testing.expect(t.containsText("Next I will patch store.zig"));

    try std.testing.expect(!t.hasText("DIFF"));
    try revealAndClick(&t, "Edit");
    try std.testing.expect(t.hasText("DIFF"));
    try std.testing.expect(t.hasText("+3"));
    try std.testing.expect(t.hasText("−2"));
    try std.testing.expect(t.containsText("const busy_ms = 0;"));
    try std.testing.expect(t.containsText("const busy_ms = 250;"));
    try std.testing.expect(t.containsText("const temp_mem = true;"));
    try std.testing.expect(t.containsText("Edited native/zig-nanoui/src/store.zig (+3 -2)"));
    try revealAndClick(&t, "Edit");
    try std.testing.expect(!t.hasText("DIFF"));

    try revealAndClick(&t, "Bash");
    try std.testing.expect(t.hasText("$"));
    try std.testing.expect(t.hasText("Run headless Zig store tests"));
    try std.testing.expect(t.containsText("24/24 tests passed"));
    try revealAndClick(&t, "Bash");

    try std.testing.expect(!t.containsText("Adapter Review Skill"));
    try revealAndClick(&t, "SKILL.md");
    try std.testing.expect(t.containsText("Adapter Review Skill"));
    try std.testing.expect(t.containsText("Verify ADR 0007 canonical round-trip invariants."));

    try std.testing.expect(t.hasText("stage1-gate"));
    try std.testing.expect(t.hasText("COMPLETED"));
    try std.testing.expect(t.hasText("2 agents"));
    try std.testing.expect(t.hasText("schema-checker"));
    try std.testing.expect(t.hasText("frame-bencher"));

    try std.testing.expect(!t.containsText("Running pragma inspection in subagent."));
    try revealAndClick(&t, "View conversation →");
    try std.testing.expectEqual(ui_app.Route.subagent, viewer.route);
    try std.testing.expectEqualStrings("agent-claude-verifier", viewer.subagent_id.items);
    try std.testing.expect(t.containsText("Running pragma inspection in subagent."));
    try clickAndSync(&t, "← Back to session");
    t.settle(0.3);
    try std.testing.expectEqual(ui_app.Route.session_detail, viewer.route);
}

test "ui memories: inspects stock and sync-ready memories, lists archived ones, searches memories_fts, and jumps to source session" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    {
        const stock_dir = try std.fs.path.join(gpa, &.{ dir_abs, "stock-home" });
        defer gpa.free(stock_dir);
        try tmp.dir.createDirPath(std.testing.io, "stock-home");

        var stock_paths = try resolveIsolatedObeliskPaths(gpa, stock_dir);
        defer stock_paths.deinit(gpa);
        try fixture_sql.createSeededFixtureDb(gpa, stock_paths.db_path, .{ .sync_memory_columns = false });

        var viewer = try ViewerApp.initWithPaths(gpa, std.testing.io, stock_paths, .{});
        defer viewer.deinit();

        var t: ui.Tester = undefined;
        try initTester(gpa, &viewer, &t);
        defer t.deinit();

        try std.testing.expectEqual(ui_app.Route.memory, viewer.route);
        try openSessions(&t, &viewer);
        try std.testing.expect(t.shortcut(.{ .key = '2', .cmd = true }));
        t.settle(0.3);
        try std.testing.expectEqual(ui_app.Route.memory, viewer.route);
        try std.testing.expect(!viewer.show_archived);

        try std.testing.expectEqual(@as(usize, 2), viewer.memories.len);
        try std.testing.expect(!t.containsText("Superseded Pi branch"));

        try clickMainAndSync(&t, "memory-stage1-wal-contract.md");
        try std.testing.expectEqual(ui_app.Route.memory_detail, viewer.route);
        try std.testing.expectEqualStrings("mem-local-wal", viewer.selected_memory_id.items);
        try std.testing.expect(t.containsText("Stage 1 WAL Read-Only Contract"));
        try std.testing.expect(t.containsText("SQLITE_OPEN_READONLY"));
        try clickAndSync(&t, "Provenance");
        t.settle(0.3);
        try std.testing.expect(t.hasText("mem-local-wal"));
        try std.testing.expect(t.hasText("2026-12-17T09:16:00Z"));
        try std.testing.expect(t.hasText("local markdown file"));

        try clickAndSync(&t, "Archived");
        t.settle(0.3);
        try std.testing.expect(viewer.show_archived);
        try std.testing.expectEqual(@as(usize, 1), viewer.memories.len);
        try clickMainAndSync(&t, "Superseded Pi branch");
        try std.testing.expectEqualStrings("mem-tombstoned-draft", viewer.selected_memory_id.items);
        try std.testing.expect(t.hasText("2026-12-17T09:45:00Z"));
        try std.testing.expect(t.containsText("Superseded by ADR 0007 visibility contract"));

        try clickAndSync(&t, "Active");
        t.settle(0.3);
        try std.testing.expect(t.shortcut(.{ .key = 'f', .cmd = true }));
        t.typeText("forbids");
        t.settle(0.3);

        try std.testing.expectEqual(@as(usize, 1), viewer.memories.len);
        try std.testing.expectEqualStrings("mem-remote-adr0007", viewer.memories[0].id);
        try clickMainAndSync(&t, "ADR 0007 canonical");
        try std.testing.expectEqualStrings("mem-remote-adr0007", viewer.selected_memory_id.items);
        try std.testing.expect(t.hasText("summary fallback"));

        try clickMainAndSync(&t, "Implement FTS5 safe token quoting");
        try std.testing.expectEqual(ui_app.Route.session_detail, viewer.route);
        try std.testing.expectEqualStrings("sess-codex-fts", viewer.selected_session_id.items);
        try std.testing.expect(t.containsText("Implement FTS5 safe token quoting for zig-nanoui"));
    }

    {
        const sync_dir = try std.fs.path.join(gpa, &.{ dir_abs, "sync-home" });
        defer gpa.free(sync_dir);
        try tmp.dir.createDirPath(std.testing.io, "sync-home");

        var sync_paths = try resolveIsolatedObeliskPaths(gpa, sync_dir);
        defer sync_paths.deinit(gpa);
        try fixture_sql.createSeededFixtureDb(gpa, sync_paths.db_path, .{ .sync_memory_columns = true });

        var viewer = try ViewerApp.initWithPaths(gpa, std.testing.io, sync_paths, .{});
        defer viewer.deinit();

        var t: ui.Tester = undefined;
        try initTester(gpa, &viewer, &t);
        defer t.deinit();

        try std.testing.expectEqual(@as(usize, 3), viewer.memories.len);
        try std.testing.expectEqualStrings("mem-sync-pathless", viewer.memories[0].id);
        const first = findMainTextContaining(&t, "/").?;
        t.click(first.x + 120, first.y + first.h / 2);
        t.frame();
        t.settle(0.3);
        try std.testing.expectEqualStrings("mem-sync-pathless", viewer.selected_memory_id.items);
        try std.testing.expect(t.containsText("Cross-Device Synced Memory"));
        try clickAndSync(&t, "Provenance");
        t.settle(0.3);
        try std.testing.expect(t.hasText("inline (sync-ready)"));
        try std.testing.expect(t.hasText("2026-12-17T11:00:00Z"));
        try std.testing.expect(t.hasText("sha256:4b227777d4dd1fc61c6f884f48641d02"));
    }
}

test "ui settings: renders WAL pragma diagnostics, creates .metadata_never_index guard, and runs async obelisk --build rebuild with store reopen" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);
    var resolved = try resolveIsolatedObeliskPaths(gpa, dir_abs);
    defer resolved.deinit(gpa);
    try fixture_sql.createSeededFixtureDb(gpa, resolved.db_path, .{});

    var viewer = try ViewerApp.initWithPaths(gpa, std.testing.io, resolved, .{});
    defer viewer.deinit();

    var t: ui.Tester = undefined;
    try initTester(gpa, &viewer, &t);
    defer t.deinit();

    try clickAndSync(&t, "Settings");
    t.settle(0.3);
    try std.testing.expectEqual(ui_app.Route.settings, viewer.route);
    try std.testing.expect(t.hasText("Data Sources"));
    try std.testing.expect(t.hasText(resolved.db_path));
    try std.testing.expect(t.hasText("Missing"));
    try std.testing.expect(t.hasText("wal"));
    try std.testing.expect(t.hasText("250 ms"));
    try std.testing.expect(t.hasText("-16000 KiB"));
    try std.testing.expect(t.hasText("2 (MEMORY)"));

    try std.testing.expect(!store.paths.hasMetadataNeverIndex(resolved.data_dir));
    try revealAndClick(&t, "Create .metadata_never_index");
    try std.testing.expect(store.paths.hasMetadataNeverIndex(resolved.data_dir));
    try std.testing.expect(t.hasText("Active — Spotlight excluded"));

    {
        var writer = try fixture_sql.WritableDb.openWal(gpa, resolved.db_path);
        defer writer.close();
        try writer.exec(
            \\INSERT INTO sessions (id, title, project, started_at, ended_at, source, message_count)
            \\VALUES ('sess-rebuilt-live', 'Indexed by background rebuild job', 'obelisk', '2026-12-17T12:30:00Z', '2026-12-17T12:31:00Z', 'claude', 1);
        );
    }

    const custom_argv = [_][]const u8{ "/bin/sh", "-c", "echo 'Rebuilt 42 sessions'" };
    viewer.rebuild_argv_override = &custom_argv;

    try revealAndClick(&t, "Rebuild Index (obelisk --build)");

    var spins: usize = 0;
    while (viewer.last_rebuild_ok == null and spins < 200) : (spins += 1) {
        t.pump(0.02);
        t.frame();
    }

    try std.testing.expectEqual(@as(?bool, true), viewer.last_rebuild_ok);
    try std.testing.expect(t.hasText("Last Rebuild OK"));
    try std.testing.expect(t.containsText("Rebuilt 42 sessions"));
    try std.testing.expectEqual(@as(u32, 10), viewer.total_indexed_sessions);
}

test "ui onboarding and rasterizer: opens cleanly when obelisk.sqlite is missing and rasterizes populated frames to non-empty pixels" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);

    {
        const empty_dir = try std.fs.path.join(gpa, &.{ dir_abs, "fresh-install" });
        defer gpa.free(empty_dir);
        try tmp.dir.createDirPath(std.testing.io, "fresh-install");

        var fresh_paths = try resolveIsolatedObeliskPaths(gpa, empty_dir);
        defer fresh_paths.deinit(gpa);

        var viewer = try ViewerApp.initWithPaths(gpa, std.testing.io, fresh_paths, .{});
        defer viewer.deinit();

        var t: ui.Tester = undefined;
        try initTester(gpa, &viewer, &t);
        defer t.deinit();

        try std.testing.expect(viewer.db_missing);
        try std.testing.expectEqual(ui_app.Route.sessions, viewer.route);
        try std.testing.expect(t.hasText("No Obelisk SQLite database found yet"));

        try clickAndSync(&t, "Open Settings");
        t.settle(0.3);
        try std.testing.expectEqual(ui_app.Route.settings, viewer.route);
        try std.testing.expect(t.hasText(fresh_paths.db_path));
    }

    {
        const pop_dir = try std.fs.path.join(gpa, &.{ dir_abs, "populated" });
        defer gpa.free(pop_dir);
        try tmp.dir.createDirPath(std.testing.io, "populated");

        var pop_paths = try resolveIsolatedObeliskPaths(gpa, pop_dir);
        defer pop_paths.deinit(gpa);
        try fixture_sql.createSeededFixtureDb(gpa, pop_paths.db_path, .{});

        var viewer = try ViewerApp.initWithPaths(gpa, std.testing.io, pop_paths, .{});
        defer viewer.deinit();

        var t: ui.Tester = undefined;
        try initTester(gpa, &viewer, &t);
        defer t.deinit();

        try openSessions(&t, &viewer);
        try clickMainAndSync(&t, "Audit SQLite WAL");
        try revealAndClick(&t, "THINKING");
        try revealAndClick(&t, "Edit");

        const pixels = try t.render(gpa);
        defer pixels.deinit(gpa);

        try std.testing.expect(pixels.width >= 1240);
        try std.testing.expect(pixels.height >= 820);
        try std.testing.expectEqual(pixels.width * pixels.height * 4, pixels.bytes.len);

        const bg0 = pixels.bytes[0..4];
        var differing_pixels: usize = 0;
        var px_idx: usize = 4;
        while (px_idx + 4 <= pixels.bytes.len) : (px_idx += 64) {
            if (!std.mem.eql(u8, bg0, pixels.bytes[px_idx .. px_idx + 4])) {
                differing_pixels += 1;
            }
        }
        try std.testing.expect(differing_pixels > 100);
    }
}

test "ui resilience: a 225-turn timeline mounts only the rows near the viewport, long tool output and raw input open, and slash focuses search" {
    const gpa = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir_abs = try fixture_sql.tmpDirPathAlloc(gpa, &tmp);
    defer gpa.free(dir_abs);
    var resolved = try resolveIsolatedObeliskPaths(gpa, dir_abs);
    defer resolved.deinit(gpa);
    try fixture_sql.createSeededFixtureDb(gpa, resolved.db_path, .{});

    // Seed a 225-turn session whose first turn carries a 28-line tool output so both
    // timeline windowing (>200 turns) and `"Show full output"` (>20 lines) are exercised.
    {
        var wdb = try fixture_sql.WritableDb.openWal(gpa, resolved.db_path);
        defer wdb.close();

        try wdb.exec(
            \\INSERT INTO sessions (id, title, project, started_at, ended_at, source, message_count)
            \\VALUES ('sess-long-225', 'Large 225-turn stress session', 'obelisk', '2026-12-17T13:00:00Z', '2026-12-17T14:00:00Z', 'claude', 225);
        );

        var idx: usize = 0;
        while (idx < 225) : (idx += 1) {
            const role = if (idx % 2 == 0) "user" else "assistant";
            const sql = try std.fmt.allocPrint(
                gpa,
                "INSERT INTO messages (uuid, session_id, type, timestamp, role, text, content_type, visibility) " ++
                    "VALUES ('long-m-{d:0>4}', 'sess-long-225', '{s}', '2026-12-17T13:{d:0>2}:{d:0>2}Z', '{s}', 'Turn payload #{d}', 'text', 'visible');",
                .{ idx, role, idx / 60, idx % 60, role, idx + 1 },
            );
            defer gpa.free(sql);
            try wdb.execDynamic(gpa, sql);
        }

        // Attach a 26-line tool output onto turn #2 (`long-m-0001`).
        var long_out: std.ArrayList(u8) = .empty;
        defer long_out.deinit(gpa);
        for (0..26) |line_no| {
            const line = try std.fmt.allocPrint(gpa, "out-line-{d:0>2}\n", .{line_no + 1});
            defer gpa.free(line);
            try long_out.appendSlice(gpa, line);
        }
        const tc_sql = try std.fmt.allocPrint(
            gpa,
            \\INSERT INTO tool_calls (id, message_uuid, session_id, name, presentation, input_json)
            \\VALUES ('tc-long-out', 'long-m-0001', 'sess-long-225', 'Bash', 'default', '{{"command":"seq 1 26"}}');
            \\INSERT INTO tool_results (tool_use_id, message_uuid, session_id, content, is_error)
            \\VALUES ('tc-long-out', 'long-m-0001', 'sess-long-225', '{s}', 0);
        ,
            .{long_out.items},
        );
        defer gpa.free(tc_sql);
        try wdb.execDynamic(gpa, tc_sql);
    }

    var viewer = try ViewerApp.initWithPaths(gpa, std.testing.io, resolved, .{});
    defer viewer.deinit();

    var t: ui.Tester = undefined;
    try initTester(gpa, &viewer, &t);
    defer t.deinit();

    try openSessions(&t, &viewer);
    try clickMainAndSync(&t, "Large 225-turn stress session");
    try std.testing.expectEqualStrings("sess-long-225", viewer.selected_session_id.items);
    try std.testing.expect(t.containsText("/ 225"));
    try std.testing.expect(t.hasText("Turn payload #1"));
    try std.testing.expect(!t.hasText("Turn payload #225"));
    try std.testing.expect(!t.hasText("Turn payload #120"));

    try std.testing.expect(!t.containsText("out-line-26"));
    try revealAndClick(&t, "Bash");
    try std.testing.expect(t.containsText("out-line-26"));
    try std.testing.expect(!t.containsText("\"command\""));
    try revealAndClick(&t, "{ } Raw");
    try std.testing.expect(t.containsText("\"command\""));
    try std.testing.expect(t.containsText("seq 1 26"));

    t.scroll(820, 460, -1000000);
    t.settle(0.5);
    try std.testing.expect(t.hasText("225 / 225"));
    try std.testing.expect(t.hasText("Turn payload #225"));
    try std.testing.expect(!t.hasText("Turn payload #1"));

    try openSessions(&t, &viewer);
    t.typeText("/");
    t.frame();
    try std.testing.expectEqualStrings("", viewer.search_buf.text());
    t.typeText("stress");
    t.settle(0.3);
    try std.testing.expectEqualStrings("stress", viewer.search_buf.text());
}
