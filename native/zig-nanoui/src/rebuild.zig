// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Synchronous and background-thread execution of `obelisk --build` for the
//! Stage 1 native viewer. Output capture is strictly bounded to 64 KiB per
//! stream while draining child pipes to EOF so verbose builds never SIGPIPE or
//! deadlock, and idle frames never poll.

const std = @import("std");

pub const default_argv: []const []const u8 = &.{ "obelisk", "--build" };
pub const max_capture_bytes: usize = 64 * 1024;

/// Thread-safe callback matching `nanoui.ui.Context.waker` (`requestFrameFromAnyThread`).
pub const Waker = struct {
    ctx: *anyopaque,
    wake: *const fn (ctx: *anyopaque) void,
};

pub const RebuildResult = struct {
    ok: bool,
    spawn_failed: bool = false,
    exit_code: ?u8 = null,
    stdout: []u8,
    stderr: []u8,
    stdout_truncated: bool = false,
    stderr_truncated: bool = false,
    error_message: ?[]u8 = null,

    pub fn deinit(self: *RebuildResult, gpa: std.mem.Allocator) void {
        gpa.free(self.stdout);
        gpa.free(self.stderr);
        if (self.error_message) |msg| gpa.free(msg);
        self.* = undefined;
    }

    /// Formats an auditable, human-readable summary of the rebuild outcome and
    /// captured stdout/stderr streams into `alloc`.
    pub fn formatDisplay(self: *const RebuildResult, alloc: std.mem.Allocator) std.mem.Allocator.Error![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(alloc);

        if (self.ok) {
            try out.appendSlice(alloc, "Status: succeeded (exit 0)\n");
        } else if (self.error_message) |msg| {
            try out.appendSlice(alloc, "Status: ");
            try out.appendSlice(alloc, msg);
            try out.append(alloc, '\n');
        } else if (self.exit_code) |code| {
            const line = try std.fmt.allocPrint(alloc, "Status: failed (exit {d})\n", .{code});
            defer alloc.free(line);
            try out.appendSlice(alloc, line);
        } else {
            try out.appendSlice(alloc, "Status: failed\n");
        }

        const trimmed_out = std.mem.trim(u8, self.stdout, " \t\r\n");
        const trimmed_err = std.mem.trim(u8, self.stderr, " \t\r\n");

        if (trimmed_out.len > 0) {
            try out.appendSlice(alloc, "\n--- stdout ---\n");
            try out.appendSlice(alloc, trimmed_out);
            try out.append(alloc, '\n');
            if (self.stdout_truncated) {
                try out.appendSlice(alloc, "[stdout truncated at 64 KiB]\n");
            }
        }
        if (trimmed_err.len > 0) {
            try out.appendSlice(alloc, "\n--- stderr ---\n");
            try out.appendSlice(alloc, trimmed_err);
            try out.append(alloc, '\n');
            if (self.stderr_truncated) {
                try out.appendSlice(alloc, "[stderr truncated at 64 KiB]\n");
            }
        }
        if (trimmed_out.len == 0 and trimmed_err.len == 0 and self.ok) {
            try out.appendSlice(alloc, "(no console output)\n");
        }

        return out.toOwnedSlice(alloc);
    }
};

fn isExecutableFile(io: std.Io, path: []const u8) bool {
    if (path.len == 0) return false;
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    if (st.kind != .file) return false;
    std.Io.Dir.cwd().access(io, path, .{ .execute = true }) catch return false;
    return true;
}

/// Resolves `exe_name` against `env_map`'s `PATH` when `env_map` is provided and
/// `exe_name` is a bare command name, because `std.process.spawn` resolves
/// `argv[0]` using the parent process environment rather than `environ_map`.
fn resolveExeFromEnvMap(
    gpa: std.mem.Allocator,
    io: std.Io,
    exe_name: []const u8,
    env_map: ?*const std.process.Environ.Map,
) std.mem.Allocator.Error!?[]u8 {
    if (exe_name.len == 0) return null;
    if (std.mem.indexOfScalar(u8, exe_name, '/') != null) return null;
    const map = env_map orelse return null;
    const path_val = map.get("PATH") orelse return null;

    var it = std.mem.splitScalar(u8, path_val, ':');
    while (it.next()) |dir_raw| {
        const dir = std.mem.trim(u8, dir_raw, " \t");
        if (dir.len == 0) continue;
        const candidate = try std.fs.path.join(gpa, &.{ dir, exe_name });
        if (isExecutableFile(io, candidate)) {
            return candidate;
        }
        gpa.free(candidate);
    }
    return null;
}

fn appendInstallDir(
    gpa: std.mem.Allocator,
    path: *std.ArrayList(u8),
    comptime fmt: []const u8,
    value: ?[]const u8,
) std.mem.Allocator.Error!void {
    const v = value orelse return;
    if (v.len == 0) return;
    const dir = try std.fmt.allocPrint(gpa, fmt, .{v});
    defer gpa.free(dir);
    if (path.items.len > 0) try path.append(gpa, ':');
    try path.appendSlice(gpa, dir);
}

fn cloneEnvWithInstallDirs(
    gpa: std.mem.Allocator,
    env_map: *const std.process.Environ.Map,
) std.mem.Allocator.Error!std.process.Environ.Map {
    var cloned = std.process.Environ.Map.init(gpa);
    errdefer cloned.deinit();
    for (env_map.keys(), env_map.values()) |k, v| try cloned.put(k, v);

    var path: std.ArrayList(u8) = .empty;
    defer path.deinit(gpa);
    const home = env_map.get("HOME");
    try path.appendSlice(gpa, env_map.get("PATH") orelse "");
    try appendInstallDir(gpa, &path, "{s}/.nix-profile/bin", home);
    try appendInstallDir(gpa, &path, "/etc/profiles/per-user/{s}/bin", env_map.get("USER"));
    try appendInstallDir(gpa, &path, "{s}", "/run/current-system/sw/bin:/nix/var/nix/profiles/default/bin:/opt/homebrew/bin:/usr/local/bin");
    try appendInstallDir(gpa, &path, "{s}/.local/bin", home);
    try appendInstallDir(gpa, &path, "{s}/.bun/bin", home);
    try cloned.put("PATH", path.items);
    return cloned;
}

fn appendBounded(
    gpa: std.mem.Allocator,
    dest: *std.ArrayList(u8),
    truncated: *bool,
    chunk: []const u8,
) std.mem.Allocator.Error!void {
    if (chunk.len == 0) return;
    if (dest.items.len >= max_capture_bytes) {
        truncated.* = true;
        return;
    }
    const remaining = max_capture_bytes - dest.items.len;
    const take = @min(remaining, chunk.len);
    try dest.appendSlice(gpa, chunk[0..take]);
    if (chunk.len > take) truncated.* = true;
}

/// Runs `obelisk --build` (or `argv_override`) synchronously, capturing up to
/// 64 KiB of stdout and 64 KiB of stderr while draining pipes completely.
/// Missing binaries or non-zero exits are reported inside `RebuildResult`
/// rather than crashing the UI.
pub fn runRebuildSync(
    gpa: std.mem.Allocator,
    io: std.Io,
    argv_override: ?[]const []const u8,
    env_map: ?*const std.process.Environ.Map,
) std.mem.Allocator.Error!RebuildResult {
    const base_argv = if (argv_override) |custom|
        (if (custom.len > 0) custom else default_argv)
    else
        default_argv;

    var child_env: ?std.process.Environ.Map = if (env_map) |src| try cloneEnvWithInstallDirs(gpa, src) else null;
    defer if (child_env) |*m| m.deinit();
    const child_env_ptr: ?*const std.process.Environ.Map = if (child_env) |*m| m else null;

    const resolved_exe = try resolveExeFromEnvMap(gpa, io, base_argv[0], child_env_ptr);
    defer if (resolved_exe) |p| gpa.free(p);

    var effective_argv_list: std.ArrayList([]const u8) = .empty;
    defer effective_argv_list.deinit(gpa);
    if (resolved_exe) |exe_path| {
        try effective_argv_list.ensureTotalCapacity(gpa, base_argv.len);
        effective_argv_list.appendAssumeCapacity(exe_path);
        for (base_argv[1..]) |arg| effective_argv_list.appendAssumeCapacity(arg);
    }
    const effective_argv = if (resolved_exe != null) effective_argv_list.items else base_argv;

    var child = std.process.spawn(io, .{
        .argv = effective_argv,
        .environ_map = child_env_ptr,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch |err| {
        return .{
            .ok = false,
            .spawn_failed = true,
            .exit_code = null,
            .stdout = try gpa.dupe(u8, ""),
            .stderr = try gpa.dupe(u8, ""),
            .error_message = try std.fmt.allocPrint(
                gpa,
                "Could not launch '{s}': {s} — ensure the `obelisk` CLI is installed and on PATH.",
                .{ base_argv[0], @errorName(err) },
            ),
        };
    };
    defer child.kill(io);

    var stdout_buf: std.ArrayList(u8) = .empty;
    errdefer stdout_buf.deinit(gpa);
    var stderr_buf: std.ArrayList(u8) = .empty;
    errdefer stderr_buf.deinit(gpa);
    var stdout_truncated = false;
    var stderr_truncated = false;

    var mr_storage: std.Io.File.MultiReader.Buffer(2) = undefined;
    var mr: std.Io.File.MultiReader = undefined;
    mr.init(gpa, io, mr_storage.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer mr.deinit();

    const out_r = mr.reader(0);
    const err_r = mr.reader(1);

    var read_err_name: ?[]const u8 = null;
    while (mr.fill(4096, .none)) |_| {
        if (out_r.end > out_r.seek) {
            try appendBounded(gpa, &stdout_buf, &stdout_truncated, out_r.buffer[out_r.seek..out_r.end]);
            out_r.seek = out_r.end;
        }
        if (err_r.end > err_r.seek) {
            try appendBounded(gpa, &stderr_buf, &stderr_truncated, err_r.buffer[err_r.seek..err_r.end]);
            err_r.seek = err_r.end;
        }
    } else |err| switch (err) {
        error.EndOfStream => {},
        else => read_err_name = @errorName(err),
    }

    if (out_r.end > out_r.seek) {
        try appendBounded(gpa, &stdout_buf, &stdout_truncated, out_r.buffer[out_r.seek..out_r.end]);
        out_r.seek = out_r.end;
    }
    if (err_r.end > err_r.seek) {
        try appendBounded(gpa, &stderr_buf, &stderr_truncated, err_r.buffer[err_r.seek..err_r.end]);
        err_r.seek = err_r.end;
    }

    if (read_err_name == null) {
        mr.checkAnyError() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => read_err_name = @errorName(err),
        };
    }

    const stdout_owned = try stdout_buf.toOwnedSlice(gpa);
    errdefer gpa.free(stdout_owned);
    const stderr_owned = try stderr_buf.toOwnedSlice(gpa);
    errdefer gpa.free(stderr_owned);

    const term = child.wait(io) catch |err| {
        return .{
            .ok = false,
            .spawn_failed = false,
            .exit_code = null,
            .stdout = stdout_owned,
            .stderr = stderr_owned,
            .stdout_truncated = stdout_truncated,
            .stderr_truncated = stderr_truncated,
            .error_message = try std.fmt.allocPrint(
                gpa,
                "Waiting for '{s}' failed: {s}",
                .{ base_argv[0], @errorName(err) },
            ),
        };
    };

    if (read_err_name) |rerr| {
        return .{
            .ok = false,
            .spawn_failed = false,
            .exit_code = switch (term) {
                .exited => |code| code,
                else => null,
            },
            .stdout = stdout_owned,
            .stderr = stderr_owned,
            .stdout_truncated = stdout_truncated,
            .stderr_truncated = stderr_truncated,
            .error_message = try std.fmt.allocPrint(
                gpa,
                "Reading output from '{s}' failed: {s}",
                .{ base_argv[0], rerr },
            ),
        };
    }

    return switch (term) {
        .exited => |code| .{
            .ok = code == 0,
            .spawn_failed = false,
            .exit_code = code,
            .stdout = stdout_owned,
            .stderr = stderr_owned,
            .stdout_truncated = stdout_truncated,
            .stderr_truncated = stderr_truncated,
            .error_message = if (code == 0)
                null
            else
                try std.fmt.allocPrint(gpa, "'{s}' exited with status {d}", .{ base_argv[0], code }),
        },
        .signal => |sig| .{
            .ok = false,
            .spawn_failed = false,
            .exit_code = null,
            .stdout = stdout_owned,
            .stderr = stderr_owned,
            .stdout_truncated = stdout_truncated,
            .stderr_truncated = stderr_truncated,
            .error_message = try std.fmt.allocPrint(
                gpa,
                "'{s}' terminated by signal {d}",
                .{ base_argv[0], @backingInt(sig) },
            ),
        },
        .stopped, .unknown => .{
            .ok = false,
            .spawn_failed = false,
            .exit_code = null,
            .stdout = stdout_owned,
            .stderr = stderr_owned,
            .stdout_truncated = stdout_truncated,
            .stderr_truncated = stderr_truncated,
            .error_message = try std.fmt.allocPrint(
                gpa,
                "'{s}' terminated unexpectedly",
                .{base_argv[0]},
            ),
        },
    };
}

/// Asynchronous background thread wrapper around `runRebuildSync` for live UI
/// frames. Uses a lock-free single-producer/single-consumer state transition and
/// wakes NanoUI once on completion (`Zero Polling at Idle`).
pub const RebuildJob = struct {
    const State = enum(u8) {
        idle = 0,
        running = 1,
        finished = 2,
    };

    gpa: std.mem.Allocator,
    io: std.Io,
    state: std.atomic.Value(u8) = .init(@backingInt(State.idle)),
    thread: ?std.Thread = null,
    waker: ?Waker = null,

    // Exclusively owned by worker while `state == .running`, and by UI thread
    // when `state == .idle` or after `state` loads `.finished`.
    owned_argv: ?[][]u8 = null,
    owned_env: ?std.process.Environ.Map = null,
    pending_result: ?RebuildResult = null,
    pending_oom: bool = false,

    pub fn init(gpa: std.mem.Allocator, io: std.Io) RebuildJob {
        return .{
            .gpa = gpa,
            .io = io,
        };
    }

    pub fn deinit(self: *RebuildJob) void {
        if (self.thread) |th| {
            th.join();
            self.thread = null;
        }
        self.freeJobInputs();
        if (self.pending_result) |*res| {
            res.deinit(self.gpa);
            self.pending_result = null;
        }
        self.state.store(@backingInt(State.idle), .release);
    }

    pub fn isRunning(self: *const RebuildJob) bool {
        return self.state.load(.acquire) == @backingInt(State.running);
    }

    pub fn hasFinished(self: *const RebuildJob) bool {
        return self.state.load(.acquire) == @backingInt(State.finished);
    }

    /// Spawns a background thread running `obelisk --build` (or `argv_override`).
    /// Returns `false` if a rebuild is already in flight.
    pub fn start(
        self: *RebuildJob,
        argv_override: ?[]const []const u8,
        env_map: ?*const std.process.Environ.Map,
        waker: ?Waker,
    ) (std.mem.Allocator.Error || std.Thread.SpawnError)!bool {
        const cur = self.state.load(.acquire);
        if (cur == @backingInt(State.running)) return false;
        if (cur == @backingInt(State.finished)) {
            if (try self.pollResult()) |*old| {
                var discard = old.*;
                discard.deinit(self.gpa);
            }
        }

        const argv_copy: ?[][]u8 = if (argv_override) |src| blk: {
            const outer = try self.gpa.alloc([]u8, src.len);
            var copied: usize = 0;
            errdefer {
                for (outer[0..copied]) |s| self.gpa.free(s);
                self.gpa.free(outer);
            }
            for (src, 0..) |arg, idx| {
                outer[idx] = try self.gpa.dupe(u8, arg);
                copied += 1;
            }
            break :blk outer;
        } else null;
        errdefer if (argv_copy) |outer| {
            for (outer) |s| self.gpa.free(s);
            self.gpa.free(outer);
        };

        var env_copy: ?std.process.Environ.Map = if (env_map) |src| blk: {
            var cloned = std.process.Environ.Map.init(self.gpa);
            errdefer cloned.deinit();
            const ks = src.keys();
            const vs = src.values();
            for (ks, vs) |k, v| {
                try cloned.put(k, v);
            }
            break :blk cloned;
        } else null;
        errdefer if (env_copy) |*m| m.deinit();

        self.owned_argv = argv_copy;
        self.owned_env = env_copy;
        self.pending_result = null;
        self.pending_oom = false;
        self.waker = waker;
        self.state.store(@backingInt(State.running), .release);

        self.thread = std.Thread.spawn(.{}, workerMain, .{self}) catch |err| {
            self.state.store(@backingInt(State.idle), .release);
            // Ownership transferred back to `self`; free here so errdefers don't double-free.
            self.owned_argv = null;
            self.owned_env = null;
            return err;
        };
        return true;
    }

    /// Harvests the completed `RebuildResult` if the background job has finished,
    /// joining the worker thread and resetting the job back to `.idle`.
    pub fn pollResult(self: *RebuildJob) std.mem.Allocator.Error!?RebuildResult {
        if (self.state.load(.acquire) != @backingInt(State.finished)) return null;

        if (self.thread) |th| {
            th.join();
            self.thread = null;
        }
        self.freeJobInputs();

        const was_oom = self.pending_oom;
        const res = self.pending_result;
        self.pending_oom = false;
        self.pending_result = null;
        self.state.store(@backingInt(State.idle), .release);

        if (was_oom) return error.OutOfMemory;
        return res;
    }

    fn freeJobInputs(self: *RebuildJob) void {
        if (self.owned_argv) |outer| {
            for (outer) |s| self.gpa.free(s);
            self.gpa.free(outer);
            self.owned_argv = null;
        }
        if (self.owned_env) |*m| {
            m.deinit();
            self.owned_env = null;
        }
    }

    fn workerMain(self: *RebuildJob) void {
        const argv_slice: ?[]const []const u8 = if (self.owned_argv) |outer|
            @ptrCast(outer)
        else
            null;
        const env_ptr: ?*const std.process.Environ.Map = if (self.owned_env) |*m| m else null;

        if (runRebuildSync(self.gpa, self.io, argv_slice, env_ptr)) |res| {
            self.pending_result = res;
        } else |_| {
            self.pending_oom = true;
        }

        const waker = self.waker;
        self.state.store(@backingInt(State.finished), .release);
        if (waker) |w| w.wake(w.ctx);
    }
};

/// Unified namespace exposing both synchronous (`RebuildRunner.runSync`) and
/// background-thread (`RebuildRunner.Job`) rebuild execution.
pub const RebuildRunner = struct {
    pub const Result = RebuildResult;
    pub const Job = RebuildJob;
    pub const runSync = runRebuildSync;
};

test "runRebuildSync reports missing binary cleanly without crashing" {
    const gpa = std.testing.allocator;
    var res = try runRebuildSync(
        gpa,
        std.testing.io,
        &.{ "obelisk-definitely-missing-binary-9f8e7d", "--build" },
        null,
    );
    defer res.deinit(gpa);

    try std.testing.expect(!res.ok);
    try std.testing.expect(res.spawn_failed);
    try std.testing.expectEqual(@as(?u8, null), res.exit_code);
    try std.testing.expect(res.error_message != null);
    try std.testing.expect(std.mem.indexOf(u8, res.error_message.?, "FileNotFound") != null);
}

test "runRebuildSync captures stdout, stderr, and non-zero exit status" {
    const gpa = std.testing.allocator;

    var ok_res = try runRebuildSync(
        gpa,
        std.testing.io,
        &.{ "/bin/sh", "-c", "printf 'indexed 42 sessions\\n'; printf 'warn: none\\n' >&2" },
        null,
    );
    defer ok_res.deinit(gpa);

    try std.testing.expect(ok_res.ok);
    try std.testing.expect(!ok_res.spawn_failed);
    try std.testing.expectEqual(@as(?u8, 0), ok_res.exit_code);
    try std.testing.expectEqualStrings("indexed 42 sessions\n", ok_res.stdout);
    try std.testing.expectEqualStrings("warn: none\n", ok_res.stderr);

    var fail_res = try runRebuildSync(
        gpa,
        std.testing.io,
        &.{ "/bin/sh", "-c", "printf 'lock busy\\n' >&2; exit 7" },
        null,
    );
    defer fail_res.deinit(gpa);

    try std.testing.expect(!fail_res.ok);
    try std.testing.expectEqual(@as(?u8, 7), fail_res.exit_code);
    try std.testing.expectEqualStrings("lock busy\n", fail_res.stderr);
    try std.testing.expect(fail_res.error_message != null);
}

test "runRebuildSync bounds captured output to 64 KiB without killing the child process" {
    const gpa = std.testing.allocator;
    var res = try runRebuildSync(
        gpa,
        std.testing.io,
        &.{ "/bin/sh", "-c", "dd if=/dev/zero bs=1024 count=96 2>/dev/null | tr '\\0' 'A'" },
        null,
    );
    defer res.deinit(gpa);

    try std.testing.expect(res.ok);
    try std.testing.expectEqual(@as(?u8, 0), res.exit_code);
    try std.testing.expectEqual(max_capture_bytes, res.stdout.len);
    try std.testing.expect(res.stdout_truncated);
    try std.testing.expect(!res.stderr_truncated);
}

test "runRebuildSync resolves default obelisk command from custom PATH in env_map" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    const script =
        "#!/bin/sh\n" ++
        "echo \"mock obelisk args:$* home:$OBELISK_HOME\"\n";
    try tmp.dir.writeFile(io, .{
        .sub_path = "obelisk",
        .data = script,
        .flags = .{ .permissions = .fromMode(0o755) },
    });

    const cwd = try std.process.currentPathAlloc(io, gpa);
    defer gpa.free(cwd);
    const tmp_abs = try std.fs.path.resolve(gpa, &.{ cwd, ".zig-cache", "tmp", &tmp.sub_path });
    defer gpa.free(tmp_abs);

    var env_map = std.process.Environ.Map.init(gpa);
    defer env_map.deinit();
    const path_val = try std.fmt.allocPrint(gpa, "{s}:/usr/bin:/bin", .{tmp_abs});
    defer gpa.free(path_val);
    try env_map.put("PATH", path_val);
    try env_map.put("OBELISK_HOME", tmp_abs);

    var res = try runRebuildSync(gpa, io, null, &env_map);
    defer res.deinit(gpa);

    try std.testing.expect(res.ok);
    try std.testing.expect(std.mem.indexOf(u8, res.stdout, "mock obelisk args:--build") != null);
    try std.testing.expect(std.mem.indexOf(u8, res.stdout, tmp_abs) != null);
}

test "runRebuildSync finds obelisk in a Nix profile when PATH is the Finder default" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, ".nix-profile/bin");
    try tmp.dir.writeFile(io, .{
        .sub_path = ".nix-profile/bin/obelisk",
        .data = "#!/bin/sh\necho \"args:$* path:$PATH\"\n",
        .flags = .{ .permissions = .fromMode(0o755) },
    });

    var home_buf: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const home = home_buf[0..try tmp.dir.realPath(io, &home_buf)];

    var env_map = std.process.Environ.Map.init(gpa);
    defer env_map.deinit();
    try env_map.put("HOME", home);
    try env_map.put("PATH", "/usr/bin:/bin:/usr/sbin:/sbin");

    var res = try runRebuildSync(gpa, io, null, &env_map);
    defer res.deinit(gpa);

    try std.testing.expect(res.ok);
    const expected = try std.fmt.allocPrint(gpa, "args:--build path:/usr/bin:/bin:/usr/sbin:/sbin:{s}/.nix-profile/bin:", .{home});
    defer gpa.free(expected);
    try std.testing.expect(std.mem.startsWith(u8, res.stdout, expected));
    try std.testing.expectEqualStrings("/usr/bin:/bin:/usr/sbin:/sbin", env_map.get("PATH").?);
}

test "RebuildJob runs asynchronously on background thread and fires waker once" {
    const gpa = std.testing.allocator;
    const WakeCounter = struct {
        wakes: std.atomic.Value(u32) = .init(0),
        fn wake(ctx: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            _ = self.wakes.fetchAdd(1, .acq_rel);
        }
    };

    var counter: WakeCounter = .{};
    var job = RebuildJob.init(gpa, std.testing.io);
    defer job.deinit();

    const started = try job.start(
        &.{ "/bin/sh", "-c", "printf 'async build complete\\n'" },
        null,
        .{ .ctx = &counter, .wake = WakeCounter.wake },
    );
    try std.testing.expect(started);

    while (!job.hasFinished()) {
        std.Thread.yield() catch {};
    }

    var res = (try job.pollResult()).?;
    defer res.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1), counter.wakes.load(.acquire));
    try std.testing.expect(res.ok);
    try std.testing.expectEqualStrings("async build complete\n", res.stdout);
}
