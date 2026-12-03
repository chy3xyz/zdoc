//! Checks that `zdoc init` + `zdoc portal` produced a combined public tree.
const std = @import("std");
const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    if (args.len != 2) {
        std.debug.print("usage: check_portal_fixture OUTPUT_DIR\n", .{});
        return error.BadArgs;
    }
    const root = args[1];

    const index = try read(io, gpa, root, "index.html");
    try expectContains(index, "创作完成之后，才开始卖");
    try expectContains(index, "href=\"/blog/\"");
    try expectContains(index, "href=\"/docs/\"");
    try expectContains(index, "href=\"/wiki/\"");
    try expectContains(index, "href=\"/book/\"");

    const blog = try read(io, gpa, root, "blog/index.html");
    try expectContains(blog, "博客");
    try expectContains(blog, "href=\"/blog/cover/\"");

    const docs = try read(io, gpa, root, "docs/index.html");
    try expectContains(docs, "南窗");
    try expectContains(docs, "稿酬文档");
    try expectContains(docs, "application/ld+json");
    try expectContains(docs, "\"@type\":\"TechArticle\"");
    try expectContains(docs, "href=\"/docs/llms.txt\"");

    const docs_llms = try read(io, gpa, root, "docs/llms.txt");
    try expectContains(docs_llms, "# 南窗");
    try expectContains(docs_llms, "## Docs");
    try expectContains(docs_llms, "](/docs/");

    const docs_robots = try read(io, gpa, root, "docs/robots.txt");
    try expectContains(docs_robots, "Sitemap: /sitemap.xml");
    try expectContains(docs_robots, "/llms.txt");

    const wiki = try read(io, gpa, root, "wiki/index.html");
    try expectContains(wiki, "词条库");
    try expectContains(wiki, "概述");
    try expectContains(wiki, "href=\"/wiki/01-overview/\"");
    try expectContains(wiki, "doc__backlinks");
    try expectContains(wiki, "application/ld+json");
    try expectContains(wiki, "\"@type\":\"TechArticle\"");

    const wiki_page = try read(io, gpa, root, "wiki/01-overview/index.html");
    try expectContains(wiki_page, "href=\"/wiki/\"");
    try expectContains(wiki_page, "doc__backlinks");

    const wiki_llms = try read(io, gpa, root, "wiki/llms.txt");
    try expectContains(wiki_llms, "# 词条库");
    try expectContains(wiki_llms, "## Wiki");
    try expectContains(wiki_llms, "](/wiki/");

    const wiki_robots = try read(io, gpa, root, "wiki/robots.txt");
    try expectContains(wiki_robots, "Sitemap: /sitemap.xml");

    const book = try read(io, gpa, root, "book/index.html");
    try expectContains(book, "作品如何变成收入");
    try expectContains(book, "01-question");
    try expectContains(book, "application/ld+json");
    try expectContains(book, "\"@type\":\"TechArticle\"");

    const book_llms = try read(io, gpa, root, "book/llms.txt");
    try expectContains(book_llms, "## Book");

    const book_robots = try read(io, gpa, root, "book/robots.txt");
    try expectContains(book_robots, "/llms.txt");
}

fn read(io: Io, gpa: std.mem.Allocator, root: []const u8, rel: []const u8) ![]u8 {
    const path = try std.fs.path.join(gpa, &.{ root, rel });
    return Io.Dir.cwd().readFileAllocOptions(
        io,
        path,
        gpa,
        .limited(8 * 1024 * 1024),
        .of(u8),
        0,
    ) catch |err| {
        std.debug.print("missing {s}: {s}\n", .{ path, @errorName(err) });
        return err;
    };
}

fn expectContains(hay: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, hay, needle) == null) {
        std.debug.print("output is missing `{s}`\n", .{needle});
        return error.Missing;
    }
}
