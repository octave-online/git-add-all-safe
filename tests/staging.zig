const std = @import("std");
const testing = std.testing;
const Fixture = @import("harness.zig").Fixture;

test "stages additions, changes, deletions, and file and directory swaps" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("swap", "old\n");
    try f.write("to-file/child", "old\n");
    try f.write("dir/file", "old\n");
    try f.write("deleted", "old\n");
    try f.stageQuietly();
    try f.commit();

    try f.remove("swap");
    try f.write("swap/file with spaces", "new\n");
    try f.remove("to-file");
    try f.write("to-file", "replacement\n");
    try f.write("dir/file", "modified\n");
    try f.remove("deleted");
    try f.stageQuietly();

    try f.expectFiles("dir/file\nswap/file with spaces\nto-file\n");
    try f.expectContent("dir/file", "modified\n");
    try f.expectContent("to-file", "replacement\n");
}

test "stores modes, symlinks, odd names and raw contents" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write(".gitattributes", "*.txt text eol=lf\n");
    try f.write("crlf.txt", "raw\r\n");
    try f.write("empty", "");
    try f.write("line\nbreak", "x");
    try f.write("-dash", "x");
    try f.write("\u{e9}", "x");
    try f.write("executable", "#!/bin/sh\n");
    try f.chmod("+x", "executable");
    try f.write("dir/file", "x");
    try f.symlink("dir", "dir-link");
    try f.symlink("/nonexistent", "dangling");
    const long: [1000]u8 = @splat('a');
    try f.symlink(&long, "long-link");
    try f.stageQuietly();

    try f.expectFiles("-dash\n.gitattributes\ncrlf.txt\ndangling\ndir-link\ndir/file\n" ++
        "empty\nexecutable\nline\nbreak\nlong-link\n\u{e9}\n");
    try f.expectContent("crlf.txt", "raw\r\n");
    try f.expectContent("dir-link", "dir");
    try f.expectContent("long-link", &long);
    const entries = try f.entries();
    for ([_][]const u8{ "100755 ", "120000 " }) |mode| {
        try testing.expect(std.mem.find(u8, entries, mode) != null);
    }
}

test "stores file times and sizes, so that Git sees a clean worktree" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("file", "content\n");
    try f.symlink("file", "link");
    try f.stageQuietly();
    try f.commit();

    try testing.expectEqualStrings("", try f.git(&.{ "diff-files", "--name-only" }));
    const debug = try f.git(&.{ "ls-files", "--debug", "file" });
    try testing.expect(std.mem.find(u8, debug, "size: 8\t") != null);
    try testing.expect(std.mem.find(u8, debug, "mtime: 0:0") == null);
}

test "does not stage FIFOs, including over a tracked file" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("tracked", "x");
    try f.write("other", "x");
    try f.stageQuietly();
    try f.remove("tracked");
    try f.fifo("tracked");
    try f.fifo("new");
    try f.stageQuietly();

    try f.expectFiles("other\n");
}

test "a FIFO as .gitattributes does not block" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("dir/file", "x");
    try f.fifo(".gitattributes");
    try f.fifo("dir/.gitattributes");
    try f.stageQuietly();
    // Git itself would block reading these
    try f.remove(".gitattributes");
    try f.remove("dir/.gitattributes");

    try f.expectFiles("dir/file\n");
}

test "keeps the executable bit when core.filemode is false" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("executable", "x");
    try f.chmod("+x", "executable");
    try f.stageQuietly();
    _ = try f.git(&.{ "config", "core.filemode", "false" });
    try f.chmod("-x", "executable");
    try f.write("new", "x");
    try f.chmod("+x", "new");
    try f.stageQuietly();

    const entries = try f.entries();
    try testing.expect(std.mem.startsWith(u8, entries, "100755 "));
    try testing.expect(std.mem.find(u8, entries, "\x00100644 ") != null);
}

test "resolves merge conflicts with the file in the worktree" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("file", "base\n");
    try f.stageQuietly();
    try f.commit();
    _ = try f.git(&.{ "checkout", "-q", "-b", "side" });
    try f.write("file", "side\n");
    try f.stageQuietly();
    try f.commit();
    _ = try f.git(&.{ "checkout", "-q", "main" });
    try f.write("file", "main\n");
    try f.stageQuietly();
    try f.commit();
    const merge = try f.run("work", &.{ "git", "merge", "side" });
    try testing.expect(!merge.term.success());

    try f.write("file", "resolved\n");
    try f.stageQuietly();

    try testing.expectEqualStrings("", try f.git(&.{ "ls-files", "--unmerged" }));
    try f.expectContent("file", "resolved\n");
}

test "stages the whole worktree when run from a subdirectory" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("top", "x");
    try f.write("dir/file", "x");
    const result = try f.toolIn("work/dir", &.{});
    try testing.expect(result.term.success());

    try f.expectFiles("dir/file\ntop\n");
}

test "works with a separate git directory, and never stages .git" {
    var f: Fixture = undefined;
    try f.initEmpty();
    defer f.deinit();

    try f.tmp.dir.createDirPath(testing.io, "git");
    try f.tmp.dir.createDirPath(testing.io, "work");
    _ = try f.gitIn("git", &.{ "--git-dir=.", "--work-tree=../work", "init", "-q" });
    try f.write("file", "x");

    // A user can create a repository at the root of the worktree
    for ([_]bool{ true, false }) |as_directory| {
        try f.remove(".git");
        if (as_directory) {
            try f.write(".git/config", try f.fmt("[core]\n\tfsmonitor = {s}\n", .{try f.payload("root")}));
        } else {
            try f.write(".git", "gitdir: /nonexistent\n");
        }
        const result = try f.toolIn("git", &.{});
        try testing.expectEqualStrings("", result.stderr);
        try testing.expect(result.term.success());
        try testing.expectEqualStrings("file\n", try f.gitIn("git", &.{"ls-files"}));
        _ = try f.gitIn("git", &.{ "commit", "-q", "--allow-empty", "-m", "test" });
    }
    try f.expectNoMarkers();
}

test "rejects unknown arguments, and fails outside a repository or in a bare one" {
    var f: Fixture = undefined;
    try f.initEmpty();
    defer f.deinit();

    try f.tmp.dir.createDirPath(testing.io, "bare");
    _ = try f.gitIn("bare", &.{ "init", "-q", "--bare" });
    try testing.expectEqual(1, (try f.toolIn("bare", &.{})).term.exited);
    try testing.expectEqual(1, (try f.toolIn("home", &.{})).term.exited);
    for ([_][]const u8{ "--all", "path", "--help" }) |argument| {
        const result = try f.toolIn("home", &.{argument});
        try testing.expectEqual(2, result.term.exited);
        try testing.expect(std.mem.startsWith(u8, result.stderr, "usage: "));
    }
}

fn expectFailureKeepsIndex(f: *Fixture) !void {
    const index = try f.tmp.dir.readFileAlloc(testing.io, "work/.git/index", f.arena(), .unlimited);
    const result = try f.tool(&.{});
    try testing.expectEqual(1, result.term.exited);
    try testing.expect(std.mem.startsWith(u8, result.stderr, "git-add-all-safe: "));
    const after = try f.tmp.dir.readFileAlloc(testing.io, "work/.git/index", f.arena(), .unlimited);
    try testing.expectEqualSlices(u8, index, after);
}

test "leaves the index alone when it is locked, corrupt, or a file cannot be read" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("file", "old");
    try f.stageQuietly();
    try f.write("file", "new");

    try f.write(".git/index.lock", "");
    try expectFailureKeepsIndex(&f);
    try f.remove(".git/index.lock");

    // Root can read any file
    if (std.os.linux.getuid() != 0) {
        try f.write("unreadable", "x");
        try f.chmod("000", "unreadable");
        try expectFailureKeepsIndex(&f);
        try f.remove("unreadable");
    }

    try f.write(".git/index", "not an index");
    try expectFailureKeepsIndex(&f);
}
