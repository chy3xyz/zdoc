const std = @import("std");
const builtin = @import("builtin");

/// Set from `main` when `ZDOC_DEBUG_TRACE` is in the process environment.
/// Opt-in stack dump on `msg` in debug builds; `--help` uses `usage` instead.
pub var debug_trace = false;

pub fn msg(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt, args);
    // Help and usage must exit cleanly even in debug builds. Real failures
    // can still dump a stack when ZDOC_DEBUG_TRACE is set.
    if (builtin.mode == .debug and debug_trace) {
        std.debug.panic("\n\n(zdoc debug stack trace)\n", .{});
    }
    std.process.exit(1);
}

/// Print usage text and exit 1 without a debug panic. Prefer this for `--help`.
pub fn usage(comptime fmt: []const u8, args: anytype) noreturn {
    std.debug.print(fmt, args);
    std.process.exit(1);
}

pub fn oom() noreturn {
    msg("oom\n", .{});
}

pub fn dir(path: []const u8, err: anyerror) noreturn {
    msg("error accessing dir '{s}': {t}\n", .{ path, err });
}

pub fn file(path: []const u8, err: anyerror) noreturn {
    msg("error accessing file '{s}': {t}\n", .{ path, err });
}

pub fn help() noreturn {
    std.debug.print(
        \\Usage: zdoc [COMMAND] [OPTIONS]
        \\
        \\Commands:
        \\  site [dir]         Build the official site from SuperMD (.smd) and
        \\                     SuperHTML (.shtml). Defaults to 'site/' when
        \\                     that directory has a zine.ziggy
        \\  blog [dir]         Build the blog the same way: dated posts and a
        \\                     feed. Defaults to 'blog/' when it has a zine.ziggy
            \\  docs [dir]         Build a documentation site from Markdown, with
            \\                     no config file. Defaults to 'docs/' when that
            \\                     directory exists, otherwise the current directory
            \\  ebook [dir]        Build that same tree as a book. The root page
            \\                     is the cover; other pages are chapters
            \\  wiki [dir]         The same engine as docs, defaulting to 'wiki/'
            \\  portal [dir]       Build the landing, blog, docs, wiki, and book
            \\                     into one public/ tree (the layout `zdoc init` writes)
        \\  (no command)       Development server. With zine.ziggy, previews the
        \\                     site or blog. Otherwise previews the docs tree
        \\  init [dir]         Initialize an official site: landing, product,
        \\                     blog, plus docs/ and book/ Markdown trees
        \\  release            Previous name of 'blog', from the current directory
        \\  install-schemas    Install up-to-date Ziggy Schemas for editor support
        \\  help               Show this menu and exit
        \\  version            Print the zdoc version and exit
        \\
        \\Documentation options:
        \\  --title, -t TITLE   Site title (defaults to the directory name)
        \\  --base DIR          Base directory the content path is relative to
        \\  --output, -o DIR    Output directory (defaults to 'public/')
        \\  --mermaid FILE|DIR  Vendored mermaid bundle or dist directory,
        \\                      for rendering diagrams without network access
        \\  --force, -f         Ignore other files in the output directory
        \\
        \\General Options:
        \\  --drafts           Enable draft pages
        \\  --help, -h         Print command specific usage and extra options
        \\
        \\Development web server options:
        \\  --host HOST             Listening host (default 'localhost')
        \\  --port PORT             Listening port (default 1990)
        \\  --debounce <ms>         Rebuild delay after a file change (default 25)
        \\  --url-path-prefix PATH  Override the 'url_path_prefix' value in 'zine.ziggy'
        // \\  --config, -c FILE  Use a custom config file instead of searching
        // \\                     recursively upwards for a 'zine.ziggy' file
        \\
        \\
    , .{});
    std.process.exit(1);
}
