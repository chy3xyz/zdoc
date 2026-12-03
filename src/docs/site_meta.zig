//! Optional chrome for a documentation site.
//!
//! `site.yaml` lives in the theme directory (`.zdoc-theme/site.yaml` next to
//! the content). It is not required: a tree with no such file builds exactly
//! as before. The keys it does understand are the ones authors otherwise have
//! to fork a layout to change.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

pub const LocaleLink = struct {
    name: []const u8,
    /// URL prefix of that locale, such as `/` or `/en/`.
    prefix: []const u8,
};

pub const VersionLink = struct {
    name: []const u8,
    /// URL prefix of that version, such as `/` or `/docs/v0/`.
    prefix: []const u8,
};

pub const Chrome = struct {
    /// File name of an image in the theme directory, shown beside the title.
    logo: []const u8 = "",
    /// Plain text for the page footer.
    footer: []const u8 = "",
    /// Link to the page source. `{path}` is replaced with the page's path
    /// relative to the content directory.
    edit_url: []const u8 = "",
    /// Site title. A `--title` flag replaces this.
    title: []const u8 = "",
    /// BCP 47 language tag. A `--lang` flag replaces this.
    lang: []const u8 = "",
    /// URL prefix, the same shape as `--url-prefix`.
    url_prefix: []const u8 = "",
    /// Public site origin for GEO (`llms.txt`, JSON-LD), such as
    /// `https://example.com`. Without it those files use site-absolute paths.
    host: []const u8 = "",
    /// One-line site summary for `llms.txt` and structured data.
    description: []const u8 = "",
    /// Vendored mermaid file or dist directory, relative to the directory
    /// `zdoc` is run from. A `--mermaid` flag replaces this.
    mermaid: []const u8 = "",
    locales: []const LocaleLink = &.{},
    /// Other published versions of this site. Each build is separate; these
    /// are links, not a second render of the current tree.
    versions: []const VersionLink = &.{},
};

pub const Parsed = struct {
    chrome: Chrome = .{},
    /// Set when the file could be read but not understood. Static, or
    /// allocated with the same allocator as the chrome strings.
    err: ?[]const u8 = null,
};

pub fn parse(gpa: Allocator, src: []const u8) error{OutOfMemory}!Parsed {
    var p: Partial = .{ .gpa = gpa };
    const OpenList = enum { none, locales, versions };
    var open: OpenList = .none;

    var it = std.mem.splitScalar(u8, src, '\n');
    while (it.next()) |raw_line| {
        const line = std.mem.trimEnd(u8, raw_line, "\r");
        if (isIgnorable(line)) continue;

        const indent = leadingSpaces(line);
        const text = std.mem.trim(u8, line, " ");
        if (indent == 0) {
            if (try finishItem(LocaleLink, "locale", gpa, &p.locales, &p.locale_item)) |err| return p.fail(err);
            if (try finishItem(VersionLink, "version", gpa, &p.versions, &p.version_item)) |err| return p.fail(err);
            open = .none;
            const key, const value = splitField(text) orelse return p.fail("site.yaml: expected 'key: value'");
            if (std.mem.eql(u8, key, "locales")) {
                if (value.len != 0) return p.fail("site.yaml: 'locales' is a list, not a scalar");
                open = .locales;
                continue;
            }
            if (std.mem.eql(u8, key, "versions")) {
                if (value.len != 0) return p.fail("site.yaml: 'versions' is a list, not a scalar");
                open = .versions;
                continue;
            }
            const stored = try unquote(gpa, value);
            if (stored.len == 0) {
                gpa.free(stored);
                return p.fail("site.yaml: a value is empty");
            }
            if (std.mem.eql(u8, key, "logo")) {
                if (!validLogo(stored)) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'logo' must be a file name in the theme directory");
                }
                if (p.logo != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'logo' is repeated");
                }
                p.logo = stored;
            } else if (std.mem.eql(u8, key, "footer")) {
                if (p.footer != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'footer' is repeated");
                }
                p.footer = stored;
            } else if (std.mem.eql(u8, key, "edit_url")) {
                if (p.edit_url != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'edit_url' is repeated");
                }
                p.edit_url = stored;
            } else if (std.mem.eql(u8, key, "title")) {
                if (p.title != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'title' is repeated");
                }
                p.title = stored;
            } else if (std.mem.eql(u8, key, "lang")) {
                if (p.lang != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'lang' is repeated");
                }
                p.lang = stored;
            } else if (std.mem.eql(u8, key, "url_prefix")) {
                if (p.url_prefix != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'url_prefix' is repeated");
                }
                p.url_prefix = stored;
            } else if (std.mem.eql(u8, key, "host")) {
                if (p.host != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'host' is repeated");
                }
                if (!validHost(stored)) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'host' must be an http(s) origin without a path");
                }
                p.host = stored;
            } else if (std.mem.eql(u8, key, "description")) {
                if (p.description != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'description' is repeated");
                }
                p.description = stored;
            } else if (std.mem.eql(u8, key, "mermaid")) {
                if (p.mermaid != null) {
                    gpa.free(stored);
                    return p.fail("site.yaml: 'mermaid' is repeated");
                }
                p.mermaid = stored;
            } else {
                gpa.free(stored);
                return p.fail(try std.fmt.allocPrint(gpa, "site.yaml: unknown key '{s}'", .{key}));
            }
            continue;
        }

        switch (open) {
            .none => return p.fail("site.yaml: indented line is not under 'locales' or 'versions'"),
            .locales => {
                if (try takeListLine(LocaleLink, "locale", gpa, &p.locales, &p.locale_item, text)) |err| {
                    return p.fail(err);
                }
            },
            .versions => {
                if (try takeListLine(VersionLink, "version", gpa, &p.versions, &p.version_item, text)) |err| {
                    return p.fail(err);
                }
            },
        }
    }

    if (try finishItem(LocaleLink, "locale", gpa, &p.locales, &p.locale_item)) |err| return p.fail(err);
    if (try finishItem(VersionLink, "version", gpa, &p.versions, &p.version_item)) |err| return p.fail(err);

    const locales = try p.locales.toOwnedSlice(gpa);
    errdefer {
        for (locales) |l| {
            gpa.free(l.name);
            gpa.free(l.prefix);
        }
        gpa.free(locales);
    }
    const versions = try p.versions.toOwnedSlice(gpa);
    // Ownership of scalars moves into the returned chrome; clear so discard
    // is not needed on the success path.
    const chrome: Chrome = .{
        .logo = p.logo orelse "",
        .footer = p.footer orelse "",
        .edit_url = p.edit_url orelse "",
        .title = p.title orelse "",
        .lang = p.lang orelse "",
        .url_prefix = p.url_prefix orelse "",
        .host = p.host orelse "",
        .description = p.description orelse "",
        .mermaid = p.mermaid orelse "",
        .locales = locales,
        .versions = versions,
    };
    p.logo = null;
    p.footer = null;
    p.edit_url = null;
    p.title = null;
    p.lang = null;
    p.url_prefix = null;
    p.host = null;
    p.description = null;
    p.mermaid = null;
    p.locales = .empty;
    p.versions = .empty;
    return .{ .chrome = chrome };
}

const Partial = struct {
    gpa: Allocator,
    logo: ?[]const u8 = null,
    footer: ?[]const u8 = null,
    edit_url: ?[]const u8 = null,
    title: ?[]const u8 = null,
    lang: ?[]const u8 = null,
    url_prefix: ?[]const u8 = null,
    host: ?[]const u8 = null,
    description: ?[]const u8 = null,
    mermaid: ?[]const u8 = null,
    locales: std.ArrayListUnmanaged(LocaleLink) = .empty,
    versions: std.ArrayListUnmanaged(VersionLink) = .empty,
    locale_item: ?LocaleLink = null,
    version_item: ?VersionLink = null,

    fn fail(self: *Partial, msg: []const u8) Parsed {
        self.discard();
        return .{ .err = msg };
    }

    fn discard(self: *Partial) void {
        const gpa = self.gpa;
        if (self.logo) |s| gpa.free(s);
        if (self.footer) |s| gpa.free(s);
        if (self.edit_url) |s| gpa.free(s);
        if (self.title) |s| gpa.free(s);
        if (self.lang) |s| gpa.free(s);
        if (self.url_prefix) |s| gpa.free(s);
        if (self.host) |s| gpa.free(s);
        if (self.description) |s| gpa.free(s);
        if (self.mermaid) |s| gpa.free(s);
        if (self.locale_item) |l| freeLinkFields(gpa, l);
        if (self.version_item) |v| freeLinkFields(gpa, v);
        for (self.locales.items) |l| freeLinkFields(gpa, l);
        for (self.versions.items) |v| freeLinkFields(gpa, v);
        self.locales.deinit(gpa);
        self.versions.deinit(gpa);
        self.* = .{ .gpa = gpa };
    }
};

fn freeLinkFields(gpa: Allocator, link: anytype) void {
    if (link.name.len != 0) gpa.free(link.name);
    if (link.prefix.len != 0) gpa.free(link.prefix);
}

/// `https://example.com` with no path/query/fragment/userinfo.
/// Trailing slash is fine.
fn validHost(value: []const u8) bool {
    const u = std.Uri.parse(value) catch return false;
    if (!(std.mem.eql(u8, u.scheme, "http") or std.mem.eql(u8, u.scheme, "https"))) return false;
    if (u.host == null) return false;
    if (u.user != null or u.password != null) return false;
    if (u.query != null) return false;
    if (u.fragment != null) return false;
    if (!u.path.isEmpty()) {
        switch (u.path) {
            .raw => |p| if (!(p.len == 0 or std.mem.eql(u8, p, "/"))) return false,
            .percent_encoded => |p| if (!(p.len == 0 or std.mem.eql(u8, p, "/"))) return false,
        }
    }
    return true;
}

/// Strip a trailing slash so `host` + `/docs/` joins cleanly.
pub fn trimHost(host: []const u8) []const u8 {
    return std.mem.trimEnd(u8, host, "/");
}

fn finishItem(
    comptime T: type,
    comptime kind: []const u8,
    gpa: Allocator,
    list: *std.ArrayListUnmanaged(T),
    item: *?T,
) error{OutOfMemory}!?[]const u8 {
    const current = item.* orelse return null;
    item.* = null;
    if (current.name.len == 0) {
        freeLinkFields(gpa, current);
        return "site.yaml: a " ++ kind ++ " is missing 'name'";
    }
    if (current.prefix.len == 0) {
        freeLinkFields(gpa, current);
        return "site.yaml: a " ++ kind ++ " is missing 'prefix'";
    }
    try list.append(gpa, current);
    return null;
}

fn takeListLine(
    comptime T: type,
    comptime kind: []const u8,
    gpa: Allocator,
    list: *std.ArrayListUnmanaged(T),
    item: *?T,
    text: []const u8,
) error{OutOfMemory}!?[]const u8 {
    if (std.mem.startsWith(u8, text, "- ")) {
        if (try finishItem(T, kind, gpa, list, item)) |err| return err;
        item.* = .{ .name = "", .prefix = "" };
        const rest = std.mem.trim(u8, text["- ".len..], " ");
        if (rest.len == 0) return null;
        return assignLinkField(kind, gpa, &item.*.?, rest);
    }
    if (item.* == null) return "site.yaml: " ++ kind ++ " field is not under a list item";
    return assignLinkField(kind, gpa, &item.*.?, text);
}

fn assignLinkField(comptime kind: []const u8, gpa: Allocator, item: anytype, text: []const u8) error{OutOfMemory}!?[]const u8 {
    const key, const value = splitField(text) orelse return "site.yaml: expected 'key: value' in a " ++ kind;
    const stored = try unquote(gpa, value);
    if (stored.len == 0) {
        gpa.free(stored);
        return "site.yaml: a " ++ kind ++ " value is empty";
    }
    if (std.mem.eql(u8, key, "name")) {
        if (item.name.len != 0) {
            gpa.free(stored);
            return "site.yaml: a " ++ kind ++ " repeats 'name'";
        }
        item.name = stored;
    } else if (std.mem.eql(u8, key, "prefix")) {
        if (item.prefix.len != 0) {
            gpa.free(stored);
            return "site.yaml: a " ++ kind ++ " repeats 'prefix'";
        }
        item.prefix = stored;
    } else {
        gpa.free(stored);
        return try std.fmt.allocPrint(gpa, "site.yaml: unknown " ++ kind ++ " key '{s}'", .{key});
    }
    return null;
}

fn splitField(text: []const u8) ?struct { []const u8, []const u8 } {
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse return null;
    const key = std.mem.trim(u8, text[0..colon], " ");
    const value = std.mem.trim(u8, text[colon + 1 ..], " ");
    if (key.len == 0) return null;
    return .{ key, value };
}

fn unquote(gpa: Allocator, value: []const u8) error{OutOfMemory}![]const u8 {
    if (value.len >= 2) {
        const q = value[0];
        if ((q == '"' or q == '\'') and value[value.len - 1] == q) {
            return gpa.dupe(u8, value[1 .. value.len - 1]);
        }
    }
    return gpa.dupe(u8, value);
}

fn validLogo(name: []const u8) bool {
    if (name.len == 0 or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return false;
    if (std.mem.indexOfAny(u8, name, "/\\") != null) return false;
    return true;
}

fn isIgnorable(line: []const u8) bool {
    const text = std.mem.trim(u8, line, " \t");
    return text.len == 0 or text[0] == '#';
}

fn leadingSpaces(line: []const u8) usize {
    var n: usize = 0;
    while (n < line.len and line[n] == ' ') : (n += 1) {}
    return n;
}

pub fn trimSlash(s: []const u8) []const u8 {
    var out = s;
    while (out.len > 0 and out[0] == '/') out = out[1..];
    while (out.len > 0 and out[out.len - 1] == '/') out = out[0 .. out.len - 1];
    return out;
}

pub fn prefixEqual(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, trimSlash(a), trimSlash(b));
}

/// `{path}` in `template` becomes the page's content-relative source path.
pub fn applyEditTemplate(gpa: Allocator, template: []const u8, path: []const u8) error{OutOfMemory}![]u8 {
    const needle = "{path}";
    var out: std.ArrayListUnmanaged(u8) = .empty;
    var rest = template;
    while (std.mem.indexOf(u8, rest, needle)) |at| {
        try out.appendSlice(gpa, rest[0..at]);
        try out.appendSlice(gpa, path);
        rest = rest[at + needle.len ..];
    }
    try out.appendSlice(gpa, rest);
    return out.toOwnedSlice(gpa);
}

pub fn writeLocaleHref(w: *Writer, prefix: []const u8, page_rel: []const u8) Writer.Error!void {
    try w.writeByte('/');
    const p = trimSlash(prefix);
    if (p.len != 0) {
        try w.writeAll(p);
        try w.writeByte('/');
    }
    const rel = std.mem.trim(u8, page_rel, "/");
    if (rel.len != 0) {
        try w.writeAll(rel);
        try w.writeByte('/');
    }
}

pub fn appendEscaped(w: *Writer, text: []const u8) Writer.Error!void {
    for (text) |c| switch (c) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        else => try w.writeByte(c),
    };
}

const testing = std.testing;

test "site.yaml reads logo, footer, edit url and locales" {
    const parsed = try parse(testing.allocator,
        \\# chrome
        \\logo: logo.svg
        \\footer: "© 2026"
        \\edit_url: https://github.com/org/repo/blob/main/docs/{path}
        \\title: Fixture Docs
        \\lang: zh-CN
        \\url_prefix: /docs/
        \\mermaid: vendor/mermaid/dist
        \\locales:
        \\  - name: 中文
        \\    prefix: /
        \\  - name: English
        \\    prefix: /en/
    );
    defer {
        testing.allocator.free(parsed.chrome.logo);
        testing.allocator.free(parsed.chrome.footer);
        testing.allocator.free(parsed.chrome.edit_url);
        testing.allocator.free(parsed.chrome.title);
        testing.allocator.free(parsed.chrome.lang);
        testing.allocator.free(parsed.chrome.url_prefix);
        testing.allocator.free(parsed.chrome.mermaid);
        for (parsed.chrome.locales) |l| {
            testing.allocator.free(l.name);
            testing.allocator.free(l.prefix);
        }
        testing.allocator.free(parsed.chrome.locales);
    }
    try testing.expect(parsed.err == null);
    try testing.expectEqualStrings("logo.svg", parsed.chrome.logo);
    try testing.expectEqualStrings("© 2026", parsed.chrome.footer);
    try testing.expectEqualStrings("https://github.com/org/repo/blob/main/docs/{path}", parsed.chrome.edit_url);
    try testing.expectEqual(@as(usize, 2), parsed.chrome.locales.len);
    try testing.expectEqualStrings("中文", parsed.chrome.locales[0].name);
    try testing.expectEqualStrings("/", parsed.chrome.locales[0].prefix);
    try testing.expectEqualStrings("/en/", parsed.chrome.locales[1].prefix);
    try testing.expectEqualStrings("Fixture Docs", parsed.chrome.title);
    try testing.expectEqualStrings("zh-CN", parsed.chrome.lang);
    try testing.expectEqualStrings("/docs/", parsed.chrome.url_prefix);
    try testing.expectEqualStrings("vendor/mermaid/dist", parsed.chrome.mermaid);
}

test "site.yaml reads versions and locales in either order" {
    const versions_first =
        \\logo: logo.svg
        \\footer: "© 2026"
        \\edit_url: https://github.com/org/repo/blob/main/docs/{path}
        \\title: Fixture Docs
        \\lang: zh-CN
        \\url_prefix: /docs/
        \\mermaid: vendor/mermaid/dist
        \\versions:
        \\  - name: v1
        \\    prefix: /docs/
        \\  - name: v0
        \\    prefix: /docs/v0/
        \\locales:
        \\  - name: 中文
        \\    prefix: /
        \\  - name: English
        \\    prefix: /en/
    ;
    const locales_first =
        \\logo: logo.svg
        \\footer: "© 2026"
        \\edit_url: https://github.com/org/repo/blob/main/docs/{path}
        \\title: Fixture Docs
        \\lang: zh-CN
        \\url_prefix: /docs/
        \\mermaid: vendor/mermaid/dist
        \\locales:
        \\  - name: 中文
        \\    prefix: /
        \\  - name: English
        \\    prefix: /en/
        \\versions:
        \\  - name: v1
        \\    prefix: /docs/
        \\  - name: v0
        \\    prefix: /docs/v0/
    ;
    for ([_][]const u8{ versions_first, locales_first }) |src| {
        const parsed = try parse(testing.allocator, src);
        defer {
            testing.allocator.free(parsed.chrome.logo);
            testing.allocator.free(parsed.chrome.footer);
            testing.allocator.free(parsed.chrome.edit_url);
            testing.allocator.free(parsed.chrome.title);
            testing.allocator.free(parsed.chrome.lang);
            testing.allocator.free(parsed.chrome.url_prefix);
            testing.allocator.free(parsed.chrome.mermaid);
            for (parsed.chrome.locales) |l| {
                testing.allocator.free(l.name);
                testing.allocator.free(l.prefix);
            }
            testing.allocator.free(parsed.chrome.locales);
            for (parsed.chrome.versions) |v| {
                testing.allocator.free(v.name);
                testing.allocator.free(v.prefix);
            }
            testing.allocator.free(parsed.chrome.versions);
        }
        try testing.expect(parsed.err == null);
        try testing.expectEqual(@as(usize, 2), parsed.chrome.versions.len);
        try testing.expectEqualStrings("v1", parsed.chrome.versions[0].name);
        try testing.expectEqualStrings("/docs/", parsed.chrome.versions[0].prefix);
        try testing.expectEqualStrings("v0", parsed.chrome.versions[1].name);
        try testing.expectEqualStrings("/docs/v0/", parsed.chrome.versions[1].prefix);
        try testing.expectEqual(@as(usize, 2), parsed.chrome.locales.len);
        try testing.expectEqualStrings("中文", parsed.chrome.locales[0].name);
        try testing.expectEqualStrings("/", parsed.chrome.locales[0].prefix);
        try testing.expectEqualStrings("English", parsed.chrome.locales[1].name);
        try testing.expectEqualStrings("/en/", parsed.chrome.locales[1].prefix);
    }
}

test "site.yaml reads host and description" {
    const parsed = try parse(testing.allocator,
        \\host: https://docs.example.com/
        \\description: "Fixture blurb"
    );
    defer {
        testing.allocator.free(parsed.chrome.host);
        testing.allocator.free(parsed.chrome.description);
    }
    try testing.expect(parsed.err == null);
    try testing.expectEqualStrings("https://docs.example.com/", parsed.chrome.host);
    try testing.expectEqualStrings("Fixture blurb", parsed.chrome.description);
    try testing.expectEqualStrings("https://docs.example.com", trimHost(parsed.chrome.host));
}

test "site.yaml rejects a host with a path" {
    const parsed = try parse(testing.allocator, "host: https://example.com/docs\n");
    try testing.expectEqualStrings(
        "site.yaml: 'host' must be an http(s) origin without a path",
        parsed.err.?,
    );
}

test "site.yaml rejects a host with userinfo" {
    const parsed = try parse(testing.allocator, "host: https://user:pass@example.com\n");
    try testing.expectEqualStrings(
        "site.yaml: 'host' must be an http(s) origin without a path",
        parsed.err.?,
    );
}

test "site.yaml error path frees prior scalars" {
    const parsed = try parse(testing.allocator,
        \\title: Keep
        \\host: https://bad.example.com/path
    );
    try testing.expect(parsed.err != null);
}

test "site.yaml rejects a scalar versions value" {
    const parsed = try parse(testing.allocator, "versions: foo\n");
    try testing.expectEqualStrings("site.yaml: 'versions' is a list, not a scalar", parsed.err.?);
}

test "site.yaml rejects a logo path" {
    const parsed = try parse(testing.allocator, "logo: ../logo.svg\n");
    try testing.expect(parsed.err != null);
}

test "edit template substitutes the page path" {
    const href = try applyEditTemplate(
        testing.allocator,
        "https://github.com/org/repo/blob/main/docs/{path}",
        "guide/intro.md",
    );
    defer testing.allocator.free(href);
    try testing.expectEqualStrings(
        "https://github.com/org/repo/blob/main/docs/guide/intro.md",
        href,
    );
}

test "locale href joins the prefix and the page" {
    var guide: Writer.Allocating = .init(testing.allocator);
    defer guide.deinit();
    try writeLocaleHref(&guide.writer, "/en/", "guide/");
    try testing.expectEqualStrings("/en/guide/", guide.written());

    var index: Writer.Allocating = .init(testing.allocator);
    defer index.deinit();
    try writeLocaleHref(&index.writer, "/", "");
    try testing.expectEqualStrings("/", index.written());
    try testing.expect(prefixEqual("en", "/en/"));
}
