//! Per-page JSON-LD (`TechArticle`) for generative-engine optimization.
//!
//! Emitted as a full `<script type="application/ld+json">` element so SuperHTML
//! templates can mount it with `:html` without string concatenation.

const std = @import("std");
const Io = std.Io;
const site_meta = @import("site_meta.zig");

pub const PageInfo = struct {
    title: []const u8,
    description: []const u8 = "",
    /// Site-absolute path without a leading slash, such as `docs/guide/`.
    path: []const u8,
    /// Public origin without trailing slash, or empty for a path-only `url`.
    host: []const u8 = "",
    /// `YYYY-MM-DD`, or empty to omit `dateModified`.
    date_modified: []const u8 = "",
    lang: []const u8 = "",
    site_title: []const u8 = "",
    site_description: []const u8 = "",
};

/// Writes a `<script type="application/ld+json">…</script>` for one page.
pub fn writeScript(writer: *Io.Writer, info: PageInfo) Io.Writer.Error!void {
    try writer.writeAll("<script type=\"application/ld+json\">");
    try writeObject(writer, info);
    try writer.writeAll("</script>");
}

fn writeObject(w: *Io.Writer, info: PageInfo) Io.Writer.Error!void {
    try w.writeAll("{\"@context\":\"https://schema.org\",\"@type\":\"TechArticle\",\"headline\":");
    try writeJsonString(w, if (info.title.len != 0) info.title else info.path);

    if (info.description.len != 0) {
        try w.writeAll(",\"description\":");
        try writeJsonString(w, info.description);
    }

    try w.writeAll(",\"url\":");
    try writeUrl(w, info.host, info.path);

    if (info.date_modified.len != 0) {
        try w.writeAll(",\"dateModified\":");
        try writeJsonString(w, info.date_modified);
    }
    if (info.lang.len != 0) {
        try w.writeAll(",\"inLanguage\":");
        try writeJsonString(w, info.lang);
    }
    if (info.site_title.len != 0) {
        try w.writeAll(",\"isPartOf\":{\"@type\":\"WebSite\",\"name\":");
        try writeJsonString(w, info.site_title);
        if (info.site_description.len != 0) {
            try w.writeAll(",\"description\":");
            try writeJsonString(w, info.site_description);
        }
        try w.writeAll("}");
    }
    try w.writeAll("}");
}

fn writeUrl(w: *Io.Writer, host: []const u8, path: []const u8) Io.Writer.Error!void {
    try w.writeByte('"');
    const origin = site_meta.trimHost(host);
    if (origin.len != 0) {
        try appendJsonChars(w, origin);
    }
    try w.writeByte('/');
    try appendJsonChars(w, path);
    try w.writeByte('"');
}

fn writeJsonString(w: *Io.Writer, s: []const u8) Io.Writer.Error!void {
    try w.writeByte('"');
    try appendJsonChars(w, s);
    try w.writeByte('"');
}

/// Escapes a JSON string body. `<` becomes `\u003c` so a page title cannot
/// close the surrounding `<script>` element early.
fn appendJsonChars(w: *Io.Writer, s: []const u8) Io.Writer.Error!void {
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        '<' => try w.writeAll("\\u003c"),
        '>' => try w.writeAll("\\u003e"),
        '&' => try w.writeAll("\\u0026"),
        0x00...0x08, 0x0b, 0x0c, 0x0e...0x1f => try w.print("\\u{x:0>4}", .{c}),
        else => try w.writeByte(c),
    };
}

const testing = std.testing;

test "writeScript emits TechArticle with path-only url" {
    var buf: [512]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try writeScript(&w, .{
        .title = "Guide",
        .description = "How to start",
        .path = "docs/guide/",
        .lang = "zh-CN",
        .site_title = "Fixture Docs",
        .site_description = "A short blurb",
    });
    const out = w.buffered();
    try testing.expect(std.mem.startsWith(u8, out, "<script type=\"application/ld+json\">"));
    try testing.expect(std.mem.endsWith(u8, out, "</script>"));
    try testing.expect(std.mem.indexOf(u8, out, "\"@type\":\"TechArticle\"") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\"url\":\"/docs/guide/\"") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\"headline\":\"Guide\"") != null);
    try testing.expect(std.mem.indexOf(u8, out, "\"name\":\"Fixture Docs\"") != null);
}

test "writeScript prefixes host when set" {
    var buf: [256]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try writeScript(&w, .{
        .title = "Home",
        .path = "",
        .host = "https://example.com/",
    });
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "\"url\":\"https://example.com/\"") != null);
}

test "writeScript escapes script-breaking characters" {
    var buf: [256]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try writeScript(&w, .{
        .title = "</script>",
        .path = "x/",
    });
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "</script>\"") == null);
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "\\u003c/script\\u003e") != null);
}
