// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const store = @import("store");
const theme = @import("theme.zig");
const kit = @import("kit.zig");
const format = @import("format.zig");
const source_catalog = @import("source_catalog.zig");
const ui_app = @import("ui_app.zig");
const ui = nanoui.ui;
const ViewerApp = ui_app.ViewerApp;

pub const title_bar_height: f32 = 32;
pub const sidebar_width: f32 = 220;
pub const toolbar_height: f32 = 44;

pub fn scopeText(app: *ViewerApp, c: *ui.Context) []const u8 {
    switch (app.route) {
        .activity => return "Activity",
        .recap => return "Recap",
        .recap_detail => return c.print("Recap · {s}", .{app.recap_id.items}),
        .settings => return "Settings",
        .session_detail, .subagent => {
            const title = app.detailTitle() orelse return "Sessions";
            return c.print("Sessions · {s}", .{title});
        },
        .sessions => {
            if (app.selected_project.items.len == 0) return "Sessions";
            return c.print("Sessions · {s}", .{app.projectLabel(app.selected_project.items)});
        },
        .memory_detail => {
            const m = app.selected_memory orelse return "Memory";
            return c.print("Memory · {s}", .{ui_app.memoryFileName(m)});
        },
        .memory => {
            const view: []const u8 = if (app.show_archived) "Archived" else "Active";
            if (app.selected_project.items.len == 0) return c.print("Memory · {s}", .{view});
            return c.print("Memory · {s} · {s}", .{ view, app.projectLabel(app.selected_project.items) });
        },
    }
}

pub fn titleBar(app: *ViewerApp, c: *ui.Context) void {
    const wrap = ui.div(c).column().wFull().h(title_bar_height).bg(theme.black(0.15)).windowDrag();
    defer wrap.end();
    {
        const row = ui.div(c).row().wFull().grow().pl(78).pr(16).gap(6).center();
        defer row.end();
        ui.text(c, "Obelisk", .{ .size = 12, .weight = .semibold, .color = theme.fg_2 });
        ui.text(c, "—", .{ .size = 12, .weight = .medium, .color = theme.muted_2 });
        const scope = ui.div(c).row().maxW(@max(120, c.size.w - 260)).clip();
        defer scope.end();
        ui.text(c, scopeText(app, c), .{ .size = 12, .weight = .medium, .color = theme.muted, .truncate = .ellipsis });
    }
    kit.hline(c, theme.hairline);
}

fn sectionOpen(c: *ui.Context, title: []const u8) ui.Div {
    const box = ui.div(c).column().wFull().px(6).py(8);
    if (title.len > 0) sectionTitle(c, title);
    return box;
}

fn sectionTitle(c: *ui.Context, title: []const u8) void {
    const t = ui.div(c).row().wFull().h(25).px(10).pt(4).pb(6).itemsCenter();
    defer t.end();
    ui.text(c, title, .{ .size = 10.5, .weight = .medium, .tracking = 0.42, .color = theme.muted });
}

pub fn sidebar(app: *ViewerApp, c: *ui.Context) void {
    const aside = ui.div(c).column().w(sidebar_width - 1).hFull().bg(theme.black(0.2));
    defer aside.end();

    brandRow(app, c);
    kit.hline(c, theme.hairline);

    const scope = app.route.scope();
    const all_projects = app.selected_project.items.len == 0;
    {
        const s = sectionOpen(c, "Library");
        defer s.end();
        if (kit.sidebarItem(c, .{
            .key = "nav-sessions",
            .icon = .sessions,
            .label = "Sessions",
            .count = app.total_indexed_sessions,
            .active = scope == .sessions and all_projects,
        })) app.openScope(c, .sessions);
        if (kit.sidebarItem(c, .{
            .key = "nav-memory",
            .icon = .memory,
            .label = "Memory",
            .count = app.active_memory_count + app.archived_memory_count,
            .active = scope == .memory and !app.show_archived and all_projects,
        })) app.openMemories(c, false);
        if (kit.sidebarItem(c, .{
            .key = "nav-active",
            .icon = .dot_filled,
            .label = "Active",
            .count = app.active_memory_count,
            .active = scope == .memory and !app.show_archived and all_projects,
            .sub = true,
        })) app.openMemories(c, false);
        if (kit.sidebarItem(c, .{
            .key = "nav-archived",
            .icon = .dot_ring,
            .label = "Archived",
            .count = app.archived_memory_count,
            .active = scope == .memory and app.show_archived and all_projects,
            .sub = true,
        })) app.openMemories(c, true);
    }
    kit.hline(c, theme.hairline);
    {
        const s = sectionOpen(c, "Stats");
        defer s.end();
        if (kit.sidebarItem(c, .{ .key = "nav-activity", .icon = .activity, .label = "Activity", .active = scope == .activity })) app.openScope(c, .activity);
        if (kit.sidebarItem(c, .{ .key = "nav-recap", .icon = .recap, .label = "Recap", .active = app.route == .recap })) app.openScope(c, .recap);
    }
    kit.hline(c, theme.hairline);

    if (scope == .sessions or scope == .memory) {
        projects(app, c);
    } else {
        ui.spacer(c);
    }
    kit.hline(c, theme.hairline);
    {
        const s = sectionOpen(c, "");
        defer s.end();
        if (kit.sidebarItem(c, .{ .key = "nav-settings", .icon = .settings, .label = "Settings", .active = app.route == .settings })) app.openScope(c, .settings);
    }
}

fn brandRow(app: *ViewerApp, c: *ui.Context) void {
    const row = ui.div(c).row().wFull().h(35).pl(14).pr(8).gap(8).itemsCenter();
    defer row.end();
    _ = ui.svg(c, .{ .key = "obelisk-mark", .bytes = kit.obelisk_mark, .size = 18 });
    ui.text(c, "Obelisk", .{ .size = 13, .weight = .semibold, .color = theme.fg_2 });
    ui.spacer(c);

    const crowded = app.source_rows.len > 12;
    const gap: f32 = if (crowded) 2 else 3;
    const size: f32 = if (crowded) 4 else 5;
    ui.key(c, "source-health");
    const dots = ui.div(c).row().h(20).px(6).gap(gap).itemsCenter().rounded(4).control().bg(theme.clear).hover(theme.surface_strong);
    defer dots.end();
    c.addA11y(dots.index, .button, "Connected sources", "", app.show_source_popover, true);
    _ = dots.tooltip("Connected sources", .{});
    if (dots.clicked()) app.show_source_popover = !app.show_source_popover;
    for (app.source_rows) |src| switch (src.status) {
        .ok => kit.glowDot(c, size, src.color, 4),
        .warn => kit.dot(c, size, src.color.alpha(0.4)),
        .err => kit.dot(c, size, src.color.alpha(0.25)),
    };
}

const ProjectRow = struct { slug: []const u8, label: []const u8, count: u32 };

fn scopedProjects(app: *ViewerApp, c: *ui.Context) []const ProjectRow {
    const a = c.alloc();
    var out: std.ArrayList(ProjectRow) = .empty;
    if (app.route.scope() == .sessions) {
        for (app.projects) |p| {
            out.append(a, .{ .slug = p.project, .label = format.projectLabel(p.project, p.project_path), .count = p.session_count }) catch break;
        }
        return out.items;
    }
    for (app.projects) |p| {
        const n = memoryProjectCount(app, p.project);
        if (n > 0) out.append(a, .{ .slug = p.project, .label = format.projectLabel(p.project, p.project_path), .count = n }) catch break;
    }
    outer: for (app.memory_projects) |mp| {
        if (memoryProjectCount(app, mp.project) == 0) continue;
        for (out.items) |have| if (std.mem.eql(u8, have.slug, mp.project)) continue :outer;
        out.append(a, .{ .slug = mp.project, .label = app.projectLabel(mp.project), .count = memoryProjectCount(app, mp.project) }) catch break;
    }
    return out.items;
}

fn memoryProjectCount(app: *const ViewerApp, slug: []const u8) u32 {
    for (app.memory_projects) |mp| {
        if (std.mem.eql(u8, mp.project, slug)) return if (app.show_archived) mp.archived else mp.active;
    }
    return 0;
}

fn projects(app: *ViewerApp, c: *ui.Context) void {
    const section = ui.div(c).column().wFull().grow().px(6).pt(8).clip();
    defer section.end();

    const rows = scopedProjects(app, c);
    const q = std.mem.trim(u8, app.project_search_buf.text(), " \t");
    var noise: u32 = 0;
    for (rows) |r| {
        if (matches(r, q) and format.isNoiseProject(r.label, r.count)) noise += 1;
    }

    {
        const head = ui.div(c).row().wFull().h(if (noise > 0) 35.5 else 24.7).px(10).pt(4).pb(6).itemsCenter().justifyBetween();
        defer head.end();
        ui.text(c, "Projects", .{ .size = 10.5, .weight = .medium, .tracking = 0.42, .color = theme.muted });
        if (noise > 0) {
            ui.key(c, "noise-toggle");
            const on = app.show_noise_projects;
            const b = ui.div(c).row().h(20).px(6).gap(4).itemsCenter().rounded(3).control().bg(if (on) theme.accent_soft else theme.clear).hover(theme.surface);
            if (on) _ = b.border(theme.accent.alpha(0.35));
            defer b.end();
            const it = b.interaction();
            kit.icon(c, .lines, 10, if (on) theme.accent_2 else theme.muted);
            kit.mono(c, if (on) "hide noise" else "show all", 10, if (on) theme.accent_2 else if (it.hovered) theme.fg_2 else theme.muted);
            if (it.clicked) {
                app.show_noise_projects = !on;
                c.changed = true;
            }
        }
    }

    if (rows.len >= 6) {
        const holder = ui.div(c).row().wFull().px(6).pb(6);
        defer holder.end();
        const focused = app.project_search_buf.last_id != 0 and c.focus == app.project_search_buf.last_id;
        const box = ui.div(c).row().wFull().h(24).pl(8).pr(8).gap(5).itemsCenter().rounded(4)
            .bg(if (focused) theme.surface_strong else theme.surface)
            .border(if (focused) theme.accent else theme.hairline);
        defer box.end();
        kit.icon(c, .search, 11, theme.muted);
        ui.key(c, "project-filter");
        _ = ui.textField(c, &app.project_search_buf, .{
            .placeholder = "Filter projects…",
            .width = .fill,
            .size = 12,
            .bare = true,
            .color = theme.fg,
            .placeholder_color = theme.muted,
        });
    }

    ui.key(c, "project-list");
    const list = ui.div(c).column().wFull().grow().pt(2).pb(8).scrollY();
    defer list.end();
    const inner = ui.div(c).column().wFull().pr(8);
    defer inner.end();
    for (rows) |r| {
        if (matches(r, q) and !format.isNoiseProject(r.label, r.count)) projectItem(app, c, r, false);
    }
    if (noise == 0) return;
    {
        ui.key(c, "noise-fold");
        const open = app.show_noise_projects;
        const fold = ui.div(c).row().wFull().h(26).px(10).gap(8).itemsCenter().rounded(5).control().bg(theme.clear).hover(theme.surface_strong);
        defer fold.end();
        const it = fold.interaction();
        kit.icon(c, if (open) .chevron_down else .chevron, 9, theme.muted);
        kit.fillText(c, c.print("{d} test projects hidden", .{noise}), .{ .size = 12, .color = if (it.hovered) theme.fg_2 else theme.muted });
        ui.textf(c, .{ .size = 10, .mono = true, .color = theme.muted }, "{d}", .{noise});
        if (it.clicked) {
            app.show_noise_projects = !open;
            c.changed = true;
        }
    }
    if (!app.show_noise_projects) return;
    for (rows) |r| {
        if (matches(r, q) and format.isNoiseProject(r.label, r.count)) projectItem(app, c, r, true);
    }
}

fn matches(r: ProjectRow, q: []const u8) bool {
    return q.len == 0 or std.ascii.findIgnoreCase(r.label, q) != null;
}

fn projectItem(app: *ViewerApp, c: *ui.Context, r: ProjectRow, noise: bool) void {
    if (kit.sidebarItem(c, .{
        .key = c.print("project:{s}", .{r.slug}),
        .icon = .folder,
        .label = r.label,
        .count = r.count,
        .active = std.mem.eql(u8, app.selected_project.items, r.slug),
        .noise = noise,
    })) app.selectProject(c, r.slug);
}

fn crumb(c: *ui.Context, label: []const u8) bool {
    ui.key(c, c.print("crumb:{s}", .{label}));
    const b = ui.div(c).row().h(22).px(6).itemsCenter().rounded(4).control().bg(theme.clear).hover(theme.surface_strong);
    defer b.end();
    const it = b.interaction();
    c.addA11y(b.index, .link, label, "", false, true);
    ui.text(c, label, .{ .size = 14, .color = if (it.hovered) theme.fg_2 else theme.muted });
    if (it.clicked) c.changed = true;
    return it.clicked;
}

fn crumbSep(c: *ui.Context) void {
    ui.text(c, "/", .{ .size = 14, .color = theme.muted_2 });
}

fn terminal(c: *ui.Context, label: []const u8, as_file: bool) void {
    const b = ui.div(c).row().h(22).px(6).itemsCenter().clip();
    defer b.end();
    ui.text(c, label, .{
        .size = 14,
        .weight = if (as_file) .medium else .semibold,
        .mono = as_file,
        .color = theme.fg,
        .truncate = .ellipsis,
    });
}

pub fn toolbar(app: *ViewerApp, c: *ui.Context) void {
    const wrap = ui.div(c).column().wFull().h(toolbar_height).bg(theme.black(0.15));
    defer wrap.end();
    {
        const bar = ui.div(c).row().wFull().grow().px(14).gap(10).itemsCenter();
        defer bar.end();
        breadcrumb(app, c);
        switch (app.route) {
            .sessions, .memory => listTools(app, c),
            .recap => recapTools(app, c),
            else => {},
        }
    }
    kit.hline(c, theme.hairline_strong);
}

fn breadcrumb(app: *ViewerApp, c: *ui.Context) void {
    const row = ui.div(c).row().grow().gap(6).itemsCenter().clip();
    defer row.end();
    switch (app.route) {
        .sessions, .memory => {
            const name: []const u8 = if (app.route == .sessions) "Sessions" else "Memory";
            if (app.selected_project.items.len == 0) return terminal(c, name, false);
            if (crumb(c, name)) app.selectProject(c, "");
            crumbSep(c);
            terminal(c, app.projectLabel(app.selected_project.items), false);
        },
        .session_detail => {
            if (crumb(c, "Sessions")) app.go(c, .sessions);
            crumbSep(c);
            terminal(c, app.detailTitle() orelse app.selected_session_id.items, false);
        },
        .subagent => {
            if (crumb(c, "Sessions")) app.go(c, .sessions);
            crumbSep(c);
            const title = app.detailTitle() orelse app.selected_session_id.items;
            if (crumb(c, ui_app.utf8Prefix(title, 30))) app.go(c, .session_detail);
            crumbSep(c);
            terminal(c, app.subagent_id.items, false);
        },
        .memory_detail => {
            if (crumb(c, "Memory")) app.go(c, .memory);
            crumbSep(c);
            terminal(c, if (app.selected_memory) |m| ui_app.memoryFileName(m) else app.selected_memory_id.items, true);
        },
        .activity => terminal(c, "Activity", false),
        .recap => terminal(c, "Recap", false),
        .recap_detail => {
            if (crumb(c, "Recap")) app.go(c, .recap);
            crumbSep(c);
            terminal(c, app.recap_id.items, false);
        },
        .settings => terminal(c, "Settings", false),
    }
}

fn listTools(app: *ViewerApp, c: *ui.Context) void {
    if (app.route == .sessions and app.source_rows.len > 1) sourceFilterButton(app, c);
    searchField(app, c);

    ui.key(c, "sort-toggle");
    const b = ui.div(c).row().h(26).pl(8).pr(4).gap(2).itemsCenter().rounded(5).control().bg(theme.clear).hover(theme.surface_strong);
    defer b.end();
    const it = b.interaction();
    const color = if (it.hovered) theme.fg_2 else theme.muted;
    c.addA11y(b.index, .button, "Toggle sort (S)", "", false, true);
    ui.text(c, if (app.sort_desc) "newest" else "oldest", .{ .size = 12, .mono = true, .tracking = 0.24, .color = color });
    const arrows = ui.div(c).size(13, 13);
    {
        const up = ui.div(c).absolute().opacity(if (app.sort_desc) 0.25 else 1);
        defer up.end();
        kit.icon(c, .arrow_up, 13, color);
    }
    {
        const down = ui.div(c).absolute().opacity(if (app.sort_desc) 1 else 0.25);
        defer down.end();
        kit.icon(c, .arrow_down, 13, color);
    }
    arrows.end();
    if (it.clicked) app.toggleSort(c);
}

fn searchField(app: *ViewerApp, c: *ui.Context) void {
    const focused = app.search_buf.last_id != 0 and c.focus == app.search_buf.last_id;
    const box = ui.div(c).row().w(220).h(26).pl(8).pr(6).gap(6).itemsCenter().rounded(5)
        .bg(if (focused) theme.surface_strong else theme.surface)
        .border(if (focused) theme.accent else theme.hairline);
    if (focused) _ = box.shadow(.{ .color = theme.accent_soft, .blur = 0, .y = 0, .spread = 2, .knockout = true });
    defer box.end();
    kit.icon(c, .search, 12, theme.muted);
    ui.key(c, "list-search");
    _ = ui.textField(c, &app.search_buf, .{
        .placeholder = "Search…",
        .label = "Search",
        .width = .fill,
        .size = 13,
        .bare = true,
        .color = theme.fg,
        .placeholder_color = theme.muted,
        .select_all_on_focus = true,
    });
    if (!focused and app.search_buf.text().len == 0) {
        const k = ui.div(c).row().h(16).px(5).itemsCenter().rounded(3).border(theme.hairline);
        defer k.end();
        kit.mono(c, "/", 10, theme.muted);
    }
}

fn sourceFilterButton(app: *ViewerApp, c: *ui.Context) void {
    const active = app.selected_source.items.len > 0;
    ui.key(c, "source-filter");
    const b = ui.div(c).row().h(26).px(10).gap(6).itemsCenter().rounded(5).control()
        .bg(if (active) theme.accent_soft else theme.surface)
        .hover(if (active) theme.accent_soft else theme.surface_strong)
        .border(if (active) theme.accent.alpha(0.35) else theme.hairline_strong);
    defer b.end();
    const label = if (active) app.sourceName(app.selected_source.items) else "All sources";
    c.addA11y(b.index, .button, "Filter by source", label, app.show_source_filter, true);
    kit.icon(c, .filter, 11, if (active) theme.accent_2 else theme.fg_2);
    ui.text(c, label, .{ .size = 10.5, .mono = true, .tracking = 0.42, .color = if (active) theme.accent else theme.muted });
    if (b.clicked()) app.show_source_filter = !app.show_source_filter;
    if (c.rects.get(b.id())) |r| app.source_filter_anchor = r;
}

fn recapTools(app: *ViewerApp, c: *ui.Context) void {
    const group = ui.div(c).row().h(26).rounded(5).border(theme.hairline_strong).clip();
    inline for (.{ .{ "Weekly", false }, .{ "Monthly", true } }) |tab| {
        {
            ui.key(c, tab[0]);
            const active = app.recap_monthly == tab[1];
            const b = ui.div(c).row().hFull().px(12).itemsCenter().control()
                .bg(if (active) theme.accent_soft else theme.clear)
                .hover(if (active) theme.accent_soft else theme.surface);
            defer b.end();
            c.addA11y(b.index, .radio_button, tab[0], "", active, true);
            const it = b.interaction();
            ui.text(c, tab[0], .{ .size = 12, .color = if (active) theme.accent_2 else if (it.hovered) theme.fg_2 else theme.muted });
            if (it.clicked) {
                app.recap_monthly = tab[1];
                c.changed = true;
            }
        }
        if (!tab[1]) kit.vline(c, theme.hairline_strong);
    }
    group.end();

    ui.key(c, "recap-generate");
    const b = ui.div(c).row().h(26).px(12).gap(5).itemsCenter().rounded(5).control()
        .bg(theme.accent_soft)
        .hover(theme.accent.alpha(0.18))
        .border(theme.accent.alpha(0.35));
    defer b.end();
    const it = b.interaction();
    c.addA11y(b.index, .button, "Generate", "", false, true);
    ui.text(c, "+", .{ .size = 14, .color = theme.accent_2.alpha(0.8) });
    ui.text(c, "Generate", .{ .size = 12, .weight = .medium, .color = if (it.hovered) theme.fg else theme.accent_2 });
    if (it.clicked) {
        app.recap_generate_open = true;
        c.changed = true;
    }
}

fn scrim(c: *ui.Context, key: []const u8) bool {
    ui.key(c, key);
    const back = ui.div(c).fixed().sizeFull().layer(8).occlude();
    defer back.end();
    return back.clicked();
}

pub fn popovers(app: *ViewerApp, c: *ui.Context) void {
    if (app.show_source_popover) {
        if (scrim(c, "sources-scrim")) app.show_source_popover = false;
        sourcesPopover(app, c);
    }
    if (app.show_source_filter and app.route == .sessions) {
        if (scrim(c, "filter-scrim")) app.show_source_filter = false;
        sourceFilterMenu(app, c);
    }
}

fn popoverBox(c: *ui.Context, x: f32, y: f32, w: f32) ui.Div {
    return ui.div(c).column().fixed().offset(x, y).w(w).layer(9).occlude().rounded(8)
        .bg(theme.popover)
        .border(theme.hairline_strong)
        .shadow(.{ .color = theme.black(0.6), .blur = 40, .y = 12 })
        .clip();
}

fn sourcesPopover(app: *ViewerApp, c: *ui.Context) void {
    const y = title_bar_height + 42;
    const box = popoverBox(c, 8, y, 260);
    defer box.end();
    {
        const head = ui.div(c).row().wFull().px(14).pt(10).pb(8);
        defer head.end();
        ui.text(c, "Connected sources", .{ .size = 11.5, .color = theme.muted });
    }
    kit.hline(c, theme.hairline);
    {
        ui.key(c, "sources-popover-list");
        const list = ui.div(c).column().wFull().py(6).maxH(@max(160, c.size.h - y - 120)).scrollY();
        defer list.end();
        for (app.source_rows) |src| {
            ui.key(c, src.id);
            const row = ui.div(c).row().wFull().px(14).py(8).gap(10).itemsCenter().control().bg(theme.clear).hover(theme.white(0.03));
            defer row.end();
            kit.glowDot(c, 7, src.color, 6);
            {
                const body = ui.div(c).column().grow().gap(2);
                defer body.end();
                {
                    const name = ui.div(c).row().gap(6).itemsCenter();
                    defer name.end();
                    ui.text(c, src.name, .{ .size = 12.5, .weight = .medium, .color = theme.fg });
                    if (src.session_count > 0) {
                        ui.textf(c, .{ .size = 10.5, .mono = true, .color = theme.muted }, "{d} sessions", .{src.session_count});
                    }
                }
                kit.mono(c, src.status_text, 10.5, switch (src.status) {
                    .ok => theme.muted,
                    .warn => theme.warn,
                    .err => theme.danger,
                });
            }
            if (row.clicked()) {
                app.show_source_popover = false;
                app.openScope(c, .settings);
            }
        }
    }
    kit.hline(c, theme.hairline);
    {
        const foot = ui.div(c).row().wFull().px(14).py(8).bg(theme.black(0.2));
        defer foot.end();
        ui.key(c, "manage-sources");
        const link = ui.div(c).column().control();
        defer link.end();
        const it = link.interaction();
        ui.text(c, "Manage in Settings →", .{ .size = 11.5, .color = if (it.hovered) theme.accent else theme.accent_2 });
        kit.hline(c, if (it.hovered) theme.accent else theme.accent.alpha(0.4));
        if (it.clicked) {
            app.show_source_popover = false;
            app.openScope(c, .settings);
        }
    }
}

fn sourceFilterMenu(app: *ViewerApp, c: *ui.Context) void {
    const r = app.source_filter_anchor;
    const y = r.y + r.h + 6;
    const box = popoverBox(c, r.x + r.w - 220, y, 220);
    defer box.end();
    ui.key(c, "source-filter-list");
    const list = ui.div(c).column().wFull().p(6).maxH(@max(160, c.size.h - y - 24)).scrollY();
    defer list.end();
    const all = app.selected_source.items.len == 0;
    for (app.source_rows) |src| {
        const on = all or std.mem.eql(u8, app.selected_source.items, src.id);
        if (filterRow(c, src.id, src.name, on, if (on) theme.fg else theme.fg_2)) app.selectSource(c, src.id);
    }
    {
        const gap = ui.div(c).column().wFull().px(6).py(4);
        defer gap.end();
        kit.hline(c, theme.hairline);
    }
    if (filterRow(c, "all-sources", "All sources", all, theme.accent_2)) app.selectSource(c, "");
}

fn filterRow(c: *ui.Context, key: []const u8, label: []const u8, on: bool, color: theme.Color) bool {
    ui.key(c, key);
    const row = ui.div(c).row().wFull().px(10).py(8).gap(10).itemsCenter().rounded(5).control().bg(theme.clear).hover(theme.white(0.03));
    defer row.end();
    c.addA11y(row.index, .radio_button, label, "", on, true);
    {
        const box = ui.div(c).size(14, 14).center().rounded(3).borderW(1.5)
            .border(if (on) theme.accent else theme.muted);
        if (on) _ = box.bg(theme.accent).shadow(.{ .color = theme.accent_glow, .blur = 6, .y = 0 });
        defer box.end();
        if (on) kit.icon(c, .check, 10, theme.bg);
    }
    ui.text(c, label, .{ .size = 12.5, .color = color });
    return row.clicked();
}

pub fn banner(app: *ViewerApp, c: *ui.Context) void {
    const is_error = app.last_error != null;
    const message = app.last_error orelse app.status_notice orelse return;
    const bar = ui.div(c).row().wFull().px(16).py(6).gap(10).itemsCenter().bg(if (is_error) theme.danger_soft else theme.surface);
    defer bar.end();
    if (is_error) kit.chip(c, "Error", theme.danger.alpha(0.18), theme.danger);
    kit.fillText(c, message, .{ .size = 12, .color = if (is_error) theme.fg else theme.muted });
    if (kit.button(c, "banner-dismiss", "Dismiss", .normal, 22)) app.dismissBanner();
}
