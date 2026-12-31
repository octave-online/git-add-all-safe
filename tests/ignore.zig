const std = @import("std");
const testing = std.testing;
const Fixture = @import("harness.zig").Fixture;

test "follows ignore rules for untracked files only" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("tracked.log", "old");
    try f.write("out/tracked", "old");
    try f.stageQuietly();

    try f.write(".gitignore", "*.log\nout/\n/anchored\n");
    try f.write("sub/.gitignore", "!*.log\nlocal\n");
    try f.write("tracked.log", "new");
    try f.write("out/tracked", "new");
    try f.write("out/untracked", "x");
    try f.write("new.log", "x");
    try f.write("sub/kept.log", "x");
    try f.write("sub/local", "x");
    try f.write("local", "x");
    try f.write("anchored", "x");
    try f.write("sub/anchored", "x");
    try f.write("excluded", "x");
    try f.write("global", "x");
    try f.write(".git/info/exclude", "excluded\n");
    try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "global-ignore", .data = "global\n" });
    _ = try f.git(&.{ "config", "core.excludesFile", try f.abs("global-ignore") });
    try f.stageQuietly();

    try f.expectFiles(".gitignore\nlocal\nout/tracked\nsub/.gitignore\nsub/anchored\nsub/kept.log\ntracked.log\n");
    try f.expectContent("tracked.log", "new");
    try f.expectContent("out/tracked", "new");
}

const Kind = enum { fifo, symlink, symlink_to_fifo, directory };

fn makeIgnoreFile(f: *Fixture, path: []const u8, kind: Kind) !void {
    switch (kind) {
        .fifo => try f.fifo(path),
        .symlink => try f.symlink("/dev/null", path),
        .symlink_to_fifo => {
            try f.fifo(".git/pipe");
            try f.symlink(try f.abs("work/.git/pipe"), path);
        },
        .directory => try f.mkdir(path),
    }
}

test "adds nothing new below a .gitignore that is not a regular file" {
    for (std.enums.values(Kind)) |kind| {
        var f: Fixture = undefined;
        try f.init();
        defer f.deinit();

        try f.write("bad/tracked", "old");
        try f.write("bad/deeper/deleted", "old");
        try f.stageQuietly();

        try f.write("bad/tracked", "new");
        try f.remove("bad/deeper/deleted");
        try f.write("bad/new", "x");
        try f.write("bad/deeper/new", "x");
        try f.write("good/new", "x");
        try makeIgnoreFile(&f, "bad/.gitignore", kind);

        const warnings = try f.stage(&.{});

        try testing.expectEqualStrings(
            "git-add-all-safe: warning: \"bad/.gitignore\": " ++
                "not a regular file; new files in its directory are not staged\n",
            warnings,
        );
        try f.expectFiles("bad/tracked\ngood/new\n");
        try f.expectContent("bad/tracked", "new");
    }
}

test "adds nothing new at all when the root .gitignore is a FIFO" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("tracked", "old");
    try f.stageQuietly();
    try f.write("tracked", "new");
    try f.write("new", "x");
    try f.write("dir/new", "x");
    try f.fifo(".gitignore");

    _ = try f.stage(&.{});
    try f.remove(".gitignore");

    try f.expectFiles("tracked\n");
    try f.expectContent("tracked", "new");
}

// Cases where libgit2 ignores a file that Git does not.  The README lists them.  If a new libgit2
// version makes this fail, update both.
test "known differences from Git's ignore rules" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    // A "!" rule without wildcards, overriding a rule from another file
    try f.write(".gitignore", "*.log\nlink/\n");
    try f.write("sub/.gitignore", "!keep.log\n");
    try f.write("sub/keep.log", "x");
    // A symlink to a directory, matched by a rule for directories only
    try f.mkdir("dir");
    try f.symlink("dir", "link");

    _ = try f.git(&.{ "add", "--all" });
    try f.expectFiles(".gitignore\nlink\nsub/.gitignore\nsub/keep.log\n");
    _ = try f.git(&.{ "read-tree", "--empty" });
    try f.stageQuietly();
    try f.expectFiles(".gitignore\nsub/.gitignore\n");
}
