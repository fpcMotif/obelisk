// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const nanoui = @import("nanoui");
const theme = @import("theme.zig");
const kit = @import("kit.zig");
const parse = @import("markdown_parse.zig");
const ui = nanoui.ui;
const Color = ui.Color;
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const Doc = parse.Doc;
pub const parseDoc = parse.parseDoc;
pub const isOpenable = parse.isOpenable;

pub const Variant = enum { body, msg, compact };

pub const Options = struct {
    variant: Variant = .body,
    size: f32 = 0,
    query: []const u8 = "",
    key: []const u8 = "md",
    margin_before: f32 = 0,
    margin_after: f32 = 0,
};

pub const Metrics = struct {
    size: f32,
    lh: f32,
    color: Color,
    h: [3]f32,
    h_color: ?Color = null,
    h_top: f32,
    h_bottom: f32,
    p_em: f32,
    zero_edges: bool,
    list_em: f32,
    list_pad: f32,
    li_em: f32,
    code_px: f32,
    code_pad_x: f32,
    pre_px: f32,
    pre_lh: f32,
    pre_pad_x: f32,
    pre_pad_y: f32,
    pre_radius: f32,
    pre_em: f32,
    bq_em: f32,
    bq_pad: f32,
    bq_color: Color,
    table_px: f32,
    table_em: f32,
    cell_x: f32,
    cell_y: f32,
    strong_weight: ui.Weight,
    strong_color: ?Color = null,
    rule_em: f32,
    tracking: f32 = 0,
    family: ?[]const u8 = null,
};

pub fn metrics(variant: Variant, size_override: f32) Metrics {
    var m: Metrics = switch (variant) {
        .body => .{
            .size = 14,
            .lh = 1.65,
            .color = theme.fg,
            .h = .{ 20, 17, 15 },
            .h_top = 1.5,
            .h_bottom = 0.5,
            .p_em = 0.6,
            .zero_edges = false,
            .list_em = 0.6,
            .list_pad = 24,
            .li_em = 0.2,
            .code_px = 12.5,
            .code_pad_x = 5,
            .pre_px = 12,
            .pre_lh = 1.55,
            .pre_pad_x = 14,
            .pre_pad_y = 12,
            .pre_radius = 6,
            .pre_em = 0.8,
            .bq_em = 0.8,
            .bq_pad = 14,
            .bq_color = theme.fg_2,
            .table_px = 12.5,
            .table_em = 0.8,
            .cell_x = 10,
            .cell_y = 6,
            .strong_weight = .bold,
            .rule_em = 1.5,
        },
        .msg => .{
            .size = 13,
            .lh = 1.75,
            .color = theme.fg,
            .h = .{ 16, 15, 14 },
            .h_top = 1,
            .h_bottom = 0.4,
            .p_em = 0.5,
            .zero_edges = true,
            .list_em = 0.5,
            .list_pad = 22,
            .li_em = 0.18,
            .code_px = 12,
            .code_pad_x = 5,
            .pre_px = 11.5,
            .pre_lh = 1.55,
            .pre_pad_x = 12,
            .pre_pad_y = 10,
            .pre_radius = 5,
            .pre_em = 0.7,
            .bq_em = 0.6,
            .bq_pad = 12,
            .bq_color = theme.fg_2,
            .table_px = 12,
            .table_em = 0.6,
            .cell_x = 9,
            .cell_y = 5,
            .strong_weight = .semibold,
            .rule_em = 0,
            .tracking = 0.065,
            .family = theme.message_family,
        },
        .compact => .{
            .size = 12,
            .lh = 1.55,
            .color = theme.fg_2,
            .h = .{ 14, 13, 12 },
            .h_color = theme.fg,
            .h_top = 1,
            .h_bottom = 0.4,
            .p_em = 0.5,
            .zero_edges = true,
            .list_em = 0.5,
            .list_pad = 20,
            .li_em = 0.15,
            .code_px = 11.5,
            .code_pad_x = 4,
            .pre_px = 11,
            .pre_lh = 1.5,
            .pre_pad_x = 10,
            .pre_pad_y = 8,
            .pre_radius = 4,
            .pre_em = 0.6,
            .bq_em = 0.6,
            .bq_pad = 12,
            .bq_color = theme.muted,
            .table_px = 11.5,
            .table_em = 0.6,
            .cell_x = 8,
            .cell_y = 4,
            .strong_weight = .semibold,
            .strong_color = theme.fg,
            .rule_em = 0,
        },
    };
    if (size_override > 0 and size_override != m.size) {
        const k = size_override / m.size;
        m.size = size_override;
        for (&m.h) |*h| h.* *= k;
        m.code_px *= k;
        m.pre_px *= k;
        m.table_px *= k;
        m.tracking *= k;
    }
    return m;
}

const Edges = struct { top: f32, bottom: f32 };

pub const Built = struct {
    text: []const u8,
    spans: []const ui.Span,
    links: []const LinkRange,
};

pub const LinkRange = struct { start: u32, end: u32, url: []const u8 };

pub const TextSpec = struct {
    size: f32,
    line_height: f32,
    weight: ui.Weight = .regular,
    color: Color,
    italic: bool = false,
    code_px: f32,
    code_pad_x: f32,
    strong_weight: ui.Weight,
    strong_color: ?Color = null,
    align_: ui.TextAlign = .start,
    tracking: f32 = 0,
    family: ?[]const u8 = null,
    pad: []const u8 = "",
    prefix: []const u8 = "",
};

fn weightMax(a: ui.Weight, b: ui.Weight) ui.Weight {
    return if (a.css() >= b.css()) a else b;
}

pub fn build(a: Allocator, seg: parse.Seg, links: []const []const u8, spec: TextSpec, query: []const u8) Allocator.Error!Built {
    var out: ArrayList(u8) = .empty;
    var spans: ArrayList(ui.Span) = .empty;
    var ranges: ArrayList(LinkRange) = .empty;
    try out.appendSlice(a, spec.prefix);
    for (seg.runs) |r| {
        const piece = seg.text[r.start..r.end];
        if (r.flags.code and spec.pad.len > 0) try out.appendSlice(a, spec.pad);
        var from: usize = 0;
        while (from < piece.len) {
            var hit_start: usize = piece.len;
            var hit_end: usize = piece.len;
            if (query.len > 0) if (std.ascii.findIgnoreCasePos(piece, from, query)) |at| {
                hit_start = at;
                hit_end = at + query.len;
            };
            if (hit_start > from) try emitPiece(a, &out, &spans, &ranges, piece[from..hit_start], r, links, spec, false);
            if (hit_end > hit_start) try emitPiece(a, &out, &spans, &ranges, piece[hit_start..hit_end], r, links, spec, true);
            from = hit_end;
        }
        if (r.flags.code and spec.pad.len > 0) try out.appendSlice(a, spec.pad);
    }
    return .{ .text = out.items, .spans = spans.items, .links = ranges.items };
}

fn emitPiece(a: Allocator, out: *ArrayList(u8), spans: *ArrayList(ui.Span), ranges: *ArrayList(LinkRange), piece: []const u8, r: parse.Run, links: []const []const u8, spec: TextSpec, marked: bool) Allocator.Error!void {
    const start: u32 = @intCast(out.items.len);
    if (r.flags.code) try out.appendSlice(a, piece) else for (piece) |ch| {
        if (ch == ' ' and out.items.len > 0 and out.items[out.items.len - 1] == ' ') continue;
        try out.append(a, ch);
    }
    const end: u32 = @intCast(out.items.len);
    const linked = r.link >= 0 and @as(usize, @intCast(r.link)) < links.len;
    var sp: ui.Span = .{ .start = start, .end = end };
    var any = false;
    if (r.flags.bold) {
        sp.weight = weightMax(spec.weight, spec.strong_weight);
        if (spec.strong_color) |col| sp.color = col;
        any = true;
    }
    if (r.flags.italic and !spec.italic) {
        sp.italic = true;
        any = true;
    }
    if (r.flags.code) {
        sp.mono = true;
        sp.color = theme.accent_2;
        sp.background = theme.white(0.06);
        any = true;
    }
    if (linked) {
        sp.color = theme.accent_2;
        sp.underline = true;
        any = true;
        try ranges.append(a, .{ .start = start, .end = end, .url = links[@intCast(r.link)] });
    }
    if (r.flags.strike) {
        sp.strike = true;
        any = true;
    }
    if (marked) {
        sp.color = theme.accent_2;
        sp.background = theme.accent_soft;
        any = true;
    }
    if (any) try spans.append(a, sp);
}

pub fn padFor(c: *ui.Context, style: ui.TextStyle, want: f32) []const u8 {
    const unit = "\u{202F}";
    const w = c.text.width(unit, style);
    if (w <= 0.01) return "";
    const n: usize = @intFromFloat(@max(0, @round(want / w)));
    if (n == 0) return "";
    const buf = c.alloc().alloc(u8, unit.len * n) catch return "";
    for (0..n) |i| @memcpy(buf[i * unit.len ..][0..unit.len], unit);
    return buf;
}

const Renderer = struct {
    c: *ui.Context,
    a: Allocator,
    m: Metrics,
    opts: Options,
    query: []const u8,
    pending: f32 = 0,
    skip: bool = false,
    uid: u32 = 0,
    indent: f32 = 0,
    avail: f32,
    italic: bool = false,
    list_depth: u8 = 0,

    fn nextKey(self: *Renderer, tag: []const u8) []const u8 {
        self.uid += 1;
        return self.c.print("{s}:{s}{d}", .{ self.opts.key, tag, self.uid });
    }

    fn gapBefore(self: *Renderer, top: f32) void {
        if (self.skip) {
            self.skip = false;
            self.pending = 0;
            return;
        }
        const gap = @max(self.pending, top);
        self.pending = 0;
        if (gap > 0.01) kit.vspace(self.c, gap);
    }

    fn paraEdges(self: *Renderer, first: bool, last: bool, tight: bool) Edges {
        if (tight) return .{ .top = 0, .bottom = 0 };
        const em = self.m.p_em * self.m.size;
        if (self.m.zero_edges) return .{ .top = if (first) 0 else em, .bottom = if (last) 0 else em };
        return .{ .top = em, .bottom = em };
    }

    fn headingSize(self: *Renderer, level: u8) f32 {
        return switch (level) {
            1 => self.m.h[0],
            2 => self.m.h[1],
            3 => self.m.h[2],
            4 => self.m.size,
            5 => self.m.size * 0.83,
            else => self.m.size * 0.67,
        };
    }

    fn headingEdges(self: *Renderer, level: u8, first: bool) Edges {
        if (level > 3) return .{ .top = 0, .bottom = 0 };
        const s = self.headingSize(level);
        return .{ .top = if (first) 0 else self.m.h_top * s, .bottom = self.m.h_bottom * s };
    }

    fn tableEm(self: *Renderer) f32 {
        return self.m.table_em * self.m.table_px;
    }

    fn ownEdges(self: *Renderer, blk: parse.Block, first: bool, last: bool, tight: bool) Edges {
        const m = self.m;
        return switch (blk) {
            .paragraph => self.paraEdges(first, last, tight),
            .heading => |h| self.headingEdges(h.level, first),
            .code => .{ .top = m.pre_em * m.size, .bottom = m.pre_em * m.size },
            .rule => .{ .top = m.rule_em * m.size, .bottom = m.rule_em * m.size },
            .quote => .{ .top = m.bq_em * m.size, .bottom = m.bq_em * m.size },
            .list => .{ .top = m.list_em * m.size, .bottom = m.list_em * m.size },
            .table => .{ .top = self.tableEm(), .bottom = self.tableEm() },
        };
    }

    fn collapsedTop(self: *Renderer, blk: parse.Block, first: bool, last: bool, tight: bool) f32 {
        const own = self.ownEdges(blk, first, last, tight).top;
        switch (blk) {
            .quote => |inner| {
                if (inner.len == 0) return own;
                return @max(own, self.collapsedTop(inner[0], true, inner.len == 1, false));
            },
            .list => |l| {
                if (l.items.len == 0) return own;
                const li = self.m.li_em * self.m.size;
                const item = l.items[0];
                var t = @max(own, li);
                if (item.blocks.len > 0) t = @max(t, self.collapsedTop(item.blocks[0], true, item.blocks.len == 1, !l.loose));
                return t;
            },
            else => return own,
        }
    }

    fn renderBlocks(self: *Renderer, blocks: []const parse.Block, tight: bool) void {
        for (blocks, 0..) |blk, i| {
            const first = i == 0;
            const last = i + 1 == blocks.len;
            const top = self.collapsedTop(blk, first, last, tight);
            self.gapBefore(top);
            const edges = self.ownEdges(blk, first, last, tight);
            switch (blk) {
                .paragraph => |p| {
                    self.paragraph(p, "");
                    self.pending = edges.bottom;
                },
                .heading => |h| {
                    self.heading(h);
                    self.pending = edges.bottom;
                },
                .code => |text| {
                    self.codeBlock(text);
                    self.pending = edges.bottom;
                },
                .rule => {
                    kit.hline(self.c, if (self.opts.variant == .body) theme.hairline else theme.hairline_strong);
                    self.pending = edges.bottom;
                },
                .quote => |inner| {
                    self.quote(inner);
                    self.pending = @max(self.pending, edges.bottom);
                },
                .list => |l| {
                    self.list(l);
                    self.pending = @max(self.pending, edges.bottom);
                },
                .table => |t| {
                    self.table(t);
                    self.pending = edges.bottom;
                },
            }
        }
    }

    fn baseSpec(self: *Renderer) TextSpec {
        const m = self.m;
        return .{
            .size = m.size,
            .line_height = m.size * m.lh,
            .color = m.color,
            .italic = self.italic,
            .code_px = m.code_px,
            .code_pad_x = m.code_pad_x,
            .strong_weight = m.strong_weight,
            .strong_color = m.strong_color,
            .tracking = m.tracking,
            .family = m.family,
        };
    }

    fn textStyle(spec: TextSpec) ui.TextStyle {
        return .{
            .size = spec.size,
            .weight = spec.weight,
            .color = spec.color,
            .wrap = true,
            .italic = spec.italic,
            .line_height = spec.line_height,
            .mono_scale = spec.code_px / spec.size,
            .span_box = .{ .pad_x = spec.code_pad_x, .inset_y = @max(0, (spec.line_height - (spec.code_px * 1.2 + 2)) / 2), .radius = 3 },
            .tracking = spec.tracking,
            .family = spec.family,
            .text_align = spec.align_,
        };
    }

    fn paragraph(self: *Renderer, inl: parse.Inline, prefix: []const u8) void {
        var spec = self.baseSpec();
        spec.prefix = prefix;
        self.inlineText(inl, spec);
    }

    fn heading(self: *Renderer, h: parse.Heading) void {
        const size = self.headingSize(h.level);
        var spec = self.baseSpec();
        spec.size = size;
        spec.line_height = if (h.level <= 3) size * 1.3 else size * self.m.lh;
        spec.weight = if (h.level <= 3) .semibold else .bold;
        if (self.m.h_color) |col| spec.color = col;
        spec.code_px = self.m.code_px * size / self.m.size;
        self.inlineText(h.content, spec);
    }

    fn inlineText(self: *Renderer, inl: parse.Inline, spec_in: TextSpec) void {
        const c = self.c;
        var spec = spec_in;
        const style = textStyle(spec);
        spec.pad = padFor(c, style, spec.code_pad_x);
        const style2 = textStyle(spec);
        for (inl.segs) |seg| {
            if (seg.text.len == 0 and spec.prefix.len == 0) {
                kit.vspace(c, spec.line_height);
                continue;
            }
            const b = build(self.a, seg, inl.links, spec, self.query) catch return;
            self.drawBuilt(b, style2);
        }
    }

    fn drawBuilt(self: *Renderer, b: Built, style: ui.TextStyle) void {
        const c = self.c;
        if (b.links.len == 0) {
            const box = ui.div(c).column().wFull();
            defer box.end();
            ui.richText(c, b.text, b.spans, style);
            return;
        }
        ui.key(c, self.nextKey("t"));
        const box = ui.div(c).column().wFull();
        defer box.end();
        const it = box.interaction();
        ui.richText(c, b.text, b.spans, style);
        if (it.clicked) {
            if (it.rect) |r| if (linkAt(c, b, style, r, c.input.mouse)) |url| {
                if (isOpenable(url)) _ = nanoui.shell.openUrl(url);
            };
        }
    }

    fn quote(self: *Renderer, inner: []const parse.Block) void {
        const c = self.c;
        const row = ui.div(c).row().wFull().itemsStretch();
        defer row.end();
        _ = c.leaf(.{ .width = .{ .px = 2 }, .height = .fill, .background = theme.accent_soft }, .none, null);
        const col = ui.div(c).column().grow().pl(self.m.bq_pad);
        defer col.end();
        const saved_italic = self.italic;
        const saved_indent = self.indent;
        self.italic = true;
        self.indent += self.m.bq_pad + 2;
        self.skip = true;
        self.pending = 0;
        const saved_color = self.m.color;
        self.m.color = self.m.bq_color;
        self.renderBlocks(inner, false);
        self.m.color = saved_color;
        self.skip = false;
        self.italic = saved_italic;
        self.indent = saved_indent;
    }

    fn list(self: *Renderer, l: parse.List) void {
        const c = self.c;
        const m = self.m;
        const li_edge = m.li_em * m.size;
        const depth = self.list_depth;
        self.list_depth += 1;
        defer self.list_depth -= 1;
        self.skip = true;
        var number = l.start;
        for (l.items, 0..) |item, idx| {
            var top = li_edge;
            if (item.blocks.len > 0) top = @max(top, self.collapsedTop(item.blocks[0], true, item.blocks.len == 1, !l.loose));
            self.gapBefore(top);
            const li = ui.div(c).column().wFull().pl(m.list_pad);
            self.skip = true;
            self.pending = 0;
            const lh = m.size * m.lh;
            self.marker(l, idx, number, item, depth, lh);
            const saved_indent = self.indent;
            self.indent += m.list_pad;
            if (item.blocks.len == 0) {
                kit.vspace(c, lh);
                self.skip = false;
            } else {
                self.renderListItem(item, l, lh);
            }
            self.indent = saved_indent;
            li.end();
            self.skip = false;
            self.pending = @max(self.pending, li_edge);
            number +%= 1;
        }
    }

    fn renderListItem(self: *Renderer, item: parse.Item, l: parse.List, lh: f32) void {
        _ = lh;
        if (item.task != null) {
            if (item.blocks[0] == .paragraph) {
                const rest = item.blocks[1..];
                self.gapBefore(0);
                self.taskParagraph(item.blocks[0].paragraph, item.task.?);
                self.pending = 0;
                self.renderBlocks(rest, !l.loose);
                return;
            }
        }
        self.renderBlocks(item.blocks, !l.loose);
    }

    fn taskParagraph(self: *Renderer, inl: parse.Inline, checked: bool) void {
        const c = self.c;
        const lh = self.m.size * self.m.lh;
        const style = textStyle(self.baseSpec());
        const w = c.text.width("\u{00A0}", style);
        const n: usize = if (w > 0.01) @intFromFloat(@ceil(20.0 / w)) else 5;
        const buf = c.alloc().alloc(u8, 2 * n) catch return;
        for (0..n) |i| {
            buf[2 * i] = 0xC2;
            buf[2 * i + 1] = 0xA0;
        }
        const holder = ui.div(c).column().wFull();
        defer holder.end();
        {
            const box = ui.div(c).absolute().offset(4, (lh - 13) / 2).size(13, 13).rounded(2.5).bg(if (checked) theme.white(0.4) else theme.white(0.1)).border(theme.white(0.3)).center();
            defer box.end();
            if (checked) kit.icon(c, .check, 10, theme.bg);
        }
        self.paragraph(inl, buf);
    }

    fn marker(self: *Renderer, l: parse.List, idx: usize, number: u32, item: parse.Item, depth: u8, lh: f32) void {
        _ = idx;
        const c = self.c;
        const m = self.m;
        const mk = ui.div(c).absolute().offset(-m.list_pad, 0).w(m.list_pad).h(lh).row().justifyEnd().itemsCenter();
        defer mk.end();
        if (l.ordered) {
            const label = c.print("{d}.", .{number});
            const pad = ui.div(c).row().pr(m.size * 0.28);
            defer pad.end();
            ui.text(c, label, .{ .size = m.size, .color = m.color, .tabular = true, .tracking = m.tracking, .family = m.family });
            return;
        }
        _ = item;
        const d: f32 = @round(m.size * 0.36);
        const right = 10.5 - d / 2.0;
        const pad = ui.div(c).row().pr(right).pt(1);
        defer pad.end();
        switch (@min(depth, 2)) {
            0 => _ = c.leaf(.{ .width = .{ .px = d }, .height = .{ .px = d }, .radius = d / 2, .corner_circular = true, .background = m.color }, .none, null),
            1 => _ = c.leaf(.{ .width = .{ .px = d }, .height = .{ .px = d }, .radius = d / 2, .corner_circular = true, .border = m.color, .border_width = 1 }, .none, null),
            else => _ = c.leaf(.{ .width = .{ .px = d }, .height = .{ .px = d }, .background = m.color }, .none, null),
        }
    }

    fn codeBlock(self: *Renderer, text: []const u8) void {
        const c = self.c;
        const m = self.m;
        const box = ui.div(c).column().wFull().bg(theme.black(0.4)).border(theme.hairline).rounded(m.pre_radius).clip().px(m.pre_pad_x).py(m.pre_pad_y);
        defer box.end();
        const scroll_key = self.nextKey("pre");
        const lh = m.pre_px * m.pre_lh;
        _ = c.open(.{ .direction = .column, .width = .fill, .scroll_x = true, .scroll_bar = false }, scroll_key);
        defer ui.end(c);
        var it = std.mem.splitScalar(u8, text, '\n');
        while (it.next()) |line| {
            if (line.len == 0) {
                kit.vspace(c, lh);
                continue;
            }
            ui.text(c, line, .{ .size = m.pre_px, .mono = true, .color = theme.fg_2, .line_height = lh });
        }
    }

    fn table(self: *Renderer, t: parse.Table) void {
        const c = self.c;
        const m = self.m;
        const cols: usize = t.cols;
        if (cols == 0) return;
        var spec = self.baseSpec();
        spec.size = m.table_px;
        spec.line_height = m.table_px * m.lh;
        spec.code_px = m.code_px * m.table_px / m.size;
        const base_style = textStyle(spec);
        spec.pad = padFor(c, base_style, spec.code_pad_x);
        const a = self.a;
        const maxw = a.alloc(f32, cols) catch return;
        const minw = a.alloc(f32, cols) catch return;
        @memset(maxw, 0);
        @memset(minw, 0);
        const rows = t.rowCount();
        var r: usize = 0;
        while (r <= rows) : (r += 1) {
            var j: usize = 0;
            while (j < cols) : (j += 1) {
                const inl = if (r == 0) t.head[j] else t.cells[(r - 1) * cols + j];
                var sp = spec;
                if (r == 0) sp.weight = .semibold;
                const style = textStyle(sp);
                for (inl.segs) |seg| {
                    const b = build(a, seg, inl.links, sp, "") catch continue;
                    const w = lineWidth(c, b.text, style, b.spans);
                    maxw[j] = @max(maxw[j], w);
                    var word_max: f32 = 0;
                    var words = std.mem.tokenizeAny(u8, b.text, " \n");
                    while (words.next()) |word| word_max = @max(word_max, c.text.width(word, style));
                    minw[j] = @max(minw[j], word_max);
                }
            }
        }
        const chrome = 2 * m.cell_x + 1;
        var sum_max: f32 = 1;
        var sum_min: f32 = 1;
        for (0..cols) |j| {
            maxw[j] = @ceil(maxw[j]) + 1 + chrome;
            minw[j] = @min(maxw[j], @ceil(minw[j]) + 1 + chrome);
            sum_max += maxw[j];
            sum_min += minw[j];
        }
        const room = @max(120, self.avail - self.indent);
        const widths = a.alloc(f32, cols) catch return;
        if (sum_max <= room) {
            @memcpy(widths, maxw);
        } else if (sum_min >= room) {
            @memcpy(widths, minw);
        } else {
            const k = (room - sum_min) / (sum_max - sum_min);
            for (0..cols) |j| widths[j] = @floor(minw[j] + (maxw[j] - minw[j]) * k);
        }
        var total: f32 = 1;
        for (widths) |w| total += w;
        const wrap = ui.div(c).column().w(total).border(theme.hairline).clip();
        defer wrap.end();
        r = 0;
        while (r <= rows) : (r += 1) {
            if (r > 0) kit.hline(c, theme.hairline);
            const row = ui.div(c).row().wFull().itemsStretch();
            defer row.end();
            if (r == 0) _ = row.bg(theme.white(0.04));
            for (0..cols) |j| {
                if (j > 0) kit.vline(c, theme.hairline);
                const inl = if (r == 0) t.head[j] else t.cells[(r - 1) * cols + j];
                const cell = ui.div(c).column().w(widths[j] - 1).px(m.cell_x).py(m.cell_y).justifyCenter();
                defer cell.end();
                var sp = spec;
                sp.align_ = switch (t.aligns[j]) {
                    .left => .start,
                    .center => .center,
                    .right => .end,
                };
                if (r == 0) sp.weight = .semibold;
                self.inlineText(inl, sp);
            }
        }
    }
};

pub fn linkAt(c: *ui.Context, b: Built, style: ui.TextStyle, rect: ui.Rect, mouse: ui.Point) ?[]const u8 {
    if (rect.w <= 0 or !rect.contains(mouse)) return null;
    const lines = c.text.wrapAttributed(b.text, style, b.spans, rect.w);
    const lh = if (style.line_height > 0) style.line_height else c.text.lineHeight(style);
    const row_f = @floor((mouse.y - rect.y) / lh);
    if (row_f < 0) return null;
    const row: usize = @intFromFloat(row_f);
    if (row >= lines.len) return null;
    const line = lines[row];
    const x = mouse.x - rect.x - lineOffset(style, rect.w, line.width);
    for (b.links) |lk| {
        const s = @max(lk.start, @as(u32, @intCast(line.start)));
        const e = @min(lk.end, @as(u32, @intCast(line.end)));
        if (e <= s) continue;
        const x0 = prefixWidth(c, b, style, line.start, s);
        const x1 = prefixWidth(c, b, style, line.start, e);
        if (x >= x0 - 1 and x <= x1 + 1) return lk.url;
    }
    return null;
}

fn lineOffset(style: ui.TextStyle, box_w: f32, line_w: f32) f32 {
    return switch (style.text_align) {
        .start => 0,
        .center => (box_w - line_w) / 2,
        .end => box_w - line_w,
    };
}

fn prefixWidth(c: *ui.Context, b: Built, style: ui.TextStyle, from: usize, to: usize) f32 {
    if (to <= from) return 0;
    const a = c.alloc();
    var shifted: ArrayList(ui.Span) = .empty;
    for (b.spans) |sp| {
        if (sp.end <= from or sp.start >= to) continue;
        var s2 = sp;
        s2.start = @intCast(@max(sp.start, from) - from);
        s2.end = @intCast(@min(sp.end, to) - from);
        shifted.append(a, s2) catch return 0;
    }
    const piece = b.text[from..to];
    const trimmed = std.mem.trimEnd(u8, piece, " ");
    const trailing = piece.len - trimmed.len;
    const w = lineWidth(c, trimmed, style, shifted.items);
    return w + @as(f32, @floatFromInt(trailing)) * c.text.width(" ", style);
}

fn lineWidth(c: *ui.Context, s: []const u8, style: ui.TextStyle, spans: []const ui.Span) f32 {
    if (@hasDecl(@TypeOf(c.text.*), "oneLine")) {
        const one = c.text.oneLine(s, style, spans, 1e6);
        return if (one) |ln| ln.width else 0;
    }
    const lines = c.text.wrapAttributed(s, style, spans, 1e6);
    return if (lines.len == 1) lines[0].width else 0;
}

pub fn renderDoc(c: *ui.Context, doc: *const Doc, opts: Options) void {
    renderBlocks(c, doc.blocks, opts);
}

pub fn render(c: *ui.Context, text: []const u8, opts: Options) void {
    const a = c.alloc();
    const blocks = parse.parse(a, text) catch {
        ui.text(c, text, .{ .size = opts.size, .wrap = true });
        return;
    };
    renderBlocks(c, blocks, opts);
}

fn renderBlocks(c: *ui.Context, blocks: []const parse.Block, opts: Options) void {
    ui.key(c, c.print("{s}:root", .{opts.key}));
    const root = ui.div(c).column().wFull();
    defer root.end();
    const avail: f32 = if (c.rects.get(root.id())) |r| r.w else @max(200, c.size.w - 300);
    var r: Renderer = .{
        .c = c,
        .a = c.alloc(),
        .m = metrics(opts.variant, opts.size),
        .opts = opts,
        .query = std.mem.trim(u8, opts.query, " \t\r\n"),
        .pending = opts.margin_before,
        .avail = avail,
    };
    r.renderBlocks(blocks, false);
    const tail = @max(r.pending, opts.margin_after);
    if (tail > 0.01) kit.vspace(c, tail);
}

test "build marks query matches and styles runs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inl = try parse.parseInline(a, "Find **Needle** in [needle docs](https://x.dev) and `needle` end");
    const m = metrics(.body, 0);
    const spec: TextSpec = .{
        .size = m.size,
        .line_height = m.size * m.lh,
        .color = m.color,
        .code_px = m.code_px,
        .code_pad_x = m.code_pad_x,
        .strong_weight = m.strong_weight,
    };
    const b = try build(a, inl.segs[0], inl.links, spec, "needle");
    try std.testing.expectEqualStrings("Find Needle in needle docs and needle end", b.text);
    var marks: usize = 0;
    for (b.spans) |sp| {
        if (sp.background != null and sp.color != null and std.meta.eql(sp.background.?, theme.accent_soft)) {
            marks += 1;
            try std.testing.expect(std.ascii.eqlIgnoreCase(b.text[sp.start..sp.end], "needle"));
        }
    }
    try std.testing.expectEqual(@as(usize, 3), marks);
    try std.testing.expectEqual(@as(usize, 2), b.links.len);
    try std.testing.expectEqualStrings("needle", b.text[b.links[0].start..b.links[0].end]);
    try std.testing.expectEqualStrings(" docs", b.text[b.links[1].start..b.links[1].end]);
    try std.testing.expectEqualStrings("https://x.dev", b.links[1].url);
    var last_end: u32 = 0;
    for (b.spans) |sp| {
        try std.testing.expect(sp.start >= last_end and sp.end > sp.start);
        last_end = sp.end;
    }
}

test "variant metrics follow detail.css" {
    const body = metrics(.body, 0);
    try std.testing.expectEqual(@as(f32, 14), body.size);
    try std.testing.expectEqual(@as(f32, 12.5), body.code_px);
    try std.testing.expectApproxEqAbs(@as(f32, 23.1), body.size * body.lh, 0.001);
    const msg = metrics(.msg, 0);
    try std.testing.expectEqual(@as(f32, 13), msg.size);
    try std.testing.expect(msg.zero_edges);
    try std.testing.expectEqual(ui.Weight.semibold, msg.strong_weight);
    const compact = metrics(.compact, 0);
    try std.testing.expectEqual(@as(f32, 12), compact.size);
    try std.testing.expectEqual(@as(f32, 20), compact.list_pad);
    const scaled = metrics(.body, 28);
    try std.testing.expectEqual(@as(f32, 40), scaled.h[0]);
    try std.testing.expectEqual(@as(f32, 25), scaled.code_px);
}

const sample_doc =
    \\# Title
    \\
    \\Para with **bold**, *it*, ~~gone~~, `code`, [web](https://example.com) and [bad](javascript:alert(1)).
    \\
    \\- one
    \\  - nested
    \\- [x] done
    \\
    \\1. first
    \\2. second
    \\
    \\> quote
    \\
    \\```
    \\fenced line
    \\```
    \\
    \\| a | b |
    \\|---|--:|
    \\| 1 | 2 |
    \\
    \\---
    \\
    \\tail
;

const Harness = struct {
    text: []const u8,
    variant: Variant = .body,
    query: []const u8 = "",

    pub fn view(self: *Harness, c: *ui.Context) void {
        c.theme = theme.dark();
        const root = ui.div(c).column().sizeFull().p(20);
        defer root.end();
        render(c, self.text, .{ .variant = self.variant, .query = self.query });
    }
};

fn runHarness(h: *Harness, check: *const fn (*ui.Tester) anyerror!void) !void {
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, ui.View.init(h, Harness.view), .{ .width = 700, .height = 900, .theme = theme.dark() });
    defer t.deinit();
    t.settle(0.2);
    try check(&t);
}

test "every block kind renders in all three variants" {
    const Check = struct {
        fn run(t: *ui.Tester) anyerror!void {
            for ([_][]const u8{ "Title", "Para with", "nested", "done", "first", "quote", "fenced line", "tail" }) |needle| {
                var found = false;
                for (t.ctx.nodes.items) |n| switch (n.content) {
                    .text => |tx| if (std.mem.indexOf(u8, tx.str, needle) != null) {
                        found = true;
                    },
                    else => {},
                };
                try std.testing.expect(found);
            }
        }
    };
    var h: Harness = .{ .text = sample_doc };
    try runHarness(&h, Check.run);
    h.variant = .msg;
    try runHarness(&h, Check.run);
    h.variant = .compact;
    h.query = "para";
    try runHarness(&h, Check.run);
}

test "hostile markdown renders without crashing" {
    const Check = struct {
        fn run(_: *ui.Tester) anyerror!void {}
    };
    var h: Harness = .{ .text = "\xff\xfe[**](\n\n> > > ```\n- - -\n|a|\n|-|\n|\xc3|\n&#99999999999;<\n" ++ "[click](javascript:alert(1))" };
    try runHarness(&h, Check.run);
    h.text = "";
    try runHarness(&h, Check.run);
}
