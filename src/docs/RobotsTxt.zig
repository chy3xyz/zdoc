//! Default `robots.txt` for documentation sites.
//!
//! Points crawlers at `sitemap.xml` and notes `llms.txt` for generative
//! engines. Authors can replace this by shipping their own file under
//! `static/robots.txt`.

const std = @import("std");
const Io = std.Io;
const site_meta = @import("site_meta.zig");

pub const file_name = "robots.txt";

pub const SiteInfo = struct {
    /// Public origin without trailing slash, or empty for path-only sitemap.
    host: []const u8 = "",
};

pub fn write(writer: *Io.Writer, info: SiteInfo) Io.Writer.Error!void {
    try writer.writeAll(
        \\User-agent: *
        \\Allow: /
        \\
    );
    try writer.writeAll("Sitemap: ");
    const host = site_meta.trimHost(info.host);
    if (host.len != 0) {
        try writer.writeAll(host);
    }
    try writer.writeAll("/sitemap.xml\n");
    try writer.writeAll(
        \\
        \\# Generative engines: see /llms.txt (https://llmstxt.org/)
        \\
    );
}

const testing = std.testing;

test "write uses a path-only sitemap without host" {
    var buf: [256]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try write(&w, .{});
    try testing.expectEqualStrings(
        \\User-agent: *
        \\Allow: /
        \\Sitemap: /sitemap.xml
        \\
        \\# Generative engines: see /llms.txt (https://llmstxt.org/)
        \\
    , w.buffered());
}

test "write prefixes host on the sitemap URL" {
    var buf: [256]u8 = undefined;
    var w = Io.Writer.fixed(&buf);
    try write(&w, .{ .host = "https://docs.example.com/" });
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "Sitemap: https://docs.example.com/sitemap.xml\n") != null);
}
