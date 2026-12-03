//! `llms.txt` for generative-engine optimization (GEO).
//!
//! AI assistants look for a short, structured summary of a documentation site.
//! This file is that summary: site title, optional blurb, then every published
//! page as a Markdown link. Paths match `sitemap.xml` (site-absolute). When
//! `site.yaml` sets `host`, each link is an absolute URL.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Variant = @import("../Variant.zig");
const site_meta = @import("site_meta.zig");

pub const file_name = "llms.txt";

pub const SiteInfo = struct {
    title: []const u8,
    description: []const u8 = "",
    /// Public origin without trailing slash, or empty for path-only links.
    host: []const u8 = "",
    /// Markdown `##` heading for the page list (`Docs`, `Wiki`, or `Book`).
    section: []const u8 = "Docs",
};

/// Writes an `llms.txt` covering every active, non-hidden page.
///
/// Callers that pass an allocating writer should treat `WriteFailed` as OOM:
/// the writer maps allocation failure that way, and a partial buffer must not
/// be published.
pub fn write(
    gpa: Allocator,
    writer: *Io.Writer,
    info: SiteInfo,
    variants: []const *const Variant,
    simple_url_prefix: []const u8,
) Io.Writer.Error!void {
    try writer.print("# {s}\n", .{info.title});
    if (info.description.len != 0) {
        try writer.writeAll("\n> ");
        try writeOneLine(writer, info.description);
        try writer.writeAll("\n");
    }

    try writer.print("\n## {s}\n\n", .{if (info.section.len != 0) info.section else "Docs"});

    const host = site_meta.trimHost(info.host);
    for (variants) |v| {
        const prefix = if (v.output_path_prefix.len == 0)
            simple_url_prefix
        else
            v.output_path_prefix;

        for (v.pages.items) |*p| {
            if (!p._parse.active) continue;
            if (p._parse.status != .parsed) continue;
            if (p.hidden) continue;

            var loc_aw: Io.Writer.Allocating = .init(gpa);
            defer loc_aw.deinit();
            loc_aw.writer.print("{f}", .{p._scan.url.fmt(
                &v.string_table,
                &v.path_table,
                if (prefix.len == 0) null else prefix,
                true,
            )}) catch return error.WriteFailed;
            const loc = loc_aw.written();

            const label = if (p.title.len != 0) p.title else loc;
            try writer.writeAll("- [");
            try writeMdLabel(writer, label);
            try writer.writeAll("](");
            if (host.len != 0) {
                try writeMdUrl(writer, host);
            }
            try writer.writeAll("/");
            try writeMdUrl(writer, loc);
            try writer.writeAll(")");
            if (p.description.len != 0) {
                try writer.writeAll(": ");
                try writeOneLine(writer, p.description);
            }
            try writer.writeAll("\n");
        }
    }
}

fn writeOneLine(writer: *Io.Writer, text: []const u8) Io.Writer.Error!void {
    for (text) |c| switch (c) {
        '\n', '\r' => try writer.writeByte(' '),
        else => try writer.writeByte(c),
    };
}

/// Text inside `[...]` of a Markdown link.
fn writeMdLabel(writer: *Io.Writer, text: []const u8) Io.Writer.Error!void {
    for (text) |c| switch (c) {
        '\n', '\r' => try writer.writeByte(' '),
        '\\', '[', ']' => {
            try writer.writeByte('\\');
            try writer.writeByte(c);
        },
        else => try writer.writeByte(c),
    };
}

/// Text inside `(...)` of a Markdown link.
fn writeMdUrl(writer: *Io.Writer, text: []const u8) Io.Writer.Error!void {
    for (text) |c| switch (c) {
        '\\', '(', ')' => {
            try writer.writeByte('\\');
            try writer.writeByte(c);
        },
        else => try writer.writeByte(c),
    };
}

const testing = std.testing;

test "trimHost strips a trailing slash" {
    try testing.expectEqualStrings(
        "https://example.com",
        site_meta.trimHost("https://example.com/"),
    );
}

test "writeMdLabel escapes brackets" {
    var buf: [64]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try writeMdLabel(&w, "a]b[c");
    try testing.expectEqualStrings("a\\]b\\[c", w.buffered());
}

test "writeMdUrl escapes parentheses" {
    var buf: [64]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try writeMdUrl(&w, "a)b(c");
    try testing.expectEqualStrings("a\\)b\\(c", w.buffered());
}
