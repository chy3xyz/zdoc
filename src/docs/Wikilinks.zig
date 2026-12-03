//! Obsidian-style `[[wikilink]]` rewrite for docs / wiki / ebook trees.
//!
//! Documentation often links by page title. SuperMD has no `[[...]]` syntax,
//! so before the AST is built we turn each link into a normal Markdown link
//! that the existing page resolver (path, then title) can finish.
//!
//! ```markdown
//! [[Overview]]
//! [[Overview|see overview]]
//! [[01-overview#anchor]]
//! ```
//!
//! becomes:
//!
//! ```markdown
//! [Overview](Overview)
//! [see overview](Overview)
//! [01-overview#anchor](01-overview#anchor)
//! ```
//!
//! Fenced and indented code blocks, and `` `inline code` ``, are left alone.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Rewrites every `[[...]]` outside code into a Markdown link.
///
/// Returns null when there is nothing to rewrite so the caller can keep the
/// original buffer.
pub fn rewrite(
    arena: Allocator,
    src: []const u8,
) Allocator.Error!?[]const u8 {
    if (std.mem.indexOf(u8, src, "[[") == null) return null;

    var out: std.ArrayListUnmanaged(u8) = .empty;
    var rewrote = false;
    var i: usize = 0;
    var fence: ?u8 = null; // '`' or '~'
    var fence_len: usize = 0;
    var inline_tick = false;

    while (i < src.len) {
        // Closing fence
        if (fence) |marker| {
            if (atLineStart(src, i)) {
                if (closesFence(src[i..], marker, fence_len)) |eaten| {
                    try out.appendSlice(arena, src[i..][0..eaten]);
                    i += eaten;
                    fence = null;
                    continue;
                }
            }
            try out.append(arena, src[i]);
            i += 1;
            continue;
        }

        // Opening fence at line start
        if (atLineStart(src, i)) {
            if (startsFence(src[i..], &fence_len)) |marker| {
                fence = marker;
                try out.append(arena, src[i]);
                i += 1;
                continue;
            }
        }

        // Inline code
        if (src[i] == '`') {
            inline_tick = !inline_tick;
            try out.append(arena, '`');
            i += 1;
            continue;
        }
        if (inline_tick) {
            try out.append(arena, src[i]);
            i += 1;
            continue;
        }

        if (src[i] == '[' and i + 1 < src.len and src[i + 1] == '[') {
            if (parseWikilink(src[i..])) |wl| {
                try emitMarkdownLink(arena, &out, wl.target, wl.label);
                i += wl.bytes;
                rewrote = true;
                continue;
            }
        }

        try out.append(arena, src[i]);
        i += 1;
    }

    if (!rewrote) {
        out.deinit(arena);
        return null;
    }
    return try out.toOwnedSlice(arena);
}

const Wikilink = struct {
    target: []const u8,
    label: []const u8,
    bytes: usize,
};

fn parseWikilink(src: []const u8) ?Wikilink {
    if (src.len < 5 or src[0] != '[' or src[1] != '[') return null;
    const close = std.mem.indexOf(u8, src[2..], "]]") orelse return null;
    const inner = src[2 .. 2 + close];
    if (inner.len == 0) return null;
    // Nested `[` is not a wikilink we understand.
    if (std.mem.indexOfScalar(u8, inner, '[') != null) return null;

    var target = inner;
    var label = inner;
    if (std.mem.indexOfScalar(u8, inner, '|')) |bar| {
        target = std.mem.trim(u8, inner[0..bar], " \t");
        label = std.mem.trim(u8, inner[bar + 1 ..], " \t");
    } else {
        target = std.mem.trim(u8, inner, " \t");
        label = target;
    }
    if (target.len == 0 or label.len == 0) return null;
    return .{
        .target = target,
        .label = label,
        .bytes = 2 + close + 2,
    };
}

fn emitMarkdownLink(
    arena: Allocator,
    out: *std.ArrayListUnmanaged(u8),
    target: []const u8,
    label: []const u8,
) Allocator.Error!void {
    try out.append(arena, '[');
    try out.appendSlice(arena, label);
    try out.appendSlice(arena, "](");
    try out.appendSlice(arena, target);
    try out.append(arena, ')');
}

fn atLineStart(src: []const u8, i: usize) bool {
    if (i == 0) return true;
    return src[i - 1] == '\n';
}

fn startsFence(line: []const u8, fence_marker_len: *usize) ?u8 {
    const trimmed = std.mem.trimStart(u8, line, " \t");
    if (trimmed.len < 3) return null;
    const marker = trimmed[0];
    if (marker != '`' and marker != '~') return null;
    var n: usize = 0;
    while (n < trimmed.len and trimmed[n] == marker) : (n += 1) {}
    if (n < 3) return null;
    // Indented code (>= 4 spaces) is not a fence opener for our purposes;
    // callers already require line-start after optional indent via Containers
    // rules — here we only open when the fence itself is not indented past 3.
    const indent = line.len - trimmed.len;
    if (indent >= 4) return null;
    fence_marker_len.* = n;
    return marker;
}

fn closesFence(line: []const u8, marker: u8, open_len: usize) ?usize {
    const trimmed = std.mem.trimStart(u8, line, " \t");
    var n: usize = 0;
    while (n < trimmed.len and trimmed[n] == marker) : (n += 1) {}
    if (n < open_len) return null;
    // Rest of the line after the fence markers must be whitespace only.
    const rest = std.mem.trim(u8, trimmed[n..], " \t\r");
    if (rest.len != 0 and rest[0] != '\n') return null;
    // Consume through the newline if present.
    var eaten = (line.len - trimmed.len) + n;
    while (eaten < line.len and (line[eaten] == ' ' or line[eaten] == '\t' or line[eaten] == '\r')) : (eaten += 1) {}
    if (eaten < line.len and line[eaten] == '\n') eaten += 1;
    return eaten;
}

test "rewrite basic wikilink" {
    const gpa = std.testing.allocator;
    const out = (try rewrite(gpa, "See [[Overview]] today.")).?;
    defer gpa.free(out);
    try std.testing.expectEqualStrings("See [Overview](Overview) today.", out);
}

test "rewrite aliased wikilink" {
    const gpa = std.testing.allocator;
    const out = (try rewrite(gpa, "[[Overview|see this]]")).?;
    defer gpa.free(out);
    try std.testing.expectEqualStrings("[see this](Overview)", out);
}

test "rewrite skips fenced code" {
    const gpa = std.testing.allocator;
    const src =
        \\```
        \\[[Overview]]
        \\```
        \\
        \\[[Overview]]
    ;
    const out = (try rewrite(gpa, src)).?;
    defer gpa.free(out);
    try std.testing.expect(std.mem.indexOf(u8, out, "```\n[[Overview]]\n```") != null);
    try std.testing.expect(std.mem.endsWith(u8, out, "[Overview](Overview)"));
}

test "rewrite skips inline code" {
    const gpa = std.testing.allocator;
    const out = (try rewrite(gpa, "code `[[x]]` and [[y]]")).?;
    defer gpa.free(out);
    try std.testing.expectEqualStrings("code `[[x]]` and [y](y)", out);
}

test "rewrite returns null when unchanged" {
    const gpa = std.testing.allocator;
    try std.testing.expect((try rewrite(gpa, "no links here")) == null);
}
