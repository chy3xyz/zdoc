//! Small parsers used by `zdoc portal` to name docs and books without
//! another CLI flag.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// Pull the first `.title = "..."` string out of a Ziggy config body.
pub fn quotedField(gpa: Allocator, src: []const u8, key: []const u8) error{OutOfMemory}!?[]const u8 {
    var rest = src;
    while (std.mem.indexOf(u8, rest, key)) |at| {
        var i = at + key.len;
        while (i < rest.len and (rest[i] == ' ' or rest[i] == '=')) : (i += 1) {}
        if (i >= rest.len or rest[i] != '"') {
            rest = rest[at + key.len ..];
            continue;
        }
        i += 1;
        const start = i;
        while (i < rest.len and rest[i] != '"' and rest[i] != '\n') : (i += 1) {}
        if (i >= rest.len or rest[i] != '"') return null;
        return try gpa.dupe(u8, rest[start..i]);
    }
    return null;
}

/// First ATX H1 in a Markdown body.
pub fn firstHeading(gpa: Allocator, src: []const u8) error{OutOfMemory}!?[]const u8 {
    var lines = std.mem.splitScalar(u8, src, '\n');
    while (lines.next()) |line| {
        const trimmed = std.mem.trim(u8, line, " \t\r");
        if (std.mem.startsWith(u8, trimmed, "# ")) {
            return try gpa.dupe(u8, trimmed[2..]);
        }
    }
    return null;
}

test "quotedField reads the site title" {
    const gpa = std.testing.allocator;
    const src =
        \\.zine_version = "0.17.0",
        \\.site = .simple(.{
        \\    .title = "南窗",
        \\    .lang = "zh-CN",
        \\}),
    ;
    const title = (try quotedField(gpa, src, ".title")).?;
    defer gpa.free(title);
    try std.testing.expectEqualStrings("南窗", title);
}

test "firstHeading finds the cover title" {
    const gpa = std.testing.allocator;
    const src =
        \\
        \\# 作品如何变成收入
        \\
        \\正文。
    ;
    const title = (try firstHeading(gpa, src)).?;
    defer gpa.free(title);
    try std.testing.expectEqualStrings("作品如何变成收入", title);
}
