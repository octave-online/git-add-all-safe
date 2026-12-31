const std = @import("std");
const options = @import("options");
const testing = std.testing;
const Fixture = @import("harness.zig").Fixture;

const include = "--include-nested-repos";
const remove = "--remove-gitlinks";

/// Changes a file of a nested repository, so that Git has a reason to inspect it again.
fn touchNested(f: *Fixture) !void {
    try f.write("sub/file", "y\n");
}

// Without this, the other tests could pass only because the attack does not work
test "control: git add --all runs commands configured in a nested repository" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.nestedRepo("sub");
    try f.plantAttack("sub");
    _ = try f.git(&.{ "add", "--all" });
    try touchNested(&f);
    _ = try f.git(&.{ "add", "--all" });

    try f.tmp.dir.access(testing.io, "markers/fsmonitor", .{});
    try f.tmp.dir.access(testing.io, "markers/filter", .{});
}

test "skips new files of a nested repository, with one warning" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.nestedRepo("sub");
    try f.nestedRepo("sub/inner");
    try f.write("sub/dir/another", "x");
    try f.plantAttack("sub");

    const warnings = try f.stage(&.{});
    try testing.expectEqualStrings(
        "git-add-all-safe: warning: \"sub\": nested Git repository; its new files are not staged\n",
        warnings,
    );
    try f.expectFiles("");

    try touchNested(&f);
    try f.commitAndMerge(&.{});
    try f.expectFiles("local\nside\n");
    try f.expectNoMarkers();
}

test "stages files of nested repositories as plain files when asked to, never .git" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.nestedRepo("sub");
    try f.nestedRepo("sub/inner");
    try f.write("sub/.gitignore", "ignored\n");
    try f.write("sub/ignored", "x");
    try f.plantAttack("sub");
    try f.plantAttack("sub/inner");

    try testing.expectEqualStrings("", try f.stage(&.{include}));
    try f.expectFiles("sub/.gitignore\nsub/file\nsub/inner/file\n");

    try touchNested(&f);
    try f.commitAndMerge(&.{include});
    try f.expectContent("sub/file", "y\n");
    try f.expectNoMarkers();
}

test "keeps tracked files inside a nested repository up to date, safely" {
    for ([_][]const []const u8{ &.{}, &.{include} }) |args| {
        var f: Fixture = undefined;
        try f.init();
        defer f.deinit();

        // The files are tracked before the directory becomes a repository
        try f.write("sub/file", "x\n");
        try f.write("sub/deleted", "x\n");
        try f.stageQuietly();
        try f.commit();
        try f.nestedRepo("sub");
        try f.remove("sub/deleted");
        try f.write("sub/new", "x\n");
        try f.plantAttack("sub");
        try touchNested(&f);

        _ = try f.stage(args);
        try f.expectContent("sub/file", "y\n");
        try f.expectFiles(if (args.len == 0) "sub/file\n" else "sub/file\nsub/new\n");

        try f.write("sub/file", "z\n");
        try f.commitAndMerge(args);
        try f.expectContent("sub/file", "z\n");
        try f.expectNoMarkers();
    }
}

test "does not let .gitmodules make Git look into a nested repository" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.nestedRepo("sub");
    try f.plantAttack("sub");
    try f.write(".gitmodules", "[submodule \"sub\"]\n\tpath = sub\n\turl = ./x\n\tignore = none\n");

    _ = try f.stage(&.{});
    try touchNested(&f);
    try f.commitAndMerge(&.{});
    try f.expectNoMarkers();
}

/// A repository whose index already has "sub" as a gitlink.
fn addGitlink(f: *Fixture) !void {
    try f.nestedRepo("sub");
    _ = try f.git(&.{ "add", "sub" });
    try f.commit();
    try f.plantAttack("sub");
}

test "keeps a gitlink without reading it, and warns that later Git commands can be attacked" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try addGitlink(&f);
    const before = try f.entries();

    try touchNested(&f);
    const warnings = try f.stage(&.{});

    try testing.expectEqualStrings("git-add-all-safe: warning: \"sub\": " ++
        "keeping a gitlink; later git commands may run commands configured inside it\n", warnings);
    try testing.expectEqualStrings(before, try f.entries());
    try f.expectNoMarkers();

    // This is why servers need --remove-gitlinks
    try f.commit();
    try testing.expect(try f.markers() > 0);
}

test "removes gitlinks when asked to, after which Git commands are safe" {
    for ([_][]const []const u8{ &.{remove}, &.{ remove, include } }) |args| {
        var f: Fixture = undefined;
        try f.init();
        defer f.deinit();
        try addGitlink(&f);

        try touchNested(&f);
        _ = try f.stage(args);
        try f.expectFiles(if (args.len == 1) "" else "sub/file\n");
        try f.commitAndMerge(args);
        try f.expectNoMarkers();
    }
}

test "drops or replaces a gitlink whose directory is gone" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try addGitlink(&f);

    try f.remove("sub");
    try f.stageQuietly();
    try f.expectFiles("");

    _ = try f.git(&.{ "reset", "-q" });
    try f.write("sub", "now a file");
    try f.stageQuietly();
    try f.expectContent("sub", "now a file");
}

test "keeps the gitlink of a submodule that is not checked out" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try addGitlink(&f);
    try f.remove("sub");
    try f.mkdir("sub");
    const before = try f.entries();

    _ = try f.stage(&.{});

    try testing.expectEqualStrings(before, try f.entries());
}

test "runs no filters, hooks or fsmonitor of the repository itself" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write(".gitattributes", "* filter=m\n");
    try f.write("file", "x");
    try f.plantAttack(".");
    try f.stageQuietly();

    try f.expectNoMarkers();
}

test "escapes file names in warnings" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.write("a\nb\x1b\"\\/.git/x", "x");
    const warnings = try f.stage(&.{});

    try testing.expectEqualStrings("git-add-all-safe: warning: \"a\\x0ab\\x1b\\x22\\x5c\": " ++
        "nested Git repository; its new files are not staged\n", warnings);
}

test "starts no processes" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();

    try f.nestedRepo("sub");
    try f.plantAttack("sub");
    try f.write("file", "x");
    _ = try f.succeed("work", &.{
        "strace",   "-f", "-qq",                                           "-o",
        "../trace", "-e", "trace=execve,execveat,fork,vfork,clone,clone3", f.exe,
    });

    const trace = try f.tmp.dir.readFileAlloc(testing.io, "trace", f.arena(), .unlimited);
    // The only call is strace starting the tool
    try testing.expectEqual(1, std.mem.countScalar(u8, trace, '\n'));
    try testing.expect(std.mem.find(u8, trace, "execve(") != null);
}

test "has no functions that create processes" {
    // A dynamically linked binary does not contain libgit2 and what it loads
    if (options.system_libgit2) return error.SkipZigTest;

    var f: Fixture = undefined;
    try f.initEmpty();
    defer f.deinit();

    const symbols = try f.succeed("home", &.{ "nm", "--portability", f.exe });
    // Release binaries are stripped.  The same source is checked in CI before being stripped.
    if (options.prebuilt and symbols.len == 0) return error.SkipZigTest;
    var lines = std.mem.tokenizeScalar(u8, symbols, '\n');
    var count: usize = 0;
    while (lines.next()) |line| : (count += 1) {
        const symbol = line[0 .. std.mem.findScalar(u8, line, ' ') orelse line.len];
        for ([_][]const u8{ "fork", "_Fork", "vfork", "posix_spawn", "posix_spawnp", "system", "popen" }) |banned| {
            try testing.expect(!std.mem.eql(u8, symbol, banned));
        }
    }
    try testing.expect(count > 100);
}
