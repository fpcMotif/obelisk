// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

//! Obelisk Stage 1 NanoUI desktop viewer shell (`PRODUCT.md`: calm, exact,
//! auditable). Strictly decoupled from provider semantics (ADR 0007): zero
//! provider branching, zero message-text heuristics, bounded arena-per-slice
//! memory ownership, and zero idle polling.

const std = @import("std");
const nanoui = @import("nanoui");
const store = @import("store");
const theme = @import("theme.zig");
const rebuild = @import("rebuild.zig");

const ui = nanoui.ui;
const types = store.types;

pub const Workspace = enum(usize) {
    sessions = 0,
    memories = 1,
    settings = 2,

    pub fn label(self: Workspace) []const u8 {
        return switch (self) {
            .sessions => "Sessions",
            .memories => "Memories",
            .settings => "Settings",
        };
    }
};

const catalogue_page_size: u32 = 100;
const timeline_window_threshold: usize = 200;
const timeline_window_size: usize = 100;
const tool_output_preview_lines: usize = 20;
const tool_output_preview_bytes: usize = 2048;
const diff_preview_lines: usize = 160;
const message_body_preview_bytes: usize = 24 * 1024;

pub const ViewerApp = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    paths: types.ObeliskPaths,
    open_opts: types.OpenOptions,

    store_handle: ?store.Store = null,
    db_missing: bool = false,
    last_error: ?[]u8 = null,
    status_notice: ?[]u8 = null,

    workspace: Workspace = .sessions,
    light_mode: bool = false,

    // Bounded arena-per-slice ownership: each slice resets `.free_all` on change.
    catalogue_arena: std.heap.ArenaAllocator,
    detail_arena: std.heap.ArenaAllocator,
    memories_arena: std.heap.ArenaAllocator,
    settings_arena: std.heap.ArenaAllocator,

    // Sessions master state.
    session_search_buf: ui.TextBuffer = .{},
    applied_session_query: std.ArrayList(u8) = .empty,
    selected_source: std.ArrayList(u8) = .empty,
    selected_project: std.ArrayList(u8) = .empty,
    include_quiet: bool = false,
    catalogue_limit: u32 = catalogue_page_size,
    catalogue_offset: u32 = 0,
    sources: []const types.SourceSummary = &.{},
    projects: []const types.ProjectSummary = &.{},
    catalogue_page: types.CataloguePage = .{ .rows = &.{}, .total = 0, .used_fts = false },
    total_indexed_sessions: u32 = 0,

    // Session detail timeline state (single active session in `detail_arena`).
    selected_session_id: std.ArrayList(u8) = .empty,
    pending_session_id: std.ArrayList(u8) = .empty,
    has_pending_session: bool = false,
    detail: ?types.SessionDetailSnapshot = null,
    timeline_window_start: usize = 0,
    subagent_timelines: std.StringHashMapUnmanaged([]const types.AssembledMessage) = .empty,

    // Per-session UI disclosure sets (cleared whenever switching sessions).
    expanded_thinking: std.AutoHashMapUnmanaged(u64, void) = .empty,
    expanded_skills: std.AutoHashMapUnmanaged(u64, void) = .empty,
    expanded_tools: std.AutoHashMapUnmanaged(u64, void) = .empty,
    expanded_full_output: std.AutoHashMapUnmanaged(u64, void) = .empty,
    expanded_full_diff: std.AutoHashMapUnmanaged(u64, void) = .empty,
    expanded_raw_json: std.AutoHashMapUnmanaged(u64, void) = .empty,
    expanded_subagents: std.AutoHashMapUnmanaged(u64, void) = .empty,
    expanded_full_body: std.AutoHashMapUnmanaged(u64, void) = .empty,

    // Memories workspace state.
    memory_search_buf: ui.TextBuffer = .{},
    applied_memory_query: std.ArrayList(u8) = .empty,
    selected_memory_project: std.ArrayList(u8) = .empty,
    include_deleted_memories: bool = false,
    active_memory_count: u32 = 0,
    memories: []const types.MemoryRecord = &.{},
    selected_memory_id: std.ArrayList(u8) = .empty,
    pending_memory_id: std.ArrayList(u8) = .empty,
    has_pending_memory: bool = false,
    selected_memory: ?types.MemoryRecord = null,

    // Settings & background rebuild state.
    diagnostics: ?types.StoreDiagnostics = null,
    rebuild_job: rebuild.RebuildJob,
    rebuild_argv_override: ?[]const []const u8 = null,
    rebuild_env_map: ?*const std.process.Environ.Map = null,
    last_rebuild_display: ?[]u8 = null,
    last_rebuild_ok: ?bool = null,
    last_waker: ?rebuild.Waker = null,

    // Deferred dirty flags processed cleanly at the top of a view pass so
    // arena resets never invalidate slices mid-pass.
    reload_requested: bool = false,
    catalogue_dirty: bool = false,
    detail_dirty: bool = false,
    memories_dirty: bool = false,
    settings_dirty: bool = false,
    evict_inactive_arenas: bool = false,
    spotlight_guard_requested: bool = false,

    /// Initializes `ViewerApp` by resolving paths from `env_map` (or the host
    /// environment when `env_map` is null).
    pub fn init(
        gpa: std.mem.Allocator,
        io: std.Io,
        env_map: ?*const std.process.Environ.Map,
        open_opts: types.OpenOptions,
    ) !ViewerApp {
        const resolved = if (env_map) |m|
            try store.paths.resolvePathsFromEnvMap(gpa, m)
        else
            try store.paths.resolvePathsSystem(gpa);
        defer resolved.deinit(gpa);

        var app = try initWithPaths(gpa, io, resolved, open_opts);
        app.rebuild_env_map = env_map;
        return app;
    }

    /// Headless-testable initializer accepting explicit `ObeliskPaths`.
    /// Clones `paths` onto `gpa` so callers retain ownership of `paths`.
    /// At launch, opens SQLite read-only (gracefully handling missing DB),
    /// loads ONLY the initial 100-row catalogue + source/project summaries +
    /// O(1) active memory count, and defers session detail, memory markdown
    /// reads, and diagnostics loads until their workspace is painted.
    pub fn initWithPaths(
        gpa: std.mem.Allocator,
        io: std.Io,
        paths: types.ObeliskPaths,
        open_opts: types.OpenOptions,
    ) !ViewerApp {
        const owned_paths = try clonePaths(gpa, paths);
        errdefer owned_paths.deinit(gpa);

        var self: ViewerApp = .{
            .gpa = gpa,
            .io = io,
            .paths = owned_paths,
            .open_opts = open_opts,
            .catalogue_arena = .init(gpa),
            .detail_arena = .init(gpa),
            .memories_arena = .init(gpa),
            .settings_arena = .init(gpa),
            .rebuild_job = rebuild.RebuildJob.init(gpa, io),
        };
        errdefer self.deinit();

        self.openStoreReadOnly();
        self.loadCatalogueNow();
        self.refreshActiveMemoryCount();
        self.memories_dirty = true;
        self.settings_dirty = true;
        return self;
    }

    pub fn deinit(self: *ViewerApp) void {
        self.rebuild_job.deinit();
        if (self.store_handle) |*st| {
            st.close();
            self.store_handle = null;
        }

        if (self.last_error) |msg| self.gpa.free(msg);
        if (self.status_notice) |msg| self.gpa.free(msg);
        if (self.last_rebuild_display) |msg| self.gpa.free(msg);

        self.session_search_buf.deinit();
        self.applied_session_query.deinit(self.gpa);
        self.selected_source.deinit(self.gpa);
        self.selected_project.deinit(self.gpa);
        self.selected_session_id.deinit(self.gpa);
        self.pending_session_id.deinit(self.gpa);

        self.expanded_thinking.deinit(self.gpa);
        self.expanded_skills.deinit(self.gpa);
        self.expanded_tools.deinit(self.gpa);
        self.expanded_full_output.deinit(self.gpa);
        self.expanded_full_diff.deinit(self.gpa);
        self.expanded_raw_json.deinit(self.gpa);
        self.expanded_subagents.deinit(self.gpa);
        self.expanded_full_body.deinit(self.gpa);

        self.memory_search_buf.deinit();
        self.applied_memory_query.deinit(self.gpa);
        self.selected_memory_project.deinit(self.gpa);
        self.selected_memory_id.deinit(self.gpa);
        self.pending_memory_id.deinit(self.gpa);

        self.catalogue_arena.deinit();
        self.detail_arena.deinit();
        self.memories_arena.deinit();
        self.settings_arena.deinit();
        self.paths.deinit(self.gpa);
    }

    /// Invoked from native menu bar `Reload` item or tests outside `view()`.
    pub fn reloadDatabase(self: *ViewerApp) void {
        self.reloadNow();
        if (self.last_waker) |w| w.wake(w.ctx);
    }

    fn setError(self: *ViewerApp, comptime fmt: []const u8, args: anytype) void {
        if (self.last_error) |old| self.gpa.free(old);
        self.last_error = std.fmt.allocPrint(self.gpa, fmt, args) catch null;
    }

    fn clearError(self: *ViewerApp) void {
        if (self.last_error) |old| self.gpa.free(old);
        self.last_error = null;
    }

    fn setNotice(self: *ViewerApp, comptime fmt: []const u8, args: anytype) void {
        if (self.status_notice) |old| self.gpa.free(old);
        self.status_notice = std.fmt.allocPrint(self.gpa, fmt, args) catch null;
    }

    fn openStoreReadOnly(self: *ViewerApp) void {
        if (self.store_handle) |*existing| {
            existing.close();
            self.store_handle = null;
        }
        self.clearError();

        if (store.Store.openReadOnly(self.gpa, self.paths.db_path, self.open_opts)) |opened| {
            self.store_handle = opened;
            self.db_missing = false;
        } else |err| switch (err) {
            error.DatabaseNotFound => {
                self.db_missing = true;
            },
            else => {
                self.db_missing = false;
                self.setError("Could not open SQLite database at {s}: {s}", .{
                    self.paths.db_path,
                    @errorName(err),
                });
            },
        }
    }

    fn reloadNow(self: *ViewerApp) void {
        self.clearError();
        if (self.store_handle) |*st| {
            st.reopen() catch |err| switch (err) {
                error.DatabaseNotFound => {
                    st.close();
                    self.store_handle = null;
                    self.db_missing = true;
                },
                else => {
                    self.setError("Database reopen failed for {s}: {s}", .{
                        self.paths.db_path,
                        @errorName(err),
                    });
                },
            };
        } else {
            self.openStoreReadOnly();
        }

        self.loadCatalogueNow();
        self.refreshActiveMemoryCount();
        self.detail_dirty = true;
        self.memories_dirty = true;
        self.settings_dirty = true;
        if (self.workspace == .sessions) self.loadDetailNow();
        if (self.workspace == .memories) self.loadMemoriesNow();
        if (self.workspace == .settings) self.loadDiagnosticsNow();
    }

    fn refreshActiveMemoryCount(self: *ViewerApp) void {
        if (self.store_handle) |*st| {
            self.active_memory_count = st.countActiveMemories() catch 0;
        } else {
            self.active_memory_count = 0;
        }
    }

    fn clearDetailDisclosures(self: *ViewerApp) void {
        self.expanded_thinking.clearRetainingCapacity();
        self.expanded_skills.clearRetainingCapacity();
        self.expanded_tools.clearRetainingCapacity();
        self.expanded_full_output.clearRetainingCapacity();
        self.expanded_full_diff.clearRetainingCapacity();
        self.expanded_raw_json.clearRetainingCapacity();
        self.expanded_subagents.clearRetainingCapacity();
        self.expanded_full_body.clearRetainingCapacity();
        self.timeline_window_start = 0;
    }

    fn loadCatalogueNow(self: *ViewerApp) void {
        self.catalogue_dirty = false;
        self.sources = &.{};
        self.projects = &.{};
        self.catalogue_page = .{ .rows = &.{}, .total = 0, .used_fts = false };
        self.total_indexed_sessions = 0;
        _ = self.catalogue_arena.reset(.free_all);

        const st = &(self.store_handle orelse {
            self.selected_session_id.clearRetainingCapacity();
            self.resetDetailArena();
            return;
        });

        const arena = self.catalogue_arena.allocator();
        if (st.listSources(arena)) |srcs| {
            self.sources = srcs;
            var sum: u32 = 0;
            for (srcs) |s| sum +|= s.session_count;
            self.total_indexed_sessions = sum;
        } else |err| {
            self.setError("Failed to list sources: {s}", .{@errorName(err)});
        }

        const src_filter: ?[]const u8 = if (self.selected_source.items.len > 0)
            self.selected_source.items
        else
            null;

        if (st.listProjects(arena, src_filter)) |projs| {
            self.projects = projs;
        } else |err| {
            self.setError("Failed to list projects: {s}", .{@errorName(err)});
        }

        const proj_filter: ?[]const u8 = if (self.selected_project.items.len > 0)
            self.selected_project.items
        else
            null;

        if (st.listCatalogue(arena, .{
            .query = self.applied_session_query.items,
            .project = proj_filter,
            .source = src_filter,
            .include_quiet = self.include_quiet,
            .descending = true,
            .limit = self.catalogue_limit,
            .offset = self.catalogue_offset,
        })) |page| {
            self.catalogue_page = page;
        } else |err| {
            self.setError("Catalogue query failed: {s}", .{@errorName(err)});
        }

        // Preserve selection if still present or explicitly jumped to; otherwise
        // auto-select row 0 when available.
        if (self.selected_session_id.items.len == 0 and self.catalogue_page.rows.len > 0) {
            self.setSelectedSessionIdImmediate(self.catalogue_page.rows[0].id);
        } else if (self.selected_session_id.items.len > 0 and self.catalogue_page.rows.len > 0) {
            var still_visible = false;
            for (self.catalogue_page.rows) |r| {
                if (std.mem.eql(u8, r.id, self.selected_session_id.items)) {
                    still_visible = true;
                    break;
                }
            }
            if (!still_visible and self.applied_session_query.items.len > 0) {
                self.setSelectedSessionIdImmediate(self.catalogue_page.rows[0].id);
            }
        }
    }

    fn resetDetailArena(self: *ViewerApp) void {
        self.detail = null;
        self.subagent_timelines = .empty;
        _ = self.detail_arena.reset(.free_all);
    }

    fn setSelectedSessionIdImmediate(self: *ViewerApp, id: []const u8) void {
        if (std.mem.eql(u8, self.selected_session_id.items, id)) return;
        self.selected_session_id.clearRetainingCapacity();
        self.selected_session_id.appendSlice(self.gpa, id) catch return;
        self.clearDetailDisclosures();
        self.resetDetailArena();
        self.detail_dirty = true;
    }

    fn requestSelectSession(self: *ViewerApp, c: *ui.Context, id: []const u8) void {
        self.pending_session_id.clearRetainingCapacity();
        self.pending_session_id.appendSlice(self.gpa, id) catch return;
        self.has_pending_session = true;
        c.changed = true;
    }

    fn requestSelectMemory(self: *ViewerApp, c: *ui.Context, id: []const u8) void {
        self.pending_memory_id.clearRetainingCapacity();
        self.pending_memory_id.appendSlice(self.gpa, id) catch return;
        self.has_pending_memory = true;
        c.changed = true;
    }

    fn loadDetailNow(self: *ViewerApp) void {
        self.detail_dirty = false;
        self.resetDetailArena();

        if (self.selected_session_id.items.len == 0) return;
        const st = &(self.store_handle orelse return);
        const arena = self.detail_arena.allocator();

        if (st.loadSessionDetail(arena, self.selected_session_id.items)) |snap| {
            self.detail = snap;
        } else |err| {
            self.setError("Failed to load session '{s}': {s}", .{
                self.selected_session_id.items,
                @errorName(err),
            });
        }
    }

    fn ensureSubagentLoaded(self: *ViewerApp, agent_id: []const u8) ?[]const types.AssembledMessage {
        if (self.subagent_timelines.get(agent_id)) |cached| return cached;
        const st = &(self.store_handle orelse return null);
        const arena = self.detail_arena.allocator();
        const msgs = st.loadSubagentMessages(arena, agent_id) catch |err| {
            self.setError("Failed to load subagent '{s}': {s}", .{ agent_id, @errorName(err) });
            return null;
        };
        const owned_key = arena.dupe(u8, agent_id) catch return msgs;
        self.subagent_timelines.put(arena, owned_key, msgs) catch {};
        return msgs;
    }

    fn loadMemoriesNow(self: *ViewerApp) void {
        self.memories_dirty = false;
        self.memories = &.{};
        self.selected_memory = null;
        _ = self.memories_arena.reset(.free_all);

        const st = &(self.store_handle orelse return);
        const arena = self.memories_arena.allocator();

        const proj_filter: ?[]const u8 = if (self.selected_memory_project.items.len > 0)
            self.selected_memory_project.items
        else
            null;

        if (st.listMemories(arena, .{
            .query = self.applied_memory_query.items,
            .project = proj_filter,
            .include_deleted = self.include_deleted_memories,
            .limit = 100,
        })) |records| {
            self.memories = records;
        } else |err| {
            self.setError("Failed to query memories: {s}", .{@errorName(err)});
            return;
        }

        if (self.selected_memory_id.items.len > 0) {
            for (self.memories) |rec| {
                if (std.mem.eql(u8, rec.id, self.selected_memory_id.items)) {
                    self.selected_memory = rec;
                    break;
                }
            }
            if (self.selected_memory == null) {
                if (st.getMemory(arena, self.selected_memory_id.items) catch null) |fetched| {
                    if (self.include_deleted_memories or fetched.deleted_at == null) {
                        self.selected_memory = fetched;
                    }
                }
            }
        }
        if (self.selected_memory == null and self.memories.len > 0) {
            self.selected_memory_id.clearRetainingCapacity();
            self.selected_memory_id.appendSlice(self.gpa, self.memories[0].id) catch {};
            self.selected_memory = self.memories[0];
        }
    }

    fn loadDiagnosticsNow(self: *ViewerApp) void {
        self.settings_dirty = false;
        self.diagnostics = null;
        _ = self.settings_arena.reset(.free_all);

        const arena = self.settings_arena.allocator();
        if (self.store_handle) |*st| {
            if (st.diagnostics(arena, self.paths.data_dir)) |diag| {
                self.diagnostics = diag;
                return;
            } else |err| {
                self.setError("Diagnostics query failed: {s}", .{@errorName(err)});
            }
        }

        // Populate path & Spotlight guard diagnostics even before DB exists.
        self.diagnostics = .{
            .db_path = arena.dupe(u8, self.paths.db_path) catch self.paths.db_path,
            .db_exists = false,
            .read_only = true,
            .metadata_never_index_present = store.paths.hasMetadataNeverIndex(self.paths.data_dir),
        };
    }

    fn startRebuildJob(self: *ViewerApp, c: *ui.Context) void {
        const waker: ?rebuild.Waker = if (c.waker) |w|
            .{ .ctx = w.ctx, .wake = w.wake }
        else
            null;

        const started = self.rebuild_job.start(
            self.rebuild_argv_override,
            self.rebuild_env_map,
            waker,
        ) catch |err| {
            self.setError("Could not spawn background rebuild thread: {s}", .{@errorName(err)});
            c.changed = true;
            return;
        };

        if (started) {
            self.setNotice("Running obelisk --build in background…", .{});
            c.changed = true;
        }
    }

    fn harvestCompletedRebuild(self: *ViewerApp, c: *ui.Context) void {
        const maybe_res = self.rebuild_job.pollResult() catch |err| {
            self.setError("Failed to collect rebuild output: {s}", .{@errorName(err)});
            return;
        };
        var res = maybe_res orelse return;
        defer res.deinit(self.gpa);

        if (self.last_rebuild_display) |old| self.gpa.free(old);
        self.last_rebuild_display = res.formatDisplay(self.gpa) catch null;
        self.last_rebuild_ok = res.ok;

        if (res.ok) {
            self.setNotice("Index rebuild completed; reopened SQLite database.", .{});
        } else if (res.error_message) |msg| {
            self.setNotice("{s}", .{msg});
        } else {
            self.setNotice("Index rebuild exited with errors.", .{});
        }

        self.reloadNow();
        c.changed = true;
    }

    fn syncFrameState(self: *ViewerApp, c: *ui.Context) void {
        if (c.waker) |w| {
            self.last_waker = .{ .ctx = w.ctx, .wake = w.wake };
        }

        self.harvestCompletedRebuild(c);

        if (self.spotlight_guard_requested) {
            self.spotlight_guard_requested = false;
            if (store.paths.ensureMetadataNeverIndex(self.paths.data_dir)) |_| {
                self.setNotice("Created {s}", .{self.paths.metadata_never_index_path});
                self.settings_dirty = true;
            } else |err| {
                self.setError("Could not create .metadata_never_index in {s}: {s}", .{
                    self.paths.data_dir,
                    @errorName(err),
                });
            }
        }

        if (self.reload_requested) {
            self.reload_requested = false;
            self.reloadNow();
        }

        if (self.has_pending_session) {
            self.has_pending_session = false;
            self.setSelectedSessionIdImmediate(self.pending_session_id.items);
        }

        if (self.has_pending_memory) {
            self.has_pending_memory = false;
            self.selected_memory_id.clearRetainingCapacity();
            self.selected_memory_id.appendSlice(self.gpa, self.pending_memory_id.items) catch {};
            self.selected_memory = null;
            for (self.memories) |rec| {
                if (std.mem.eql(u8, rec.id, self.selected_memory_id.items)) {
                    self.selected_memory = rec;
                    break;
                }
            }
            if (self.selected_memory == null) self.memories_dirty = true;
        }

        if (self.evict_inactive_arenas) {
            self.evict_inactive_arenas = false;
            if (self.workspace != .memories and !self.memories_dirty) {
                self.memories = &.{};
                self.selected_memory = null;
                _ = self.memories_arena.reset(.free_all);
                self.memories_dirty = true;
            }
            if (self.workspace != .settings and !self.settings_dirty) {
                self.diagnostics = null;
                _ = self.settings_arena.reset(.free_all);
                self.settings_dirty = true;
            }
        }

        if (self.catalogue_dirty) self.loadCatalogueNow();
        if (self.workspace == .sessions and self.detail_dirty) self.loadDetailNow();
        if (self.workspace == .memories and self.memories_dirty) self.loadMemoriesNow();
        if (self.workspace == .settings and self.settings_dirty) self.loadDiagnosticsNow();
    }

    fn isSearchFieldFocused(self: *const ViewerApp, c: *const ui.Context) bool {
        if (c.focus_is_text or c.focused_text != null) return true;
        if (c.focus != 0) {
            if (self.session_search_buf.last_id != 0 and c.focus == self.session_search_buf.last_id) return true;
            if (self.memory_search_buf.last_id != 0 and c.focus == self.memory_search_buf.last_id) return true;
        }
        return false;
    }

    fn focusActiveSearch(self: *ViewerApp, c: *ui.Context) void {
        switch (self.workspace) {
            .sessions => self.session_search_buf.focus(),
            .memories => self.memory_search_buf.focus(),
            .settings => {
                self.workspace = .sessions;
                self.evict_inactive_arenas = true;
                self.session_search_buf.focus();
            },
        }
        c.input.chars = "";
        c.input.ops = &.{};
        c.changed = true;
    }

    fn switchWorkspace(self: *ViewerApp, c: *ui.Context, target: Workspace) void {
        if (self.workspace == target) return;
        self.workspace = target;
        self.evict_inactive_arenas = true;
        c.focus = 0;
        c.changed = true;
    }

    fn handleShortcuts(self: *ViewerApp, c: *ui.Context) void {
        // Modifier shortcuts work globally, even while editing search text.
        if (c.shortcut(.{ .key = '1', .cmd = true })) {
            self.switchWorkspace(c, .sessions);
            return;
        }
        if (c.shortcut(.{ .key = '2', .cmd = true })) {
            self.switchWorkspace(c, .memories);
            return;
        }
        if (c.shortcut(.{ .key = '3', .cmd = true })) {
            self.switchWorkspace(c, .settings);
            return;
        }
        if (c.shortcut(.{ .key = 'r', .cmd = true })) {
            self.reload_requested = true;
            c.changed = true;
            return;
        }
        if (c.shortcut(.{ .key = 'f', .cmd = true })) {
            self.focusActiveSearch(c);
            return;
        }

        // Single-key shortcuts (`1`, `2`, `3`, `/`) apply only when no text
        // field owns keyboard focus.
        if (self.isSearchFieldFocused(c)) return;

        if (c.shortcut(.{ .key = '1' })) {
            self.switchWorkspace(c, .sessions);
            return;
        }
        if (c.shortcut(.{ .key = '2' })) {
            self.switchWorkspace(c, .memories);
            return;
        }
        if (c.shortcut(.{ .key = '3' })) {
            self.switchWorkspace(c, .settings);
            return;
        }
        if (c.shortcut(.{ .key = '/' })) {
            self.focusActiveSearch(c);
            return;
        }

        if (!c.input.cmd and !c.input.ctrl and !c.input.alt and c.input.chars.len == 1) {
            switch (c.input.chars[0]) {
                '1' => {
                    c.input.chars = "";
                    self.switchWorkspace(c, .sessions);
                },
                '2' => {
                    c.input.chars = "";
                    self.switchWorkspace(c, .memories);
                },
                '3' => {
                    c.input.chars = "";
                    self.switchWorkspace(c, .settings);
                },
                '/' => {
                    self.focusActiveSearch(c);
                },
                else => {},
            }
        }
    }

    /// Root immediate-mode view entry point (`ui.View.init(&viewer, ViewerApp.view)`).
    pub fn view(self: *ViewerApp, c: *ui.Context) void {
        if (self.light_mode) {
            c.theme = theme.light();
            c.theme_chosen = theme.light();
        } else {
            c.theme = theme.dark();
            c.theme_chosen = theme.dark();
        }
        const p = theme.paletteFor(c);
        c.focus_ring = .{ .color = p.accent_bright, .width = 2 };

        self.handleShortcuts(c);
        self.syncFrameState(c);

        const root = ui.div(c).column().sizeFull().bg(p.canvas);
        defer root.end();

        self.renderTopBar(c, p);
        self.renderBannerBar(c, p);

        const body = ui.div(c).row().wFull().grow().clip();
        defer body.end();

        switch (self.workspace) {
            .sessions => self.renderSessionsWorkspace(c, p),
            .memories => self.renderMemoriesWorkspace(c, p),
            .settings => self.renderSettingsWorkspace(c, p),
        }
    }

    fn renderTopBar(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        const bar = ui.div(c)
            .row()
            .wFull()
            .h(46)
            .px(16)
            .gap(12)
            .itemsCenter()
            .bg(p.sidebar)
            .border(p.border);
        defer bar.end();

        // Brand mark & layout pill.
        {
            const brand = ui.div(c).row().gap(8).itemsCenter();
            defer brand.end();

            const dot = ui.div(c).w(10).h(10).rounded(3).bg(p.accent);
            dot.end();
            ui.text(c, "Obelisk", .{ .size = 15, .weight = .bold, .color = p.text_primary });
            ui.badge(c, self.paths.layout.label(), p.accent_bright);
        }

        // Primary workspace navigation tabs (`Sessions`, `Memories`, `Settings`)
        // with standalone exact labels + live count badges.
        {
            const nav = ui.div(c).row().gap(4).p(3).rounded(9).bg(p.canvas).border(p.border).itemsCenter();
            defer nav.end();

            const sessions_count = if (self.applied_session_query.items.len > 0 or
                self.selected_source.items.len > 0 or
                self.selected_project.items.len > 0)
                self.catalogue_page.total
            else if (self.total_indexed_sessions > 0)
                self.total_indexed_sessions
            else
                self.catalogue_page.total;

            const memories_count: u32 = if (!self.memories_dirty)
                @intCast(self.memories.len)
            else
                self.active_memory_count;

            self.renderWorkspaceTab(c, p, .sessions, sessions_count, "1");
            self.renderWorkspaceTab(c, p, .memories, memories_count, "2");
            self.renderWorkspaceTab(c, p, .settings, null, "3");
        }

        ui.spacer(c);

        if (self.rebuild_job.isRunning()) {
            const prog = ui.div(c).row().gap(6).px(10).py(4).rounded(6).bg(p.warning_bg).itemsCenter();
            defer prog.end();
            ui.text(c, "Rebuilding index…", .{ .size = 12, .weight = .semibold, .color = p.warning });
        } else if (self.db_missing) {
            ui.badge(c, "No Index DB", p.warning);
        } else {
            ui.badge(c, "Read-Only WAL", p.diff_add_fg);
        }

        ui.key(c, "top-theme-toggle");
        if (ui.button(c, if (self.light_mode) "Dark" else "Light", .{
            .variant = .ghost,
            .size = 12,
        }).clicked) {
            self.light_mode = !self.light_mode;
            c.changed = true;
        }

        ui.key(c, "top-reload-btn");
        if (ui.button(c, "Reload", .{
            .variant = .secondary,
            .size = 12.5,
        }).clicked) {
            self.reload_requested = true;
            c.changed = true;
        }
    }

    fn renderWorkspaceTab(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        ws: Workspace,
        count: ?u32,
        shortcut_hint: []const u8,
    ) void {
        ui.key(c, ws.label());
        const active = self.workspace == ws;
        const tab = ui.div(c)
            .row()
            .gap(6)
            .px(12)
            .py(5)
            .rounded(7)
            .itemsCenter()
            .control()
            .bg(if (active) p.elevated else p.elevated.alpha(0))
            .hover(p.elevated_hover);
        if (active) _ = tab.border(p.border_strong);
        const it = tab.interaction();
        defer tab.end();

        c.addA11y(tab.index, .radio_button, ws.label(), "", active, true);
        if (it.clicked and !active) {
            self.switchWorkspace(c, ws);
        }

        ui.text(c, ws.label(), .{
            .size = 13,
            .weight = if (active) .semibold else .medium,
            .color = if (active) p.text_primary else p.text_muted,
        });

        if (count) |n| {
            const pill = ui.div(c)
                .px(6)
                .py(1)
                .rounded(8)
                .bg(if (active) p.accent.alpha(0.22) else p.surface);
            defer pill.end();
            ui.textf(c, .{
                .size = 11,
                .weight = .semibold,
                .tabular = true,
                .color = if (active) p.accent_bright else p.text_muted,
            }, "{d}", .{n});
        }

        ui.kbd(c, shortcut_hint);
    }

    fn renderBannerBar(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        if (self.last_error) |err_msg| {
            const bar = ui.div(c)
                .row()
                .wFull()
                .px(16)
                .py(7)
                .gap(10)
                .itemsCenter()
                .bg(p.diff_del_bg)
                .border(p.diff_del_fg.alpha(0.4));
            defer bar.end();

            ui.badge(c, "Error", p.diff_del_fg);
            ui.text(c, err_msg, .{ .size = 12.5, .color = p.text_primary, .truncate = .ellipsis });
            ui.spacer(c);
            if (ui.button(c, "Dismiss", .{ .variant = .ghost, .size = 11.5 }).clicked) {
                self.clearError();
                c.changed = true;
            }
        } else if (self.status_notice) |note| {
            const bar = ui.div(c)
                .row()
                .wFull()
                .px(16)
                .py(6)
                .gap(10)
                .itemsCenter()
                .bg(p.elevated)
                .border(p.border);
            defer bar.end();

            ui.text(c, note, .{ .size = 12, .color = p.text_muted, .truncate = .ellipsis });
            ui.spacer(c);
            if (ui.button(c, "Dismiss", .{ .variant = .ghost, .size = 11 }).clicked) {
                if (self.status_notice) |old| self.gpa.free(old);
                self.status_notice = null;
                c.changed = true;
            }
        }
    }

    // =========================================================================
    // 1. Sessions Workspace (Left Master Catalogue + Right Detail Timeline)
    // =========================================================================

    fn renderSessionsWorkspace(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        self.renderSessionsMasterPane(c, p);
        _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .fill, .background = p.border }, .none, "sessions-split");
        self.renderSessionDetailPane(c, p);
    }

    fn renderSessionsMasterPane(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        const master = ui.div(c)
            .column()
            .w(372)
            .hFull()
            .bg(p.sidebar)
            .clip();
        defer master.end();

        // Search & filter controls header.
        {
            const controls = ui.div(c).column().wFull().p(12).gap(8).border(p.border);
            defer controls.end();

            // Search input row.
            {
                const srow = ui.div(c).row().wFull().gap(6).itemsCenter();
                defer srow.end();

                ui.key(c, "sessions-search-input");
                _ = ui.textField(c, &self.session_search_buf, .{
                    .placeholder = "Search sessions & messages (/)…",
                    .width = .fill,
                    .size = 13,
                });
                const current_q = std.mem.trim(u8, self.session_search_buf.text(), " \t\r\n");
                if (!std.mem.eql(u8, current_q, self.applied_session_query.items)) {
                    self.applied_session_query.clearRetainingCapacity();
                    self.applied_session_query.appendSlice(self.gpa, current_q) catch {};
                    self.catalogue_offset = 0;
                    self.catalogue_dirty = true;
                    c.changed = true;
                }

                if (self.session_search_buf.text().len > 0) {
                    ui.key(c, "sessions-clear-search");
                    if (ui.button(c, "Clear", .{ .variant = .ghost, .size = 11.5 }).clicked) {
                        self.session_search_buf.clear();
                        self.applied_session_query.clearRetainingCapacity();
                        self.catalogue_offset = 0;
                        self.catalogue_dirty = true;
                        c.changed = true;
                    }
                }
            }

            // FTS5 active indicator & result count.
            if (self.applied_session_query.items.len > 0) {
                const fts_row = ui.div(c).row().wFull().gap(6).itemsCenter();
                defer fts_row.end();

                if (self.catalogue_page.used_fts) {
                    ui.badge(c, "FTS5", p.accent_bright);
                }
                ui.textf(c, .{ .size = 11.5, .color = p.text_muted, .tabular = true }, "{d} matching sessions", .{
                    self.catalogue_page.total,
                });
            }

            // Source filter pills (`All` + pure data from `listSources()`, zero provider branching).
            {
                const src_strip = ui.div(c).row().wFull().gap(5).itemsCenter();
                c.node(src_strip.index).style.scroll_x = true;
                c.node(src_strip.index).style.scroll_bar = false;
                defer src_strip.end();

                self.renderSourceFilterPill(c, p, "All", null, self.selected_source.items.len == 0);
                for (self.sources) |src| {
                    const is_sel = std.mem.eql(u8, self.selected_source.items, src.source);
                    self.renderSourceFilterPill(c, p, src.source, src.session_count, is_sel);
                }
            }

            // Project filter pills (`All Projects` + `listProjects()`).
            if (self.projects.len > 0 or self.selected_project.items.len > 0) {
                const proj_strip = ui.div(c).row().wFull().gap(5).itemsCenter();
                c.node(proj_strip.index).style.scroll_x = true;
                c.node(proj_strip.index).style.scroll_bar = false;
                defer proj_strip.end();

                self.renderProjectFilterPill(
                    c,
                    p,
                    "All Projects",
                    self.selected_project.items.len == 0,
                    false,
                );
                for (self.projects) |proj| {
                    const is_sel = std.mem.eql(u8, self.selected_project.items, proj.project);
                    self.renderProjectFilterPill(c, p, proj.project, is_sel, false);
                }
            }

            // Quiet / untitled toggle & count summary row.
            {
                const opt_row = ui.div(c).row().wFull().itemsCenter();
                defer opt_row.end();

                ui.key(c, "include-untitled-checkbox");
                if (ui.checkbox(c, "Include untitled", &self.include_quiet)) {
                    self.catalogue_offset = 0;
                    self.catalogue_dirty = true;
                    c.changed = true;
                }
                ui.spacer(c);
                ui.textf(c, .{ .size = 11.5, .color = p.text_muted, .tabular = true }, "{d} total", .{
                    self.catalogue_page.total,
                });
            }
        }

        // Virtualized sessions list (`ui.list` with strictly uniform row height).
        if (self.catalogue_page.rows.len == 0) {
            const empty_box = ui.div(c).column().wFull().grow().p(20).gap(8).itemsCenter().justifyCenter();
            defer empty_box.end();

            if (self.db_missing) {
                ui.text(c, "No index database yet", .{ .size = 14, .weight = .semibold, .color = p.text_primary });
                ui.text(c, "Run obelisk --build from Settings to index local transcripts.", .{
                    .size = 12,
                    .color = p.text_muted,
                    .wrap = true,
                });
            } else if (self.applied_session_query.items.len > 0) {
                ui.text(c, "No matching sessions", .{ .size = 14, .weight = .semibold, .color = p.text_primary });
                ui.text(c, "Try broadening your search terms or clearing source/project filters.", .{
                    .size = 12,
                    .color = p.text_muted,
                    .wrap = true,
                });
            } else {
                ui.text(c, "No sessions in view", .{ .size = 14, .weight = .semibold, .color = p.text_primary });
                if (!self.include_quiet) {
                    ui.text(c, "Enable \"Include untitled\" to inspect quiet or untitled sessions.", .{
                        .size = 12,
                        .color = p.text_muted,
                        .wrap = true,
                    });
                }
            }
        } else {
            const row_h: f32 = if (self.catalogue_page.used_fts) 90 else 66;
            const list_wrap = ui.div(c).column().wFull().grow().clip();
            defer list_wrap.end();

            ui.key(c, "sessions-virtual-list");
            var rows = ui.list(c, .{
                .count = self.catalogue_page.rows.len,
                .row_height = row_h,
                .gap = 4,
                .padding = .all(8),
            });
            while (rows.next()) |idx| {
                const row = self.catalogue_page.rows[idx];
                self.renderSessionListRow(c, p, row, row_h, self.catalogue_page.used_fts);
            }
            rows.end();
        }

        // Pagination footer when `total > limit`.
        if (self.catalogue_page.total > self.catalogue_limit) {
            const pager = ui.div(c)
                .row()
                .wFull()
                .px(12)
                .py(8)
                .gap(8)
                .itemsCenter()
                .bg(p.surface)
                .border(p.border);
            defer pager.end();

            const start_n = self.catalogue_offset + 1;
            const end_n = @min(
                self.catalogue_page.total,
                self.catalogue_offset + @as(u32, @intCast(self.catalogue_page.rows.len)),
            );
            ui.textf(c, .{ .size = 11.5, .color = p.text_muted, .tabular = true }, "{d}–{d} of {d}", .{
                start_n,
                end_n,
                self.catalogue_page.total,
            });
            ui.spacer(c);

            ui.key(c, "catalogue-prev-page");
            if (ui.button(c, "Prev", .{
                .variant = .secondary,
                .size = 11.5,
                .disabled = self.catalogue_offset == 0,
            }).clicked) {
                self.catalogue_offset -|= self.catalogue_limit;
                self.catalogue_dirty = true;
                c.changed = true;
            }

            ui.key(c, "catalogue-next-page");
            if (ui.button(c, "Next", .{
                .variant = .secondary,
                .size = 11.5,
                .disabled = self.catalogue_offset + self.catalogue_limit >= self.catalogue_page.total,
            }).clicked) {
                self.catalogue_offset += self.catalogue_limit;
                self.catalogue_dirty = true;
                c.changed = true;
            }
        }
    }

    fn renderSourceFilterPill(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        label_str: []const u8,
        count: ?u32,
        selected: bool,
    ) void {
        ui.key(c, c.print("src-pill-{s}", .{label_str}));
        const pill = ui.div(c)
            .row()
            .gap(4)
            .px(9)
            .py(3.5)
            .rounded(12)
            .itemsCenter()
            .control()
            .bg(if (selected) p.accent_tint else p.elevated)
            .border(if (selected) p.accent else p.border)
            .hover(p.elevated_hover);
        const it = pill.interaction();
        defer pill.end();

        if (it.clicked) {
            self.selected_source.clearRetainingCapacity();
            if (!std.mem.eql(u8, label_str, "All")) {
                self.selected_source.appendSlice(self.gpa, label_str) catch {};
            }
            self.catalogue_offset = 0;
            self.catalogue_dirty = true;
            c.changed = true;
        }

        const col = if (std.mem.eql(u8, label_str, "All"))
            (if (selected) p.accent_bright else p.text_primary)
        else
            theme.sourceColor(c.theme.dark, label_str);

        ui.text(c, label_str, .{
            .size = 11.5,
            .weight = if (selected) .semibold else .medium,
            .color = if (selected) col else p.text_muted,
        });
        if (count) |n| {
            ui.textf(c, .{ .size = 10.5, .tabular = true, .color = p.text_muted }, "{d}", .{n});
        }
    }

    fn renderProjectFilterPill(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        proj_name: []const u8,
        selected: bool,
        for_memories: bool,
    ) void {
        ui.key(c, c.print("proj-pill-{d}-{s}", .{ @intFromBool(for_memories), proj_name }));
        const pill = ui.div(c)
            .row()
            .px(8)
            .py(3)
            .rounded(6)
            .itemsCenter()
            .control()
            .bg(if (selected) p.accent_tint else p.canvas)
            .border(if (selected) p.accent else p.border)
            .hover(p.elevated_hover);
        const it = pill.interaction();
        defer pill.end();

        if (it.clicked) {
            const target = if (for_memories) &self.selected_memory_project else &self.selected_project;
            target.clearRetainingCapacity();
            if (!std.mem.eql(u8, proj_name, "All Projects")) {
                target.appendSlice(self.gpa, proj_name) catch {};
            }
            if (for_memories) {
                self.memories_dirty = true;
            } else {
                self.catalogue_offset = 0;
                self.catalogue_dirty = true;
            }
            c.changed = true;
        }

        ui.text(c, proj_name, .{
            .size = 11,
            .weight = if (selected) .semibold else .regular,
            .color = if (selected) p.accent_bright else p.text_muted,
        });
    }

    fn renderSessionListRow(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        row: types.SessionSummary,
        row_h: f32,
        show_fts: bool,
    ) void {
        const selected = std.mem.eql(u8, self.selected_session_id.items, row.id);
        const card = ui.div(c)
            .column()
            .wFull()
            .h(row_h)
            .px(10)
            .py(7)
            .gap(4)
            .rounded(8)
            .clip()
            .control()
            .bg(if (selected) p.accent_tint else p.elevated)
            .border(if (selected) p.accent else p.border)
            .hover(if (selected) p.accent_tint else p.elevated_hover);
        const it = card.interaction();
        defer card.end();

        if (it.clicked) {
            self.requestSelectSession(c, row.id);
        }

        // Row line 1: Title + source pill (+ match count when FTS active).
        {
            const top = ui.div(c).row().wFull().gap(6).itemsCenter();
            defer top.end();

            const title_str = nonEmptyOr(row.title, "(untitled session)");
            const title_box = ui.div(c).row().grow().clip();
            ui.text(c, title_str, .{
                .size = 13,
                .weight = if (selected) .semibold else .medium,
                .color = if (row.title != null and row.title.?.len > 0) p.text_primary else p.text_muted,
                .truncate = .ellipsis,
            });
            title_box.end();

            if (show_fts and row.fts_match_count > 0) {
                ui.badge(c, c.print("{d} hits", .{row.fts_match_count}), p.accent_bright);
            }
            ui.badge(c, row.source, theme.sourceColor(c.theme.dark, row.source));
        }

        // Row line 2: project, git_branch, message count, timestamp.
        {
            const meta = ui.div(c).row().wFull().gap(6).itemsCenter().clip();
            defer meta.end();

            if (nonEmpty(row.project)) |proj| {
                ui.text(c, proj, .{ .size = 11, .weight = .medium, .color = p.text_muted, .truncate = .ellipsis });
            }
            if (nonEmpty(row.git_branch)) |branch| {
                ui.text(c, branch, .{ .size = 10.5, .mono = true, .color = p.accent_bright, .truncate = .ellipsis });
            }
            ui.spacer(c);
            ui.textf(c, .{ .size = 11, .tabular = true, .color = p.text_muted }, "{d} msgs", .{row.message_count});
            if (nonEmpty(row.ended_at orelse row.started_at)) |ts| {
                ui.text(c, compactTimestamp(ts), .{ .size = 10.5, .tabular = true, .color = p.text_muted });
            }
        }

        // Row line 3 (FTS5 mode): single-line snippet preview.
        if (show_fts) {
            const snip_raw = nonEmptyOr(row.fts_snippet, "");
            const snip = compactSingleLine(c.alloc(), snip_raw, 140);
            const snip_box = ui.div(c).row().wFull().px(6).py(2).rounded(4).bg(p.code_bg).clip();
            defer snip_box.end();
            ui.text(c, if (snip.len > 0) snip else "(matched message)", .{
                .size = 11,
                .color = p.text_primary,
                .truncate = .ellipsis,
            });
        }
    }

    // =========================================================================
    // Session Detail Timeline (Right Pane — Zero Provider Branching per ADR 0007)
    // =========================================================================

    fn renderSessionDetailPane(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        const pane = ui.div(c).column().grow().hFull().bg(p.canvas).clip();
        defer pane.end();

        if (self.db_missing) {
            self.renderOnboardingEmptyState(c, p);
            return;
        }

        const snap = self.detail orelse {
            const empty_box = ui.div(c).column().sizeFull().itemsCenter().justifyCenter().gap(8);
            defer empty_box.end();
            ui.text(c, "Select a session to inspect its canonical timeline", .{
                .size = 14,
                .weight = .medium,
                .color = p.text_muted,
            });
            return;
        };

        const sess = snap.session orelse {
            const empty_box = ui.div(c).column().sizeFull().itemsCenter().justifyCenter().gap(8);
            defer empty_box.end();
            ui.text(c, "Session record not found in index", .{
                .size = 14,
                .weight = .medium,
                .color = p.text_muted,
            });
            return;
        };

        // Session Detail Header Bar.
        {
            const hdr = ui.div(c)
                .column()
                .wFull()
                .px(20)
                .py(14)
                .gap(8)
                .bg(p.surface)
                .border(p.border);
            defer hdr.end();

            // Title + Copy ID action.
            {
                const trow = ui.div(c).row().wFull().gap(12).itemsCenter();
                defer trow.end();

                const tbox = ui.div(c).row().grow().clip();
                ui.text(c, nonEmptyOr(sess.title, "(untitled session)"), .{
                    .size = 17,
                    .weight = .bold,
                    .color = p.text_primary,
                    .truncate = .ellipsis,
                });
                tbox.end();

                ui.badge(c, sess.source, theme.sourceColor(c.theme.dark, sess.source));
                if (nonEmpty(sess.started_by)) |sb| {
                    ui.badge(c, c.print("started_by:{s}", .{sb}), p.warning);
                }

                ui.key(c, "copy-session-id-btn");
                if (ui.button(c, "Copy ID", .{ .variant = .secondary, .size = 12 }).clicked) {
                    c.clipboard.write(c.clipboard.ctx, sess.id);
                    self.setNotice("Copied session ID: {s}", .{sess.id});
                    c.changed = true;
                }
            }

            // Provenance metadata strip.
            {
                const mrow = ui.div(c).row().wFull().gap(12).itemsCenter().clip();
                defer mrow.end();

                ui.text(c, sess.id, .{ .size = 11.5, .mono = true, .color = p.text_muted, .truncate = .middle });

                if (nonEmpty(sess.project)) |proj| {
                    ui.badge(c, proj, p.info);
                }
                if (nonEmpty(sess.git_branch)) |br| {
                    ui.badge(c, br, p.accent_bright);
                }

                if (nonEmpty(sess.started_at)) |st_at| {
                    if (nonEmpty(sess.ended_at)) |end_at| {
                        ui.textf(c, .{ .size = 11.5, .tabular = true, .color = p.text_muted }, "{s} -> {s}", .{
                            compactTimestamp(st_at),
                            compactTimestamp(end_at),
                        });
                    } else {
                        ui.text(c, compactTimestamp(st_at), .{ .size = 11.5, .tabular = true, .color = p.text_muted });
                    }
                }

                ui.spacer(c);

                ui.textf(c, .{ .size = 11.5, .tabular = true, .color = p.text_muted }, "{d} turns", .{
                    snap.messages.len,
                });
                if (snap.subagents.len > 0) {
                    ui.textf(c, .{ .size = 11.5, .tabular = true, .color = p.accent_bright }, "{d} subagents", .{
                        snap.subagents.len,
                    });
                }
                if (snap.workflows.len > 0) {
                    ui.textf(c, .{ .size = 11.5, .tabular = true, .color = p.diff_add_fg }, "{d} workflows", .{
                        snap.workflows.len,
                    });
                }
            }
        }

        // Windowing controls for multi-hundred / multi-thousand-turn sessions so
        // frame node count remains strictly O(window).
        const total_msgs = snap.messages.len;
        const windowed = total_msgs > timeline_window_threshold;
        if (self.timeline_window_start >= total_msgs) self.timeline_window_start = 0;
        const win_start = if (windowed) self.timeline_window_start else 0;
        const win_end = if (windowed) @min(total_msgs, win_start + timeline_window_size) else total_msgs;

        if (windowed) {
            self.renderTimelineWindowBar(c, p, win_start, win_end, total_msgs);
        }

        // Scrollable canonical timeline.
        ui.key(c, c.print("session-timeline-scroll-{s}-{d}", .{ sess.id, win_start }));
        ui.scroll(c, .{
            .width = .fill,
            .height = .fill,
            .padding = .xy(20, 16),
            .gap = 12,
        });
        defer ui.end(c);

        // Session-level Summaries (`snap.summaries`).
        if (snap.summaries.len > 0) {
            for (snap.summaries, 0..) |sum, sidx| {
                self.renderSummaryCard(c, p, sum, sidx);
            }
        }

        // Unattached session-level Workflows (`parent_tool_use_id == null` or not
        // attached to any tool call).
        for (snap.workflows, 0..) |wf, widx| {
            if (!workflowAttachedToAnyTool(snap.messages, wf)) {
                ui.key(c, c.print("top-wf-{s}-{d}", .{ wf.run_id, widx }));
                self.renderWorkflowCard(c, p, wf);
            }
        }

        if (snap.messages.len == 0) {
            const ecard = ui.div(c).column().wFull().p(20).rounded(10).bg(p.surface).border(p.border).gap(4);
            defer ecard.end();
            ui.text(c, "No visible messages in this session", .{
                .size = 13.5,
                .weight = .medium,
                .color = p.text_muted,
            });
        } else {
            for (snap.messages[win_start..win_end], win_start..) |msg, midx| {
                self.renderTimelineMessage(c, p, msg, midx, false);
            }
        }
    }

    fn renderTimelineWindowBar(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        win_start: usize,
        win_end: usize,
        total: usize,
    ) void {
        const bar = ui.div(c)
            .row()
            .wFull()
            .px(20)
            .py(7)
            .gap(8)
            .itemsCenter()
            .bg(p.elevated)
            .border(p.border);
        defer bar.end();

        ui.textf(c, .{ .size = 12, .weight = .medium, .tabular = true, .color = p.text_primary }, "Showing turns {d}–{d} of {d}", .{
            win_start + 1,
            win_end,
            total,
        });
        ui.spacer(c);

        if (ui.button(c, "First", .{ .variant = .ghost, .size = 11.5, .disabled = win_start == 0 }).clicked) {
            self.timeline_window_start = 0;
            c.changed = true;
        }
        if (ui.button(c, "Prev 100", .{ .variant = .secondary, .size = 11.5, .disabled = win_start == 0 }).clicked) {
            self.timeline_window_start -|= timeline_window_size;
            c.changed = true;
        }
        if (ui.button(c, "Next 100", .{ .variant = .secondary, .size = 11.5, .disabled = win_end >= total }).clicked) {
            self.timeline_window_start = @min(total - 1, win_start + timeline_window_size);
            c.changed = true;
        }
        if (ui.button(c, "Latest", .{ .variant = .ghost, .size = 11.5, .disabled = win_end >= total }).clicked) {
            self.timeline_window_start = total -| timeline_window_size;
            c.changed = true;
        }
    }

    fn renderSummaryCard(
        _: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        sum: types.SessionSummaryRecord,
        idx: usize,
    ) void {
        ui.key(c, c.print("summary-card-{s}-{d}", .{ sum.id, idx }));
        const card = ui.div(c)
            .column()
            .wFull()
            .p(14)
            .gap(8)
            .rounded(10)
            .bg(p.elevated)
            .border(p.accent.alpha(0.45));
        defer card.end();

        {
            const hdr = ui.div(c).row().wFull().gap(8).itemsCenter();
            defer hdr.end();

            ui.badge(c, "Summary", p.accent_bright);
            if (nonEmpty(sum.source)) |src| {
                ui.badge(c, src, theme.sourceColor(c.theme.dark, src));
            }
            ui.spacer(c);
            if (sum.input_tokens != null or sum.output_tokens != null) {
                ui.textf(c, .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted }, "tokens {d} in / {d} out", .{
                    sum.input_tokens orelse 0,
                    sum.output_tokens orelse 0,
                });
            }
            if (nonEmpty(sum.timestamp)) |ts| {
                ui.text(c, compactTimestamp(ts), .{ .size = 11, .tabular = true, .color = p.text_muted });
            }
        }

        const body_box = ui.div(c).column().wFull();
        c.node(body_box.index).style.selectable = true;
        defer body_box.end();
        ui.markdown.view(c, utf8Prefix(sum.content, message_body_preview_bytes), .{
            .size = 13,
            .wrap = true,
            .leading = 1.4,
            .color = p.text_primary,
        }, .{ .code_background = p.code_bg });
    }

    fn renderTimelineMessage(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        msg: types.AssembledMessage,
        turn_idx: usize,
        nested_subagent: bool,
    ) void {
        ui.key(c, c.print("msg-{d}-{s}", .{ @intFromBool(nested_subagent), msg.uuid }));
        const role_key = nonEmpty(msg.role) orelse nonEmpty(msg.type);
        const role_col = theme.roleColor(p, role_key);

        const card = ui.div(c)
            .column()
            .wFull()
            .p(if (nested_subagent) 11 else 14)
            .gap(10)
            .rounded(10)
            .bg(if (nested_subagent) p.canvas else p.surface)
            .border(if (msg.is_meta) p.warning.alpha(0.35) else p.border);
        defer card.end();

        // Turn metadata header.
        {
            const hdr = ui.div(c).row().wFull().gap(8).itemsCenter();
            defer hdr.end();

            ui.badge(c, canonicalRoleLabel(role_key), role_col);

            if (msg.is_meta) {
                ui.badge(c, "Meta", p.warning);
            }
            if (nonEmpty(msg.harness_kind)) |hk| {
                ui.badge(c, hk, p.info);
            }
            if (nonEmpty(msg.skill)) |sk| {
                ui.badge(c, sk, p.accent_bright);
            }
            if (nonEmpty(msg.model)) |mdl| {
                ui.text(c, mdl, .{ .size = 11.5, .mono = true, .color = p.text_muted });
            }

            ui.spacer(c);

            if (msg.turn_duration_ms) |dur_ms| {
                ui.text(c, formatDurationMs(c, dur_ms), .{
                    .size = 11,
                    .mono = true,
                    .tabular = true,
                    .color = p.text_muted,
                });
            }
            if (msg.input_tokens != null or msg.output_tokens != null) {
                ui.textf(c, .{
                    .size = 11,
                    .mono = true,
                    .tabular = true,
                    .color = p.text_muted,
                }, "{d} in / {d} out", .{
                    msg.input_tokens orelse 0,
                    msg.output_tokens orelse 0,
                });
            }
            if (nonEmpty(msg.timestamp)) |ts| {
                ui.text(c, compactTimestamp(ts), .{ .size = 11, .tabular = true, .color = p.text_muted });
            }
            ui.textf(c, .{ .size = 10.5, .tabular = true, .color = p.text_muted }, "#{d}", .{turn_idx + 1});

            if (nonEmpty(msg.text)) |body_txt| {
                ui.key(c, c.print("copy-msg-{s}", .{msg.uuid}));
                if (ui.button(c, "Copy", .{ .variant = .ghost, .size = 11 }).clicked) {
                    c.clipboard.write(c.clipboard.ctx, body_txt);
                    self.setNotice("Copied message #{d} text", .{turn_idx + 1});
                    c.changed = true;
                }
            }
        }

        // Collapsible Thinking disclosure (collapsed by default).
        if (nonEmpty(msg.thinking)) |thinking_txt| {
            self.renderThinkingDisclosure(c, p, msg.uuid, thinking_txt);
        }

        // Collapsible Skill Instructions disclosure.
        if (nonEmpty(msg.skill_md)) |skill_txt| {
            self.renderSkillDisclosure(c, p, msg.uuid, skill_txt);
        }

        // Message body text (selectable & copyable).
        if (nonEmpty(msg.text)) |body_txt| {
            const body_hash = hashKey("body:", msg.uuid);
            const show_all = inSet(&self.expanded_full_body, body_hash);
            const truncated = !show_all and body_txt.len > message_body_preview_bytes;
            const shown = if (truncated) utf8Prefix(body_txt, message_body_preview_bytes) else body_txt;

            const body_box = ui.div(c).column().wFull().gap(6);
            c.node(body_box.index).style.selectable = true;
            defer body_box.end();

            ui.markdown.view(c, shown, .{
                .size = 13.5,
                .wrap = true,
                .leading = 1.45,
                .color = p.text_primary,
            }, .{ .code_background = p.code_bg });

            if (body_txt.len > message_body_preview_bytes) {
                ui.key(c, c.print("toggle-body-{s}", .{msg.uuid}));
                if (ui.button(
                    c,
                    if (show_all) "Collapse message text" else "Show full message text",
                    .{ .variant = .ghost, .size = 11.5 },
                ).clicked) {
                    toggleSet(&self.expanded_full_body, self.gpa, body_hash);
                    c.changed = true;
                }
            }
        }

        // Auditable Tool Calls.
        if (msg.tool_calls.len > 0) {
            const tc_col = ui.div(c).column().wFull().gap(8);
            defer tc_col.end();

            for (msg.tool_calls, 0..) |call, cidx| {
                self.renderToolCallCard(c, p, call, cidx);
            }
        }
    }

    fn renderThinkingDisclosure(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        msg_uuid: []const u8,
        thinking_txt: []const u8,
    ) void {
        const key_id = hashKey("think:", msg_uuid);
        const expanded = inSet(&self.expanded_thinking, key_id);
        const lines = countLines(thinking_txt);

        const wrap = ui.div(c)
            .column()
            .wFull()
            .rounded(8)
            .bg(p.warning_bg)
            .border(p.warning.alpha(0.35))
            .clip();
        defer wrap.end();

        {
            ui.key(c, c.print("think-head-{s}", .{msg_uuid}));
            const head = ui.div(c)
                .row()
                .wFull()
                .px(10)
                .py(6)
                .gap(8)
                .itemsCenter()
                .control()
                .hover(p.elevated_hover);
            const it = head.interaction();
            defer head.end();

            if (it.clicked) {
                toggleSet(&self.expanded_thinking, self.gpa, key_id);
                c.changed = true;
            }

            ui.text(c, if (expanded) "▾" else "▸", .{ .size = 12, .weight = .bold, .color = p.warning });
            ui.text(c, "Thinking", .{ .size = 12, .weight = .semibold, .color = p.warning });
            ui.textf(c, .{ .size = 11.5, .tabular = true, .color = p.text_muted }, "{d} lines · {d} chars", .{
                lines,
                thinking_txt.len,
            });
        }

        if (expanded) {
            const body = ui.div(c).column().wFull().px(12).pb(10).pt(4);
            c.node(body.index).style.selectable = true;
            defer body.end();

            ui.text(c, utf8Prefix(thinking_txt, message_body_preview_bytes), .{
                .size = 12.5,
                .wrap = true,
                .leading = 1.4,
                .color = p.text_primary,
            });
        }
    }

    fn renderSkillDisclosure(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        msg_uuid: []const u8,
        skill_txt: []const u8,
    ) void {
        const key_id = hashKey("skill:", msg_uuid);
        const expanded = inSet(&self.expanded_skills, key_id);
        const lines = countLines(skill_txt);

        const wrap = ui.div(c)
            .column()
            .wFull()
            .rounded(8)
            .bg(p.accent_tint)
            .border(p.accent.alpha(0.4))
            .clip();
        defer wrap.end();

        {
            ui.key(c, c.print("skill-head-{s}", .{msg_uuid}));
            const head = ui.div(c)
                .row()
                .wFull()
                .px(10)
                .py(6)
                .gap(8)
                .itemsCenter()
                .control()
                .hover(p.elevated_hover);
            const it = head.interaction();
            defer head.end();

            if (it.clicked) {
                toggleSet(&self.expanded_skills, self.gpa, key_id);
                c.changed = true;
            }

            ui.text(c, if (expanded) "▾" else "▸", .{ .size = 12, .weight = .bold, .color = p.accent_bright });
            ui.text(c, "Skill Instructions", .{ .size = 12, .weight = .semibold, .color = p.accent_bright });
            ui.textf(c, .{ .size = 11.5, .tabular = true, .color = p.text_muted }, "{d} lines · {d} chars", .{
                lines,
                skill_txt.len,
            });
        }

        if (expanded) {
            const body = ui.div(c).column().wFull().px(12).pb(10).pt(4);
            c.node(body.index).style.selectable = true;
            defer body.end();

            ui.markdown.view(c, utf8Prefix(skill_txt, message_body_preview_bytes), .{
                .size = 12.5,
                .wrap = true,
                .leading = 1.4,
                .color = p.text_primary,
            }, .{ .code_background = p.code_bg });
        }
    }

    fn renderToolCallCard(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        call: types.AssembledToolCall,
        cidx: usize,
    ) void {
        const tool_hash = hashKey("tool:", call.id);
        const expanded = inSet(&self.expanded_tools, tool_hash);
        const is_err = if (call.result) |r| r.is_error else false;

        ui.key(c, c.print("tool-card-{s}-{d}", .{ call.id, cidx }));
        const card = ui.div(c)
            .column()
            .wFull()
            .rounded(8)
            .bg(p.elevated)
            .border(if (is_err) p.diff_del_fg.alpha(0.55) else p.border)
            .clip();
        defer card.end();

        // Clickable tool header row.
        {
            ui.key(c, c.print("tool-head-{s}", .{call.id}));
            const head = ui.div(c)
                .row()
                .wFull()
                .px(10)
                .py(7)
                .gap(8)
                .itemsCenter()
                .control()
                .hover(p.elevated_hover);
            const it = head.interaction();
            defer head.end();

            if (it.clicked) {
                toggleSet(&self.expanded_tools, self.gpa, tool_hash);
                c.changed = true;
            }

            ui.text(c, if (expanded) "▾" else "▸", .{ .size = 12, .weight = .bold, .color = p.text_muted });
            ui.text(c, call.name, .{ .size = 12.5, .weight = .semibold, .mono = true, .color = p.text_primary });

            if (call.presentation == .skill) {
                ui.badge(c, "skill", p.accent_bright);
            }

            const preview = if (call.arg_preview.len > 0)
                call.arg_preview
            else
                (call.file_path orelse "");
            if (preview.len > 0) {
                const pbox = ui.div(c).row().grow().clip();
                ui.text(c, compactSingleLine(c.alloc(), preview, 120), .{
                    .size = 12,
                    .mono = true,
                    .color = p.text_muted,
                    .truncate = .ellipsis,
                });
                pbox.end();
            } else {
                ui.spacer(c);
            }

            if (call.diff) |d| {
                ui.textf(c, .{ .size = 11, .weight = .semibold, .mono = true, .color = p.diff_add_fg }, "+{d}", .{d.adds});
                ui.textf(c, .{ .size = 11, .weight = .semibold, .mono = true, .color = p.diff_del_fg }, "-{d}", .{d.dels});
            }

            if (call.result) |res| {
                if (res.is_error) {
                    ui.badge(c, "Error", p.diff_del_fg);
                } else {
                    ui.badge(c, "OK", p.diff_add_fg);
                }
            } else {
                ui.badge(c, "Call", p.text_muted);
            }
        }

        // Expanded tool detail body (command, unified diff, tool result, raw JSON).
        if (expanded) {
            const body = ui.div(c).column().wFull().px(10).pb(10).pt(4).gap(8).bg(p.canvas);
            defer body.end();

            if (nonEmpty(call.command)) |cmd| {
                const term = ui.div(c)
                    .row()
                    .wFull()
                    .px(10)
                    .py(7)
                    .gap(6)
                    .rounded(6)
                    .bg(p.code_bg)
                    .border(p.border);
                c.node(term.index).style.selectable = true;
                defer term.end();

                ui.textf(c, .{
                    .size = 12,
                    .mono = true,
                    .wrap = true,
                    .color = p.text_primary,
                }, "$ {s}", .{cmd});
            }

            if (call.diff) |diff| {
                self.renderUnifiedDiff(c, p, call.id, diff);
            }

            if (call.result) |res| {
                self.renderToolResultBlock(c, p, call.id, res);
            }

            // Raw input_json toggle.
            if (call.input_json.len > 0) {
                const raw_hash = hashKey("rawjson:", call.id);
                const show_raw = inSet(&self.expanded_raw_json, raw_hash);

                {
                    const act_row = ui.div(c).row().wFull().gap(8).itemsCenter();
                    defer act_row.end();

                    ui.key(c, c.print("toggle-raw-json-{s}", .{call.id}));
                    if (ui.button(
                        c,
                        if (show_raw) "Hide input_json" else "Raw input_json",
                        .{ .variant = .ghost, .size = 11.5 },
                    ).clicked) {
                        toggleSet(&self.expanded_raw_json, self.gpa, raw_hash);
                        c.changed = true;
                    }
                }

                if (show_raw) {
                    const jbox = ui.div(c)
                        .column()
                        .wFull()
                        .p(8)
                        .rounded(6)
                        .bg(p.code_bg)
                        .border(p.border);
                    c.node(jbox.index).style.selectable = true;
                    defer jbox.end();

                    ui.text(c, utf8Prefix(call.input_json, 8192), .{
                        .size = 11.5,
                        .mono = true,
                        .wrap = true,
                        .color = p.text_muted,
                    });
                }
            }
        }

        // Attached Subagent & Workflow provenance cards: always surfaced on the
        // tool card so subagents and workflows are one click away.
        if (call.subagent) |sa| {
            const sub_wrap = ui.div(c).column().wFull().px(10).pb(10).pt(4);
            defer sub_wrap.end();
            self.renderSubagentCard(c, p, sa);
        }
        if (call.workflow) |wf| {
            const wf_wrap = ui.div(c).column().wFull().px(10).pb(10).pt(4);
            defer wf_wrap.end();
            self.renderWorkflowCard(c, p, wf);
        }
    }

    fn renderUnifiedDiff(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        call_id: []const u8,
        diff: types.ToolDiff,
    ) void {
        const diff_hash = hashKey("fulldiff:", call_id);
        const show_all = inSet(&self.expanded_full_diff, diff_hash);

        const box = ui.div(c)
            .column()
            .wFull()
            .rounded(6)
            .bg(p.code_bg)
            .border(p.border)
            .clip();
        defer box.end();

        // Diff stats header.
        {
            const hdr = ui.div(c)
                .row()
                .wFull()
                .px(10)
                .py(6)
                .gap(8)
                .itemsCenter()
                .bg(p.elevated)
                .border(p.border);
            defer hdr.end();

            ui.text(c, "Unified Diff", .{ .size = 11.5, .weight = .semibold, .color = p.text_primary });
            if (nonEmpty(diff.file_path)) |fp| {
                ui.text(c, fp, .{ .size = 11.5, .mono = true, .color = p.text_muted, .truncate = .middle });
            }
            ui.spacer(c);
            ui.textf(c, .{ .size = 11.5, .weight = .semibold, .mono = true, .color = p.diff_add_fg }, "+{d}", .{diff.adds});
            ui.textf(c, .{ .size = 11.5, .weight = .semibold, .mono = true, .color = p.diff_del_fg }, "-{d}", .{diff.dels});
        }

        const shown_count = if (show_all) diff.lines.len else @min(diff.lines.len, diff_preview_lines);
        {
            const lines_box = ui.div(c).column().wFull();
            c.node(lines_box.index).style.selectable = true;
            defer lines_box.end();

            for (diff.lines[0..shown_count]) |dl| {
                const row_bg: ?ui.Color = switch (dl.kind) {
                    .add => p.diff_add_bg,
                    .del => p.diff_del_bg,
                    .context => null,
                };
                const fg: ui.Color = switch (dl.kind) {
                    .add => p.diff_add_fg,
                    .del => p.diff_del_fg,
                    .context => p.text_primary,
                };
                const prefix: []const u8 = switch (dl.kind) {
                    .add => "+",
                    .del => "-",
                    .context => " ",
                };

                var lrow = ui.div(c).row().wFull().px(8).py(1.5).gap(6).itemsStart();
                if (row_bg) |bg| lrow = lrow.bg(bg);
                defer lrow.end();

                // Old / new line number gutters.
                const old_str = if (dl.old_line) |n| c.print("{d: >4}", .{n}) else "    ";
                const new_str = if (dl.new_line) |n| c.print("{d: >4}", .{n}) else "    ";
                ui.text(c, old_str, .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted });
                ui.text(c, new_str, .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted });
                ui.text(c, prefix, .{ .size = 11.5, .mono = true, .weight = .semibold, .color = fg });
                ui.text(c, dl.text, .{ .size = 11.5, .mono = true, .wrap = true, .color = fg });
            }
        }

        if (diff.lines.len > diff_preview_lines) {
            const foot = ui.div(c).row().wFull().px(10).py(4).itemsCenter().bg(p.elevated);
            defer foot.end();

            ui.key(c, c.print("toggle-diff-lines-{s}", .{call_id}));
            if (ui.button(
                c,
                if (show_all) "Collapse diff" else c.print("Show all {d} diff lines", .{diff.lines.len}),
                .{ .variant = .ghost, .size = 11.5 },
            ).clicked) {
                toggleSet(&self.expanded_full_diff, self.gpa, diff_hash);
                c.changed = true;
            }
        }
    }

    fn renderToolResultBlock(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        call_id: []const u8,
        res: types.ToolResult,
    ) void {
        const out_hash = hashKey("fullout:", call_id);
        const show_full = inSet(&self.expanded_full_output, out_hash);
        const preview = previewLines(res.content, tool_output_preview_lines, tool_output_preview_bytes);
        const shown = if (show_full) utf8Prefix(res.content, 64 * 1024) else preview.slice;

        const box = ui.div(c)
            .column()
            .wFull()
            .p(9)
            .gap(6)
            .rounded(6)
            .bg(if (res.is_error) p.diff_del_bg else p.code_bg)
            .border(if (res.is_error) p.diff_del_fg.alpha(0.5) else p.border);
        defer box.end();

        {
            const hdr = ui.div(c).row().wFull().gap(8).itemsCenter();
            defer hdr.end();

            if (res.is_error) {
                ui.badge(c, "Error", p.diff_del_fg);
            } else {
                ui.badge(c, "Output", p.text_muted);
            }
            ui.textf(c, .{ .size = 11, .tabular = true, .color = p.text_muted }, "{d} lines · {d} bytes", .{
                preview.total_lines,
                res.content.len,
            });
            ui.spacer(c);

            if (preview.truncated) {
                ui.key(c, c.print("show-full-output-{s}", .{call_id}));
                if (ui.button(
                    c,
                    if (show_full) "Collapse output" else "Show full output",
                    .{ .variant = .secondary, .size = 11 },
                ).clicked) {
                    toggleSet(&self.expanded_full_output, self.gpa, out_hash);
                    c.changed = true;
                }
            }
        }

        if (shown.len > 0) {
            const cbox = ui.div(c).column().wFull();
            c.node(cbox.index).style.selectable = true;
            defer cbox.end();

            ui.text(c, shown, .{
                .size = 11.5,
                .mono = true,
                .wrap = true,
                .leading = 1.35,
                .color = if (res.is_error) p.diff_del_fg else p.text_primary,
            });
        }
    }

    fn renderSubagentCard(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        sa: types.SubagentInfo,
    ) void {
        const sa_hash = hashKey("subagent:", sa.agent_id);
        const expanded = inSet(&self.expanded_subagents, sa_hash);

        const card = ui.div(c)
            .column()
            .wFull()
            .p(10)
            .gap(8)
            .rounded(8)
            .bg(p.accent_tint)
            .border(p.accent.alpha(0.45));
        defer card.end();

        {
            const hdr = ui.div(c).row().wFull().gap(8).itemsCenter();
            defer hdr.end();

            ui.badge(c, "Subagent", p.accent_bright);
            if (nonEmpty(sa.agent_type)) |at| {
                ui.text(c, at, .{ .size = 12, .weight = .semibold, .color = p.text_primary });
            }
            ui.text(c, sa.agent_id, .{ .size = 11, .mono = true, .color = p.text_muted, .truncate = .middle });

            ui.spacer(c);

            if (sa.duration_ms) |ms| {
                ui.text(c, formatDurationMs(c, ms), .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted });
            }
            if (sa.total_tokens) |toks| {
                ui.textf(c, .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted }, "{d} tok", .{toks});
            }

            ui.key(c, c.print("inspect-subagent-{s}", .{sa.agent_id}));
            if (ui.button(
                c,
                if (expanded) "Hide Subagent Timeline" else "Inspect Subagent Timeline",
                .{ .variant = .secondary, .size = 11.5 },
            ).clicked) {
                toggleSet(&self.expanded_subagents, self.gpa, sa_hash);
                if (inSet(&self.expanded_subagents, sa_hash)) {
                    _ = self.ensureSubagentLoaded(sa.agent_id);
                }
                c.changed = true;
            }
        }

        if (nonEmpty(sa.description)) |desc| {
            ui.text(c, desc, .{ .size = 12, .wrap = true, .color = p.text_primary });
        }

        if (expanded) {
            const nested_msgs = self.ensureSubagentLoaded(sa.agent_id) orelse &.{};
            const thread_box = ui.div(c)
                .column()
                .wFull()
                .pl(10)
                .pt(4)
                .gap(8)
                .border(p.accent.alpha(0.3));
            defer thread_box.end();

            if (nested_msgs.len == 0) {
                ui.text(c, "No visible subagent messages recorded.", .{ .size = 12, .color = p.text_muted });
            } else {
                const cap = @min(nested_msgs.len, 60);
                for (nested_msgs[0..cap], 0..) |sub_msg, sidx| {
                    self.renderTimelineMessage(c, p, sub_msg, sidx, true);
                }
            }
        }
    }

    fn renderWorkflowCard(
        _: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        wf: types.WorkflowInfo,
    ) void {
        const card = ui.div(c)
            .column()
            .wFull()
            .p(11)
            .gap(8)
            .rounded(8)
            .bg(p.elevated)
            .border(p.diff_add_fg.alpha(0.45));
        defer card.end();

        {
            const hdr = ui.div(c).row().wFull().gap(8).itemsCenter();
            defer hdr.end();

            ui.badge(c, "Workflow", p.diff_add_fg);
            ui.text(c, nonEmptyOr(wf.workflow_name, wf.run_id), .{
                .size = 12.5,
                .weight = .semibold,
                .color = p.text_primary,
            });
            if (nonEmpty(wf.status)) |st| {
                ui.badge(c, st, p.info);
            }
            ui.spacer(c);
            ui.textf(c, .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted }, "{d} agents", .{
                wf.agent_count,
            });
            if (wf.duration_ms) |ms| {
                ui.text(c, formatDurationMs(c, ms), .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted });
            }
            if (wf.total_tokens) |toks| {
                ui.textf(c, .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted }, "{d} tok", .{toks});
            }
        }

        if (wf.agents.len > 0) {
            const list = ui.div(c).column().wFull().gap(4);
            defer list.end();

            for (wf.agents, 0..) |ag, aidx| {
                ui.key(c, c.print("wf-ag-{s}-{s}-{d}", .{ wf.run_id, ag.agent_id, aidx }));
                const arow = ui.div(c)
                    .row()
                    .wFull()
                    .px(8)
                    .py(5)
                    .gap(8)
                    .rounded(5)
                    .bg(p.code_bg)
                    .itemsCenter();
                defer arow.end();

                if (nonEmpty(ag.phase)) |ph| {
                    ui.badge(c, ph, p.accent_bright);
                }
                ui.text(c, nonEmptyOr(ag.label, ag.agent_id), .{
                    .size = 11.5,
                    .weight = .medium,
                    .color = p.text_primary,
                });
                if (nonEmpty(ag.model)) |mdl| {
                    ui.text(c, mdl, .{ .size = 11, .mono = true, .color = p.text_muted });
                }
                ui.spacer(c);
                if (nonEmpty(ag.state)) |st| {
                    ui.text(c, st, .{ .size = 11, .color = p.text_muted });
                }
                if (ag.tool_calls) |tc| {
                    ui.textf(c, .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted }, "{d} tools", .{tc});
                }
                if (ag.tokens) |tok| {
                    ui.textf(c, .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted }, "{d} tok", .{tok});
                }
                if (ag.duration_ms) |ms| {
                    ui.text(c, formatDurationMs(c, ms), .{ .size = 11, .mono = true, .tabular = true, .color = p.text_muted });
                }
            }
        }
    }

    fn renderOnboardingEmptyState(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        const center = ui.div(c).column().sizeFull().p(32).itemsCenter().justifyCenter();
        defer center.end();

        const card = ui.div(c)
            .column()
            .maxW(540)
            .wFull()
            .p(24)
            .gap(14)
            .rounded(12)
            .bg(p.surface)
            .border(p.border);
        defer card.end();

        ui.badge(c, "Local Evidence Layer", p.accent_bright);
        ui.text(c, "No Obelisk SQLite database found yet", .{
            .size = 18,
            .weight = .bold,
            .color = p.text_primary,
        });
        ui.textf(c, .{
            .size = 13,
            .wrap = true,
            .leading = 1.45,
            .color = p.text_muted,
        }, "Resolved index path ({s} layout): {s}", .{
            self.paths.layout.label(),
            self.paths.db_path,
        });
        ui.text(
            c,
            "Build the local index now with `obelisk --build`, or inspect storage paths and Spotlight WAL guard configuration in Settings.",
            .{ .size = 13, .wrap = true, .leading = 1.45, .color = p.text_muted },
        );

        const actions = ui.div(c).row().gap(10).itemsCenter();
        defer actions.end();

        ui.key(c, "onboarding-rebuild-btn");
        if (ui.button(c, "Rebuild Index (obelisk --build)", .{
            .variant = .primary,
            .size = 13,
            .disabled = self.rebuild_job.isRunning(),
        }).clicked) {
            self.startRebuildJob(c);
        }

        ui.key(c, "onboarding-settings-btn");
        if (ui.button(c, "Open Settings", .{
            .variant = .secondary,
            .size = 13,
        }).clicked) {
            self.switchWorkspace(c, .settings);
        }
    }

    // =========================================================================
    // 2. Memories Workspace (Virtualized List + Sync-Ready Provenance Inspector)
    // =========================================================================

    fn renderMemoriesWorkspace(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        if (self.memories_dirty) self.loadMemoriesNow();

        // Left virtualized list pane.
        {
            const left = ui.div(c).column().w(384).hFull().bg(p.sidebar).clip();
            defer left.end();

            {
                const controls = ui.div(c).column().wFull().p(12).gap(8).border(p.border);
                defer controls.end();

                // Search input (`memories_fts`).
                {
                    const srow = ui.div(c).row().wFull().gap(6).itemsCenter();
                    defer srow.end();

                    ui.key(c, "memories-search-input");
                    _ = ui.textField(c, &self.memory_search_buf, .{
                        .placeholder = "Search durable memories (/)…",
                        .width = .fill,
                        .size = 13,
                    });
                    const q = std.mem.trim(u8, self.memory_search_buf.text(), " \t\r\n");
                    if (!std.mem.eql(u8, q, self.applied_memory_query.items)) {
                        self.applied_memory_query.clearRetainingCapacity();
                        self.applied_memory_query.appendSlice(self.gpa, q) catch {};
                        self.memories_dirty = true;
                        c.changed = true;
                    }

                    if (self.memory_search_buf.text().len > 0) {
                        if (ui.button(c, "Clear", .{ .variant = .ghost, .size = 11.5 }).clicked) {
                            self.memory_search_buf.clear();
                            self.applied_memory_query.clearRetainingCapacity();
                            self.memories_dirty = true;
                            c.changed = true;
                        }
                    }
                }

                // Project filter pills.
                if (self.projects.len > 0 or self.selected_memory_project.items.len > 0) {
                    const pstrip = ui.div(c).row().wFull().gap(5).itemsCenter();
                    c.node(pstrip.index).style.scroll_x = true;
                    c.node(pstrip.index).style.scroll_bar = false;
                    defer pstrip.end();

                    self.renderProjectFilterPill(
                        c,
                        p,
                        "All Projects",
                        self.selected_memory_project.items.len == 0,
                        true,
                    );
                    for (self.projects) |proj| {
                        const is_sel = std.mem.eql(u8, self.selected_memory_project.items, proj.project);
                        self.renderProjectFilterPill(c, p, proj.project, is_sel, true);
                    }
                }

                // Tombstoned toggle (`include_deleted`).
                {
                    const trow = ui.div(c).row().wFull().itemsCenter();
                    defer trow.end();

                    ui.key(c, "show-tombstoned-checkbox");
                    if (ui.checkbox(c, "Show tombstoned (deleted_at)", &self.include_deleted_memories)) {
                        self.memories_dirty = true;
                        c.changed = true;
                    }
                }
            }

            if (self.memories.len == 0) {
                const empty_box = ui.div(c).column().wFull().grow().p(20).gap(6).itemsCenter().justifyCenter();
                defer empty_box.end();
                ui.text(c, "No durable memories found", .{ .size = 14, .weight = .semibold, .color = p.text_primary });
                ui.text(c, "Approved durable memories recorded via `obelisk --attune` appear here.", .{
                    .size = 12,
                    .color = p.text_muted,
                    .wrap = true,
                });
            } else {
                const list_wrap = ui.div(c).column().wFull().grow().clip();
                defer list_wrap.end();

                const row_h: f32 = 76;
                ui.key(c, "memories-virtual-list");
                var rows = ui.list(c, .{
                    .count = self.memories.len,
                    .row_height = row_h,
                    .gap = 4,
                    .padding = .all(8),
                });
                while (rows.next()) |idx| {
                    const rec = self.memories[idx];
                    self.renderMemoryListRow(c, p, rec, row_h);
                }
                rows.end();
            }
        }

        _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .fill, .background = p.border }, .none, "memories-split");

        // Right sync-ready memory detail inspector.
        self.renderMemoryDetailPane(c, p);
    }

    fn renderMemoryListRow(
        self: *ViewerApp,
        c: *ui.Context,
        p: theme.Palette,
        rec: types.MemoryRecord,
        row_h: f32,
    ) void {
        const selected = std.mem.eql(u8, self.selected_memory_id.items, rec.id);
        const is_deleted = rec.deleted_at != null;

        const card = ui.div(c)
            .column()
            .wFull()
            .h(row_h)
            .px(10)
            .py(7)
            .gap(5)
            .rounded(8)
            .clip()
            .control()
            .bg(if (selected) p.accent_tint else p.elevated)
            .border(if (selected) p.accent else if (is_deleted) p.diff_del_fg.alpha(0.45) else p.border)
            .hover(if (selected) p.accent_tint else p.elevated_hover);
        const it = card.interaction();
        defer card.end();

        if (it.clicked) {
            self.requestSelectMemory(c, rec.id);
        }

        // Line 1: summary (or body first line) + Tombstoned badge.
        {
            const top = ui.div(c).row().wFull().gap(6).itemsCenter();
            defer top.end();

            const title_raw = if (rec.summary.len > 0) rec.summary else rec.body;
            const title_line = compactSingleLine(c.alloc(), title_raw, 100);
            const tbox = ui.div(c).row().grow().clip();
            ui.text(c, if (title_line.len > 0) title_line else rec.id, .{
                .size = 13,
                .weight = if (selected) .semibold else .medium,
                .color = if (is_deleted) p.text_muted else p.text_primary,
                .truncate = .ellipsis,
            });
            tbox.end();

            if (is_deleted) {
                ui.badge(c, "Tombstoned", p.diff_del_fg);
            }
        }

        // Line 2: project, body_source pill, updated_at.
        {
            const meta = ui.div(c).row().wFull().gap(6).itemsCenter().clip();
            defer meta.end();

            if (nonEmpty(rec.project)) |proj| {
                ui.badge(c, proj, p.info);
            }
            ui.badge(c, rec.body_source.label(), p.accent_bright);
            ui.spacer(c);
            if (rec.updated_at.len > 0) {
                ui.text(c, compactTimestamp(rec.updated_at), .{
                    .size = 10.5,
                    .tabular = true,
                    .color = p.text_muted,
                });
            }
        }
    }

    fn renderMemoryDetailPane(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        const pane = ui.div(c).column().grow().hFull().bg(p.canvas).clip();
        defer pane.end();

        if (self.db_missing) {
            self.renderOnboardingEmptyState(c, p);
            return;
        }

        const mem = self.selected_memory orelse {
            const empty_box = ui.div(c).column().sizeFull().itemsCenter().justifyCenter().gap(8);
            defer empty_box.end();
            ui.text(c, "Select a durable memory to inspect provenance and body", .{
                .size = 14,
                .weight = .medium,
                .color = p.text_muted,
            });
            return;
        };

        ui.key(c, c.print("memory-detail-scroll-{s}", .{mem.id}));
        ui.scroll(c, .{
            .width = .fill,
            .height = .fill,
            .padding = .xy(24, 18),
            .gap = 14,
        });
        defer ui.end(c);

        // Header & action bar.
        {
            const hdr = ui.div(c)
                .column()
                .wFull()
                .p(16)
                .gap(10)
                .rounded(10)
                .bg(p.surface)
                .border(p.border);
            defer hdr.end();

            {
                const trow = ui.div(c).row().wFull().gap(10).itemsCenter();
                defer trow.end();

                const title = if (mem.summary.len > 0) mem.summary else mem.id;
                const tbox = ui.div(c).row().grow().clip();
                ui.text(c, title, .{
                    .size = 17,
                    .weight = .bold,
                    .color = p.text_primary,
                    .wrap = true,
                });
                tbox.end();

                ui.badge(c, mem.body_source.label(), p.accent_bright);
                if (mem.deleted_at != null) {
                    ui.badge(c, "Tombstoned", p.diff_del_fg);
                } else {
                    ui.badge(c, "Active", p.diff_add_fg);
                }
            }

            {
                const arow = ui.div(c).row().wFull().gap(8).itemsCenter();
                defer arow.end();

                ui.key(c, "copy-memory-id-btn");
                if (ui.button(c, "Copy Memory ID", .{ .variant = .secondary, .size = 12 }).clicked) {
                    c.clipboard.write(c.clipboard.ctx, mem.id);
                    self.setNotice("Copied memory ID: {s}", .{mem.id});
                    c.changed = true;
                }

                if (nonEmpty(mem.session_id)) |sid| {
                    ui.key(c, "jump-to-source-session-btn");
                    if (ui.button(c, "Jump to Source Session", .{ .variant = .primary, .size = 12 }).clicked) {
                        self.workspace = .sessions;
                        self.requestSelectSession(c, sid);
                    }
                }
            }
        }

        // Tombstone banner when `deleted_at != null`.
        if (nonEmpty(mem.deleted_at)) |del_at| {
            const tcard = ui.div(c)
                .column()
                .wFull()
                .p(12)
                .gap(4)
                .rounded(8)
                .bg(p.diff_del_bg)
                .border(p.diff_del_fg.alpha(0.5));
            defer tcard.end();

            ui.textf(c, .{ .size = 12.5, .weight = .semibold, .color = p.diff_del_fg }, "Tombstoned at {s}", .{del_at});
            if (nonEmpty(mem.deleted_reason)) |reason| {
                ui.textf(c, .{ .size = 12, .wrap = true, .color = p.text_primary }, "Reason: {s}", .{reason});
            }
        }

        // Sync-Ready Contract & Provenance Inspector Card.
        {
            const pcard = ui.div(c)
                .column()
                .wFull()
                .p(16)
                .gap(8)
                .rounded(10)
                .bg(p.surface)
                .border(p.border);
            c.node(pcard.index).style.selectable = true;
            defer pcard.end();

            ui.text(c, "Sync Contract & Provenance", .{
                .size = 13.5,
                .weight = .semibold,
                .color = p.text_primary,
            });
            ui.divider(c);

            renderFieldRow(c, p, "id", mem.id, true);
            renderFieldRow(c, p, "updated_at", nonEmptyOr(mem.updated_at, "—"), true);
            renderFieldRow(c, p, "deleted_at", nonEmptyOr(mem.deleted_at, "null (active)"), true);
            if (nonEmpty(mem.deleted_reason)) |reason| {
                renderFieldRow(c, p, "deleted_reason", reason, false);
            }
            renderFieldRow(c, p, "body_source", mem.body_source.label(), false);
            renderFieldRow(c, p, "project", nonEmptyOr(mem.project, "—"), false);
            renderFieldRow(c, p, "session_id", nonEmptyOr(mem.session_id, "—"), true);
            if (nonEmpty(mem.session_title)) |stitle| {
                renderFieldRow(c, p, "session_title", stitle, false);
            }
            renderFieldRow(c, p, "path", nonEmptyOr(mem.path, "—"), true);
            renderFieldRow(c, p, "anchors", nonEmptyOr(mem.anchors, "—"), true);
            if (nonEmpty(mem.content_hash)) |ch| {
                renderFieldRow(c, p, "content_hash", ch, true);
            }
            if (nonEmpty(mem.created_at)) |ca| {
                renderFieldRow(c, p, "created_at", ca, true);
            }
        }

        // Full Markdown Body card.
        {
            const bcard = ui.div(c)
                .column()
                .wFull()
                .p(16)
                .gap(10)
                .rounded(10)
                .bg(p.surface)
                .border(p.border);
            c.node(bcard.index).style.selectable = true;
            defer bcard.end();

            ui.text(c, "Markdown Body", .{ .size = 13.5, .weight = .semibold, .color = p.text_primary });
            ui.divider(c);

            if (mem.body.len > 0) {
                ui.markdown.view(c, utf8Prefix(mem.body, 64 * 1024), .{
                    .size = 13.5,
                    .wrap = true,
                    .leading = 1.45,
                    .color = p.text_primary,
                }, .{ .code_background = p.code_bg });
            } else {
                ui.text(c, "(empty memory body)", .{ .size = 13, .color = p.text_muted });
            }
        }
    }

    // =========================================================================
    // 3. Settings Workspace (Paths, Pragmas, Spotlight WAL Guard, Rebuild)
    // =========================================================================

    fn renderSettingsWorkspace(self: *ViewerApp, c: *ui.Context, p: theme.Palette) void {
        if (self.settings_dirty) self.loadDiagnosticsNow();

        ui.key(c, "settings-scroll");
        ui.scroll(c, .{
            .width = .fill,
            .height = .fill,
            .padding = .xy(28, 20),
            .gap = 16,
        });
        defer ui.end(c);

        const diag = self.diagnostics orelse types.StoreDiagnostics{
            .db_path = self.paths.db_path,
            .db_exists = !self.db_missing,
            .metadata_never_index_present = store.paths.hasMetadataNeverIndex(self.paths.data_dir),
        };

        // 1. Index Rebuild (`obelisk --build`) Card.
        {
            const rcard = ui.div(c)
                .column()
                .wFull()
                .p(18)
                .gap(10)
                .rounded(10)
                .bg(p.surface)
                .border(p.border);
            defer rcard.end();

            {
                const hdr = ui.div(c).row().wFull().gap(10).itemsCenter();
                defer hdr.end();

                ui.text(c, "Index Rebuild", .{ .size = 15, .weight = .bold, .color = p.text_primary });
                if (self.rebuild_job.isRunning()) {
                    ui.badge(c, "Rebuilding index…", p.warning);
                } else if (self.last_rebuild_ok) |ok| {
                    if (ok) {
                        ui.badge(c, "Last Rebuild OK", p.diff_add_fg);
                    } else {
                        ui.badge(c, "Last Rebuild Failed", p.diff_del_fg);
                    }
                }
                ui.spacer(c);

                ui.key(c, "settings-rebuild-btn");
                if (ui.button(c, "Rebuild Index (obelisk --build)", .{
                    .variant = .primary,
                    .size = 13,
                    .disabled = self.rebuild_job.isRunning(),
                }).clicked) {
                    self.startRebuildJob(c);
                }
            }

            ui.text(
                c,
                "Runs `obelisk --build` asynchronously on a background thread without blocking UI frames, then reopens the read-only WAL connection and refreshes all views.",
                .{ .size = 12.5, .wrap = true, .color = p.text_muted },
            );

            if (self.last_rebuild_display) |out_txt| {
                const obox = ui.div(c)
                    .column()
                    .wFull()
                    .p(10)
                    .rounded(8)
                    .bg(p.code_bg)
                    .border(p.border);
                c.node(obox.index).style.selectable = true;
                defer obox.end();

                ui.text(c, utf8Prefix(out_txt, 16 * 1024), .{
                    .size = 11.5,
                    .mono = true,
                    .wrap = true,
                    .leading = 1.35,
                    .color = p.text_primary,
                });
            }
        }

        // 2. Spotlight WAL Guard (`.metadata_never_index`) Card.
        {
            const scard = ui.div(c)
                .column()
                .wFull()
                .p(18)
                .gap(10)
                .rounded(10)
                .bg(p.surface)
                .border(p.border);
            defer scard.end();

            const guard_present = diag.metadata_never_index_present or
                store.paths.hasMetadataNeverIndex(self.paths.data_dir);

            {
                const hdr = ui.div(c).row().wFull().gap(10).itemsCenter();
                defer hdr.end();

                ui.text(c, "Spotlight WAL Guard (.metadata_never_index)", .{
                    .size = 15,
                    .weight = .bold,
                    .color = p.text_primary,
                });
                if (guard_present) {
                    ui.badge(c, "Active — Spotlight excluded", p.diff_add_fg);
                } else {
                    ui.badge(c, "Missing", p.warning);
                }
                ui.spacer(c);

                ui.key(c, "create-metadata-never-index-btn");
                if (ui.button(c, "Create .metadata_never_index", .{
                    .variant = if (guard_present) .secondary else .primary,
                    .size = 12.5,
                }).clicked) {
                    self.spotlight_guard_requested = true;
                    c.changed = true;
                }
            }

            renderFieldRow(c, p, "guard_path", self.paths.metadata_never_index_path, true);
        }

        // 3. Storage Layout & Resolved Paths Card.
        {
            const pcard = ui.div(c)
                .column()
                .wFull()
                .p(18)
                .gap(8)
                .rounded(10)
                .bg(p.surface)
                .border(p.border);
            c.node(pcard.index).style.selectable = true;
            defer pcard.end();

            {
                const hdr = ui.div(c).row().wFull().gap(8).itemsCenter();
                defer hdr.end();

                ui.text(c, "Resolved Storage Layout", .{ .size = 15, .weight = .bold, .color = p.text_primary });
                ui.badge(c, self.paths.layout.label(), p.accent_bright);
                ui.spacer(c);
                if (ui.button(c, "Copy DB Path", .{ .variant = .ghost, .size = 11.5 }).clicked) {
                    c.clipboard.write(c.clipboard.ctx, self.paths.db_path);
                    self.setNotice("Copied db_path: {s}", .{self.paths.db_path});
                    c.changed = true;
                }
            }
            ui.divider(c);

            renderFieldRow(c, p, "layout", self.paths.layout.label(), true);
            renderFieldRow(c, p, "db_path", self.paths.db_path, true);
            renderFieldRow(c, p, "data_dir", self.paths.data_dir, true);
            renderFieldRow(c, p, "config_dir", self.paths.config_dir, true);
            renderFieldRow(c, p, "settings_path", self.paths.settings_path, true);
            renderFieldRow(c, p, "writer_lock_path", self.paths.writer_lock_path, true);
        }

        // 4. Live SQLite & Stage 1 Pragma Diagnostics Card.
        {
            const dcard = ui.div(c)
                .column()
                .wFull()
                .p(18)
                .gap(8)
                .rounded(10)
                .bg(p.surface)
                .border(p.border);
            c.node(dcard.index).style.selectable = true;
            defer dcard.end();

            ui.text(c, "SQLite Read-Only & Pragma Diagnostics", .{
                .size = 15,
                .weight = .bold,
                .color = p.text_primary,
            });
            ui.divider(c);

            renderFieldRow(c, p, "db_exists", if (diag.db_exists) "true" else "false", true);
            renderFieldRow(
                c,
                p,
                "db_size",
                c.print("{s} ({d} bytes)", .{ formatBytes(c, diag.db_size_bytes), diag.db_size_bytes }),
                true,
            );
            renderFieldRow(c, p, "read_only", if (diag.read_only) "true" else "false", true);
            renderFieldRow(c, p, "journal_mode", diag.journal_mode, true);
            renderFieldRow(c, p, "busy_timeout", c.print("{d} ms", .{diag.busy_timeout_ms}), true);
            renderFieldRow(c, p, "cache_size", c.print("{d} KiB", .{diag.cache_size_kib}), true);
            renderFieldRow(
                c,
                p,
                "temp_store",
                if (diag.temp_store == 2) "2 (MEMORY)" else c.print("{d}", .{diag.temp_store}),
                true,
            );
            renderFieldRow(c, p, "mmap_size", c.print("{d} bytes", .{diag.mmap_size_bytes}), true);
            renderFieldRow(c, p, "page_size", c.print("{d} bytes", .{diag.page_size_bytes}), true);
            renderFieldRow(c, p, "session_count", c.print("{d}", .{diag.session_count}), true);
            renderFieldRow(c, p, "active_memory_count", c.print("{d}", .{diag.active_memory_count}), true);
            renderFieldRow(c, p, "archived_memory_count", c.print("{d}", .{diag.archived_memory_count}), true);
            renderFieldRow(
                c,
                p,
                "daemon_heartbeat_mtime",
                if (diag.daemon_heartbeat_mtime) |hb| c.print("{d:.0}", .{hb}) else "none",
                true,
            );
            renderFieldRow(
                c,
                p,
                "last_successful_build_mtime",
                if (diag.last_successful_build_mtime) |lb| c.print("{d:.0}", .{lb}) else "none",
                true,
            );

            if (diag.sources.len > 0) {
                ui.divider(c);
                ui.text(c, "Indexed Sources", .{ .size = 13, .weight = .semibold, .color = p.text_primary });
                for (diag.sources) |src| {
                    const srow = ui.div(c).row().wFull().py(3).gap(10).itemsCenter();
                    defer srow.end();

                    ui.badge(c, src.source, theme.sourceColor(c.theme.dark, src.source));
                    ui.textf(c, .{ .size = 12, .mono = true, .tabular = true, .color = p.text_primary }, "{d} sessions", .{
                        src.session_count,
                    });
                    ui.spacer(c);
                    if (nonEmpty(src.last_indexed)) |li| {
                        ui.textf(c, .{ .size = 11.5, .tabular = true, .color = p.text_muted }, "last: {s}", .{li});
                    }
                }
            }
        }
    }
};

fn renderFieldRow(
    c: *ui.Context,
    p: theme.Palette,
    key_label: []const u8,
    val: []const u8,
    mono_val: bool,
) void {
    const r = ui.div(c).row().wFull().gap(12).py(2).itemsStart();
    defer r.end();

    const kbox = ui.div(c).w(196);
    ui.text(c, key_label, .{ .size = 12, .mono = true, .color = p.text_muted });
    kbox.end();

    const vbox = ui.div(c).column().grow();
    ui.text(c, val, .{
        .size = 12.5,
        .mono = mono_val,
        .wrap = true,
        .color = p.text_primary,
    });
    vbox.end();
}

fn clonePaths(gpa: std.mem.Allocator, src: types.ObeliskPaths) std.mem.Allocator.Error!types.ObeliskPaths {
    const config_dir = try gpa.dupe(u8, src.config_dir);
    errdefer gpa.free(config_dir);
    const data_dir = try gpa.dupe(u8, src.data_dir);
    errdefer gpa.free(data_dir);
    const settings_path = try gpa.dupe(u8, src.settings_path);
    errdefer gpa.free(settings_path);
    const db_path = try gpa.dupe(u8, src.db_path);
    errdefer gpa.free(db_path);
    const writer_lock_path = try gpa.dupe(u8, src.writer_lock_path);
    errdefer gpa.free(writer_lock_path);
    const recap_dir = try gpa.dupe(u8, src.recap_dir);
    errdefer gpa.free(recap_dir);
    const legacy_dir = try gpa.dupe(u8, src.legacy_dir);
    errdefer gpa.free(legacy_dir);
    const legacy_db_path = try gpa.dupe(u8, src.legacy_db_path);
    errdefer gpa.free(legacy_db_path);
    const metadata_never_index_path = try gpa.dupe(u8, src.metadata_never_index_path);
    errdefer gpa.free(metadata_never_index_path);

    return .{
        .layout = src.layout,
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

fn nonEmpty(s: ?[]const u8) ?[]const u8 {
    const val = s orelse return null;
    if (val.len == 0) return null;
    return val;
}

fn nonEmptyOr(s: ?[]const u8, fallback: []const u8) []const u8 {
    return nonEmpty(s) orelse fallback;
}

fn canonicalRoleLabel(role_or_type: ?[]const u8) []const u8 {
    const r = role_or_type orelse return "Message";
    if (std.mem.eql(u8, r, "user")) return "User";
    if (std.mem.eql(u8, r, "assistant")) return "Assistant";
    if (std.mem.eql(u8, r, "system")) return "System";
    return r;
}

fn hashKey(prefix: []const u8, key: []const u8) u64 {
    var h = std.hash.Wyhash.init(0x9e3779b97f4a7c15);
    h.update(prefix);
    h.update(key);
    return h.final();
}

fn inSet(set: *const std.AutoHashMapUnmanaged(u64, void), id: u64) bool {
    return set.contains(id);
}

fn toggleSet(set: *std.AutoHashMapUnmanaged(u64, void), gpa: std.mem.Allocator, id: u64) void {
    if (set.remove(id)) return;
    set.put(gpa, id, {}) catch {};
}

fn utf8Prefix(s: []const u8, max_bytes: usize) []const u8 {
    if (s.len <= max_bytes) return s;
    var end = max_bytes;
    while (end > 0 and (s[end] & 0b1100_0000) == 0b1000_0000) {
        end -= 1;
    }
    return s[0..end];
}

fn countLines(s: []const u8) usize {
    if (s.len == 0) return 0;
    var lines: usize = 1;
    for (s) |b| {
        if (b == '\n') lines += 1;
    }
    return lines;
}

fn previewLines(
    s: []const u8,
    max_lines: usize,
    max_bytes: usize,
) struct { slice: []const u8, truncated: bool, total_lines: usize } {
    const total = countLines(s);
    const byte_cap = utf8Prefix(s, max_bytes);
    var lines_seen: usize = 0;
    var cut_idx: usize = byte_cap.len;
    for (byte_cap, 0..) |b, idx| {
        if (b == '\n') {
            lines_seen += 1;
            if (lines_seen >= max_lines) {
                cut_idx = idx;
                break;
            }
        }
    }
    return .{
        .slice = byte_cap[0..cut_idx],
        .truncated = cut_idx < s.len,
        .total_lines = total,
    };
}

fn compactSingleLine(alloc: std.mem.Allocator, s: []const u8, max_bytes: usize) []const u8 {
    const capped = utf8Prefix(std.mem.trim(u8, s, " \t\r\n"), max_bytes);
    if (capped.len == 0) return "";
    var out = alloc.alloc(u8, capped.len) catch return capped;
    var n: usize = 0;
    var prev_space = false;
    for (capped) |ch| {
        const is_ws = ch == '\n' or ch == '\r' or ch == '\t' or ch == ' ';
        if (is_ws) {
            if (!prev_space) {
                out[n] = ' ';
                n += 1;
                prev_space = true;
            }
        } else {
            out[n] = ch;
            n += 1;
            prev_space = false;
        }
    }
    return out[0..n];
}

fn compactTimestamp(ts: []const u8) []const u8 {
    if (ts.len >= 16 and ts[10] == 'T') {
        return ts[0..16];
    }
    return utf8Prefix(ts, 19);
}

fn formatDurationMs(c: *ui.Context, ms: i64) []const u8 {
    if (ms < 1000) return c.print("{d} ms", .{ms});
    const secs = @as(f64, @floatFromInt(ms)) / 1000.0;
    if (secs < 60.0) return c.print("{d:.1} s", .{secs});
    const mins = @divTrunc(ms, 60_000);
    const rem_s = @divTrunc(@mod(ms, 60_000), 1000);
    return c.print("{d}m {d}s", .{ mins, rem_s });
}

fn formatBytes(c: *ui.Context, bytes: u64) []const u8 {
    if (bytes < 1024) return c.print("{d} B", .{bytes});
    const kib = @as(f64, @floatFromInt(bytes)) / 1024.0;
    if (kib < 1024.0) return c.print("{d:.1} KiB", .{kib});
    const mib = kib / 1024.0;
    if (mib < 1024.0) return c.print("{d:.2} MiB", .{mib});
    return c.print("{d:.2} GiB", .{mib / 1024.0});
}

fn workflowAttachedToAnyTool(messages: []const types.AssembledMessage, wf: types.WorkflowInfo) bool {
    const pid = wf.parent_tool_use_id orelse return false;
    if (pid.len == 0) return false;
    for (messages) |m| {
        for (m.tool_calls) |tc| {
            if (std.mem.eql(u8, tc.id, pid)) return true;
        }
    }
    return false;
}
