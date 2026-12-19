// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");

const macos_frameworks = [_][]const u8{
    "AppKit",
    "WebKit",
    "Metal",
    "QuartzCore",
    "CoreText",
    "CoreGraphics",
    "CoreFoundation",
    "Foundation",
    "ImageIO",
    "UniformTypeIdentifiers",
    "CoreVideo",
    "ApplicationServices",
};

const info_plist =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    \\<plist version="1.0"><dict>
    \\<key>CFBundleIdentifier</key><string>dev.fpcmotif.obelisk.nanoui</string>
    \\<key>CFBundleName</key><string>Obelisk</string>
    \\<key>CFBundleDisplayName</key><string>Obelisk</string>
    \\<key>CFBundleExecutable</key><string>obelisk-native</string>
    \\<key>CFBundlePackageType</key><string>APPL</string>
    \\<key>CFBundleShortVersionString</key><string>0.1.0</string>
    \\<key>CFBundleVersion</key><string>1</string>
    \\<key>LSMinimumSystemVersion</key><string>14.0</string>
    \\<key>NSHighResolutionCapable</key><true/>
    \\</dict></plist>
    \\
;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const nanoui_dep = b.dependency("nanoui", .{
        .target = target,
        .optimize = optimize,
        .@"tester-shares-caches" = true,
    });
    const nanoui_mod = nanoui_dep.module("nanoui");

    // UI-free SQLite + ADR 0007 projection module (`store.zig`).
    // Deliberately does NOT import `nanoui` so storage and projection remain
    // strictly decoupled from windowing and rendering.
    const strip_release = optimize != .debug;

    const store_mod = b.createModule(.{
        .root_source_file = b.path("src/store.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip_release,
        .link_libc = true,
    });
    store_mod.linkSystemLibrary("sqlite3", .{});

    const app_imports: []const std.Build.Module.Import = &.{
        .{ .name = "nanoui", .module = nanoui_mod },
        .{ .name = "store", .module = store_mod },
    };

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .strip = strip_release,
        .link_libc = true,
        .imports = app_imports,
    });
    exe_mod.linkSystemLibrary("sqlite3", .{});
    linkPlatformLibraries(exe_mod);

    const exe = b.addExecutable(.{
        .name = "obelisk-native",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    b.step("run", "Run Obelisk Stage 1 native viewer").dependOn(&run_cmd.step);

    // macOS .app bundle target (`zig build -Doptimize=ReleaseFast bundle`).
    const plist = b.addWriteFiles().add("Info.plist", info_plist);
    const bundle = b.addSystemCommand(&.{
        "/bin/sh",
        "-c",
        "set -e; mkdir -p \"$1/Contents/MacOS\"; cp \"$2\" \"$1/Contents/MacOS/obelisk-native\"; cp \"$3\" \"$1/Contents/Info.plist\"; if [ -x /usr/bin/codesign ]; then /usr/bin/codesign --force --sign - \"$1\" 2>/dev/null || true; fi",
        "bundle",
    });
    const app_dir = bundle.addOutputDirectoryArg("Obelisk.app");
    bundle.addFileArg(exe.getEmittedBin());
    bundle.addFileArg(plist);
    b.step("bundle", "Build zig-out/Obelisk.app").dependOn(&b.addInstallDirectory(.{
        .source_dir = app_dir,
        .install_dir = .prefix,
        .install_subdir = "Obelisk.app",
    }).step);

    // 1. UI-free store unit + fixture DB tests (verifying zero UI coupling).
    const store_unit_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/store_tests.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
            .imports = &.{
                .{ .name = "store", .module = store_mod },
            },
        }),
    });
    store_unit_tests.root_module.linkSystemLibrary("sqlite3", .{});

    const store_inline_tests = b.addTest(.{ .root_module = store_mod });

    // 2. Full application + headless nanoui.ui.Tester frame tests.
    const app_tests_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = app_imports,
    });
    app_tests_mod.linkSystemLibrary("sqlite3", .{});
    linkPlatformLibraries(app_tests_mod);

    const app_tests = b.addTest(.{
        .root_module = app_tests_mod,
    });

    const test_step = b.step("test", "Run headless store, fixture DB, and UI tests");
    test_step.dependOn(&b.addRunArtifact(store_unit_tests).step);
    test_step.dependOn(&b.addRunArtifact(store_inline_tests).step);
    test_step.dependOn(&b.addRunArtifact(app_tests).step);
}

fn linkPlatformLibraries(module: *std.Build.Module) void {
    const owner = module.owner;
    const resolved = module.resolved_target orelse return;
    if (resolved.result.os.tag != .macos) return;
    if (!resolved.query.isNative()) {
        if (std.zig.system.darwin.getSdk(owner.allocator, owner.graph.io, &resolved.result)) |sdk| {
            module.addSystemFrameworkPath(.{ .cwd_relative = owner.pathJoin(&.{ sdk, "System/Library/Frameworks" }) });
            module.addLibraryPath(.{ .cwd_relative = owner.pathJoin(&.{ sdk, "usr/lib" }) });
        }
    }
    for (macos_frameworks) |fw| {
        module.linkFramework(fw, .{});
    }
    module.linkSystemLibrary("objc", .{});
}
