//! Compares the tool with `git add --all` on random worktrees without nested repositories.

const std = @import("std");
const testing = std.testing;
const Fixture = @import("harness.zig").Fixture;

const names = [_][]const u8{ "a", "b", "c.txt", "d.log", "build", "a b", "[x]" };

// Fixed targets, so that there are no loops, for which Git keeps stale entries.  "/" is a directory.
const targets = [_][]const u8{ "missing", ".gitignore", "/" };

const rules = [_][]const u8{
    "*.log",  "!d.log",  "!*.log",   "build/", "/a",       "c.txt",      "b/c.txt",
    "**/b/a", "a b",     "\\[x\\]",  "*",      "!*/",      "!*.txt",     "a/**",
    "/build", "!/build", "d.[lm]og", "?",      "!build/a", "build/**/b",
};

fn randomPath(f: *Fixture, random: std.Random) ![]const u8 {
    var path: []const u8 = names[random.uintLessThan(usize, names.len)];
    for (0..random.uintLessThan(usize, 3)) |_| {
        path = try f.fmt("{s}/{s}", .{ path, names[random.uintLessThan(usize, names.len)] });
    }
    return path;
}

/// Creates, replaces or deletes a few paths and ignore files.
fn mutate(f: *Fixture, random: std.Random) !void {
    for (0..12) |_| {
        const path = try randomPath(f, random);
        // Nothing to do if a parent of the path is a file or a symlink
        var parent = std.fs.path.dirname(path);
        const blocked = while (parent) |p| : (parent = std.fs.path.dirname(p)) {
            const stat = f.tmp.dir.statFile(testing.io, try f.fmt("work/{s}", .{p}), .{ .follow_symlinks = false }) catch continue;
            if (stat.kind != .directory) break true;
        } else false;
        if (blocked) continue;

        try f.remove(path);
        switch (random.uintLessThan(u8, 8)) {
            0 => {},
            1 => try f.symlink(targets[random.uintLessThan(usize, targets.len)], if (std.fs.path.dirname(path)) |p| blk: {
                try f.mkdir(p);
                break :blk path;
            } else path),
            2 => {
                try f.write(path, "#!/bin/sh\n");
                try f.chmod("+x", path);
            },
            else => try f.write(path, try f.fmt("{d}\n", .{random.int(u32)})),
        }
    }
    for (0..3) |_| {
        const dir: ?[]const u8 = if (random.boolean()) null else names[random.uintLessThan(usize, names.len)];
        var content: []const u8 = "";
        for (0..random.uintLessThan(usize, 4)) |_| {
            content = try f.fmt("{s}{s}\n", .{ content, rules[random.uintLessThan(usize, rules.len)] });
        }
        if (dir) |name| {
            // Only where the directory already exists
            const stat = f.tmp.dir.statFile(testing.io, try f.fmt("work/{s}", .{name}), .{ .follow_symlinks = false }) catch continue;
            if (stat.kind == .directory) try f.write(try f.fmt("{s}/.gitignore", .{name}), content);
        } else try f.write(".gitignore", content);
    }
}

fn compare(seed: u64) !void {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var prng: std.Random.DefaultPrng = .init(seed);
    const random = prng.random();

    try mutate(&f, random);
    _ = try f.git(&.{ "add", "--all" });
    _ = try f.git(&.{ "commit", "-q", "--allow-empty", "-m", "test" });
    try mutate(&f, random);

    _ = try f.git(&.{ "add", "--all" });
    const expected = try f.entries();
    _ = try f.git(&.{ "read-tree", "HEAD" });
    try f.stageQuietly();

    try testing.expectEqualStrings(expected, try f.entries());
}

test "matches git add --all on random worktrees" {
    var failures: usize = 0;
    for (0..200) |seed| {
        compare(seed) catch |err| {
            std.debug.print("seed {d}: {t}\n", .{ seed, err });
            failures += 1;
        };
    }
    try testing.expectEqual(0, failures);
}
