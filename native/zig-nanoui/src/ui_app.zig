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
const kit = @import("kit.zig");
const format = @import("format.zig");
const shell = @import("shell.zig");
const source_catalog = @import("source_catalog.zig");
const rebuild = @import("rebuild.zig");
const view_sessions = @import("view_sessions.zig");
const view_detail = @import("view_detail.zig");
const view_memory = @import("view_memory.zig");
const view_activity = @import("view_activity.zig");
const view_recap = @import("view_recap.zig");
const view_settings = @import("view_settings.zig");

const ui = nanoui.ui;
const types = store.types;

pub const Route = enum {
    sessions,
    session_detail,
    subagent,
    memory,
    memory_detail,
    activity,
    recap,
    recap_detail,
    settings,

    pub const Scope = enum { sessions, memory, activity, recap, settings };

    pub fn scope(self: Route) Scope {
        return switch (self) {
            .sessions, .session_detail, .subagent => .sessions,
            .memory, .memory_detail => .memory,
            .activity => .activity,
            .recap, .recap_detail => .recap,
            .settings => .settings,
        };
    }
};

pub const catalogue_page_size: u32 = 100;
const catalogue_slot_count = 8;

const CatalogueSlot = struct {
    arena: std.heap.ArenaAllocator,
    used: bool = false,
    quiet: bool = false,
    page: u32 = 0,
    stamp: u64 = 0,
    rows: []const types.SessionSummary = &.{},
};

pub const ViewerApp = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    paths: types.ObeliskPaths,
    open_opts: types.OpenOptions,

    store_handle: ?store.Store = null,
    db_missing: bool = false,
    last_error: ?[]u8 = null,
    status_notice: ?[]u8 = null,
    data_version: u64 = 0,

    route: Route = .memory,
    pending_route: ?Route = null,

    // Bounded arena-per-slice ownership: each slice resets `.free_all` on change.
    catalogue_arena: std.heap.ArenaAllocator,
    detail_arena: std.heap.ArenaAllocator,
    memories_arena: std.heap.ArenaAllocator,
    settings_arena: std.heap.ArenaAllocator,

    search_buf: ui.TextBuffer = .{},
    project_search_buf: ui.TextBuffer = .{},
    applied_query: std.ArrayList(u8) = .empty,
    selected_source: std.ArrayList(u8) = .empty,
    selected_project: std.ArrayList(u8) = .empty,
    sort_desc: bool = true,
    show_source_popover: bool = false,
    show_source_filter: bool = false,
    source_filter_anchor: ui.Rect = .{},
    show_noise_projects: bool = false,

    sources: []const types.SourceSummary = &.{},
    source_rows: []const source_catalog.Source = &.{},
    projects: []const types.ProjectSummary = &.{},
    memory_projects: []const types.MemoryProjectCount = &.{},
    catalogue_slots: [catalogue_slot_count]CatalogueSlot,
    catalogue_stamp: u64 = 0,
    normal_total: u32 = 0,
    quiet_total: u32 = 0,
    show_quiet: bool = false,
    search_is_fulltext: bool = false,
    total_indexed_sessions: u32 = 0,
    sessions_scroll_reset: bool = false,

    // Session detail timeline state (single active session in `detail_arena`).
    selected_session_id: std.ArrayList(u8) = .empty,
    subagent_id: std.ArrayList(u8) = .empty,
    detail: ?types.SessionDetailSnapshot = null,
    subagent_timelines: std.StringHashMapUnmanaged([]const types.AssembledMessage) = .empty,
    detail_view: view_detail.State = .{},

    // Memories workspace state.
    show_archived: bool = false,
    active_memory_count: u32 = 0,
    archived_memory_count: u32 = 0,
    memories: []const types.MemoryRecord = &.{},
    selected_memory_id: std.ArrayList(u8) = .empty,
    selected_memory: ?types.MemoryRecord = null,
    memory_view: view_memory.State = .{},

    activity_view: view_activity.State = .{},
    recap_monthly: bool = false,
    recap_generate_open: bool = false,
    recap_id: std.ArrayList(u8) = .empty,
    recap_view: view_recap.State = .{},
    settings_view: view_settings.State = .{},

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
            .catalogue_slots = @splat(.{ .arena = .init(gpa) }),
            .rebuild_job = rebuild.RebuildJob.init(gpa, io),
        };
        errdefer self.deinit();

        self.openStoreReadOnly();
        if (self.db_missing) self.route = .sessions;
        self.loadCatalogueNow();
        self.refreshMemoryCounts();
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

        self.search_buf.deinit();
        self.project_search_buf.deinit();
        self.applied_query.deinit(self.gpa);
        self.selected_source.deinit(self.gpa);
        self.selected_project.deinit(self.gpa);
        self.selected_session_id.deinit(self.gpa);
        self.subagent_id.deinit(self.gpa);
        self.selected_memory_id.deinit(self.gpa);
        self.recap_id.deinit(self.gpa);

        self.detail_view.deinit(self.gpa);
        self.memory_view.deinit(self.gpa);
        self.activity_view.deinit(self.gpa);
        self.recap_view.deinit(self.gpa);
        self.settings_view.deinit(self.gpa);

        for (&self.catalogue_slots) |*slot| slot.arena.deinit();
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

    pub fn setError(self: *ViewerApp, comptime fmt: []const u8, args: anytype) void {
        if (self.last_error) |old| self.gpa.free(old);
        self.last_error = std.fmt.allocPrint(self.gpa, fmt, args) catch null;
    }

    pub fn clearError(self: *ViewerApp) void {
        if (self.last_error) |old| self.gpa.free(old);
        self.last_error = null;
    }

    pub fn setNotice(self: *ViewerApp, comptime fmt: []const u8, args: anytype) void {
        if (self.status_notice) |old| self.gpa.free(old);
        self.status_notice = std.fmt.allocPrint(self.gpa, fmt, args) catch null;
    }

    pub fn dismissBanner(self: *ViewerApp) void {
        if (self.last_error != null) return self.clearError();
        if (self.status_notice) |old| self.gpa.free(old);
        self.status_notice = null;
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

        self.data_version += 1;
        self.loadCatalogueNow();
        self.refreshMemoryCounts();
        self.detail_dirty = true;
        self.memories_dirty = true;
        self.settings_dirty = true;
        self.loadRouteData();
    }

    fn refreshMemoryCounts(self: *ViewerApp) void {
        self.active_memory_count = 0;
        self.archived_memory_count = 0;
        const st = &(self.store_handle orelse return);
        self.active_memory_count = st.countActiveMemories() catch 0;
        self.archived_memory_count = st.countArchivedMemories() catch 0;
    }

    fn loadSourceRows(self: *ViewerApp, arena: std.mem.Allocator) void {
        const settings = readSettings(arena, self.io, self.paths.settings_path);
        const home = std.fs.path.dirname(self.paths.legacy_dir) orelse self.paths.legacy_dir;
        self.source_rows = source_catalog.resolve(arena, self.io, home, settings, self.sources) catch &.{};
    }

    fn loadCatalogueNow(self: *ViewerApp) void {
        self.catalogue_dirty = false;
        self.sources = &.{};
        self.source_rows = &.{};
        self.projects = &.{};
        self.memory_projects = &.{};
        self.total_indexed_sessions = 0;
        _ = self.catalogue_arena.reset(.free_all);
        self.resetCataloguePages();

        const arena = self.catalogue_arena.allocator();
        const st = &(self.store_handle orelse {
            self.loadSourceRows(arena);
            self.resetDetailArena();
            return;
        });

        if (st.listSources(arena)) |srcs| {
            self.sources = srcs;
            for (srcs) |s| self.total_indexed_sessions +|= s.session_count;
        } else |err| {
            self.setError("Failed to list sources: {s}", .{@errorName(err)});
        }
        self.loadSourceRows(arena);

        if (st.listProjects(arena, null)) |projs| {
            self.projects = projs;
        } else |err| {
            self.setError("Failed to list projects: {s}", .{@errorName(err)});
        }
        self.memory_projects = st.listMemoryProjects(arena) catch &.{};

        self.search_is_fulltext = false;
        _ = self.loadCataloguePage(false, 0);
        _ = self.loadCataloguePage(true, 0);
        if (self.applied_query.items.len > 0 and self.normal_total + self.quiet_total == 0) {
            self.search_is_fulltext = true;
            self.resetCataloguePages();
            _ = self.loadCataloguePage(false, 0);
            _ = self.loadCataloguePage(true, 0);
        }
    }

    fn resetCataloguePages(self: *ViewerApp) void {
        for (&self.catalogue_slots) |*slot| {
            _ = slot.arena.reset(.free_all);
            slot.used = false;
            slot.rows = &.{};
        }
        self.normal_total = 0;
        self.quiet_total = 0;
    }

    fn loadCataloguePage(self: *ViewerApp, quiet: bool, page: u32) []const types.SessionSummary {
        self.catalogue_stamp += 1;
        var victim = &self.catalogue_slots[0];
        for (&self.catalogue_slots) |*slot| {
            if (slot.used and slot.quiet == quiet and slot.page == page) {
                slot.stamp = self.catalogue_stamp;
                return slot.rows;
            }
            if (!victim.used) continue;
            if (!slot.used or slot.stamp < victim.stamp) victim = slot;
        }
        const st = &(self.store_handle orelse return &.{});
        _ = victim.arena.reset(.free_all);
        victim.used = true;
        victim.quiet = quiet;
        victim.page = page;
        victim.stamp = self.catalogue_stamp;
        victim.rows = &.{};
        const found = st.listCatalogue(victim.arena.allocator(), .{
            .query = self.applied_query.items,
            .project = nonEmpty(self.selected_project.items),
            .source = nonEmpty(self.selected_source.items),
            .quiet_only = quiet,
            .metadata_only = !self.search_is_fulltext,
            .descending = self.sort_desc,
            .limit = catalogue_page_size,
            .offset = page * catalogue_page_size,
        }) catch |err| {
            self.setError("Catalogue query failed: {s}", .{@errorName(err)});
            return &.{};
        };
        victim.rows = found.rows;
        if (page == 0 or found.total > 0) {
            if (quiet) self.quiet_total = found.total else self.normal_total = found.total;
        }
        return victim.rows;
    }

    pub fn catalogueRow(self: *ViewerApp, quiet: bool, index: u32) ?*const types.SessionSummary {
        const rows = self.loadCataloguePage(quiet, index / catalogue_page_size);
        const at = index % catalogue_page_size;
        return if (at < rows.len) &rows[at] else null;
    }

    pub fn projectLabel(self: *const ViewerApp, slug: []const u8) []const u8 {
        for (self.projects) |p| {
            if (std.mem.eql(u8, p.project, slug)) return format.projectLabel(slug, p.project_path);
        }
        return format.projectLabel(slug, null);
    }

    pub fn sourceName(self: *const ViewerApp, id: []const u8) []const u8 {
        for (self.source_rows) |s| {
            if (std.mem.eql(u8, s.id, id)) return s.name;
        }
        return id;
    }

    pub fn detailTitle(self: *const ViewerApp) ?[]const u8 {
        const snap = self.detail orelse return null;
        const session = snap.session orelse return null;
        return nonEmpty(session.title);
    }

    fn setText(self: *ViewerApp, list: *std.ArrayList(u8), value: []const u8) bool {
        if (std.mem.eql(u8, list.items, value)) return false;
        const owned = self.gpa.dupe(u8, value) catch return false;
        defer self.gpa.free(owned);
        list.clearRetainingCapacity();
        list.appendSlice(self.gpa, owned) catch return false;
        return true;
    }

    pub fn go(self: *ViewerApp, c: *ui.Context, route: Route) void {
        if (route == .recap) self.recap_view.markListStale();
        self.pending_route = route;
        c.changed = true;
    }

    pub fn openScope(self: *ViewerApp, c: *ui.Context, route: Route) void {
        self.clearQuery();
        _ = self.setText(&self.selected_project, "");
        self.catalogue_dirty = true;
        self.memories_dirty = true;
        self.go(c, route);
    }

    pub fn openMemories(self: *ViewerApp, c: *ui.Context, archived: bool) void {
        self.show_archived = archived;
        self.openScope(c, .memory);
    }

    pub fn openSession(self: *ViewerApp, c: *ui.Context, id: []const u8) void {
        if (self.setText(&self.selected_session_id, id)) {
            self.detail_view.reset();
            self.detail_dirty = true;
        }
        self.go(c, .session_detail);
    }

    pub fn openSubagent(self: *ViewerApp, c: *ui.Context, agent_id: []const u8) void {
        _ = self.setText(&self.subagent_id, agent_id);
        self.go(c, .subagent);
    }

    pub fn openMemory(self: *ViewerApp, c: *ui.Context, id: []const u8) void {
        _ = self.setText(&self.selected_memory_id, id);
        self.memories_dirty = true;
        self.go(c, .memory_detail);
    }

    pub fn openRecap(self: *ViewerApp, c: *ui.Context, id: []const u8) void {
        _ = self.setText(&self.recap_id, id);
        self.recap_view.markDetailStale();
        self.go(c, .recap_detail);
    }

    pub fn selectProject(self: *ViewerApp, c: *ui.Context, slug: []const u8) void {
        _ = self.setText(&self.selected_project, slug);
        self.catalogue_dirty = true;
        self.memories_dirty = true;
        self.sessions_scroll_reset = true;
        self.go(c, if (self.route.scope() == .memory) .memory else .sessions);
    }

    pub fn selectSource(self: *ViewerApp, c: *ui.Context, id: []const u8) void {
        _ = self.setText(&self.selected_source, id);
        self.show_source_filter = false;
        self.catalogue_dirty = true;
        self.sessions_scroll_reset = true;
        c.changed = true;
    }

    pub fn toggleSort(self: *ViewerApp, c: *ui.Context) void {
        self.sort_desc = !self.sort_desc;
        self.catalogue_dirty = true;
        self.memories_dirty = true;
        self.sessions_scroll_reset = true;
        c.changed = true;
    }

    pub fn clearQuery(self: *ViewerApp) void {
        self.search_buf.clear();
        self.applyQuery();
    }

    fn applyQuery(self: *ViewerApp) void {
        const q = std.mem.trim(u8, self.search_buf.text(), " \t\r\n");
        if (!self.setText(&self.applied_query, q)) return;
        self.catalogue_dirty = true;
        self.memories_dirty = true;
        self.sessions_scroll_reset = true;
    }

    fn resetDetailArena(self: *ViewerApp) void {
        self.detail = null;
        self.subagent_timelines = .empty;
        _ = self.detail_arena.reset(.free_all);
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

    pub fn ensureSubagentLoaded(self: *ViewerApp, agent_id: []const u8) ?[]const types.AssembledMessage {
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
        if (st.listMemories(arena, .{
            .query = self.applied_query.items,
            .project = nonEmpty(self.selected_project.items),
            .deleted_only = self.show_archived,
            .descending = self.sort_desc,
            .limit = 1000,
        })) |records| {
            self.memories = records;
        } else |err| {
            self.setError("Failed to query memories: {s}", .{@errorName(err)});
            return;
        }

        if (self.selected_memory_id.items.len == 0) return;
        for (self.memories) |rec| {
            if (std.mem.eql(u8, rec.id, self.selected_memory_id.items)) self.selected_memory = rec;
        }
        if (self.selected_memory == null) {
            self.selected_memory = st.getMemory(arena, self.selected_memory_id.items) catch null;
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

    pub fn startRebuildJob(self: *ViewerApp, c: *ui.Context) void {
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

    fn loadRouteData(self: *ViewerApp) void {
        switch (self.route) {
            .session_detail, .subagent => if (self.detail_dirty) self.loadDetailNow(),
            .memory, .memory_detail => if (self.memories_dirty) self.loadMemoriesNow(),
            .settings => if (self.settings_dirty) self.loadDiagnosticsNow(),
            else => {},
        }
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

        if (self.pending_route) |next| {
            self.pending_route = null;
            if (next != self.route) {
                self.route = next;
                self.show_source_filter = false;
                c.focus = 0;
            }
        }

        self.applyQuery();
        if (self.catalogue_dirty) self.loadCatalogueNow();
        self.loadRouteData();
    }

    fn isSearchFieldFocused(self: *const ViewerApp, c: *const ui.Context) bool {
        if (c.focus_is_text or c.focused_text != null) return true;
        if (c.focus == 0) return false;
        return (self.search_buf.last_id != 0 and c.focus == self.search_buf.last_id) or
            (self.project_search_buf.last_id != 0 and c.focus == self.project_search_buf.last_id);
    }

    fn focusSearch(self: *ViewerApp, c: *ui.Context) void {
        switch (self.route) {
            .sessions, .memory => {},
            .memory_detail => self.route = .memory,
            else => self.route = .sessions,
        }
        self.search_buf.focus();
        c.input.chars = "";
        c.input.ops = &.{};
        c.changed = true;
    }

    fn handleShortcuts(self: *ViewerApp, c: *ui.Context) void {
        // Modifier shortcuts work globally, even while editing search text.
        if (c.shortcut(.{ .key = '1', .cmd = true })) return self.openScope(c, .sessions);
        if (c.shortcut(.{ .key = '2', .cmd = true })) return self.openMemories(c, false);
        if (c.shortcut(.{ .key = '3', .cmd = true })) return self.openMemories(c, true);
        if (c.shortcut(.{ .key = ',', .cmd = true })) return self.openScope(c, .settings);
        if (c.shortcut(.{ .key = 'r', .cmd = true })) {
            self.reload_requested = true;
            c.changed = true;
            return;
        }
        if (c.shortcut(.{ .key = 'f', .cmd = true })) return self.focusSearch(c);

        if (self.isSearchFieldFocused(c)) return;
        if (c.input.cmd or c.input.ctrl or c.input.alt or c.input.chars.len != 1) return;
        const on_list = self.route == .sessions or self.route == .memory;
        switch (std.ascii.toLower(c.input.chars[0])) {
            '/' => if (on_list) self.focusSearch(c),
            's' => if (on_list) {
                c.input.chars = "";
                self.toggleSort(c);
            },
            else => {},
        }
    }

    /// Root immediate-mode view entry point (`ui.View.init(&viewer, ViewerApp.view)`).
    pub fn view(self: *ViewerApp, c: *ui.Context) void {
        c.theme = theme.dark();
        c.theme_chosen = theme.dark();
        c.title_bar_height = shell.title_bar_height;
        c.focus_ring = .{ .color = theme.accent, .width = 2 };

        self.handleShortcuts(c);
        self.syncFrameState(c);

        const root = ui.div(c).column().sizeFull().bg(theme.bg);
        defer root.end();
        kit.backdrop(c);
        shell.titleBar(self, c);

        {
            const columns = ui.div(c).row().wFull().grow().clip();
            defer columns.end();
            shell.sidebar(self, c);
            kit.vline(c, theme.hairline_strong);
            const main = ui.div(c).column().grow().hFull().clip();
            defer main.end();
            shell.toolbar(self, c);
            shell.banner(self, c);
            switch (self.route) {
                .sessions => view_sessions.render(self, c),
                .session_detail, .subagent => view_detail.render(self, c),
                .memory, .memory_detail => view_memory.render(self, c),
                .activity => view_activity.render(self, c),
                .recap, .recap_detail => view_recap.render(self, c),
                .settings => view_settings.render(self, c),
            }
        }
        shell.popovers(self, c);
    }
};

pub fn readSettings(arena: std.mem.Allocator, io: std.Io, path: []const u8) ?std.json.Value {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1024 * 1024)) catch return null;
    return std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{}) catch null;
}

pub fn memoryFileName(m: types.MemoryRecord) []const u8 {
    const path = nonEmpty(m.path) orelse return m.id;
    return format.baseName(path);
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

pub fn nonEmpty(s: ?[]const u8) ?[]const u8 {
    const val = s orelse return null;
    if (val.len == 0) return null;
    return val;
}

pub fn nonEmptyOr(s: ?[]const u8, fallback: []const u8) []const u8 {
    return nonEmpty(s) orelse fallback;
}

pub fn hashKey(prefix: []const u8, key: []const u8) u64 {
    var h = std.hash.Wyhash.init(0x9e3779b97f4a7c15);
    h.update(prefix);
    h.update(key);
    return h.final();
}

pub fn inSet(set: *const std.AutoHashMapUnmanaged(u64, void), id: u64) bool {
    return set.contains(id);
}

pub fn toggleSet(set: *std.AutoHashMapUnmanaged(u64, void), gpa: std.mem.Allocator, id: u64) void {
    if (set.remove(id)) return;
    set.put(gpa, id, {}) catch {};
}

pub fn utf8Prefix(s: []const u8, max_bytes: usize) []const u8 {
    if (s.len <= max_bytes) return s;
    var end = max_bytes;
    while (end > 0 and (s[end] & 0b1100_0000) == 0b1000_0000) {
        end -= 1;
    }
    return s[0..end];
}

pub fn countLines(s: []const u8) usize {
    if (s.len == 0) return 0;
    var lines: usize = 1;
    for (s) |b| {
        if (b == '\n') lines += 1;
    }
    return lines;
}

pub fn previewLines(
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

pub fn compactSingleLine(alloc: std.mem.Allocator, s: []const u8, max_bytes: usize) []const u8 {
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

pub fn formatDurationMs(c: *ui.Context, ms: i64) []const u8 {
    if (ms < 1000) return c.print("{d} ms", .{ms});
    const secs = @as(f64, @floatFromInt(ms)) / 1000.0;
    if (secs < 60.0) return c.print("{d:.1} s", .{secs});
    const mins = @divTrunc(ms, 60_000);
    const rem_s = @divTrunc(@mod(ms, 60_000), 1000);
    return c.print("{d}m {d}s", .{ mins, rem_s });
}

pub fn formatBytes(c: *ui.Context, bytes: u64) []const u8 {
    if (bytes < 1024) return c.print("{d} B", .{bytes});
    const kib = @as(f64, @floatFromInt(bytes)) / 1024.0;
    if (kib < 1024.0) return c.print("{d:.1} KiB", .{kib});
    const mib = kib / 1024.0;
    if (mib < 1024.0) return c.print("{d:.2} MiB", .{mib});
    return c.print("{d:.2} GiB", .{mib / 1024.0});
}

pub fn workflowAttachedToAnyTool(messages: []const types.AssembledMessage, wf: types.WorkflowInfo) bool {
    const pid = wf.parent_tool_use_id orelse return false;
    if (pid.len == 0) return false;
    for (messages) |m| {
        for (m.tool_calls) |tc| {
            if (std.mem.eql(u8, tc.id, pid)) return true;
        }
    }
    return false;
}
