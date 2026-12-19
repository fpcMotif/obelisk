// Copyright (C) 2026 tommy0103 and contributors.
// SPDX-License-Identifier: AGPL-3.0-only

const std = @import("std");
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const Error = Allocator.Error;

pub const Flags = struct {
    bold: bool = false,
    italic: bool = false,
    strike: bool = false,
    code: bool = false,

    pub fn eql(a: Flags, b: Flags) bool {
        return a.bold == b.bold and a.italic == b.italic and a.strike == b.strike and a.code == b.code;
    }
};

pub const Run = struct {
    start: u32,
    end: u32,
    flags: Flags = .{},
    link: i32 = -1,
};

pub const Seg = struct {
    text: []const u8,
    runs: []const Run,
};

pub const Inline = struct {
    segs: []const Seg = &.{},
    links: []const []const u8 = &.{},

    pub fn isEmpty(self: Inline) bool {
        for (self.segs) |s| if (s.text.len > 0) return false;
        return true;
    }

    pub fn plain(self: Inline, a: Allocator) Error![]const u8 {
        var out: ArrayList(u8) = .empty;
        for (self.segs, 0..) |s, i| {
            if (i > 0) try out.append(a, '\n');
            try out.appendSlice(a, s.text);
        }
        return out.items;
    }
};

pub const Align = enum { left, center, right };

pub const Heading = struct { level: u8, content: Inline };

pub const Item = struct {
    task: ?bool = null,
    blocks: []const Block,
};

pub const List = struct {
    ordered: bool,
    start: u32,
    loose: bool,
    items: []const Item,
};

pub const Table = struct {
    cols: u32,
    aligns: []const Align,
    head: []const Inline,
    cells: []const Inline,

    pub fn rowCount(self: Table) usize {
        return if (self.cols == 0) 0 else self.cells.len / self.cols;
    }
};

pub const Block = union(enum) {
    heading: Heading,
    paragraph: Inline,
    code: []const u8,
    rule,
    quote: []const Block,
    list: List,
    table: Table,
};

pub const Doc = struct {
    arena: std.heap.ArenaAllocator,
    blocks: []const Block,

    pub fn deinit(self: *Doc) void {
        self.arena.deinit();
    }
};

pub fn parseDoc(gpa: Allocator, text: []const u8) Doc {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    const owned = arena.allocator().dupe(u8, text) catch return .{ .arena = arena, .blocks = &.{} };
    const blocks = parse(arena.allocator(), owned) catch &.{};
    return .{ .arena = arena, .blocks = blocks };
}

pub fn parse(a: Allocator, text: []const u8) Error![]const Block {
    const body = if (std.mem.startsWith(u8, text, "\xEF\xBB\xBF")) text[3..] else text;
    const lines = try splitLines(a, body);
    return parseBlocks(a, lines, 0, null);
}

const max_depth: u8 = 16;

fn splitLines(a: Allocator, text: []const u8) Error![]const []const u8 {
    var out: ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |raw| {
        const l = std.mem.trimEnd(u8, raw, "\r");
        try out.append(a, try expandTabs(a, l));
    }
    return out.items;
}

fn expandTabs(a: Allocator, l: []const u8) Error![]const u8 {
    if (std.mem.indexOfScalar(u8, l, '\t') == null) return l;
    var out: ArrayList(u8) = .empty;
    var col: usize = 0;
    for (l) |ch| {
        if (ch == '\t') {
            const n = 4 - col % 4;
            try out.appendNTimes(a, ' ', n);
            col += n;
        } else {
            try out.append(a, ch);
            if (ch & 0xC0 != 0x80) col += 1;
        }
    }
    return out.items;
}

fn indentOf(l: []const u8) usize {
    var i: usize = 0;
    while (i < l.len and l[i] == ' ') i += 1;
    return i;
}

fn isBlank(l: []const u8) bool {
    for (l) |ch| if (ch != ' ' and ch != '\t') return false;
    return true;
}

fn stripCols(l: []const u8, n: usize) []const u8 {
    return l[@min(indentOf(l), n)..];
}

const Atx = struct { level: u8, text: []const u8 };

fn atx(l: []const u8) ?Atx {
    const ind = indentOf(l);
    if (ind > 3) return null;
    var i = ind;
    var n: u8 = 0;
    while (i < l.len and l[i] == '#') : (i += 1) n += 1;
    if (n == 0 or n > 6) return null;
    if (i < l.len and l[i] != ' ') return null;
    var t = std.mem.trim(u8, l[i..], " ");
    var e = t.len;
    while (e > 0 and t[e - 1] == '#') e -= 1;
    if (e == 0) {
        t = "";
    } else if (e < t.len and t[e - 1] == ' ') {
        t = std.mem.trimEnd(u8, t[0..e], " ");
    }
    return .{ .level = n, .text = t };
}

fn isRule(l: []const u8) bool {
    if (indentOf(l) > 3) return false;
    var ch: u8 = 0;
    var n: usize = 0;
    for (l) |x| {
        if (x == ' ') continue;
        if (x != '-' and x != '*' and x != '_') return false;
        if (ch == 0) ch = x;
        if (x != ch) return false;
        n += 1;
    }
    return n >= 3;
}

const Fence = struct { ch: u8, len: usize, indent: usize };

fn fenceOpen(l: []const u8) ?Fence {
    const ind = indentOf(l);
    if (ind > 3 or ind >= l.len) return null;
    const ch = l[ind];
    if (ch != '`' and ch != '~') return null;
    var n: usize = 0;
    while (ind + n < l.len and l[ind + n] == ch) n += 1;
    if (n < 3) return null;
    if (ch == '`' and std.mem.indexOfScalar(u8, l[ind + n ..], '`') != null) return null;
    return .{ .ch = ch, .len = n, .indent = ind };
}

fn fenceCloses(l: []const u8, f: Fence) bool {
    const ind = indentOf(l);
    if (ind > 3) return false;
    var n: usize = 0;
    while (ind + n < l.len and l[ind + n] == f.ch) n += 1;
    if (n < f.len) return false;
    return isBlank(l[ind + n ..]);
}

fn quoteStart(l: []const u8) bool {
    const ind = indentOf(l);
    return ind <= 3 and ind < l.len and l[ind] == '>';
}

fn commentStart(l: []const u8) bool {
    const ind = indentOf(l);
    return ind <= 3 and std.mem.startsWith(u8, l[ind..], "<!--");
}

const Marker = struct {
    ordered: bool,
    number: u32,
    delim: u8,
    indent: usize,
    content_col: usize,
    empty: bool,
};

fn listMarker(l: []const u8) ?Marker {
    const ind = indentOf(l);
    if (ind > 3 or ind >= l.len) return null;
    var i = ind;
    var ordered = false;
    var number: u32 = 0;
    var delim: u8 = 0;
    if (l[i] == '-' or l[i] == '*' or l[i] == '+') {
        delim = l[i];
        i += 1;
    } else {
        var digits: usize = 0;
        while (i < l.len and std.ascii.isDigit(l[i])) : (i += 1) {
            digits += 1;
            if (digits > 9) return null;
            number = number * 10 + (l[i] - '0');
        }
        if (digits == 0 or i >= l.len or (l[i] != '.' and l[i] != ')')) return null;
        delim = l[i];
        i += 1;
        ordered = true;
    }
    if (i < l.len and l[i] != ' ') return null;
    const rest = l[i..];
    if (isBlank(rest)) return .{ .ordered = ordered, .number = number, .delim = delim, .indent = ind, .content_col = i + 1, .empty = true };
    var sp: usize = 0;
    while (sp < rest.len and rest[sp] == ' ') sp += 1;
    const col = if (sp >= 5) i + 1 else i + sp;
    return .{ .ordered = ordered, .number = number, .delim = delim, .indent = ind, .content_col = col, .empty = false };
}

fn sameKind(a: Marker, b: Marker) bool {
    return a.ordered == b.ordered and a.delim == b.delim;
}

fn startsBlock(l: []const u8) bool {
    if (indentOf(l) > 3) return false;
    if (atx(l) != null or isRule(l) or fenceOpen(l) != null or quoteStart(l) or commentStart(l)) return true;
    if (listMarker(l)) |m| return !m.empty;
    return false;
}

fn interrupts(l: []const u8) bool {
    if (isBlank(l)) return true;
    if (indentOf(l) > 3) return false;
    if (atx(l) != null or isRule(l) or fenceOpen(l) != null or quoteStart(l) or commentStart(l)) return true;
    if (listMarker(l)) |m| {
        if (m.empty) return false;
        if (m.ordered and m.number != 1) return false;
        return true;
    }
    return false;
}

fn setextLevel(l: []const u8) ?u8 {
    const ind = indentOf(l);
    if (ind > 3) return null;
    const t = std.mem.trim(u8, l, " ");
    if (t.len == 0) return null;
    const ch = t[0];
    if (ch != '=' and ch != '-') return null;
    for (t) |x| if (x != ch) return null;
    return if (ch == '=') 1 else 2;
}

fn splitRow(a: Allocator, line: []const u8) Error![]const []const u8 {
    var t = std.mem.trim(u8, line, " ");
    if (t.len > 0 and t[0] == '|') t = t[1..];
    if (t.len > 0 and t[t.len - 1] == '|' and !(t.len > 1 and t[t.len - 2] == '\\')) t = t[0 .. t.len - 1];
    var cells: ArrayList([]const u8) = .empty;
    var cur: ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < t.len) : (i += 1) {
        if (t[i] == '\\' and i + 1 < t.len and t[i + 1] == '|') {
            try cur.append(a, '|');
            i += 1;
        } else if (t[i] == '|') {
            try cells.append(a, std.mem.trim(u8, cur.items, " "));
            cur = .empty;
        } else {
            try cur.append(a, t[i]);
        }
    }
    try cells.append(a, std.mem.trim(u8, cur.items, " "));
    return cells.items;
}

fn delimAlign(cell: []const u8) ?Align {
    if (cell.len == 0) return null;
    const left = cell[0] == ':';
    const right = cell.len > 1 and cell[cell.len - 1] == ':';
    const core = cell[@intFromBool(left) .. cell.len - @intFromBool(right)];
    if (core.len == 0) return null;
    for (core) |ch| if (ch != '-') return null;
    return if (left and right) .center else if (right) .right else .left;
}

fn tableStart(a: Allocator, head: []const u8, delim: []const u8) Error!?struct { aligns: []const Align, cols: u32 } {
    if (indentOf(head) > 3) return null;
    if (std.mem.indexOfScalar(u8, head, '|') == null and std.mem.indexOfScalar(u8, delim, '|') == null) return null;
    if (std.mem.indexOfScalar(u8, delim, '-') == null) return null;
    const d = try splitRow(a, delim);
    var aligns: ArrayList(Align) = .empty;
    for (d) |cell| try aligns.append(a, delimAlign(cell) orelse return null);
    const h = try splitRow(a, head);
    if (h.len != aligns.items.len) return null;
    return .{ .aligns = aligns.items, .cols = @intCast(h.len) };
}

fn parseBlocks(a: Allocator, lines: []const []const u8, depth: u8, gap: ?*bool) Error![]const Block {
    var out: ArrayList(Block) = .empty;
    var i: usize = 0;
    var blank_since = false;
    while (i < lines.len) {
        const l = lines[i];
        if (isBlank(l)) {
            i += 1;
            blank_since = true;
            continue;
        }
        if (blank_since and out.items.len > 0) if (gap) |g| {
            g.* = true;
        };
        blank_since = false;
        const ind = indentOf(l);

        if (ind >= 4) {
            var j = i;
            var last = i;
            while (j < lines.len and (isBlank(lines[j]) or indentOf(lines[j]) >= 4)) : (j += 1) {
                if (!isBlank(lines[j])) last = j;
            }
            var text: ArrayList(u8) = .empty;
            for (lines[i .. last + 1], 0..) |cl, k| {
                if (k > 0) try text.append(a, '\n');
                try text.appendSlice(a, if (isBlank(cl)) "" else cl[4..]);
            }
            try out.append(a, .{ .code = text.items });
            i = last + 1;
            continue;
        }

        if (fenceOpen(l)) |f| {
            var text: ArrayList(u8) = .empty;
            var j = i + 1;
            var first = true;
            while (j < lines.len and !fenceCloses(lines[j], f)) : (j += 1) {
                if (!first) try text.append(a, '\n');
                first = false;
                try text.appendSlice(a, stripCols(lines[j], f.indent));
            }
            try out.append(a, .{ .code = text.items });
            i = if (j < lines.len) j + 1 else j;
            continue;
        }

        if (commentStart(l)) {
            var j = i;
            while (j < lines.len and std.mem.indexOf(u8, lines[j], "-->") == null) j += 1;
            i = @min(j + 1, lines.len);
            continue;
        }

        if (atx(l)) |h| {
            try out.append(a, .{ .heading = .{ .level = h.level, .content = try parseInline(a, h.text) } });
            i += 1;
            continue;
        }

        if (isRule(l)) {
            try out.append(a, .rule);
            i += 1;
            continue;
        }

        if (depth < max_depth and quoteStart(l)) {
            var inner: ArrayList([]const u8) = .empty;
            var j = i;
            while (j < lines.len and !isBlank(lines[j])) : (j += 1) {
                const cl = lines[j];
                if (quoteStart(cl)) {
                    var s = cl[indentOf(cl) + 1 ..];
                    if (s.len > 0 and s[0] == ' ') s = s[1..];
                    try inner.append(a, s);
                } else if (!startsBlock(cl) and inner.items.len > 0 and !isBlank(inner.items[inner.items.len - 1])) {
                    try inner.append(a, cl);
                } else break;
            }
            try out.append(a, .{ .quote = try parseBlocks(a, inner.items, depth + 1, null) });
            i = j;
            continue;
        }

        if (depth < max_depth) if (listMarker(l)) |first| {
            const res = try parseList(a, lines, i, first, depth);
            try out.append(a, .{ .list = res.list });
            i = res.next;
            continue;
        };

        if (i + 1 < lines.len) if (try tableStart(a, l, lines[i + 1])) |ts| {
            const head_cells = try splitRow(a, l);
            var head: ArrayList(Inline) = .empty;
            for (head_cells) |c| try head.append(a, try parseInline(a, c));
            var cells: ArrayList(Inline) = .empty;
            var j = i + 2;
            while (j < lines.len and !isBlank(lines[j]) and !startsBlock(lines[j])) : (j += 1) {
                const row = try splitRow(a, lines[j]);
                var k: usize = 0;
                while (k < ts.cols) : (k += 1) {
                    try cells.append(a, if (k < row.len) try parseInline(a, row[k]) else .{});
                }
            }
            try out.append(a, .{ .table = .{ .cols = ts.cols, .aligns = ts.aligns, .head = head.items, .cells = cells.items } });
            i = j;
            continue;
        };

        var j = i + 1;
        var setext: ?u8 = null;
        while (j < lines.len) : (j += 1) {
            const nl = lines[j];
            if (setextLevel(nl)) |lv| {
                setext = lv;
                break;
            }
            if (interrupts(nl)) break;
            if (j + 1 < lines.len and std.mem.indexOfScalar(u8, nl, '|') != null) {
                if (try tableStart(a, nl, lines[j + 1])) |_| break;
            }
        }
        var text: ArrayList(u8) = .empty;
        for (lines[i..j], 0..) |pl, k| {
            if (k > 0) try text.append(a, '\n');
            try text.appendSlice(a, std.mem.trimStart(u8, pl, " "));
        }
        const content = std.mem.trimEnd(u8, text.items, " ");
        if (setext) |lv| {
            try out.append(a, .{ .heading = .{ .level = lv, .content = try parseInline(a, content) } });
            i = j + 1;
        } else {
            try out.append(a, .{ .paragraph = try parseInline(a, content) });
            i = j;
        }
    }
    return out.items;
}

const ListResult = struct { list: List, next: usize };

fn parseList(a: Allocator, lines: []const []const u8, start: usize, first: Marker, depth: u8) Error!ListResult {
    var items: ArrayList(Item) = .empty;
    var loose = false;
    var i = start;
    while (i < lines.len) {
        const m = listMarker(lines[i]) orelse break;
        if (!sameKind(m, first)) break;
        if (isRule(lines[i])) break;
        var item_lines: ArrayList([]const u8) = .empty;
        const head = lines[i];
        const first_text = if (m.empty) "" else if (head.len > m.content_col) head[m.content_col..] else "";
        try item_lines.append(a, first_text);
        var j = i + 1;
        while (j < lines.len) {
            const l = lines[j];
            if (isBlank(l)) {
                var k = j + 1;
                while (k < lines.len and isBlank(lines[k])) k += 1;
                if (k >= lines.len or indentOf(lines[k]) < m.content_col) break;
                if (m.empty and item_lines.items.len == 1 and item_lines.items[0].len == 0) break;
                while (j < k) : (j += 1) try item_lines.append(a, "");
                continue;
            }
            if (indentOf(l) >= m.content_col) {
                try item_lines.append(a, l[m.content_col..]);
                j += 1;
                continue;
            }
            const prev_blank = item_lines.items.len == 0 or isBlank(item_lines.items[item_lines.items.len - 1]);
            if (listMarker(l) != null or startsBlock(l) or prev_blank) break;
            try item_lines.append(a, std.mem.trimStart(u8, l, " "));
            j += 1;
        }
        var task: ?bool = null;
        const f0 = item_lines.items[0];
        if (f0.len >= 3 and f0[0] == '[' and f0[2] == ']' and (f0[1] == ' ' or f0[1] == 'x' or f0[1] == 'X') and (f0.len == 3 or f0[3] == ' ')) {
            task = f0[1] != ' ';
            item_lines.items[0] = if (f0.len > 4) f0[4..] else "";
        }
        var gap = false;
        const blocks = try parseBlocks(a, item_lines.items, depth + 1, &gap);
        if (gap) loose = true;
        try items.append(a, .{ .task = task, .blocks = blocks });
        i = j;
        var k = i;
        while (k < lines.len and isBlank(lines[k])) k += 1;
        if (k < lines.len and k > i) {
            if (listMarker(lines[k])) |nm| {
                if (sameKind(nm, first) and !isRule(lines[k])) loose = true;
            }
        }
        if (k < lines.len and listMarker(lines[k]) != null and sameKind(listMarker(lines[k]).?, first) and !isRule(lines[k])) {
            i = k;
        } else break;
    }
    return .{ .list = .{ .ordered = first.ordered, .start = first.number, .loose = loose, .items = items.items }, .next = i };
}

const TokKind = enum { text, lit, code, delim, hard, open, close };

const Tok = struct {
    kind: TokKind,
    start: u32 = 0,
    end: u32 = 0,
    ch: u8 = 0,
    orig: u32 = 0,
    rem: u32 = 0,
    can_open: bool = false,
    can_close: bool = false,
    dead: bool = false,
    open_bold: u8 = 0,
    open_em: u8 = 0,
    open_del: u8 = 0,
    close_bold: u8 = 0,
    close_em: u8 = 0,
    close_del: u8 = 0,
    open_used: u32 = 0,
    close_used: u32 = 0,
    link: i32 = -1,
};

fn isWs(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\n';
}

fn isAsciiPunct(ch: u8) bool {
    return std.ascii.isPrint(ch) and !std.ascii.isAlphanumeric(ch) and ch != ' ';
}

const Scanner = struct {
    a: Allocator,
    src: []const u8,
    buf: ArrayList(u8) = .empty,
    toks: ArrayList(Tok) = .empty,
    links: ArrayList([]const u8) = .empty,
    brackets: ArrayList(struct { tok: usize, image: bool, dead: bool = false }) = .empty,

    fn pushText(s: *Scanner, bytes: []const u8) Error!void {
        const start: u32 = @intCast(s.buf.items.len);
        try s.buf.appendSlice(s.a, bytes);
        const end: u32 = @intCast(s.buf.items.len);
        if (s.toks.items.len > 0) {
            const last = &s.toks.items[s.toks.items.len - 1];
            if (last.kind == .text and last.end == start) {
                last.end = end;
                return;
            }
        }
        try s.toks.append(s.a, .{ .kind = .text, .start = start, .end = end });
    }

    fn pushLoneText(s: *Scanner, bytes: []const u8) Error!usize {
        const start: u32 = @intCast(s.buf.items.len);
        try s.buf.appendSlice(s.a, bytes);
        try s.toks.append(s.a, .{ .kind = .lit, .start = start, .end = @intCast(s.buf.items.len) });
        return s.toks.items.len - 1;
    }

    fn trimTrailingSpaces(s: *Scanner) usize {
        if (s.toks.items.len == 0) return 0;
        const last = &s.toks.items[s.toks.items.len - 1];
        if (last.kind != .text) return 0;
        var n: usize = 0;
        while (last.end > last.start and s.buf.items[last.end - 1] == ' ') {
            last.end -= 1;
            n += 1;
        }
        s.buf.shrinkRetainingCapacity(last.end);
        return n;
    }

    fn scan(s: *Scanner) Error!void {
        const src = s.src;
        var i: usize = 0;
        while (i < src.len) {
            const ch = src[i];
            switch (ch) {
                '\\' => {
                    if (i + 1 < src.len and src[i + 1] == '\n') {
                        try s.toks.append(s.a, .{ .kind = .hard });
                        i += 2;
                        while (i < src.len and src[i] == ' ') i += 1;
                    } else if (i + 1 < src.len and isAsciiPunct(src[i + 1])) {
                        try s.pushText(src[i + 1 .. i + 2]);
                        i += 2;
                    } else {
                        try s.pushText("\\");
                        i += 1;
                    }
                },
                '\n' => {
                    const sp = s.trimTrailingSpaces();
                    if (sp >= 2) {
                        try s.toks.append(s.a, .{ .kind = .hard });
                    } else {
                        try s.pushText(" ");
                    }
                    i += 1;
                    while (i < src.len and src[i] == ' ') i += 1;
                },
                '`' => i = try s.codeSpan(i),
                '*', '_', '~' => i = try s.delimRun(i),
                '[' => {
                    const t = try s.pushLoneText("[");
                    try s.brackets.append(s.a, .{ .tok = t, .image = false });
                    i += 1;
                },
                '!' => {
                    if (i + 1 < src.len and src[i + 1] == '[') {
                        const t = try s.pushLoneText("![");
                        try s.brackets.append(s.a, .{ .tok = t, .image = true });
                        i += 2;
                    } else {
                        try s.pushText("!");
                        i += 1;
                    }
                },
                ']' => i = try s.closeBracket(i),
                '<' => i = try s.angle(i),
                '&' => i = try s.entity(i),
                else => {
                    if ((ch == 'h' or ch == 'H' or ch == 'w' or ch == 'W') and s.brackets.items.len == 0) {
                        if (autolinkEnd(src, i)) |end| {
                            const text = src[i..end];
                            const url = if (std.ascii.startsWithIgnoreCase(text, "www.")) try std.fmt.allocPrint(s.a, "http://{s}", .{text}) else text;
                            try s.linkTokens(url, text);
                            i = end;
                            continue;
                        }
                    }
                    var j = i + 1;
                    while (j < src.len and !isSpecial(src[j])) j += 1;
                    try s.pushText(src[i..j]);
                    i = j;
                },
            }
        }
    }

    fn linkTokens(s: *Scanner, url: []const u8, text: []const u8) Error!void {
        const idx: i32 = @intCast(s.links.items.len);
        try s.links.append(s.a, url);
        try s.toks.append(s.a, .{ .kind = .open, .link = idx });
        _ = try s.pushLoneText(text);
        try s.toks.append(s.a, .{ .kind = .close, .link = idx });
    }

    fn codeSpan(s: *Scanner, at: usize) Error!usize {
        const src = s.src;
        var n: usize = 0;
        while (at + n < src.len and src[at + n] == '`') n += 1;
        var j = at + n;
        while (j < src.len) {
            if (src[j] != '`') {
                j += 1;
                continue;
            }
            var m: usize = 0;
            while (j + m < src.len and src[j + m] == '`') m += 1;
            if (m == n) {
                var content: ArrayList(u8) = .empty;
                for (src[at + n .. j]) |x| try content.append(s.a, if (x == '\n') ' ' else x);
                var c = content.items;
                if (c.len >= 2 and c[0] == ' ' and c[c.len - 1] == ' ' and !isBlank(c)) c = c[1 .. c.len - 1];
                const start: u32 = @intCast(s.buf.items.len);
                try s.buf.appendSlice(s.a, c);
                try s.toks.append(s.a, .{ .kind = .code, .start = start, .end = @intCast(s.buf.items.len) });
                return j + m;
            }
            j += m;
        }
        try s.pushText(src[at .. at + n]);
        return at + n;
    }

    fn delimRun(s: *Scanner, at: usize) Error!usize {
        const src = s.src;
        const ch = src[at];
        var n: usize = 0;
        while (at + n < src.len and src[at + n] == ch) n += 1;
        const before: u8 = if (at == 0) ' ' else src[at - 1];
        const after: u8 = if (at + n >= src.len) ' ' else src[at + n];
        const ws_after = isWs(after);
        const ws_before = isWs(before);
        const p_after = isAsciiPunct(after);
        const p_before = isAsciiPunct(before);
        const left = !ws_after and (!p_after or ws_before or p_before);
        const right = !ws_before and (!p_before or ws_after or p_after);
        var can_open = left;
        var can_close = right;
        if (ch == '_') {
            can_open = left and (!right or p_before);
            can_close = right and (!left or p_after);
        }
        if (ch == '~' and n > 2) {
            can_open = false;
            can_close = false;
        }
        const start: u32 = @intCast(s.buf.items.len);
        try s.buf.appendNTimes(s.a, ch, n);
        try s.toks.append(s.a, .{
            .kind = .delim,
            .start = start,
            .end = start + @as(u32, @intCast(n)),
            .ch = ch,
            .orig = @intCast(n),
            .rem = @intCast(n),
            .can_open = can_open,
            .can_close = can_close,
        });
        return at + n;
    }

    fn closeBracket(s: *Scanner, at: usize) Error!usize {
        const src = s.src;
        if (s.brackets.items.len == 0) {
            try s.pushText("]");
            return at + 1;
        }
        const br = s.brackets.items[s.brackets.items.len - 1];
        if (!br.dead and at + 1 < src.len and src[at + 1] == '(') {
            if (parseDest(src, at + 2)) |d| {
                _ = s.brackets.pop();
                const open = &s.toks.items[br.tok];
                if (br.image) {
                    open.kind = .open;
                    open.link = -1;
                    try s.toks.append(s.a, .{ .kind = .close, .link = -1 });
                } else {
                    const idx: i32 = @intCast(s.links.items.len);
                    try s.links.append(s.a, d.url);
                    open.kind = .open;
                    open.link = idx;
                    try s.toks.append(s.a, .{ .kind = .close, .link = idx });
                    for (s.brackets.items) |*b| {
                        if (!b.image) b.dead = true;
                    }
                }
                return d.end;
            }
        }
        _ = s.brackets.pop();
        try s.pushText("]");
        return at + 1;
    }

    fn angle(s: *Scanner, at: usize) Error!usize {
        const src = s.src;
        if (std.mem.indexOfScalarPos(u8, src, at + 1, '>')) |close| {
            const inner = src[at + 1 .. close];
            if (inner.len > 0 and std.mem.indexOfAny(u8, inner, " \n<") == null) {
                const schemes = [_][]const u8{ "http://", "https://", "mailto:", "ftp://" };
                for (schemes) |sc| {
                    if (std.ascii.startsWithIgnoreCase(inner, sc) and inner.len > sc.len) {
                        try s.linkTokens(inner, inner);
                        return close + 1;
                    }
                }
            }
        }
        if (tagEnd(src, at)) |end| {
            const body = src[at + 1 .. end - 1];
            var name_end: usize = 0;
            const name_start: usize = if (body.len > 0 and body[0] == '/') 1 else 0;
            name_end = name_start;
            while (name_end < body.len and (std.ascii.isAlphanumeric(body[name_end]) or body[name_end] == '-')) name_end += 1;
            if (std.ascii.eqlIgnoreCase(body[name_start..name_end], "br")) try s.toks.append(s.a, .{ .kind = .hard });
            return end;
        }
        try s.pushText("<");
        return at + 1;
    }

    fn entity(s: *Scanner, at: usize) Error!usize {
        const src = s.src;
        const semi = std.mem.indexOfScalarPos(u8, src, at + 1, ';') orelse {
            try s.pushText("&");
            return at + 1;
        };
        if (semi - at > 10) {
            try s.pushText("&");
            return at + 1;
        }
        const name = src[at + 1 .. semi];
        const named = [_]struct { []const u8, []const u8 }{
            .{ "amp", "&" },
            .{ "lt", "<" },
            .{ "gt", ">" },
            .{ "quot", "\"" },
            .{ "apos", "'" },
            .{ "nbsp", "\xC2\xA0" },
            .{ "mdash", "\xE2\x80\x94" },
            .{ "ndash", "\xE2\x80\x93" },
            .{ "hellip", "\xE2\x80\xA6" },
            .{ "copy", "\xC2\xA9" },
        };
        for (named) |e| if (std.mem.eql(u8, name, e[0])) {
            try s.pushText(e[1]);
            return semi + 1;
        };
        if (name.len > 1 and name[0] == '#') {
            const cp = if (name[1] == 'x' or name[1] == 'X')
                std.fmt.parseInt(u21, name[2..], 16) catch null
            else
                std.fmt.parseInt(u21, name[1..], 10) catch null;
            if (cp) |v| if (std.unicode.utf8ValidCodepoint(v) and v != 0) {
                var tmp: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(v, &tmp) catch 0;
                if (n > 0) {
                    try s.pushText(tmp[0..n]);
                    return semi + 1;
                }
            };
        }
        try s.pushText("&");
        return at + 1;
    }
};

fn isSpecial(ch: u8) bool {
    return switch (ch) {
        '\\', '\n', '`', '*', '_', '~', '[', ']', '!', '<', '&', 'h', 'H', 'w', 'W' => true,
        else => false,
    };
}

fn autolinkEnd(src: []const u8, at: usize) ?usize {
    if (at > 0 and (std.ascii.isAlphanumeric(src[at - 1]) or src[at - 1] == '/' or src[at - 1] == '.')) return null;
    const rest = src[at..];
    const prefix: usize = if (std.ascii.startsWithIgnoreCase(rest, "https://")) 8 else if (std.ascii.startsWithIgnoreCase(rest, "http://")) 7 else if (std.ascii.startsWithIgnoreCase(rest, "www.")) 4 else return null;
    var end = at + prefix;
    while (end < src.len and !isWs(src[end]) and src[end] != '<') end += 1;
    if (end - at <= prefix) return null;
    while (end > at + prefix) {
        const last = src[end - 1];
        if (std.mem.indexOfScalar(u8, "?!.,:*_~'\"", last) != null) {
            end -= 1;
        } else if (last == ')') {
            const body = src[at..end];
            const opens = std.mem.count(u8, body, "(");
            const closes = std.mem.count(u8, body, ")");
            if (closes > opens) end -= 1 else break;
        } else break;
    }
    if (end - at <= prefix) return null;
    return end;
}

fn tagEnd(src: []const u8, at: usize) ?usize {
    if (at + 2 >= src.len) return null;
    if (std.mem.startsWith(u8, src[at..], "<!--")) {
        const close = std.mem.indexOfPos(u8, src, at + 4, "-->") orelse return null;
        return close + 3;
    }
    var i = at + 1;
    if (src[i] == '/') i += 1;
    if (i >= src.len or !std.ascii.isAlphabetic(src[i])) return null;
    const limit = @min(src.len, at + 400);
    while (i < limit) : (i += 1) {
        if (src[i] == '<') return null;
        if (src[i] == '>') return i + 1;
    }
    return null;
}

const Dest = struct { url: []const u8, end: usize };

fn parseDest(src: []const u8, at: usize) ?Dest {
    var i = at;
    while (i < src.len and isWs(src[i])) i += 1;
    var url: []const u8 = "";
    if (i < src.len and src[i] == '<') {
        const close = std.mem.indexOfScalarPos(u8, src, i + 1, '>') orelse return null;
        if (std.mem.indexOfScalar(u8, src[i + 1 .. close], '\n') != null) return null;
        url = src[i + 1 .. close];
        i = close + 1;
    } else {
        const start = i;
        var depth: usize = 0;
        while (i < src.len) : (i += 1) {
            const ch = src[i];
            if (ch == '\\' and i + 1 < src.len) {
                i += 1;
                continue;
            }
            if (isWs(ch)) break;
            if (ch == '(') depth += 1;
            if (ch == ')') {
                if (depth == 0) break;
                depth -= 1;
            }
        }
        url = src[start..i];
    }
    while (i < src.len and isWs(src[i])) i += 1;
    if (i < src.len and (src[i] == '"' or src[i] == '\'' or src[i] == '(')) {
        const q: u8 = if (src[i] == '(') ')' else src[i];
        var j = i + 1;
        while (j < src.len and src[j] != q) : (j += 1) {
            if (src[j] == '\\') j += 1;
        }
        if (j >= src.len) return null;
        i = j + 1;
        while (i < src.len and isWs(src[i])) i += 1;
    }
    if (i >= src.len or src[i] != ')') return null;
    return .{ .url = url, .end = i + 1 };
}

fn processEmphasis(toks: []Tok) void {
    var ci: usize = 0;
    while (ci < toks.len) : (ci += 1) {
        if (toks[ci].kind != .delim or !toks[ci].can_close) continue;
        while (toks[ci].rem > 0 and toks[ci].can_close) {
            var found: ?usize = null;
            var k = ci;
            var steps: usize = 0;
            while (k > 0 and steps < 256) {
                k -= 1;
                steps += 1;
                const o = toks[k];
                if (o.kind != .delim or o.dead or o.ch != toks[ci].ch or !o.can_open or o.rem == 0) continue;
                const cl = toks[ci];
                if (cl.ch == '~') {
                    if (o.rem != cl.rem) continue;
                } else if ((o.can_close or cl.can_open) and (o.orig + cl.orig) % 3 == 0 and !(o.orig % 3 == 0 and cl.orig % 3 == 0)) continue;
                found = k;
                break;
            }
            const oi = found orelse break;
            const closer = &toks[ci];
            const opener = &toks[oi];
            const use: u32 = if (closer.ch == '~') closer.rem else if (opener.rem >= 2 and closer.rem >= 2) 2 else 1;
            if (closer.ch == '~') {
                opener.open_del += 1;
                closer.close_del += 1;
            } else if (use == 2) {
                opener.open_bold += 1;
                closer.close_bold += 1;
            } else {
                opener.open_em += 1;
                closer.close_em += 1;
            }
            opener.rem -= use;
            opener.open_used += use;
            closer.rem -= use;
            closer.close_used += use;
            var m = oi + 1;
            while (m < ci) : (m += 1) if (toks[m].kind == .delim) {
                toks[m].dead = true;
            };
        }
    }
}

const Builder = struct {
    a: Allocator,
    text: ArrayList(u8) = .empty,
    runs: ArrayList(Run) = .empty,
    segs: ArrayList(Seg) = .empty,

    fn emit(b: *Builder, bytes: []const u8, flags: Flags, link: i32) Error!void {
        if (bytes.len == 0) return;
        const start: u32 = @intCast(b.text.items.len);
        try b.text.appendSlice(b.a, bytes);
        const end: u32 = @intCast(b.text.items.len);
        if (b.runs.items.len > 0) {
            const last = &b.runs.items[b.runs.items.len - 1];
            if (last.end == start and last.link == link and last.flags.eql(flags)) {
                last.end = end;
                return;
            }
        }
        try b.runs.append(b.a, .{ .start = start, .end = end, .flags = flags, .link = link });
    }

    fn finish(b: *Builder) Error!void {
        try b.segs.append(b.a, .{ .text = b.text.items, .runs = b.runs.items });
        b.text = .empty;
        b.runs = .empty;
    }
};

pub fn parseInline(a: Allocator, src: []const u8) Error!Inline {
    var s: Scanner = .{ .a = a, .src = src };
    try s.scan();
    processEmphasis(s.toks.items);
    var b: Builder = .{ .a = a };
    var bold: u32 = 0;
    var ital: u32 = 0;
    var del: u32 = 0;
    var link: i32 = -1;
    for (s.toks.items) |t| {
        const flags: Flags = .{ .bold = bold > 0, .italic = ital > 0, .strike = del > 0 };
        switch (t.kind) {
            .text, .lit => try b.emit(s.buf.items[t.start..t.end], flags, link),
            .code => {
                var f = flags;
                f.code = true;
                try b.emit(s.buf.items[t.start..t.end], f, link);
            },
            .hard => try b.finish(),
            .open => link = t.link,
            .close => link = -1,
            .delim => {
                bold -|= t.close_bold;
                ital -|= t.close_em;
                del -|= t.close_del;
                const f2: Flags = .{ .bold = bold > 0, .italic = ital > 0, .strike = del > 0 };
                try b.emit(s.buf.items[t.start .. t.start + t.rem], f2, link);
                bold += t.open_bold;
                ital += t.open_em;
                del += t.open_del;
            },
        }
    }
    try b.finish();
    return .{ .segs = b.segs.items, .links = s.links.items };
}

pub fn isOpenable(url: []const u8) bool {
    const t = std.mem.trim(u8, url, " ");
    return std.ascii.startsWithIgnoreCase(t, "http://") or std.ascii.startsWithIgnoreCase(t, "https://");
}

fn runText(inl: Inline, seg: usize, run: usize) []const u8 {
    const s = inl.segs[seg];
    return s.text[s.runs[run].start..s.runs[run].end];
}

fn expectBlocks(text: []const u8, comptime check: fn (blocks: []const Block) anyerror!void) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try check(try parse(arena.allocator(), text));
}

test "headings: atx levels, closing hashes, setext" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(), "# One\n## Two ##\n###### Six\n#NoSpace\n\nTitle\n=====\nSub\n---\nC#\n");
    try std.testing.expectEqual(@as(usize, 7), b.len);
    try std.testing.expectEqual(@as(u8, 1), b[0].heading.level);
    try std.testing.expectEqualStrings("Two", b[1].heading.content.segs[0].text);
    try std.testing.expectEqual(@as(u8, 6), b[2].heading.level);
    try std.testing.expectEqualStrings("#NoSpace", b[3].paragraph.segs[0].text);
    try std.testing.expectEqual(@as(u8, 1), b[4].heading.level);
    try std.testing.expectEqual(@as(u8, 2), b[5].heading.level);
    try std.testing.expectEqualStrings("C#", b[6].paragraph.segs[0].text);
}

test "paragraphs join soft breaks and split hard breaks" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(), "one\ntwo  \nthree\\\nfour\n\nnext");
    try std.testing.expectEqual(@as(usize, 2), b.len);
    const p = b[0].paragraph;
    try std.testing.expectEqual(@as(usize, 3), p.segs.len);
    try std.testing.expectEqualStrings("one two", p.segs[0].text);
    try std.testing.expectEqualStrings("three", p.segs[1].text);
    try std.testing.expectEqualStrings("four", p.segs[2].text);
}

test "inline emphasis, strong, strike and code" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const inl = try parseInline(arena.allocator(), "a **bold *both* b** ~~gone~~ `co de` snake_case_name 2 * 3");
    const s = inl.segs[0];
    try std.testing.expectEqualStrings("a bold both b gone co de snake_case_name 2 * 3", s.text);
    var saw_both = false;
    var saw_strike = false;
    var saw_code = false;
    for (s.runs) |r| {
        const t = s.text[r.start..r.end];
        if (std.mem.eql(u8, t, "both")) saw_both = r.flags.bold and r.flags.italic;
        if (std.mem.eql(u8, t, "gone")) saw_strike = r.flags.strike;
        if (std.mem.eql(u8, t, "co de")) saw_code = r.flags.code;
        if (std.mem.indexOf(u8, t, "snake_case_name") != null) try std.testing.expect(!r.flags.italic);
    }
    try std.testing.expect(saw_both and saw_strike and saw_code);
}

test "unclosed markers and stray stars stay literal" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const inl = try parseInline(arena.allocator(), "**open and * alone and `tick");
    try std.testing.expectEqualStrings("**open and * alone and `tick", inl.segs[0].text);
    for (inl.segs[0].runs) |r| try std.testing.expect(!r.flags.bold and !r.flags.italic and !r.flags.code);
}

test "links, autolinks, tags and images" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const inl = try parseInline(arena.allocator(), "see [the **docs**](https://example.com/a_b \"t\") and https://x.dev/p?q=1. Also <https://y.dev> ![alt](pic.png) <kbd>K</kbd> [no](");
    try std.testing.expectEqual(@as(usize, 3), inl.links.len);
    try std.testing.expectEqualStrings("https://example.com/a_b", inl.links[0]);
    try std.testing.expectEqualStrings("https://x.dev/p?q=1", inl.links[1]);
    try std.testing.expectEqualStrings("https://y.dev", inl.links[2]);
    try std.testing.expectEqualStrings("see the docs and https://x.dev/p?q=1. Also https://y.dev alt K [no](", inl.segs[0].text);
    var linked: usize = 0;
    for (inl.segs[0].runs) |r| {
        if (r.link >= 0) linked += r.end - r.start;
    }
    try std.testing.expectEqual(@as(usize, "the docs".len + "https://x.dev/p?q=1".len + "https://y.dev".len), linked);
}

test "only http and https links are openable" {
    try std.testing.expect(isOpenable("https://example.com"));
    try std.testing.expect(isOpenable("HTTP://example.com/a"));
    try std.testing.expect(!isOpenable("javascript:alert(1)"));
    try std.testing.expect(!isOpenable("file:///etc/passwd"));
    try std.testing.expect(!isOpenable("mailto:a@b.c"));
    try std.testing.expect(!isOpenable("./relative.md"));
}

test "entities decode and hostile bytes do not crash" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inl = try parseInline(a, "a &amp; b &lt;c&gt; &#65; &#x1F600; &bogus; &");
    try std.testing.expectEqualStrings("a & b <c> A \u{1F600} &bogus; &", inl.segs[0].text);
    const nasty = "\xff\xfe[**](\n\n> > > ```\n- - -\n|a|\n|-|\n&#99999999999;<";
    _ = try parse(a, nasty);
    var deep: std.ArrayList(u8) = .empty;
    for (0..200) |_| try deep.appendSlice(a, "> - ");
    try deep.appendSlice(a, "x");
    _ = try parse(a, deep.items);
}

test "bullet, ordered, nested and task lists" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(),
        \\- one
        \\- two
        \\  - nested a
        \\  - nested b
        \\- three
        \\
        \\3. three
        \\4. four
        \\
        \\- [ ] todo
        \\- [x] done
    );
    try std.testing.expectEqual(@as(usize, 3), b.len);
    const l0 = b[0].list;
    try std.testing.expect(!l0.ordered and !l0.loose);
    try std.testing.expectEqual(@as(usize, 3), l0.items.len);
    try std.testing.expectEqual(@as(usize, 2), l0.items[1].blocks.len);
    try std.testing.expectEqual(@as(usize, 2), l0.items[1].blocks[1].list.items.len);
    try std.testing.expectEqualStrings("two", l0.items[1].blocks[0].paragraph.segs[0].text);
    const l1 = b[1].list;
    try std.testing.expect(l1.ordered);
    try std.testing.expectEqual(@as(u32, 3), l1.start);
    try std.testing.expectEqual(@as(usize, 2), l1.items.len);
    const l2 = b[2].list;
    try std.testing.expectEqual(@as(?bool, false), l2.items[0].task);
    try std.testing.expectEqual(@as(?bool, true), l2.items[1].task);
    try std.testing.expectEqualStrings("todo", l2.items[0].blocks[0].paragraph.segs[0].text);
}

test "loose lists and lazy continuation" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(), "- a\n\n- b\ncontinued\n\npara after\n\n1) x\n   y\n");
    try std.testing.expect(b[0].list.loose);
    try std.testing.expectEqualStrings("b continued", b[0].list.items[1].blocks[0].paragraph.segs[0].text);
    try std.testing.expectEqualStrings("para after", b[1].paragraph.segs[0].text);
    try std.testing.expect(b[2].list.ordered);
    try std.testing.expectEqualStrings("x y", b[2].list.items[0].blocks[0].paragraph.segs[0].text);
}

test "blockquotes nest and take lazy lines" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(), "> quote one\nlazy\n> > inner\n>\n> - item\n\nafter");
    try std.testing.expectEqual(@as(usize, 2), b.len);
    const q = b[0].quote;
    try std.testing.expectEqualStrings("quote one lazy", q[0].paragraph.segs[0].text);
    try std.testing.expectEqual(@as(usize, 3), q.len);
    try std.testing.expectEqualStrings("inner", q[1].quote[0].paragraph.segs[0].text);
    try std.testing.expectEqual(@as(usize, 1), q[2].list.items.len);
}

test "fenced and indented code, rules and comments" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(), "```zig\nconst x = 1;\n\n  indented\n```\n\n    four spaces\n\n    still code\n\n---\n<!-- hidden\nstill hidden -->\n~~~\nunclosed\nfence");
    try std.testing.expectEqual(@as(usize, 4), b.len);
    try std.testing.expectEqualStrings("const x = 1;\n\n  indented", b[0].code);
    try std.testing.expectEqualStrings("four spaces\n\nstill code", b[1].code);
    try std.testing.expect(b[2] == .rule);
    try std.testing.expectEqualStrings("unclosed\nfence", b[3].code);
}

test "tables parse alignment, escaped pipes and ragged rows" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(), "| Name | Qty | Note |\n|:-----|:---:|-----:|\n| a \\| b | 2 | x |\n| c | 3 |\n\ntail");
    try std.testing.expectEqual(@as(usize, 2), b.len);
    const t = b[0].table;
    try std.testing.expectEqual(@as(u32, 3), t.cols);
    try std.testing.expectEqual(Align.center, t.aligns[1]);
    try std.testing.expectEqual(Align.right, t.aligns[2]);
    try std.testing.expectEqual(@as(usize, 2), t.rowCount());
    try std.testing.expectEqualStrings("a | b", t.cells[0].segs[0].text);
    try std.testing.expect(t.cells[5].isEmpty());
}

test "a paragraph is cut by a table but a lone pipe line is text" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const b = try parse(arena.allocator(), "intro\n| a | b |\n|---|---|\n| 1 | 2 |\n\nx | y");
    try std.testing.expectEqual(@as(usize, 3), b.len);
    try std.testing.expect(b[1] == .table);
    try std.testing.expect(b[2] == .paragraph);
}
