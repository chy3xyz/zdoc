const Page = @This();

const std = @import("std");
const zeit = @import("zeit");
const log = std.log.scoped(.page);
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Writer = std.Io.Writer;
const builtin = @import("builtin");
const ziggy = @import("ziggy");
const scripty = @import("scripty");
const supermd = @import("supermd");
const utils = @import("utils.zig");
const tracy = @import("tracy");
const root = @import("../root.zig");
const fatal = @import("../fatal.zig");
const render = @import("../render.zig");
const docs = @import("../docs.zig");
const site_meta = @import("../docs/site_meta.zig");
const Signature = @import("doctypes.zig").Signature;
const DateTime = @import("DateTime.zig");
const context = @import("../context.zig");
const Value = context.Value;
const Optional = context.Optional;
const Bool = context.Bool;
const String = context.String;
const Build = @import("../Build.zig");
const Variant = @import("../Variant.zig");

/// Sentinel for "this page did not declare an order". Any real order is a
/// small integer, so this cannot collide with one.
pub const no_order: i64 = std.math.minInt(i64);
const PathTable = @import("../PathTable.zig");
const Path = PathTable.Path;
const PathName = PathTable.PathName;
const StringTable = @import("../StringTable.zig");
const join = @import("../root.zig").join;

pub const ziggy_options: ziggy.Options(Page) = .{
    .skip_fields = &.{
        ._debug,
        ._scan,
        ._parse,
        ._analysis,
        ._render,
        // Not frontmatter fields: these are populated by the docs-mode YAML
        // reader, and are read through builtins rather than the schema.
        .hero,
        .features,
    },
};

title: []const u8 = "",
description: []const u8 = "",
authors: []const []const u8 = &.{},
/// Defaults to the Unix epoch so that pages without an explicit date sort
/// stably instead of failing to deserialize. In docs mode every page has this
/// value, which is why docs mode sorts by path rather than by date.
date: DateTime = .{ ._raw = .{ .unix = 0 } },
/// The layout this page renders with. Docs mode fills in the built-in
/// documentation layout when a page does not pick one.
layout: []const u8 = "",
draft: bool = false,
tags: []const []const u8 = &.{},
aliases: []const []const u8 = &.{},
alternatives: []const Alternative = &.{},
translation_key: ?[]const u8 = null,
forbid_subsections: bool = false,
custom: ziggy.Dynamic = .{ .kv = .empty },

/// Documentation-mode ordering hint from frontmatter. `no_order` means the
/// author did not set one and the sidebar falls back to its own conventions.
/// It is a sentinel rather than an optional because the template value type
/// has no representation for `?i64`.
order: i64 = no_order,
/// Documentation-mode sidebar label from frontmatter, shown instead of the
/// title where the page or its section appears in the sidebar. Empty when the
/// author did not set one.
sidebar_label: []const u8 = "",
/// Documentation mode: this page is not built at all.
///
/// Distinct from `hidden`, which only keeps a page out of the sidebar. An
/// excluded page produces no HTML, no sitemap entry and no search record; on a
/// directory's index page it removes the whole section below it.
exclude: bool = false,
/// Documentation-mode flags. These have no meaning in blog mode, where the
/// content tree and the date decide what is published.
hidden: bool = false,
/// Home-page frontmatter data.
///
/// These live in `_meta` rather than alongside `title` because the template
/// value type has no representation for them, and every field on the outer
/// struct is reflected into one. The home layout reads them through builtins.
hero: docs.frontmatter.Hero = .{},
features: []const docs.frontmatter.Feature = &.{},

/// Only present in debug builds to catch programming errors
/// in the processing pipeline.
_debug: if (builtin.mode != .debug) void else struct {
    stage: std.atomic.Value(Stage),
    pub const Stage = enum(u8) { scanned, parsed, analyzed, rendered };
} = undefined,

/// Fields populated after scanning a variant.
_scan: struct {
    file: PathName,
    url: PathTable.Path,
    page_id: u32,
    subsection_id: u32, // 0 means no subsection
    parent_section_id: u32, // 0 means no parent section (only true for root index)
    variant_id: u32,
} = undefined,

/// Fields populated after parsing the page.
/// All top-level fields are also available if status == success.
_parse: struct {
    active: bool,
    forbid_subsections: bool,

    // Stores everything in parse except the cmark ast
    arena: std.heap.ArenaAllocator.State,
    full_src: [:0]const u8,
    status: union(enum) {
        /// File is empty
        empty,
        /// Missing frontmatter, contains the offset where the first
        /// non-delimiter (non-whitespace) char was found.
        no_frontmatter: u32,
        /// Ziggy parsing error.
        ziggy: struct {
            code: ziggy.Deserializer.Error,
            meta: ziggy.Deserializer.Meta,
            opts: ziggy.Deserializer.Options,
        },
        /// The frontmatter data is in order and the file was parsed.
        /// Note that the ast might contain errors still, and after that
        /// there might be supermd analysis errors.
        parsed,
    },

    // Available if status == .parsed
    ziggy_start: u32,
    date_err: ?@typeInfo(@typeInfo(@TypeOf(zeit.Time.fromISO8601)).@"fn".return_type.?).error_union.error_set = null,
    ziggy_doc: ziggy.Deserializer.Meta.Doc,
    ast: supermd.Ast,
} = undefined,

// Valid if parse.active = true and parse.status == .parsed
_analysis: struct {
    frontmatter: std.ArrayList(FrontmatterAnalysisError) = .empty,
    page: std.ArrayList(PageAnalysisError) = .empty,
    /// Parse errors that docs mode tolerates. Reported as warnings so that a
    /// real problem is still visible without blocking the build.
    warnings: []supermd.Ast.Error = &.{},
    /// Link problems that docs mode tolerates. Each of these has already had
    /// its link rewritten to pass through verbatim.
    link_warnings: std.ArrayList(PageAnalysisError) = .empty,
    /// Frontmatter constructs docs mode recognized but did not read. Reported
    /// so that "my metadata was ignored" is distinguishable from "I have no
    /// metadata".
    frontmatter_skipped: []docs.frontmatter.Skipped = &.{},
    /// Page ids this page successfully linked to (docs mode). Filled during
    /// analysis; inverted into `backlinks` on the main thread afterwards.
    outgoing: []u32 = &.{},
    /// Page ids that link to this page. Empty until `docs.invertBacklinks`.
    backlinks: []u32 = &.{},
} = .{},

// Valid if analysis contains no errors and build mode == .memory
_render: struct {
    out: []const u8 = "",
    errors: []const u8 = "",
    alternatives: []struct {
        out: []const u8,
        errors: []const u8,
    },
} = undefined,

pub const PageAnalysisError = struct {
    node: supermd.Node,
    kind: union(enum) {
        not_a_section,
        no_parent_section,
        resource_kind_mismatch: struct {
            expected: Variant.ResourceKind,
            got: Variant.ResourceKind,
        },
        unknown_page: struct {
            ref: []const u8,
        },
        unknown_alternative: struct {
            name: []const u8,
        },
        missing_asset: struct {
            ref: []const u8,
            kind: enum { site, page, build },
        },
        build_asset_missing_install_path: struct {
            ref: []const u8,
        },
        unknown_language: struct {
            lang: []const u8,
        },
        unknown_ref: struct {
            ref: []const u8,
        },
    },

    pub fn title(err: PageAnalysisError) []const u8 {
        return switch (err.kind) {
            .not_a_section => "this page has no subpages (page is not a section)",
            .no_parent_section => "the root index page has no parent section",
            .resource_kind_mismatch => "wrong resource kind",
            .unknown_page => "unknown page",
            .unknown_language => "unknown language code",
            .unknown_alternative => "unknown alternative",
            .unknown_ref => "unknown ref",
            .missing_asset => |ma| switch (ma.kind) {
                .site => "missing site asset",
                .page => "missing page asset",
                .build => "missing build asset",
            },
            .build_asset_missing_install_path => "build asset missing install path",
        };
    }
};

pub const FrontmatterAnalysisError = union(enum) {
    layout,
    forbid_subsections,
    alias: u32, // index into aliases
    alternative: struct {
        id: u32, // index into alternatives
        kind: enum {
            name,
            output,
            layout,
        },
    },

    pub fn title(err: @This()) []const u8 {
        return switch (err) {
            .layout => "missing layout file",
            .forbid_subsections => "forbid_subsections can only be true in 'index.smd' pages",
            .alias => "invalid value in 'aliases'",
            .alternative => |alt| switch (alt.kind) {
                .name => "invalid name in alternatives",
                .output => "invalid path in alternatives",
                .layout => "invalid layout in alternatives",
            },
        };
    }

    pub fn location(
        err: @This(),
        src: [:0]const u8,
        ast: ziggy.Ast,
    ) ziggy.Tokenizer.Token.Loc {
        assert(ast.errors.len == 0);
        switch (err) {
            .layout => {
                assert(ast.nodes[1].tag == .struct_h or
                    ast.nodes[1].tag == .struct_v or
                    ast.nodes[1].tag == .braceless_struct);

                var idx: u32 = 2;
                while (true) {
                    const f_name = ast.fieldName(src, idx);
                    if (std.mem.eql(u8, "layout", f_name)) {
                        return ast.nodes[idx + 1].loc;
                    }

                    const current = ast.nodes[idx];
                    assert(current.tag == .struct_field);
                    idx = current.next_idx;
                }
            },
            .forbid_subsections => {
                assert(ast.nodes[1].tag == .struct_h or
                    ast.nodes[1].tag == .struct_v or
                    ast.nodes[1].tag == .braceless_struct);

                var idx: u32 = 2;
                while (true) {
                    const f_name = ast.fieldName(src, idx);
                    if (std.mem.eql(u8, "forbid_subsections", f_name)) {
                        return ast.nodes[idx + 1].loc;
                    }

                    const current = ast.nodes[idx];
                    assert(current.tag == .struct_field);
                    idx = current.next_idx;
                }
            },
            .alias => |a| {
                assert(ast.nodes[1].tag == .struct_h or
                    ast.nodes[1].tag == .struct_v or
                    ast.nodes[1].tag == .braceless_struct);

                var idx: u32 = 2;
                while (true) {
                    const f_name = ast.fieldName(src, idx);
                    if (std.mem.eql(u8, "aliases", f_name)) {
                        return ast.nodes[idx + 1 + (a * 2) + 1].loc;
                    }

                    const current = ast.nodes[idx];
                    assert(current.tag == .struct_field);
                    idx = current.next_idx;
                }
            },
            .alternative => |alt| {
                assert(ast.nodes[1].tag == .struct_h or
                    ast.nodes[1].tag == .struct_v or
                    ast.nodes[1].tag == .braceless_struct);

                var idx: u32 = 2;
                while (true) {
                    const f_name = ast.fieldName(src, idx);
                    if (std.mem.eql(u8, "alternatives", f_name)) {
                        idx += 2;

                        var current_alt = ast.nodes[idx];
                        for (0..alt.id) |_| {
                            assert(current_alt.tag == .array_element);
                            idx = current_alt.next_idx;
                            current_alt = ast.nodes[idx];
                        }

                        idx += 2;

                        while (true) {
                            const alt_f_name = ast.fieldName(src, idx);
                            if (std.mem.eql(u8, @tagName(alt.kind), alt_f_name)) {
                                return ast.nodes[idx + 1].loc;
                            }

                            const alt_field = ast.nodes[idx];
                            assert(alt_field.tag == .struct_field);
                            idx = alt_field.next_idx;
                        }
                    }

                    const current = ast.nodes[idx];
                    assert(current.tag == .struct_field);
                    idx = current.next_idx;
                }
            },
        }

        // Failing to find the source location of a reported error is a
        // programming error.
        unreachable;
    }
};

pub fn deinit(p: *const Page, gpa: Allocator) void {
    p._parse.arena.promote(gpa).deinit();
}

/// This page's source file path, relative to the content directory and using
/// `/` separators -- the form `git log --name-only` reports.
///
/// Needed to look the page up in per-file data gathered at build time, such as
/// its last commit date.
pub fn sourcePath(
    p: *const Page,
    gpa: Allocator,
    variant: *const Variant,
) error{ OutOfMemory, WriteFailed }![]const u8 {
    var aw: Writer.Allocating = .init(gpa);
    const w = &aw.writer;

    const components = p._scan.file.path.slice(&variant.path_table);
    for (components, 0..) |c, i| {
        if (i != 0) try w.writeByte('/');
        try w.writeAll(c.slice(&variant.string_table));
    }
    const name = p._scan.file.name.slice(&variant.string_table);
    if (components.len != 0 or name.len != 0) {
        if (components.len != 0) try w.writeByte('/');
        try w.writeAll(name);
    }

    return aw.written();
}

pub fn parse(
    p: *Page,
    io: Io,
    gpa: Allocator,
    cmark: supermd.Ast.CmarkParser,
    cfg: *const root.Config,
    drafts: bool,
    progress: ?std.Progress.Node,
    variant: *const Variant,
) void {
    const zone = tracy.trace(@src());
    defer zone.end();

    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const path_bytes = std.fmt.bufPrint(&buf, "{f}", .{
        p._scan.file.fmt(
            &variant.string_table,
            &variant.path_table,
            null,
            "",
        ),
    }) catch unreachable;

    if (builtin.mode == .debug) {
        const last = p._debug.stage.swap(.parsed, .acq_rel);
        assert(last == .scanned);
        tracy.messageCopy(path_bytes);
    }

    const maybe_pr = if (progress) |parent| parent.start(path_bytes, 1) else null;
    defer if (maybe_pr) |pr| pr.end();

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    const arena = arena_state.allocator();

    const max = std.math.maxInt(u32);
    const full_src = variant.content_dir.readFileAllocOptions(
        io,
        path_bytes,
        arena,
        .limited(max),
        .@"1",
        0,
    ) catch |err| fatal.file(path_bytes, err);

    // A UTF-8 BOM is not part of the document. Without stripping it the
    // opening `---` is not recognized and YAML is rendered as prose.
    const bom = "\xEF\xBB\xBF";
    const without_bom = if (std.mem.startsWith(u8, full_src, bom))
        full_src[bom.len..]
    else
        full_src;
    const trimmed_left = std.mem.trimStart(u8, without_bom, &std.ascii.whitespace);
    if (std.mem.trimEnd(u8, trimmed_left, &std.ascii.whitespace).len == 0) {
        p.* = .{
            .date = .{ ._raw = .{ .unix = 0 } },
            .layout = "",
            ._parse = .{
                .active = false,
                .forbid_subsections = false,
                .arena = arena_state.state,
                .full_src = full_src,
                .status = .empty,
                .ziggy_start = undefined,
                .ziggy_doc = undefined,
                .ast = undefined,
            },
        };
        return;
    }

    // Save and then restore _scan on the way out because it will be overridden
    // with its default value by the ziggy paser.
    const scan = p._scan;
    defer p._scan = scan;

    // Noop in non-debug builds
    const debug = p._debug;
    defer p._debug = debug;

    // Frontmatter must open the document. Zine's blog dialect searches for
    // `---` anywhere, which misfires on ordinary Markdown containing `---`
    // table separators or horizontal rules, so docs mode requires the
    // delimiter on the first line of the file. Documentation with no
    // frontmatter at all is the common case, not an error.
    const frontmatter_start: ?usize = blk: {
        if (!cfg.isDocs()) {
            break :blk (std.mem.indexOf(u8, full_src, "---") orelse break :blk null) + "---".len;
        }

        // A file may start with leading whitespace; `trimmed_left` skips it.
        const lead = full_src.len - trimmed_left.len;
        if (!std.mem.startsWith(u8, trimmed_left, "---")) break :blk null;
        const after = trimmed_left["---".len..];
        const line_end = std.mem.indexOfScalar(u8, after, '\n') orelse after.len;
        // The rest of the delimiter's line must be blank.
        if (std.mem.trim(u8, after[0..line_end], &std.ascii.whitespace).len != 0) {
            break :blk null;
        }
        const has_newline: usize = if (line_end == after.len) 0 else 1;
        const consumed: usize = "---".len + has_newline;
        break :blk lead + consumed;
    };

    const has_frontmatter = frontmatter_start != null;
    if (has_frontmatter and cfg.isDocs()) {
        parseDocsFrontmatter(
            p,
            gpa,
            cmark,
            drafts,
            full_src,
            frontmatter_start.?,
            variant,
            cfg.isEbook(),
        );
        return;
    }

    const ziggy_start = frontmatter_start orelse {
        // No frontmatter. In docs mode this is the common case: the page is
        // all markdown, and its title comes from the first H1.
        if (cfg.isDocs()) {
            p.* = .{
                .date = .{ ._raw = .{ .unix = 0 } },
                .layout = "",
                ._parse = .{
                    .active = true,
                    .forbid_subsections = false,
                    .arena = arena_state.state,
                    .full_src = full_src,
                    .status = .parsed,
                    .ziggy_start = 0,
                    .ziggy_doc = .{ .end = 0, .lines = 0 },
                    .ast = undefined,
                },
            };
            const nofm_body = docs.rewriteBody(arena, full_src) catch fatal.oom();
            const ast = supermd.Ast.init(
                gpa,
                nofm_body,
                cmark,
                .{ .auto_target_blank = cfg.supermd.auto_target_blank },
            ) catch fatal.oom();
            p._parse.ast = ast;
            p._analysis.warnings = docs.postProcess(
                gpa,
                &p._parse.ast,
            ) catch fatal.oom();

            if (p.title.len == 0) {
                p.title = docs.titleFromHeadings(gpa, &p._parse.ast) catch |err| switch (err) {
                    error.OutOfMemory => fatal.oom(),
                } orelse std.fs.path.stem(
                    p._scan.file.name.slice(&variant.string_table),
                );
            }
            if (p.layout.len == 0) p.layout = docs.defaultLayout(cfg.isEbook());
            return;
        }

        // missing frontmatter
        p.* = .{
            .date = .{ ._raw = .{ .unix = 0 } },
            .layout = "",
            ._parse = .{
                .active = true,
                .forbid_subsections = false,
                .arena = arena_state.state,
                .full_src = full_src,
                .status = .{ .no_frontmatter = @intCast(full_src.len - trimmed_left.len) },
                .ziggy_start = undefined,
                .ziggy_doc = undefined,
                .ast = undefined,
            },
        };
        return;
    };

    var meta: ziggy.Deserializer.Meta = .init;
    const opts: ziggy.Deserializer.Options = .{ .delimiter = .{ .dashes = @intCast(ziggy_start) } };
    p.* = ziggy.deserializeLeaky(Page, arena, full_src, &meta, opts) catch |err| switch (err) {
        error.OutOfMemory, error.Overflow => fatal.oom(),
        else => {
            p.* = .{
                .date = .{ ._raw = .{ .unix = 0 } },
                .layout = "",
                ._parse = .{
                    .active = true,
                    .forbid_subsections = false,
                    .arena = arena_state.state,
                    .full_src = full_src,
                    .ziggy_start = @intCast(ziggy_start),
                    .ziggy_doc = undefined,
                    .status = .{ .ziggy = .{ .code = err, .meta = meta, .opts = opts } },
                    .ast = undefined,
                },
            };
            return;
        },
    };

    // Note that a frontmatter validation error does not prevent us from parsing
    // the SuperMD data correctly, so we do that unconditionally in order to
    // report more errors at once.

    // const smd_start = std.mem.indexOf(u8, full_src[meta.doc.end..], "---").? + "---".len + meta.doc.end;
    const smd_start = meta.doc.end;
    const ast = supermd.Ast.init(gpa, full_src[smd_start..], cmark, .{
        .auto_target_blank = cfg.supermd.auto_target_blank,
    }) catch fatal.oom();

    p._parse = .{
        .active = !p.draft or drafts,
        .forbid_subsections = p.forbid_subsections,
        .arena = arena_state.state,
        .full_src = full_src,
        .ziggy_start = @intCast(ziggy_start),
        .ziggy_doc = meta.doc,
        .ast = ast,
        .status = .parsed,
    };

    // Docs-mode pages are not required to declare a layout or a title, and
    // fall back to the built-in documentation layout and the first H1.
    if (cfg.isDocs()) {
        p._analysis.warnings = docs.postProcess(gpa, &p._parse.ast) catch fatal.oom();
        if (p.layout.len == 0) p.layout = docs.defaultLayout(cfg.isEbook());
        if (p.title.len == 0) {
            p.title = docs.titleFromHeadings(gpa, &p._parse.ast) catch |err| switch (err) {
                error.OutOfMemory => fatal.oom(),
            } orelse "";
        }
    }

    p.date.load() catch |err| {
        p._parse.date_err = err;
    };
}

/// Parses a documentation-mode page that opens with a frontmatter delimiter.
///
/// This exists instead of falling through to Ziggy because documentation
/// carries YAML, not Ziggy. Handing YAML to Ziggy made it report a parse
/// error, and a parse error on any single page aborts the whole build -- one
/// file with a VitePress homepage header took the entire site down with it.
///
/// The contract that makes docs mode safe is that this function never leaves
/// `status` as anything but `.parsed`. A frontmatter construct we cannot read
/// becomes a warning and the page renders as if that field were absent; the
/// author's prose is never at the mercy of a parser we do not control.
fn parseDocsFrontmatter(
    p: *Page,
    gpa: Allocator,
    cmark: supermd.Ast.CmarkParser,
    drafts: bool,
    full_src: [:0]const u8,
    /// Byte offset of the first character after the opening delimiter.
    fm_start: usize,
    variant: *const Variant,
    ebook: bool,
) void {
    const body_start = findBodyStart(full_src, fm_start);

    var arena_state = std.heap.ArenaAllocator.init(gpa);
    const arena = arena_state.allocator();

    // An unclosed block must not swallow the page. Report it and treat the
    // rest of the file as Markdown so the content stays visible.
    if (!body_start.closed) {
        std.log.warn(
            "frontmatter has no closing '---'; rendering the rest of the file as Markdown",
            .{},
        );
    }
    const body_offset = if (body_start.closed) body_start.offset else fm_start;
    const fm_end = if (body_start.closed) body_start.fm_end else fm_start;

    const fm_src = full_src[fm_start..fm_end];
    const result = docs.frontmatter.parse(arena, fm_src) catch |err| switch (err) {
        error.OutOfMemory => fatal.oom(),
    };
    const f = result.fields;
    const aliases = normalizeAliases(arena, f.aliases) catch fatal.oom();

    p.* = .{
        .title = f.title orelse "",
        .description = f.description orelse "",
        .layout = f.layout orelse "",
        .tags = f.tags,
        .aliases = aliases,
        .draft = f.draft orelse false,
        .order = f.order orelse f.sidebar_position orelse no_order,
        .sidebar_label = f.sidebar_label orelse "",
        .hidden = f.hidden orelse false,
        .exclude = f.exclude orelse false,
        ._parse = .{
            .active = (f.draft orelse false) == false or drafts,
            .forbid_subsections = false,
            .arena = arena_state.state,
            .full_src = full_src,
            .status = .parsed,
            .ziggy_start = @intCast(fm_start),
            // Rendering slices the body out of `full_src` at this offset, so it
            // has to describe the same block the reader consumed.
            .ziggy_doc = .{
                .end = @intCast(body_offset),
                .lines = @intCast(std.mem.countScalar(u8, fm_src, '\n')),
            },
            .ast = undefined,
        },
    };

    // `:::` containers and `[[wikilinks]]` are rewritten before SuperMD sees
    // the text: SuperMD has no syntax for either, and `setDirective` can only
    // attach a directive to a node that already exists.
    const body_src = full_src[body_offset..];
    const md_src = docs.rewriteBody(arena, body_src) catch fatal.oom();

    const ast = supermd.Ast.init(gpa, md_src, cmark, .{
        .auto_target_blank = false,
    }) catch fatal.oom();
    p._parse.ast = ast;
    p.hero = f.hero;
    p.features = f.features;

    p._analysis.warnings = docs.postProcess(gpa, &p._parse.ast) catch fatal.oom();
    p._analysis.frontmatter_skipped = @constCast(result.skipped);

    // Frontmatter is optional and so is every field in it: a page that sets
    // none of them still needs a title and a layout.
    if (p.layout.len == 0) p.layout = docs.defaultLayout(ebook);
    p.layout = docs.layoutName(gpa, p.layout) catch fatal.oom();
    if (p.title.len == 0) {
        p.title = docs.titleFromHeadings(gpa, &p._parse.ast) catch |err| switch (err) {
            error.OutOfMemory => fatal.oom(),
        } orelse std.fs.path.stem(p._scan.file.name.slice(&variant.string_table));
    }

    // Report what the reader could not use, so that "my metadata was ignored"
    // is distinguishable from "I have no metadata".
    if (result.skipped.len > 0) {
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const path = std.mem.trim(u8, std.fmt.bufPrint(&path_buf, "{f}", .{
            p._scan.file.fmt(
                &variant.string_table,
                &variant.path_table,
                variant.content_dir_path,
                "",
            ),
        }) catch unreachable, "\n");
        for (result.skipped) |s| {
            std.debug.print("{s}:{d}: warning: {s}\n", .{
                path,
                s.line + 1,
                docs.frontmatter.Skipped.explain(s.construct),
            });
        }
    }
}

/// Rewrites docs-mode aliases into the absolute, file-shaped paths that
/// `root.zig` turns into output URLs.
///
/// Aliases are authored the way VitePress spells them: site paths such as
/// `/old/` or `/old/page`, where a trailing directory becomes its
/// `index.html`. `root.zig` prefixes a relative alias with the page's own URL
/// and asserts that an alias has no backslash, has a file extension, and has
/// no dot in any directory component. Every alias is therefore made absolute,
/// and one that cannot satisfy those assertions is dropped instead of
/// aborting the build.
fn normalizeAliases(
    arena: Allocator,
    aliases: []const []const u8,
) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;

    for (aliases) |raw| {
        const body = std.mem.trimStart(u8, std.mem.trim(u8, raw, " \t"), "/");
        if (body.len == 0) continue;
        if (std.mem.indexOfScalar(u8, body, '\\') != null) continue;

        var buf: std.ArrayList(u8) = .empty;
        try buf.append(arena, '/');
        try buf.appendSlice(arena, body);
        if (body[body.len - 1] == '/') {
            try buf.appendSlice(arena, "index.html");
        } else if (std.fs.path.extension(body).len == 0) {
            try buf.appendSlice(arena, "/index.html");
        }

        const alias = try buf.toOwnedSlice(arena);
        const dir = std.fs.path.dirnamePosix(alias) orelse "";
        if (std.mem.indexOfScalar(u8, dir, '.') != null) continue;

        try out.append(arena, alias);
    }

    return out.toOwnedSlice(arena);
}

/// Locates where a page's body begins, given the offset just past its opening
/// frontmatter delimiter.
///
/// A frontmatter block that is never closed runs to the end of the document,
/// which leaves the page with no body. That is the honest reading of a file
/// whose frontmatter swallows everything, and it still does not fail the
/// build.
const BodyStart = struct {
    /// Byte offset into `full_src` where the body starts.
    offset: usize,
    /// Byte offset into `full_src` where the frontmatter block ends, before
    /// the closing delimiter. This is what the reader consumes.
    fm_end: usize,
    /// True when a closing delimiter was actually found.
    closed: bool,
};

fn findBodyStart(full_src: [:0]const u8, fm_start: usize) BodyStart {
    var line_start = fm_start;
    while (line_start < full_src.len) {
        const nl = std.mem.indexOfScalarPos(u8, full_src, line_start, '\n');
        const line_end = if (nl) |p| p else full_src.len;
        const line = std.mem.trim(u8, full_src[line_start..line_end], " \t\r");

        if (std.mem.eql(u8, line, "---")) {
            // The reader must not see the closing delimiter: it would read as
            // a key named `---` and report the block as malformed.
            return .{
                .offset = if (nl) |p| p + 1 else full_src.len,
                .fm_end = line_start,
                .closed = true,
            };
        }
        if (nl == null) break;
        line_start = nl.? + 1;
    }
    return .{ .offset = full_src.len, .fm_end = full_src.len, .closed = false };
}

pub const Translation = struct {
    site: *const context.Site,
    md_rel_path: []const u8,
};

pub const Alternative = struct {
    name: []const u8,
    layout: []const u8,
    output: []const u8,
    type: ?[]const u8 = null,
    _page: *const Page = undefined,

    pub const ziggy_options: ziggy.Options(Alternative) = .{
        .skip_fields = &.{
            ._page,
        },
    };

    pub const Dot = true;
    // pub const PassByRef = true;

    pub const docs_description =
        \\An alternative version of the current page. Title and type
        \\can be used when generating `<link rel="alternate">` elements.
    ;
    pub const Fields = struct {
        pub const layout =
            \\The SuperHTML layout to use to generate this alternative version of the page.
        ;
        pub const output =
            \\Output path where to to put the generated alternative.
        ;
        pub const name =
            \\A name that can be used to fetch this alternative version
            \\of the page.
        ;
        pub const @"type" =
            \\A metadata field that can be used to set the content-type of this alternative version of the Page. 
            \\
            \\Useful for example to generate RSS links:
            \\
            \\```superhtml
            \\<ctx alt="$page.alternative('rss')">
            \\  <a href="$ctx.alt.link()" 
            \\     type="$ctx.alt.type" 
            \\     :text="$ctx.alt.name"
            \\  ></a>
            \\</ctx>
            \\```
        ;
    };
    pub const Builtins = struct {
        pub const link = struct {
            pub const signature: Signature = .{ .ret = .String };
            pub const docs_description =
                \\Returns the URL of the target alternative.
            ;
            pub const examples =
                \\$page.alternative("rss").link()
            ;
            pub fn call(
                alt: Alternative,
                gpa: Allocator,
                ctx: *const context.Root,
                args: []const Value,
            ) context.CallError!Value {
                if (args.len != 0) return .{ .err = "expected 0 arguments" };

                const p = alt._page;
                const v = &ctx._meta.build.variants[p._scan.variant_id];

                var buf: Writer.Allocating = .init(gpa);
                const w = &buf.writer;

                ctx.printLinkPrefix(
                    w,
                    p._scan.variant_id,
                    false,
                ) catch return error.OutOfMemory;

                if (alt.output[0] != '/') w.print("{f}", .{
                    p._scan.url.fmt(
                        &v.string_table,
                        &v.path_table,
                        null,
                        true,
                    ),
                }) catch return error.OutOfMemory;

                w.writeAll(alt.output) catch return error.OutOfMemory;

                return String.init(buf.written());
            }
        };
    };
};

pub const Footnote = struct {
    def_id: []const u8,
    ref_ids: []const []const u8,

    _page: *const Page,
    _idx: usize,

    pub const docs_description =
        \\A footnote from a page.
    ;
    pub const Fields = struct {
        pub const def_id =
            \\The ID for the footnote definition.
        ;
        pub const ref_ids =
            \\The IDs of the footnote's references,
            \\to be used for creating backlinks.
        ;
    };
    pub const Builtins = struct {
        pub const html = struct {
            pub const signature: Signature = .{ .ret = .String };
            pub const docs_description =
                \\Renders the footnote definition.
            ;
            pub const examples = "";
            pub fn call(
                f: Footnote,
                gpa: Allocator,
                ctx: *const context.Root,
                args: []const Value,
            ) context.CallError!Value {
                if (args.len != 0) return .{ .err = "expected 0 arguments" };

                var buf: Writer.Allocating = .init(gpa);
                const w = &buf.writer;

                const ast = f._page._parse.ast;
                const node = ast.footnotes.values()[f._idx].node;

                render.html(
                    gpa,
                    ctx,
                    f._page,
                    node,
                    w,
                ) catch return error.OutOfMemory;
                return String.init(buf.written());
            }
        };
    };
    pub const Dot = true;
};

pub const Dot = true;
pub const PassByRef = true;

pub const docs_description =
    \\The page currently being rendered.
;
pub const Fields = struct {
    pub const title =
        \\Title of the page,
        \\as set in the SuperMD frontmatter.
    ;
    pub const date =
        \\Publication date of the page, 
        \\as set in the SuperMD frontmatter.
        \\
        \\Used to provide default ordering of pages.
    ;
    pub const description =
        \\Description of the page,
        \\as set in the SuperMD frontmatter.
    ;
    pub const authors =
        \\Authors of the page,
        \\as set in the SuperMD frontmatter.
    ;
    pub const tags =
        \\Tags associated with the page, 
        \\as set in the SuperMD frontmatter.
    ;
    pub const layout =
        \\SuperHTML layout used to render the page, 
        \\as set in the SuperMD frontmatter.
    ;
    pub const aliases =
        \\Aliases of the current page, as set in the SuperMD frontmatter.
        \\
        \\Aliases can be used to make the same page available from
        \\different locations.
        \\
        \\Every entry in the list is an output location where the rendered
        \\page will be copied to.
    ;
    pub const alternatives =
        \\Alternative versions of the page, as set in the SuperMD
        \\frontmatter.
        \\
        \\Alternatives are a good way of implementing RSS feeds, for
        \\example.
    ;
    pub const translation_key =
        \\Translation key used to map this page with corresponding
        \\localized variants, as set in the SuperMD frontmatter.
        \\
        \\See the docs on i18n for more info.
    ;
    pub const draft =
        \\When set to true the page will not be rendered in release mode,
        \\as set in the SuperMD frontmatter.
    ;
    pub const forbid_subsections =
        \\This property can only be set in the frontmatter of a section page
        \\(i.e. a page named 'index.smd') to ensure that it will not contain
        \\subsections.
        \\
        \\When set to true, any 'index.smd' subpage will trigger a build
        \\error, requiring the user to reame the subpage to something else.
        \\
        \\As a reminder, `foo/bar/index.smd` and `foo/bar.smd` are equivalent
        \\definitions with the only difference that the latter will not
        \\define a new subsection.
        \\
        \\This property is useful for guaranteeing correct behavior from
        \\`$page.leaves()` and other sectioning-related builtin functions.
    ;
    pub const custom =
        \\A Ziggy map where you can define custom properties for the page,
        \\as set in the SuperMD frontmatter.
    ;
    pub const order =
        \\Documentation mode: this page's position among its siblings, as
        \\set in the frontmatter.
        \\
        \\Zero when the author did not set one, in which case the sidebar
        \\falls back to ordering by title.
    ;
    pub const sidebar_label =
        \\Documentation mode: the label shown for this page or its section
        \\in the sidebar, as set in the frontmatter.
        \\
        \\Empty when the author did not set one, in which case the sidebar
        \\uses the page title.
    ;
    pub const hidden =
        \\Documentation mode: when true this page is left out of the
        \\sidebar, as set in the frontmatter.
        \\
        \\The page is still built and still reachable by URL.
    ;
    pub const hero =
        \\Documentation mode: the hero block of a home page, as set in the
        \\frontmatter. Empty for any page that does not declare one.
    ;
    pub const features =
        \\Documentation mode: the feature cards of a home page, as set in
        \\the frontmatter. Empty for any page that does not declare them.
    ;
};

/// Documentation-mode home page hero, as read from frontmatter.
pub const Hero = docs.frontmatter.Hero;

/// One call-to-action button of a home page hero.
pub const HeroAction = docs.frontmatter.Action;

/// Documentation-mode home page feature card.
pub const Feature = docs.frontmatter.Feature;

pub const Builtins = struct {
    pub const isCurrent = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\Returns true if the target page is the one currently being 
            \\rendered. 
            \\
            \\To be used in conjunction with the various functions that give 
            \\you references to other pages, like `$site.page()`, for example.
        ;
        pub const examples =
            \\<div class="$site.page('foo').isCurrent().then('selected')"></div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            _ = gpa;
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            return Bool.init(p == ctx.page);
        }
    };

    pub const asset = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .Asset,
        };
        pub const docs_description =
            \\Retuns an asset by name from inside the page's asset directory.
            \\
            \\Assets for a non-section page must be placed under a subdirectory 
            \\that shares the same name with the corresponding markdown file.
            \\
            \\(as a reminder sections are defined by pages named `index.smd`)
            \\
            \\| section? |     page path      | asset directory |
            \\|----------|--------------------|-----------------|
            \\|   yes    | blog/foo/index.smd |    blog/foo/    |
            \\|   no     | blog/bar.smd       |    blog/bar/    |
        ;
        pub const examples =
            \\<img src="$page.asset('foo.png').link(false)">
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 1 string argument",
            };
            if (args.len != 1) return bad_arg;

            const ref = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_arg,
            };

            if (root.validatePathMessage(ref, .{})) |msg| return .{ .err = msg };

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const st = &v.string_table;
            const pt = &v.path_table;

            var buf: [512]StringTable.String = undefined;
            const page_path = p._scan.url.slice(pt);
            @memcpy(buf[0..].ptr, page_path);

            var it = std.mem.tokenizeScalar(u8, ref, '/');
            var idx = page_path.len;
            while (it.next()) |c| : (idx += 1) {
                if (idx == buf.len) return Value.errFmt(gpa, "path too long", .{});

                buf[idx] = st.get(c) orelse {
                    return Value.errFmt(gpa, "missing page asset: '{s}'", .{ref});
                };
            }

            if (pt.get(buf[0 .. idx - 1])) |full_path| blk: {
                const pn: PathName = .{
                    .path = full_path,
                    .name = buf[idx - 1],
                };

                if (v.urls.get(pn)) |hint| {
                    switch (hint.kind) {
                        .page_asset => {
                            if (hint.id != p._scan.page_id) {
                                const other_page = &v.pages.items[hint.id];
                                return Value.errFmt(gpa, "page asset '{s}' exists but belongs to page '{f}', to reference an asset that belongs to another page you must access it through that page (see page accessing functions in SuperHTML Scripty docs)", .{
                                    ref,
                                    other_page._scan.file.fmt(
                                        st,
                                        pt,
                                        v.content_dir_path,
                                        "",
                                    ),
                                });
                            }
                        },
                        else => break :blk,
                    }
                    return .{
                        .asset = .{
                            ._meta = .{
                                .ref = context.stripTrailingSlash(ref),
                                .url = pn,
                                .kind = .{ .page = p._scan.variant_id },
                            },
                        },
                    };
                }
            }
            return Value.errFmt(gpa, "missing page asset: '{s}'", .{ref});
        }
    };
    pub const site = struct {
        pub const signature: Signature = .{ .ret = .Site };
        pub const docs_description =
            \\Returns the Site that the page belongs to.
        ;
        pub const examples =
            \\<div :text="$page.site().localeName()"></div>
        ;
        pub fn call(
            p: *const Page,
            _: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            const variant_id = p._scan.variant_id;
            const s = &ctx._meta.sites.entries.items(.value)[variant_id];
            return .{ .site = s };
        }
    };

    pub const locale = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .{ .Opt = .Page },
        };
        pub const docs_description =
            \\Returns a reference to a localized variant of the target page.
            \\
        ;
        pub const examples =
            \\<div :text="$page.locale('en-US').title"></div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 1 string argument",
            };
            if (args.len != 1) return bad_arg;

            const code = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_arg,
            };

            if (ctx._meta.build.cfg.site != .multilingual) return .{
                .err = "only available in a multilingual website",
            };

            const other_variant_id = ctx._meta.sites.getIndex(
                code,
            ) orelse return Value.errFmt(
                gpa,
                "locale '{s}' does not exist",
                .{code},
            );

            if (p.translation_key) |tk| {
                const list = ctx._meta.build.tks.get(tk).?;
                const other_page = list[other_variant_id] orelse return Value.errFmt(
                    gpa,
                    "no page with translation key '{s}' in locale '{s}'",
                    .{ tk, code },
                );

                return .{ .page = other_page };
            }

            const index_html: StringTable.String = @fromBackingInt(@intCast(11));

            const v = &ctx._meta.build.variants[p._scan.variant_id];

            var buf: [std.fs.max_path_bytes]u8 = undefined;
            const page_url = std.fmt.bufPrint(&buf, "{f}", .{
                p._scan.url.fmt(
                    &v.string_table,
                    &v.path_table,
                    null,
                    false,
                ),
            }) catch unreachable;

            const vv = ctx._meta.build.variants[other_variant_id];
            const path = vv.path_table.getPathNoName(
                &vv.string_table,
                &.{},
                page_url,
            ) orelse return Value.errFmt(
                gpa,
                "no page '{s}' in locale '{s}'",
                .{ page_url, code },
            );

            const hint = vv.urls.get(.{
                .path = path,
                .name = index_html,
            }) orelse return Value.errFmt(
                gpa,
                "no page '{s}' in locale '{s}'",
                .{ page_url, code },
            );

            if (hint.kind != .page_main) return Value.errFmt(
                gpa,
                "no page '{s}' in locale '{s}'",
                .{ page_url, code },
            );

            return .{ .page = &vv.pages.items[hint.id] };
        }
    };

    pub const @"locale?" = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .{ .Opt = .Page },
        };
        pub const docs_description =
            \\Returns a reference to a localized variant of the target page, if
            \\present. Returns null otherwise.
            \\
            \\To be used in conjunction with an `if` attribute.
        ;
        pub const examples =
            \\<div :if="$page.locale?('en-US')">
            \\  <a href="$if.link()" :text="$if.title"></a>
            \\</div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 1 string argument",
            };
            if (args.len != 1) return bad_arg;

            const code = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_arg,
            };

            if (ctx._meta.build.cfg.site != .multilingual) return .{
                .err = "only available in a multilingual website",
            };

            const other_variant_id = ctx._meta.sites.getIndex(
                code,
            ) orelse return Value.errFmt(
                gpa,
                "locale '{s}' does not exist",
                .{code},
            );

            if (p.translation_key) |tk| {
                const list = ctx._meta.build.tks.get(tk).?;
                const other_page = list[other_variant_id] orelse return Optional.Null;
                return Optional.init(gpa, other_page);
            }

            const index_html: StringTable.String = @fromBackingInt(@intCast(11));
            const v = &ctx._meta.build.variants[p._scan.variant_id];

            var buf: [std.fs.max_path_bytes]u8 = undefined;
            const page_url = std.fmt.bufPrint(&buf, "{f}", .{
                p._scan.url.fmt(
                    &v.string_table,
                    &v.path_table,
                    null,
                    false,
                ),
            }) catch unreachable;

            const vv = ctx._meta.build.variants[other_variant_id];
            const path = vv.path_table.getPathNoName(
                &vv.string_table,
                &.{},
                page_url,
            ) orelse return Optional.Null;

            const hint = vv.urls.get(.{
                .path = path,
                .name = index_html,
            }) orelse return Optional.Null;

            if (hint.kind != .page_main) return Optional.Null;

            return Optional.init(gpa, &vv.pages.items[hint.id]);
        }
    };

    pub const locales = struct {
        pub const signature: Signature = .{ .ret = .{ .Many = .Page } };
        pub const docs_description =
            \\Returns the list of localized variants of the current page.
        ;
        pub const examples =
            \\<div :loop="$page.locales()"><a href="$loop.it.link()" :text="$loop.it.title"></a></div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };

            if (ctx._meta.build.cfg.site != .multilingual) return .{
                .err = "only available in a multilingual website",
            };

            var pages: std.ArrayList(Value) = .empty;

            if (p.translation_key) |tk| {
                const list = ctx._meta.build.tks.get(tk).?;
                for (list) |maybe_variant| if (maybe_variant) |l| try pages.append(gpa, .{
                    .page = l,
                });

                return context.Array.init(gpa, Value, pages.items) catch unreachable;
            }

            const index_html: StringTable.String = @fromBackingInt(@intCast(11));

            const v = &ctx._meta.build.variants[p._scan.variant_id];

            var buf: [std.fs.max_path_bytes]u8 = undefined;
            const page_url = std.fmt.bufPrint(&buf, "{f}", .{
                p._scan.url.fmt(
                    &v.string_table,
                    &v.path_table,
                    null,
                    false,
                ),
            }) catch unreachable;

            for (ctx._meta.build.variants, 0..) |vv, vidx| {
                const path = vv.path_table.getPathNoName(
                    &vv.string_table,
                    &.{},
                    page_url,
                ) orelse continue;

                const hint = vv.urls.get(.{
                    .path = path,
                    .name = index_html,
                }) orelse continue;

                if (hint.kind != .page_main) continue;

                const other_page = &vv.pages.items[hint.id];
                if (other_page.translation_key != null) return Value.errFmt(
                    gpa,
                    "This page does not define a translation key, while the page in locale '{s}' does. Give a translation key to all corresponding pages otherwise you will get inconsistent behavior.",
                    .{ctx._meta.build.cfg.site.multilingual.locales[vidx].code},
                );

                try pages.append(gpa, .{ .page = other_page });
            }

            return context.Array.init(gpa, Value, pages.items) catch unreachable;
        }
    };

    pub const wordCount = struct {
        pub const signature: Signature = .{ .ret = .Int };
        pub const docs_description =
            \\Returns the word count of the page.
            \\
            \\The count is performed assuming 5-letter words, so it actually
            \\counts all characters and divides the result by 5.
        ;
        pub const examples =
            \\<div :loop="$page.wordCount()"></div>
        ;
        pub fn call(
            page: *const Page,
            gpa: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            _ = gpa;
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            return .{
                .int = .{
                    .value = @intCast(page._parse.full_src[page._parse.ziggy_doc.end..].len / 6),
                },
            };
        }
    };

    pub const parentSection = struct {
        pub const signature: Signature = .{ .ret = .Page };
        pub const docs_description =
            \\Returns the parent section of a page. 
            \\
            \\It's always an error to call this function on the site's main 
            \\index page as it doesn't have a parent section.
        ;
        pub const examples =
            \\$page.parentSection()
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            _ = gpa;
            if (args.len != 0) return .{ .err = "expected 0 arguments" };

            const section_id = p._scan.parent_section_id;
            if (section_id == 0) return .{
                .err = "root index page has no parent path",
            };

            const v = ctx._meta.build.variants[p._scan.variant_id];
            const index_id = v.sections.items[section_id].index;
            return .{ .page = &v.pages.items[index_id] };
        }
    };

    pub const isSection = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\Returns true if the current page defines a section (i.e. if 
            \\the current page is an 'index.smd' page).
            \\
        ;
        pub const examples =
            \\$page.isSection()
        ;
        pub fn call(
            page: *const Page,
            gpa: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            _ = gpa;
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            return Bool.init(page._scan.subsection_id != 0);
        }
    };

    pub const leaves = struct {
        pub const signature: Signature = .{
            .params = &.{.{ .Opt = .Int }},
            .ret = .{ .Many = .Page },
        };
        pub const docs_description =
            \\Returns a (flat) list of all **non-section** pages (i.e. leaf
            \\pages) in the subtree of the current section. Returns an
            \\error when called on a non-section page.
            \\
            \\Sections are defined by `index.smd` files, see the content 
            \\structure section in the official docs for more info.
            \\
            \\Make strategical use of the frontmatter `forbid_subsections`
            \\setting to ensure that "terminal" sections only contain
            \\leaf pages.
            \\
            \\Accepts an optional argument to limit the number of pages
            \\to iterate on.
        ;
        pub const examples =
            \\<div :loop="$page.leaves()">
            \\  <span :text="$loop.it.title"></span>
            \\</div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_args: Value = .{ .err = "expected up to 1 non-negative numeric argument" };
            if (args.len > 1) return bad_args;

            const limit: u32 = if (args.len == 0) std.math.maxInt(u32) else switch (args[0]) {
                .int => |i| if (i.value < 0) return bad_args else @intCast(i.value),
                else => return bad_args,
            };

            const subsection_id = p._scan.subsection_id;
            if (subsection_id == 0) return context.Array.Empty;

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.subsection_id];

            var len: usize = 0;
            var cursor: usize = 0;
            var sections: std.ArrayList(context.Iterator.LeavesIterator.Section) = .empty;
            try sections.append(gpa, .{ .page_indexes = s.pages.items });

            while (cursor < sections.items.len) : (cursor += 1) {
                for (sections.items[cursor].page_indexes) |pidx| {
                    const page = &v.pages.items[pidx];
                    if (!page._parse.active) continue;
                    if (page._scan.subsection_id == 0) {
                        len += 1;
                        continue;
                    }

                    try sections.append(gpa, .{
                        .page_indexes = v.sections.items[page._scan.subsection_id].pages.items,
                    });
                }
            }

            return .{
                .iterator = try context.Iterator.init(gpa, .{
                    .leaves_it = .init(@min(limit, len), sections.items, v.pages.items),
                }),
            };
        }
    };

    pub const subpages = struct {
        pub const signature: Signature = .{ .ret = .{ .Many = .Page } };
        pub const docs_description =
            \\Returns a list of all the pages in this section. If the page is 
            \\not a section, returns an empty list.
            \\
            \\Sections are defined by `index.smd` files, see the content 
            \\structure section in the official docs for more info.
        ;
        pub const examples =
            \\<div :loop="$page.subpages()">
            \\  <span :text="$loop.it.title"></span>
            \\</div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            const subsection_id = p._scan.subsection_id;
            if (subsection_id == 0) return context.Array.Empty;

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.subsection_id];

            const pages = try gpa.alloc(Value, s.pages.items.len);

            var out_idx: usize = 0;
            for (s.pages.items) |pidx| {
                const page = &v.pages.items[pidx];
                if (!page._parse.active) continue;
                pages[out_idx] = .{ .page = page };
                out_idx += 1;
            }

            return context.Array.init(gpa, Value, pages[0..out_idx]);
        }
    };

    pub const subpagesAlphabetic = struct {
        pub const signature: Signature = .{ .ret = .{ .Many = .Page } };
        pub const docs_description =
            \\Same as `subpages`, but returns the pages in alphabetic order by
            \\comparing their titles.
        ;
        pub const examples =
            \\<div :loop="$page.subpagesAlphabetic()">
            \\  <span :text="$loop.it.title"></span>
            \\</div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };

            const subsection_id = p._scan.subsection_id;
            if (subsection_id == 0) return context.Array.Empty;

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.subsection_id];

            const pages_buf = try gpa.alloc(Value, s.pages.items.len);

            var out_idx: usize = 0;
            for (s.pages.items) |pidx| {
                const page = &v.pages.items[pidx];
                if (!page._parse.active) continue;
                pages_buf[out_idx] = .{ .page = page };
                out_idx += 1;
            }

            const pages = pages_buf[0..out_idx];

            std.mem.sort(Value, @constCast(pages), {}, struct {
                fn alphaLessThan(_: void, lhs: Value, rhs: Value) bool {
                    return std.mem.lessThan(u8, lhs.page.title, rhs.page.title);
                }
            }.alphaLessThan);

            return context.Array.init(gpa, Value, pages);
        }
    };

    pub const subpagesByAuthor = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .{ .Many = .Page },
        };
        pub const docs_description =
            \\Retrieve subpages of this section page that have in their
            \\`authors` field the provided string. Returns an error when
            \\called on a non-section page.
            \\
            \\Sections are defined by `index.smd` files, see the content
            \\structure section in the official docs for more info.
            \\
            \\Search is performed using an index and will not impact build
            \\performance.
            \\
            \\If you want to attach extra information to an author, use the
            \\argument string as a key to a custom dictionary field or
            \\another page. For example 'loris-cro' can be used so:
            \\
            \\ - `$page.custom.get('loris-cro').get('name')`
            \\ - `$site.page('speakers', 'loris-cro').title`
            \\
            \\The latter case is a common technique for structuring sites
            \\that collect talks, books, etc.
        ;

        pub const examples =
            \\<div :loop="$site.page('talks').subpagesByAuthor('loris-cro')">
            \\  <span :text="$loop.it.title"></span>
            \\</div>
        ;

        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_args: Value = .{ .err = "expected 1 string argument" };

            if (args.len != 1) return bad_args;
            const author = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_args,
            };

            const subsection_id = p._scan.subsection_id;
            if (subsection_id == 0) return Value.errFmt(gpa, "page '{f}' is not a section", .{
                p._scan.url.fmt(&ctx._meta.build.st, &ctx._meta.build.pt, "", false),
            });

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.subsection_id];

            const entry = s.pages_by_author.get(author) orelse {
                return context.Array.Empty;
            };

            assert(entry.len != 0);

            const pages = try gpa.alloc(Value, entry.len);

            for (entry, pages) |pidx, *value| {
                value.* = .{ .page = &v.pages.items[pidx] };
            }

            return context.Array.init(gpa, Value, pages);
        }
    };

    pub const subpagesByTag = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .{ .Many = .Page },
        };
        pub const docs_description =
            \\Retrieve subpages of this section page that have in their
            \\`tags` field the provided string. Returns an error when
            \\called on a non-section page.
            \\
            \\Sections are defined by `index.smd` files, see the content
            \\structure section in the official docs for more info.
            \\
            \\Search is performed using an index and will not impact build
            \\performance.
            \\
            \\If you want to attach extra information to a tag, use the
            \\argument string as a key to a custom dictionary field or
            \\another page. For example 'adventure' can be used so:
            \\
            \\  - `$page.custom.get('adventure').get('description')`
            \\  - `$site.page('tags', 'adventure').description`
            \\
            \\The latter case is a common technique for structuring sites
            \\that collect movies, books, etc.
        ;

        pub const examples =
            \\<div :loop="$site.page('movies').subpagesByTag('adventure')">
            \\  <span :text="$loop.it.title"></span>
            \\</div>
        ;

        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_args: Value = .{ .err = "expected 1 string argument" };

            if (args.len != 1) return bad_args;
            const author = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_args,
            };

            const subsection_id = p._scan.subsection_id;
            if (subsection_id == 0) return Value.errFmt(gpa, "page '{f}' is not a section", .{
                p._scan.url.fmt(&ctx._meta.build.st, &ctx._meta.build.pt, "", false),
            });

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.subsection_id];

            const entry = s.pages_by_tag.get(author) orelse {
                return context.Array.Empty;
            };

            assert(entry.len != 0);

            const pages = try gpa.alloc(Value, entry.len);

            for (entry, pages) |pidx, *value| {
                value.* = .{ .page = &v.pages.items[pidx] };
            }

            return context.Array.init(gpa, Value, pages);
        }
    };

    pub const @"nextPage?" = struct {
        pub const signature: Signature = .{ .ret = .{ .Opt = .Page } };
        pub const docs_description =
            \\Returns the next page in the same section, sorted by date. 
            \\
            \\The returned value is an optional to be used in conjunction 
            \\with an `if` attribute. Use `$if` to access the unpacked value
            \\within the `if` block.
        ;
        pub const examples =
            \\<div :if="$page.nextPage()">
            \\  <span :text="$if.title"></span>
            \\</div>
        ;

        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            if (p._scan.parent_section_id == 0) {
                return .{
                    .err = "The root index page has no siblings. Use `$page.subpages()` instead.",
                };
            }

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.parent_section_id];
            const self_id = std.mem.indexOfScalar(
                u32,
                s.pages.items,
                p._scan.page_id,
            ).?;

            var next_id = self_id;
            while (next_id > 0) {
                next_id -= 1;
                const next = &v.pages.items[s.pages.items[next_id]];
                if (next._parse.active) return Optional.init(gpa, next);
            }

            return context.Optional.Null;
        }
    };
    pub const @"prevPage?" = struct {
        pub const signature: Signature = .{ .ret = .{ .Opt = .Page } };
        pub const docs_description =
            \\Tries to return the page before the target one (sorted by date), to be used with an `if` attribute.
        ;
        pub const examples =
            \\<div :if="$page.prevPage()"></div>
        ;

        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            if (p._scan.parent_section_id == 0) {
                return .{
                    .err = "The root index page has no siblings. Use `$page.subpages()` instead.",
                };
            }

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.parent_section_id];
            const self_id = std.mem.indexOfScalar(
                u32,
                s.pages.items,
                p._scan.page_id,
            ).?;

            var prev_id = self_id;
            while (prev_id < s.pages.items.len - 1) {
                prev_id += 1;
                const prev = &v.pages.items[s.pages.items[prev_id]];
                if (prev._parse.active) return Optional.init(gpa, prev);
            }

            return context.Optional.Null;
        }
    };

    pub const hasNext = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\Returns true of the target page has another page after (sorted by date) 
        ;
        pub const examples =
            \\$page.hasNext()
        ;

        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            _ = gpa;
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            if (p._scan.parent_section_id == 0) {
                return .{
                    .err = "The root index page has no siblings. Use `$page.subpages()` instead.",
                };
            }

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.parent_section_id];
            const self_id = std.mem.indexOfScalar(
                u32,
                s.pages.items,
                p._scan.page_id,
            ).?;

            var next_id = self_id;

            while (next_id > 0) {
                next_id -= 1;
                const next = &v.pages.items[s.pages.items[next_id]];
                if (next._parse.active) return Bool.True;
            }

            return Bool.False;
        }
    };
    pub const hasPrev = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\Returns true of the target page has another page before (sorted by date) 
        ;
        pub const examples =
            \\$page.hasPrev()
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            _ = gpa;
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            if (p._scan.parent_section_id == 0) {
                return .{
                    .err = "The root index page has no siblings. Use `$page.subpages()` instead.",
                };
            }

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const s = v.sections.items[p._scan.parent_section_id];
            const self_id = std.mem.indexOfScalar(
                u32,
                s.pages.items,
                p._scan.page_id,
            ).?;

            var prev_id = self_id;
            while (prev_id < s.pages.items.len - 1) {
                prev_id += 1;
                const prev = &v.pages.items[s.pages.items[prev_id]];
                if (prev._parse.active) return Bool.True;
            }

            return Bool.False;
        }
    };

    pub const @"prevChapter?" = struct {
        pub const signature: Signature = .{ .ret = .{ .Opt = .Page } };
        pub const docs_description =
            \\The previous chapter in reading order.
            \\
            \\Reading order is the documentation sidebar: directory order,
            \\numeric prefixes and `order` frontmatter. The root page is the
            \\cover and comes first, even though it is not itself a sidebar
            \\entry. The value is optional; use it with an `if` attribute and
            \\read the page through `$if`.
        ;
        pub const examples =
            \\<ctx :if="$page.prevChapter?()">
            \\  <a href="$if.link()" :text="$if.title"></a>
            \\</ctx>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const neighbor = chapterNeighbor(gpa, v, p, -1) catch return error.OutOfMemory;
            const prev = neighbor orelse return Optional.Null;
            return Optional.init(gpa, prev);
        }
    };

    pub const @"nextChapter?" = struct {
        pub const signature: Signature = .{ .ret = .{ .Opt = .Page } };
        pub const docs_description =
            \\The next chapter in reading order.
            \\
            \\See `prevChapter`. The last chapter has none.
        ;
        pub const examples =
            \\<ctx :if="$page.nextChapter?()">
            \\  <a href="$if.link()" :text="$if.title"></a>
            \\</ctx>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const neighbor = chapterNeighbor(gpa, v, p, 1) catch return error.OutOfMemory;
            const next = neighbor orelse return Optional.Null;
            return Optional.init(gpa, next);
        }
    };

    pub const link = struct {
        pub const signature: Signature = .{ .ret = .String };
        pub const docs_description =
            \\Returns the URL of the target page.
            \\
            \\In multilingual sites, if the target page belongs to a different
            \\localized variant, the link will containt the full host URL if
            \\'host_url_override' was specified for either page.
        ;
        pub const examples =
            \\$page.link()
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };

            const v = &ctx._meta.build.variants[p._scan.variant_id];

            var aw: Writer.Allocating = .init(gpa);
            ctx.printLinkPrefix(
                &aw.writer,
                p._scan.variant_id,
                false,
            ) catch return error.OutOfMemory;

            aw.writer.print("{f}", .{
                p._scan.url.fmt(
                    &v.string_table,
                    &v.path_table,
                    null,
                    true,
                ),
            }) catch return error.OutOfMemory;

            return String.init(aw.written());
        }
    };

    pub const linkRef = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .String,
        };
        pub const docs_description =
            \\Returns the URL of the target page, allowing you 
            \\to specify a fragment id to deep-link to a specific
            \\element of the content page.
            \\
            \\The id will be checked by Zine and an error will be  
            \\reported if it does not exist.
            \\
            \\See the SuperMD reference documentation to learn how to give
            \\ids to elements.
        ;
        pub const examples =
            \\$page.linkRef('foo')
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 1 string argument",
            };
            if (args.len != 1) return bad_arg;

            const elem_id = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_arg,
            };

            const ast = p._parse.ast;
            if (!ast.ids.contains(elem_id)) return Value.errFmt(
                gpa,
                "cannot find id '{s}' in the content page",
                .{elem_id},
            );

            const v = &ctx._meta.build.variants[p._scan.variant_id];

            var aw: Writer.Allocating = .init(gpa);
            ctx.printLinkPrefix(
                &aw.writer,
                p._scan.variant_id,
                false,
            ) catch return error.OutOfMemory;

            aw.writer.print("{f}", .{
                p._scan.url.fmt(
                    &v.string_table,
                    &v.path_table,
                    null,
                    true,
                ),
            }) catch return error.OutOfMemory;

            aw.writer.print("#{s}", .{elem_id}) catch return error.OutOfMemory;

            return String.init(aw.written());
        }
    };

    pub const alternative = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .Alternative,
        };
        pub const docs_description =
            \\Returns an alternative by name.
        ;
        pub const examples =
            \\<ctx alt="$page.alternative('rss')">
            \\  <a href="$ctx.alt.link()" 
            \\     type="$ctx.alt.type" 
            \\     :text="$ctx.alt.name"
            \\  ></a>
            \\</ctx>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 1 string argument",
            };
            if (args.len != 1) return bad_arg;

            const alt_name = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_arg,
            };

            for (p.alternatives) |alt| {
                if (std.mem.eql(u8, alt.name, alt_name)) {
                    var a = alt;
                    a._page = p;
                    return Value.from(gpa, a);
                }
            }

            return .{
                .err = "unable to find an alertnative with the provided name",
            };
        }
    };

    pub const content = struct {
        pub const signature: Signature = .{ .ret = .String };
        pub const docs_description =
            \\Renders the full Markdown page to HTML
        ;
        pub const examples = "";
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };

            var aw: Writer.Allocating = .init(gpa);
            const ast = p._parse.ast;

            render.html(
                gpa,
                ctx,
                p,
                ast.md.root,
                &aw.writer,
            ) catch return error.OutOfMemory;
            return String.init(aw.written());
        }
    };
    pub const contentSection = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .String,
        };
        pub const docs_description =
            \\Renders the specified [content section]($link.page('docs/supermd/scripty').ref('Section')) of a page.
        ;
        pub const examples =
            \\<div :html="$page.contentSection('section-id')"></div>
            \\<div :html="$page.contentSection('other-section')"></div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 1 string argument",
            };
            if (args.len != 1) return bad_arg;

            const section_id = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_arg,
            };

            const ast = p._parse.ast;

            var buf: Writer.Allocating = .init(gpa);
            const w = &buf.writer;

            const node = ast.ids.get(section_id) orelse {
                return Value.errFmt(
                    gpa,
                    "content section '{s}' doesn't exist",
                    .{section_id},
                );
            };

            if (node.getDirective() == null or node.getDirective().?.kind != .section) {
                return Value.errFmt(
                    gpa,
                    "id '{s}' exists but is not a section",
                    .{section_id},
                );
            }

            render.html(
                gpa,
                ctx,
                p,
                node,
                w,
            ) catch return error.OutOfMemory;
            return String.init(buf.written());
        }
    };
    pub const hasContentSection = struct {
        pub const signature: Signature = .{
            .params = &.{.String},
            .ret = .String,
        };
        pub const docs_description =
            \\Returns true if the page contains a content-section with the given id
        ;
        pub const examples =
            \\<div :html="$page.hasContentSection('section-id')"></div>
            \\<div :html="$page.hasContentSection('other-section')"></div>
        ;
        pub fn call(
            p: *const Page,
            _: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 1 string argument argument",
            };
            if (args.len != 1) return bad_arg;

            const section_id = switch (args[0]) {
                .string => |s| s.value,
                else => return bad_arg,
            };

            const ast = p._parse.ast;

            // a true value indicates that `contentSection` will not error
            const has_section = blk: {
                const section = ast.ids.get(section_id) orelse break :blk false;
                const directive = section.getDirective() orelse break :blk false;
                break :blk directive.kind == .section;
            };
            return Bool.init(has_section);
        }
    };

    pub const contentSections = struct {
        pub const signature: Signature = .{
            .params = &.{},
            .ret = .{ .Many = .ContentSection },
        };
        pub const docs_description =
            \\Returns a list of sections for the current page.
            \\
            \\A page that doesn't define any section will have
            \\a default section for the whole document with a 
            \\null id.
        ;
        pub const examples =
            \\<div :html="$page.contentSections()"></div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 0 arguments",
            };
            if (args.len != 0) return bad_arg;

            const ast = p._parse.ast;

            var sections: std.ArrayList(ContentSection) = .empty;
            var it = ast.ids.iterator();
            while (it.next()) |kv| {
                const d = kv.value_ptr.getDirective() orelse continue;
                if (d.kind == .section) {
                    try sections.append(gpa, .{
                        .id = d.id orelse "",
                        .data = d.data,
                        ._node = kv.value_ptr.*,
                        ._page = p,
                    });
                }
            }

            return Value.from(gpa, try sections.toOwnedSlice(gpa));
        }
    };

    pub const @"footnotes?" = struct {
        pub const signature: Signature = .{
            .params = &.{},
            .ret = .{ .Opt = .{ .Many = .Footnote } },
        };
        pub const docs_description =
            \\Returns a list of footnotes for the current page, if any exist.
        ;
        pub const examples =
            \\<ctx :if="$page.footnotes?()">
            \\  <ol :loop="$if">
            \\    <li id="$loop.it.def_id">
            \\      <ctx :html="$loop.it.html()"></ctx>
            \\      <ctx :loop="$loop.it.ref_ids">
            \\        <a href="$loop.it.prefix('#')" :html="$loop.idx"></a>
            \\      </ctx>
            \\    </li>
            \\  </ol>
            \\</ctx>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 0 arguments",
            };
            if (args.len != 0) return bad_arg;

            const ast = p._parse.ast;
            if (ast.footnotes.count() == 0) {
                return Optional.Null;
            }
            var _footnotes = try gpa.alloc(Footnote, ast.footnotes.count());
            for (ast.footnotes.values(), 0..) |footnote, i| {
                _footnotes[i] = .{
                    .def_id = footnote.def_id,
                    .ref_ids = footnote.ref_ids,
                    ._page = p,
                    ._idx = i,
                };
            }
            return Optional.init(gpa, _footnotes);
        }
    };

    /// Whether this page has a description to share.
    ///
    /// `:if` takes a bool and `description` is a string, so a template cannot
    /// ask whether it is non-empty. Most pages in a documentation tree have no
    /// description at all, which makes this worth exposing rather than
    /// rendering an empty sharing card on every page.
    pub const hasDescription = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\True when the page has a description set in its frontmatter.
        ;
        pub const examples =
            \\`<meta property="og:description" :text="$page.description">`
        ;
        pub fn call(
            p: *const Page,
            _: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            return Bool.init(p.description.len != 0);
        }
    };

    pub const jsonLd = struct {
        pub const signature: Signature = .{ .ret = .String };
        pub const docs_description =
            \\Documentation mode: a `<script type="application/ld+json">`
            \\TechArticle for this page. Mount with `:html`. When
            \\`.zdoc-theme/site.yaml` sets `host`, the `url` is absolute;
            \\otherwise it is a site-absolute path.
        ;
        pub const examples =
            \\<ctx :html="$page.jsonLd()"></ctx>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            if (!root.docsModeEnabled) return String.init("");

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const url_prefix = switch (ctx.site._meta.kind) {
                .simple => |prefix| prefix,
                .multi => |loc| loc.output_prefix_override orelse loc.code,
            };
            var path_aw: Writer.Allocating = .init(gpa);
            path_aw.writer.print("{f}", .{
                p._scan.url.fmt(
                    &v.string_table,
                    &v.path_table,
                    if (url_prefix.len == 0) null else url_prefix,
                    true,
                ),
            }) catch return error.OutOfMemory;

            var date_buf: [10]u8 = undefined;
            const date_modified: []const u8 = blk: {
                const src = p.sourcePath(gpa, v) catch return error.OutOfMemory;
                defer gpa.free(src);
                const dates = ctx._meta.build.docs_git_dates;
                const vid = p._scan.variant_id;
                if (vid >= dates.len) break :blk "";
                const date = dates[vid].get(src) orelse break :blk "";
                break :blk docs.GitDates.isoDay(&date_buf, date);
            };

            const chrome = ctx._meta.build.cfg.chrome;
            const lang = switch (ctx.site._meta.kind) {
                .simple => ctx.site.lang,
                .multi => |loc| loc.code,
            };
            var html: Writer.Allocating = .init(gpa);
            docs.JsonLd.writeScript(&html.writer, .{
                .title = p.title,
                .description = p.description,
                .path = path_aw.written(),
                .host = chrome.host,
                .date_modified = date_modified,
                .lang = lang,
                .site_title = ctx.site.title,
                .site_description = chrome.description,
            }) catch return error.OutOfMemory;
            return String.init(html.written());
        }
    };

    pub const hasBacklinks = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\Documentation mode: true when at least one other page links here.
        ;
        pub const examples =
            \\<section :if="$page.hasBacklinks()">...</section>
        ;
        pub fn call(
            p: *const Page,
            _: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            return Bool.init(p._analysis.backlinks.len != 0);
        }
    };

    pub const backlinks = struct {
        pub const signature: Signature = .{ .ret = .{ .Many = .Page } };
        pub const docs_description =
            \\Documentation mode: pages that link to this page, for a
            \\backlinks list under the article.
        ;
        pub const examples =
            \\<ul :loop="$page.backlinks()">
            \\  <li><a href="$loop.it.link()" :text="$loop.it.title"></a></li>
            \\</ul>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            if (p._analysis.backlinks.len == 0) return context.Array.Empty;

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            const pages = try gpa.alloc(Value, p._analysis.backlinks.len);
            var out_idx: usize = 0;
            for (p._analysis.backlinks) |pid| {
                if (pid >= v.pages.items.len) continue;
                const other = &v.pages.items[pid];
                if (!other._parse.active) continue;
                pages[out_idx] = .{ .page = other };
                out_idx += 1;
            }
            return context.Array.init(gpa, Value, pages[0..out_idx]);
        }
    };

    /// Whether this page has a known last-modified date.
    ///
    /// `:if` takes a bool, so the template cannot ask whether a date string is
    /// non-empty. Exposing the question directly is both clearer at the call
    /// site and cheaper than rendering an empty date.
    pub const hasLastUpdated = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\Documentation mode: true when `lastUpdated()` returns a date.
        ;
        pub const examples =
            \\<footer :if="$page.hasLastUpdated()">
            \\  <time :text="$page.lastUpdated()"></time>
            \\</footer>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{ .err = "expected 0 arguments" };
            if (args.len != 0) return bad_arg;

            const src = p.sourcePath(
                gpa,
                &ctx._meta.build.variants[ctx.site._meta.variant_id],
            ) catch return error.OutOfMemory;
            defer gpa.free(src);

            const dates = ctx._meta.build.docs_git_dates;
            const vid = ctx.site._meta.variant_id;
            return Bool.init(vid < dates.len and dates[vid].get(src) != null);
        }
    };

    pub const hasEditLink = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\True when `.zdoc-theme/site.yaml` sets `edit_url`.
        ;
        pub const examples =
            \\<a :if="$page.hasEditLink()" href="$page.editLink()">Edit this page</a>
        ;
        pub fn call(
            _: *const Page,
            _: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            return Bool.init(ctx.site._edit_url.len != 0);
        }
    };

    pub const editLink = struct {
        pub const signature: Signature = .{ .ret = .String };
        pub const docs_description =
            \\The `edit_url` template with `{path}` replaced by this page's
            \\source path, relative to the content directory.
        ;
        pub const examples =
            \\<a href="$page.editLink()">Edit this page</a>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            if (ctx.site._edit_url.len == 0) return String.init("");

            const src = p.sourcePath(
                gpa,
                &ctx._meta.build.variants[p._scan.variant_id],
            ) catch return error.OutOfMemory;
            defer gpa.free(src);

            const href = site_meta.applyEditTemplate(gpa, ctx.site._edit_url, src) catch return error.OutOfMemory;
            return String.init(href);
        }
    };

    pub const hasLocaleSwitcher = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\True when `.zdoc-theme/site.yaml` lists locales.
        ;
        pub const examples =
            \\<nav :if="$page.hasLocaleSwitcher()" :html="$page.localeSwitcher()"></nav>
        ;
        pub fn call(
            _: *const Page,
            _: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            return Bool.init(ctx.site._locale_links.len != 0);
        }
    };

    pub const localeSwitcher = struct {
        pub const signature: Signature = .{ .ret = .String };
        pub const docs_description =
            \\HTML links to this page under each locale prefix from
            \\`.zdoc-theme/site.yaml`. The locale whose prefix matches the
            \\site's `--url-prefix` is marked `aria-current="page"`.
        ;
        pub const examples =
            \\<nav :html="$page.localeSwitcher()"></nav>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            const links = ctx.site._locale_links;
            if (links.len == 0) return String.init("");

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            var rel_buf: Writer.Allocating = .init(gpa);
            rel_buf.writer.print("{f}", .{
                p._scan.url.fmt(&v.string_table, &v.path_table, null, true),
            }) catch return error.OutOfMemory;
            const rel = rel_buf.written();

            const current = switch (ctx.site._meta.kind) {
                .simple => |prefix| prefix,
                .multi => |loc| loc.output_prefix_override orelse "",
            };

            var html: Writer.Allocating = .init(gpa);
            const w = &html.writer;
            for (links, 0..) |loc, i| {
                if (i != 0) w.writeAll(" ") catch return error.OutOfMemory;
                w.writeAll("<a class=\"locale-switch__link\"") catch return error.OutOfMemory;
                if (site_meta.prefixEqual(current, loc.prefix)) {
                    w.writeAll(" aria-current=\"page\"") catch return error.OutOfMemory;
                }
                w.writeAll(" href=\"") catch return error.OutOfMemory;
                var href: Writer.Allocating = .init(gpa);
                site_meta.writeLocaleHref(&href.writer, loc.prefix, rel) catch return error.OutOfMemory;
                site_meta.appendEscaped(w, href.written()) catch return error.OutOfMemory;
                w.writeAll("\">") catch return error.OutOfMemory;
                site_meta.appendEscaped(w, loc.name) catch return error.OutOfMemory;
                w.writeAll("</a>") catch return error.OutOfMemory;
            }
            return String.init(html.written());
        }
    };

    pub const hasVersionSwitcher = struct {
        pub const signature: Signature = .{ .ret = .Bool };
        pub const docs_description =
            \\True when `.zdoc-theme/site.yaml` lists versions.
        ;
        pub const examples =
            \\<nav :if="$page.hasVersionSwitcher()" :html="$page.versionSwitcher()"></nav>
        ;
        pub fn call(
            _: *const Page,
            _: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            return Bool.init(ctx.site._version_links.len != 0);
        }
    };

    pub const versionSwitcher = struct {
        pub const signature: Signature = .{ .ret = .String };
        pub const docs_description =
            \\HTML `<select>` of this page under each version prefix from
            \\`.zdoc-theme/site.yaml`. The version whose prefix matches the
            \\site's `--url-prefix` is marked `selected`.
        ;
        pub const examples =
            \\<div :html="$page.versionSwitcher()"></div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            if (args.len != 0) return .{ .err = "expected 0 arguments" };
            const versions = ctx.site._version_links;
            if (versions.len == 0) return String.init("");

            const v = &ctx._meta.build.variants[p._scan.variant_id];
            var rel_buf: Writer.Allocating = .init(gpa);
            rel_buf.writer.print("{f}", .{
                p._scan.url.fmt(&v.string_table, &v.path_table, null, true),
            }) catch return error.OutOfMemory;
            const rel = rel_buf.written();

            const current = switch (ctx.site._meta.kind) {
                .simple => |prefix| prefix,
                .multi => |loc| loc.output_prefix_override orelse "",
            };

            var html: Writer.Allocating = .init(gpa);
            const w = &html.writer;
            w.writeAll("<select class=\"version-switch__select\" aria-label=\"Version\">") catch return error.OutOfMemory;
            for (versions) |ver| {
                w.writeAll("<option value=\"") catch return error.OutOfMemory;
                var href: Writer.Allocating = .init(gpa);
                site_meta.writeLocaleHref(&href.writer, ver.prefix, rel) catch return error.OutOfMemory;
                site_meta.appendEscaped(w, href.written()) catch return error.OutOfMemory;
                w.writeAll("\"") catch return error.OutOfMemory;
                if (site_meta.prefixEqual(current, ver.prefix)) {
                    w.writeAll(" selected") catch return error.OutOfMemory;
                }
                w.writeAll(">") catch return error.OutOfMemory;
                site_meta.appendEscaped(w, ver.name) catch return error.OutOfMemory;
                w.writeAll("</option>") catch return error.OutOfMemory;
            }
            w.writeAll("</select>") catch return error.OutOfMemory;
            return String.init(html.written());
        }
    };

    /// The date this page was last committed, as `YYYY-MM-DD`.
    ///
    /// Empty when the content is not in a git repository, when the page has
    /// never been committed, or when git is not installed. Documentation
    /// trees are often built from a tarball or a shallow clone, so an empty
    /// string is the normal case in some setups and must not be treated as an
    /// error by the template.
    pub const lastUpdated = struct {
        pub const signature: Signature = .{ .ret = .String };
        pub const docs_description =
            \\Documentation mode: the date this page was last changed, as
            \\written in `YYYY-MM-DD`.
            \\
            \\Empty when the content is not in a git repository or the page
            \\has never been committed.
        ;
        pub const examples =
            \\<span class="doc__updated" :text="$page.lastUpdated()"></span>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            ctx: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 0 arguments",
            };
            if (args.len != 0) return bad_arg;

            const src = p.sourcePath(
                gpa,
                &ctx._meta.build.variants[ctx.site._meta.variant_id],
            ) catch return error.OutOfMemory;
            defer gpa.free(src);
            const dates = ctx._meta.build.docs_git_dates;
            const vid = ctx.site._meta.variant_id;
            if (vid >= dates.len) return String.init("");
            const date = dates[vid].get(src) orelse return String.init("");

            // Formatting the date here rather than in the template is not a
            // shortcut: the template language has no date formatter and no way
            // to do arithmetic on a number.
            return String.init(try docs.GitDates.formatDay(gpa, date));
        }
    };

    pub const toc = struct {
        pub const signature: Signature = .{ .ret = .String };
        pub const docs_description =
            \\Renders the table of content.
        ;
        pub const examples =
            \\<div :html="$page.toc()"></div>
        ;
        pub fn call(
            p: *const Page,
            gpa: Allocator,
            _: *const context.Root,
            args: []const Value,
        ) context.CallError!Value {
            const bad_arg: Value = .{
                .err = "expected 0 arguments",
            };
            if (args.len != 0) return bad_arg;

            var aw: Writer.Allocating = .init(gpa);
            const w = &aw.writer;

            const ast = p._parse.ast;
            render.htmlToc(ast, w) catch return error.OutOfMemory;

            return String.init(aw.written());
        }
    };
};

pub const ContentSection = struct {
    id: []const u8,
    data: supermd.Directive.Data = .empty,
    _node: supermd.Node,
    _page: *const Page,

    pub const Dot = true;
    pub const docs_description =
        \\A content section from a page.
    ;
    pub const Fields = struct {
        pub const id =
            \\The id of the current section.
        ;
        pub const data =
            \\A Ziggy Map that contains data key-value pairs set in SuperMD
        ;
    };
    pub const Builtins = struct {
        pub const heading = struct {
            pub const signature: Signature = .{ .ret = .String };
            pub const docs_description =
                \\If the section starts with a heading element,
                \\this function returns the heading as simple text.           
            ;
            pub const examples =
                \\<div :html="$loop.it.heading()"></div>
            ;
            pub fn call(
                cs: ContentSection,
                gpa: Allocator,
                _: *const context.Root,
                args: []const Value,
            ) context.CallError!Value {
                const bad_arg: Value = .{
                    .err = "expected 0 arguments",
                };
                if (args.len != 0) return bad_arg;

                const err = Value.errFmt(gpa, "section '{s}' has no heading", .{
                    cs.id,
                });

                if (cs._node.nodeType() != .HEADING) {
                    return err;
                }

                const text = try cs._node.renderPlaintext();

                return String.init(text);
            }
        };
        pub const @"heading?" = struct {
            pub const signature: Signature = .{ .ret = .{ .Opt = .String } };
            pub const docs_description =
                \\If the section starts with a heading element,
                \\this function returns the heading as simple text.           
            ;
            pub const examples =
                \\<div :html="$loop.it.heading()"></div>
            ;
            pub fn call(
                cs: ContentSection,
                gpa: Allocator,
                _: *const context.Root,
                args: []const Value,
            ) context.CallError!Value {
                const bad_arg: Value = .{
                    .err = "expected 0 arguments",
                };
                if (args.len != 0) return bad_arg;

                if (cs._node.nodeType() != .HEADING) {
                    return Optional.Null;
                }

                const text = try cs._node.renderPlaintext();

                return Optional.init(gpa, String.init(text));
            }
        };
        pub const html = struct {
            pub const signature: Signature = .{ .ret = .String };
            pub const docs_description =
                \\Renders the section.
            ;
            pub const examples =
                \\<div :html="$loop.it.html()"></div>
            ;
            pub fn call(
                cs: ContentSection,
                gpa: Allocator,
                ctx: *const context.Root,
                args: []const Value,
            ) context.CallError!Value {
                const bad_arg: Value = .{
                    .err = "expected 0 arguments",
                };
                if (args.len != 0) return bad_arg;

                var buf: Writer.Allocating = .init(gpa);
                const w = &buf.writer;

                log.debug("rendering content section [#{s}]", .{cs.id});

                render.html(
                    gpa,
                    ctx,
                    cs._page,
                    cs._node,
                    w,
                ) catch return error.OutOfMemory;
                return String.init(buf.written());
            }
        };

        pub const htmlNoHeading = struct {
            pub const signature: Signature = .{ .ret = .String };
            pub const docs_description =
                \\Renders the section but omits the section heading if present.
            ;
            pub const examples =
                \\<div :html="$loop.it.htmlNoHeading()"></div>
            ;
            pub fn call(
                cs: ContentSection,
                gpa: Allocator,
                ctx: *const context.Root,
                args: []const Value,
            ) context.CallError!Value {
                const bad_arg: Value = .{
                    .err = "expected 0 arguments",
                };
                if (args.len != 0) return bad_arg;

                var buf: Writer.Allocating = .init(gpa);
                const w = &buf.writer;
                log.debug("rendering content section [#{s}]", .{cs.id});

                const node = switch (cs._node.nodeType()) {
                    .HEADING => cs._node.nextSibling() orelse {
                        return String.init("");
                    },
                    else => cs._node,
                };

                render.html(
                    gpa,
                    ctx,
                    cs._page,
                    node,
                    w,
                ) catch return error.OutOfMemory;

                return String.init(buf.written());
            }
        };
    };
};

/// The page `step` places away from `page` in reading order.
///
/// The spine is the root page, then every sidebar entry that links to a
/// page, in the order the sidebar was built. That is directory order with
/// numeric prefixes and `order` already applied, which is the order a reader
/// meets the chapters. A page that is not on the spine (hidden, or not part
/// of this variant) has no neighbor.
fn chapterNeighbor(
    gpa: Allocator,
    v: *const Variant,
    page: *const Page,
    step: isize,
) Allocator.Error!?*const Page {
    var spine: std.ArrayList(*const Page) = .empty;
    defer spine.deinit(gpa);

    const cover = &v.pages.items[v.root_index];
    if (cover._parse.active) try spine.append(gpa, cover);

    for (v.sidebar) |item| {
        const chapter = item.page orelse continue;
        if (chapter == cover) continue;
        if (!chapter._parse.active) continue;
        try spine.append(gpa, chapter);
    }

    const at = std.mem.indexOfScalar(*const Page, spine.items, page) orelse return null;
    const dest = @as(isize, @intCast(at)) + step;
    if (dest < 0 or dest >= @as(isize, @intCast(spine.items.len))) return null;
    return spine.items[@intCast(dest)];
}
