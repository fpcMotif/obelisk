// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Obelisk Stage 1 native viewer executable entry point (`obelisk-native`).
//! Supports `--help` / `-h`, `--check-db` / `--diagnostics` JSON output for
//! headless CLI verification, and launches the NanoUI desktop viewer window by
//! default.

const std = @import("std");
const nanoui = @import("nanoui");
const store = @import("store");

pub const theme = @import("theme.zig");
pub const rebuild = @import("rebuild.zig");
pub const ui_app = @import("ui_app.zig");

const usage_text =
    \\Usage: obelisk-native [options]
    \\
    \\Obelisk Stage 1 native desktop viewer (read-only SQLite WAL evidence inspector).
    \\
    \\Options:
    \\  -h, --help         Show this usage summary and exit
    \\  --check-db         Resolve storage paths, inspect SQLite pragmas/counts, print JSON, and exit
    \\  --diagnostics      Alias for --check-db
    \\
    \\Environment:
    \\  OBELISK_HOME       Override config and SQLite directory (custom layout)
    \\  OBELISK_USE_XDG=1  Use XDG config/data directories when ~/.obelisk is absent
    \\
;

pub const CliMode = enum {
    gui,
    help,
    diagnostics,
};

pub const ParseCliResult = union(enum) {
    mode: CliMode,
    unknown_flag: []const u8,
};

pub fn parseCliFlag(args: []const []const u8) ParseCliResult {
    var mode: CliMode = .gui;
    for (args) |arg| {
        if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
            return .{ .mode = .help };
        }
        if (std.mem.eql(u8, arg, "--check-db") or std.mem.eql(u8, arg, "--diagnostics")) {
            mode = .diagnostics;
            continue;
        }
        // Pass through NanoUI internal snapshot/headless flags (`--nanoui-*`)
        // and macOS LaunchServices `-psn_*` process serial numbers.
        if (std.mem.startsWith(u8, arg, "--nanoui-") or std.mem.startsWith(u8, arg, "-psn_")) {
            continue;
        }
        if (std.mem.startsWith(u8, arg, "-")) {
            return .{ .unknown_flag = arg };
        }
    }
    return .{ .mode = mode };
}

pub const DiagnosticsReport = struct {
    layout: []const u8,
    config_dir: []const u8,
    data_dir: []const u8,
    settings_path: []const u8,
    db_path: []const u8,
    writer_lock_path: []const u8,
    metadata_never_index_path: []const u8,
    db_exists: bool,
    db_size_bytes: u64,
    journal_mode: []const u8,
    busy_timeout_ms: i64,
    cache_size_kib: i64,
    temp_store: i64,
    mmap_size_bytes: i64,
    page_size_bytes: i64,
    read_only: bool,
    metadata_never_index_present: bool,
    session_count: u32,
    active_memory_count: u32,
    archived_memory_count: u32,
    daemon_heartbeat_mtime: ?f64,
    last_successful_build_mtime: ?f64,
    sources: []const store.types.SourceSummary,
};

pub fn buildDiagnosticsJson(
    gpa: std.mem.Allocator,
    paths: store.types.ObeliskPaths,
    open_opts: store.types.OpenOptions,
) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var diag: store.types.StoreDiagnostics = .{
        .db_path = paths.db_path,
        .db_exists = false,
        .read_only = true,
        .metadata_never_index_present = store.paths.hasMetadataNeverIndex(paths.data_dir),
    };

    if (store.Store.openReadOnly(gpa, paths.db_path, open_opts)) |opened| {
        var st = opened;
        defer st.close();
        diag = try st.diagnostics(arena, paths.data_dir);
    } else |err| switch (err) {
        error.DatabaseNotFound => {},
        else => return err,
    }

    const report: DiagnosticsReport = .{
        .layout = paths.layout.label(),
        .config_dir = paths.config_dir,
        .data_dir = paths.data_dir,
        .settings_path = paths.settings_path,
        .db_path = paths.db_path,
        .writer_lock_path = paths.writer_lock_path,
        .metadata_never_index_path = paths.metadata_never_index_path,
        .db_exists = diag.db_exists,
        .db_size_bytes = diag.db_size_bytes,
        .journal_mode = diag.journal_mode,
        .busy_timeout_ms = diag.busy_timeout_ms,
        .cache_size_kib = diag.cache_size_kib,
        .temp_store = diag.temp_store,
        .mmap_size_bytes = diag.mmap_size_bytes,
        .page_size_bytes = diag.page_size_bytes,
        .read_only = diag.read_only,
        .metadata_never_index_present = diag.metadata_never_index_present,
        .session_count = diag.session_count,
        .active_memory_count = diag.active_memory_count,
        .archived_memory_count = diag.archived_memory_count,
        .daemon_heartbeat_mtime = diag.daemon_heartbeat_mtime,
        .last_successful_build_mtime = diag.last_successful_build_mtime,
        .sources = diag.sources,
    };

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    try std.json.Stringify.value(report, .{ .whitespace = .indent_2 }, &out.writer);
    try out.writer.writeByte('\n');
    return out.toOwnedSlice();
}

fn onMenuReload(viewer: *ui_app.ViewerApp, _: *nanoui.menu.Item) void {
    viewer.reloadDatabase();
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var arg_list: std.ArrayList([]const u8) = .empty;
    defer {
        for (arg_list.items) |a| gpa.free(a);
        arg_list.deinit(gpa);
    }
    {
        var it = try std.process.Args.Iterator.initAllocator(init.minimal.args, gpa);
        defer it.deinit();
        _ = it.skip(); // argv[0]
        while (it.next()) |arg| {
            try arg_list.append(gpa, try gpa.dupe(u8, arg));
        }
    }

    switch (parseCliFlag(arg_list.items)) {
        .unknown_flag => |flag| {
            const msg = try std.fmt.allocPrint(
                gpa,
                "obelisk-native: unrecognized option '{s}' (run `obelisk-native --help` for usage)\n",
                .{flag},
            );
            defer gpa.free(msg);
            try std.Io.File.stderr().writeStreamingAll(io, msg);
            std.process.exit(2);
        },
        .mode => |mode| switch (mode) {
            .help => {
                try std.Io.File.stdout().writeStreamingAll(io, usage_text);
                return;
            },
            .diagnostics => {
                const paths = try store.paths.resolvePathsFromEnvMap(gpa, init.environ_map);
                defer paths.deinit(gpa);
                const json_bytes = try buildDiagnosticsJson(gpa, paths, .{});
                defer gpa.free(json_bytes);
                try std.Io.File.stdout().writeStreamingAll(io, json_bytes);
                return;
            },
            .gui => {},
        },
    }

    const app = try nanoui.App.create(init, .{ .name = "Obelisk" });
    defer app.destroy();

    var viewer = try ui_app.ViewerApp.init(gpa, io, init.environ_map, .{});
    defer viewer.deinit();

    const file_submenu = [_]nanoui.MenuItem{
        .{
            .id = "reload",
            .label = "Reload",
            .accelerator = "CmdOrCtrl+R",
            .click = .of(&viewer, onMenuReload),
        },
        .separator,
        .{ .role = .close },
        .{ .role = .quit },
    };
    const main_menu = [_]nanoui.MenuItem{
        .{ .role = .app_menu },
        .{ .label = "File", .submenu = &file_submenu },
        .{ .role = .edit_menu },
        .{ .role = .window_menu },
    };
    try app.setMenu(&main_menu);

    _ = try app.newWindow(.{
        .title = "Obelisk",
        .width = 1240,
        .height = 820,
        .min_width = 860,
        .min_height = 540,
        .theme = theme.dark(),
        .title_bar = if (@import("builtin").os.tag == .macos) .hidden else .default,
        .content = .{ .view = nanoui.ui.View.init(&viewer, ui_app.ViewerApp.view) },
    });

    try app.run();
}

test "parseCliFlag recognizes --help, --check-db, --diagnostics, and rejects unknown flags" {
    try std.testing.expectEqual(ParseCliResult{ .mode = .gui }, parseCliFlag(&.{}));
    try std.testing.expectEqual(ParseCliResult{ .mode = .help }, parseCliFlag(&.{"--help"}));
    try std.testing.expectEqual(ParseCliResult{ .mode = .help }, parseCliFlag(&.{"-h"}));
    try std.testing.expectEqual(ParseCliResult{ .mode = .diagnostics }, parseCliFlag(&.{"--check-db"}));
    try std.testing.expectEqual(ParseCliResult{ .mode = .diagnostics }, parseCliFlag(&.{"--diagnostics"}));
    try std.testing.expectEqual(ParseCliResult{ .mode = .gui }, parseCliFlag(&.{"--nanoui-hidden"}));
    try std.testing.expectEqual(ParseCliResult{ .unknown_flag = "--bogus" }, parseCliFlag(&.{"--bogus"}));
}
