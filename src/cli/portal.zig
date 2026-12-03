//! `zdoc portal [dir]` — build the official site, blog, docs, wiki, and book
//! into one `public/` tree, the layout `zdoc init` writes.
//!
//! The landing (and its product page and in-tree blog under `content/blog/`)
//! come from a root `zine.ziggy`. A sibling `blog/` with its own `zine.ziggy`
//! is also built into `public/blog`. When `docs/`, `wiki/`, or `book/` sit
//! beside that config, they go into `public/docs`, `public/wiki`, and
//! `public/book` with matching URL prefixes so the landing links keep working.

const std = @import("std");
const Io = std.Io;
const fatal = @import("../fatal.zig");
const paths = @import("paths.zig");
const titles = @import("titles.zig");
const Allocator = std.mem.Allocator;

pub fn portalCommand(io: Io, gpa: Allocator, args: []const []const u8) bool {
    const cmd = Command.parse(args);
    const invoked_from = std.process.currentPathAlloc(io, gpa) catch fatal.oom();
    const project = if (cmd.dir) |d|
        if (std.fs.path.isAbsolute(d)) d else std.fs.path.resolve(gpa, &.{ invoked_from, d }) catch fatal.oom()
    else
        invoked_from;

    if (!std.mem.eql(u8, project, invoked_from)) {
        std.Io.Threaded.chdir(project) catch |err| fatal.dir(project, err);
    }

    // Resolve --output against the directory the user typed from, not the
    // project dir after chdir — same rule as `zdoc site` / `zdoc docs`.
    const public_dir = paths.absoluteOutput(gpa, invoked_from, cmd.output_dir_path) catch fatal.oom();
    const blog_out = paths.absoluteJoin(gpa, public_dir, "blog") catch fatal.oom();
    const docs_out = paths.absoluteJoin(gpa, public_dir, "docs") catch fatal.oom();
    const wiki_out = paths.absoluteJoin(gpa, public_dir, "wiki") catch fatal.oom();
    const book_out = paths.absoluteJoin(gpa, public_dir, "book") catch fatal.oom();

    var any_error = false;
    var built_any = false;

    if (ziggyHere(io)) {
        const site_args = [_][]const u8{ "--output", public_dir, "--force" };
        if (@import("release.zig").siteCommand(io, gpa, &site_args)) any_error = true;
        built_any = true;
        // `site` may have entered `site/`. Come back before the next builds.
        std.Io.Threaded.chdir(project) catch |err| fatal.dir(project, err);
    }

    // Standalone blog project (`blog/zine.ziggy`). Init puts posts under
    // `content/blog/` inside the site instead — that path is already covered
    // by the site build above. A sibling `blog/` is for `zdoc blog` layouts.
    if (ziggyIn(io, "blog")) {
        const blog_args = [_][]const u8{ "blog", "--output", blog_out, "--force" };
        if (@import("release.zig").blogCommand(io, gpa, &blog_args)) any_error = true;
        built_any = true;
        std.Io.Threaded.chdir(project) catch |err| fatal.dir(project, err);
    }

    if (dirExists(io, "docs")) {
        const title = siteTitle(io, gpa) orelse "Docs";
        const docs_args = [_][]const u8{
            "docs",
            "--output",
            docs_out,
            "--url-prefix",
            "/docs",
            "--force",
            "--title",
            title,
        };
        if (@import("docs.zig").docsCommand(io, gpa, &docs_args)) any_error = true;
        built_any = true;
        std.Io.Threaded.chdir(project) catch |err| fatal.dir(project, err);
    }

    if (dirExists(io, "wiki")) {
        const title = markdownTreeTitle(io, gpa, "wiki") orelse "Wiki";
        const wiki_args = [_][]const u8{
            "wiki",
            "--output",
            wiki_out,
            "--url-prefix",
            "/wiki",
            "--force",
            "--title",
            title,
        };
        if (@import("docs.zig").wikiCommand(io, gpa, &wiki_args)) any_error = true;
        built_any = true;
        std.Io.Threaded.chdir(project) catch |err| fatal.dir(project, err);
    }

    if (dirExists(io, "book")) {
        const title = markdownTreeTitle(io, gpa, "book") orelse "Book";
        const book_args = [_][]const u8{
            "book",
            "--output",
            book_out,
            "--url-prefix",
            "/book",
            "--force",
            "--title",
            title,
        };
        if (@import("docs.zig").ebookCommand(io, gpa, &book_args)) any_error = true;
        built_any = true;
        std.Io.Threaded.chdir(project) catch |err| fatal.dir(project, err);
    }

    if (!built_any) {
        fatal.msg(
            \\error: nothing to build in '{s}'
            \\
            \\`zdoc portal` expects a `zine.ziggy`, a `blog/zine.ziggy`,
            \\and/or a `docs/`, `wiki/`, or `book/` directory. Run
            \\`zdoc init` first, or point at that project:
            \\
            \\  zdoc portal path/to/studio
            \\
            \\
        , .{project});
    }

    if (!any_error) {
        std.debug.print(
            \\
            \\Portal built in '{s}/'.
            \\Point a web server at that directory to publish it.
            \\
            \\
        , .{public_dir});
    }

    return any_error;
}

fn ziggyHere(io: Io) bool {
    var file = Io.Dir.cwd().openFile(io, "zine.ziggy", .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => fatal.file("zine.ziggy", err),
    };
    file.close(io);
    return true;
}

fn ziggyIn(io: Io, dir_name: []const u8) bool {
    var cwd = Io.Dir.cwd();
    var dir = cwd.openDir(io, dir_name, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return false,
        else => fatal.dir(dir_name, err),
    };
    defer dir.close(io);

    var file = dir.openFile(io, "zine.ziggy", .{}) catch |err| switch (err) {
        error.FileNotFound => return false,
        else => fatal.file("zine.ziggy", err),
    };
    file.close(io);
    return true;
}

fn dirExists(io: Io, name: []const u8) bool {
    var cwd = Io.Dir.cwd();
    var dir = cwd.openDir(io, name, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return false,
        else => fatal.dir(name, err),
    };
    dir.close(io);
    return true;
}

/// Pull `.title = "..."` out of `zine.ziggy` when present. Used as the docs
/// header so the portal matches the landing brand without another flag.
fn siteTitle(io: Io, gpa: Allocator) ?[]const u8 {
    const src = readAll(io, gpa, "zine.ziggy") orelse return null;
    return titles.quotedField(gpa, src, ".title") catch fatal.oom();
}

/// First `# ` heading in `{dir}/index.md` or `{dir}/README.md`.
fn markdownTreeTitle(io: Io, gpa: Allocator, dir: []const u8) ?[]const u8 {
    const names = [_][]const u8{ "index.md", "README.md" };
    for (names) |name| {
        const path = std.fmt.allocPrint(gpa, "{s}/{s}", .{ dir, name }) catch fatal.oom();
        const src = readAll(io, gpa, path) orelse continue;
        if (titles.firstHeading(gpa, src) catch fatal.oom()) |t| return t;
    }
    return null;
}

fn readAll(io: Io, gpa: Allocator, path: []const u8) ?[]u8 {
    var file = Io.Dir.cwd().openFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => fatal.file(path, err),
    };
    defer file.close(io);
    var buf: [4096]u8 = undefined;
    var reader = file.reader(io, &buf);
    return reader.interface.allocRemaining(gpa, .limited(1024 * 1024)) catch fatal.oom();
}

const Command = struct {
    dir: ?[]const u8,
    output_dir_path: ?[]const u8,

    fn parse(args: []const []const u8) Command {
        var dir: ?[]const u8 = null;
        var output_dir_path: ?[]const u8 = null;
        var idx: usize = 0;
        while (idx < args.len) : (idx += 1) {
            const arg = args[idx];
            if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
                fatal.usage(help_message, .{});
            } else if (std.mem.eql(u8, arg, "-o") or std.mem.eql(u8, arg, "--output")) {
                idx += 1;
                if (idx >= args.len) fatal.msg("error: missing argument for --output\n", .{});
                output_dir_path = args[idx];
            } else if (std.mem.startsWith(u8, arg, "--output=")) {
                output_dir_path = arg["--output=".len..];
            } else if (std.mem.startsWith(u8, arg, "-")) {
                fatal.msg("error: unexpected cli argument '{s}'\n", .{arg});
            } else if (dir == null) {
                dir = arg;
            } else {
                fatal.msg("error: unexpected cli argument '{s}'\n", .{arg});
            }
        }
        return .{ .dir = dir, .output_dir_path = output_dir_path };
    }
};

const help_message =
    \\Usage: zdoc portal [dir] [OPTIONS]
    \\
    \\Build the official site, blog, docs, wiki, and book into one public/
    \\tree. This is the layout `zdoc init` writes: zine.ziggy at the root
    \\(landing, product, and content/blog/), plus optional docs/, wiki/,
    \\and book/ Markdown directories. A sibling blog/ with its own
    \\zine.ziggy is built into public/blog as well.
    \\
    \\Command specific options:
    \\  --output, -o DIR   Output directory (defaults to 'public/')
    \\  --help, -h         Show this help menu
    \\
    \\
;
