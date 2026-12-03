//! Shared path helpers for CLI commands that absolutize output before any
//! `chdir`, so `public/` stays next to where the user typed the command.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub fn absoluteJoin(gpa: Allocator, base: []const u8, rel: []const u8) error{OutOfMemory}![]const u8 {
    if (std.fs.path.isAbsolute(rel)) return rel;
    return std.fs.path.resolve(gpa, &.{ base, rel });
}

pub fn absoluteOutput(gpa: Allocator, cwd: []const u8, output: ?[]const u8) error{OutOfMemory}![]const u8 {
    return absoluteJoin(gpa, cwd, output orelse "public");
}

test "absoluteJoin keeps absolute paths" {
    const gpa = std.testing.allocator;
    const abs = try absoluteJoin(gpa, "/tmp/proj", "/tmp/out");
    try std.testing.expectEqualStrings("/tmp/out", abs);
}

test "absoluteJoin resolves relative against the project" {
    const gpa = std.testing.allocator;
    const joined = try absoluteJoin(gpa, "/tmp/proj", "public");
    defer gpa.free(joined);
    try std.testing.expect(std.mem.endsWith(u8, joined, "/tmp/proj/public") or std.mem.eql(u8, joined, "/tmp/proj/public"));
}

test "absoluteOutput defaults to public" {
    const gpa = std.testing.allocator;
    const out = try absoluteOutput(gpa, "/work", null);
    defer gpa.free(out);
    try std.testing.expect(std.mem.endsWith(u8, out, "public"));
}
