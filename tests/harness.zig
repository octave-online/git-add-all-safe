//! A temporary repository in which to run Git and the tool under test.

const std = @import("std");
const options = @import("options");
const testing = std.testing;
const io = testing.io;
const Dir = std.Io.Dir;

pub const Result = std.process.RunResult;

pub const Fixture = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    /// Absolute path of the temporary directory.  The worktree is in "work" below it.
    root: []const u8,
    exe: []const u8,
    env: std.process.Environ.Map,

    pub fn init(self: *Fixture) !void {
        try self.initEmpty();
        errdefer self.deinit();
        try self.tmp.dir.createDirPath(io, "work");
        _ = try self.git(&.{ "init", "-q", "-b", "main" });
    }

    /// Like `init`, but without a repository.
    pub fn initEmpty(self: *Fixture) !void {
        self.arena_state = .init(testing.allocator);
        errdefer self.arena_state.deinit();
        const gpa = self.arena();

        self.tmp = testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        self.root = try self.tmp.dir.realPathFileAlloc(io, ".", gpa);
        self.exe = try Dir.cwd().realPathFileAlloc(io, options.exe, gpa);

        self.env = .init(gpa);
        const parent = try testing.environ.createMap(gpa);
        try self.env.put("PATH", parent.get("PATH").?);
        try self.env.put("HOME", try self.abs("home"));
        try self.env.put("XDG_CONFIG_HOME", try self.abs("home/.config"));
        try self.env.put("GIT_CONFIG_NOSYSTEM", "1");
        try self.env.put("LC_ALL", "C");
        for ([_][]const u8{ "GIT_AUTHOR", "GIT_COMMITTER" }) |who| {
            try self.env.put(try self.fmt("{s}_NAME", .{who}), "test");
            try self.env.put(try self.fmt("{s}_EMAIL", .{who}), "test@example.invalid");
        }
        // The temporary directory is inside this project: don't let a repository above it be found
        try self.tmp.dir.writeFile(io, .{ .sub_path = ".git", .data = "gitdir: /nonexistent\n" });
        try self.tmp.dir.createDirPath(io, "home");
        try self.tmp.dir.createDirPath(io, "markers");
    }

    pub fn deinit(self: *Fixture) void {
        self.tmp.cleanup();
        self.arena_state.deinit();
    }

    pub fn arena(self: *Fixture) std.mem.Allocator {
        return self.arena_state.allocator();
    }

    pub fn fmt(self: *Fixture, comptime format: []const u8, args: anytype) ![]const u8 {
        return std.fmt.allocPrint(self.arena(), format, args);
    }

    pub fn abs(self: *Fixture, path: []const u8) ![]const u8 {
        return self.fmt("{s}/{s}", .{ self.root, path });
    }

    // Processes.  A hang is reported as error.Timeout.

    pub fn run(self: *Fixture, cwd: []const u8, argv: []const []const u8) !Result {
        return std.process.run(self.arena(), io, .{
            .argv = argv,
            .cwd = .{ .path = try self.abs(cwd) },
            .environ_map = &self.env,
            .timeout = .{ .duration = .{ .raw = .fromSeconds(30), .clock = .awake } },
        });
    }

    pub fn succeed(self: *Fixture, cwd: []const u8, argv: []const []const u8) ![]const u8 {
        const result = try self.run(cwd, argv);
        if (!result.term.success()) {
            std.debug.print("{f} failed: {s}\n{s}{s}\n", .{
                std.json.fmt(argv, .{}), result.stderr, result.stdout, cwd,
            });
            return error.CommandFailed;
        }
        return result.stdout;
    }

    /// Runs Git in the given directory, relative to the temporary directory.
    pub fn gitIn(self: *Fixture, cwd: []const u8, args: []const []const u8) ![]const u8 {
        return self.succeed(cwd, try std.mem.concat(self.arena(), []const u8, &.{ &.{"git"}, args }));
    }

    pub fn git(self: *Fixture, args: []const []const u8) ![]const u8 {
        return self.gitIn("work", args);
    }

    pub fn toolIn(self: *Fixture, cwd: []const u8, args: []const []const u8) !Result {
        return self.run(cwd, try std.mem.concat(self.arena(), []const u8, &.{ &.{self.exe}, args }));
    }

    pub fn tool(self: *Fixture, args: []const []const u8) !Result {
        return self.toolIn("work", args);
    }

    /// Runs the tool, expects success, and returns the warnings.
    pub fn stage(self: *Fixture, args: []const []const u8) ![]const u8 {
        const result = try self.tool(args);
        if (!result.term.success()) {
            std.debug.print("tool failed: {s}\n", .{result.stderr});
            return error.ToolFailed;
        }
        try testing.expectEqualStrings("", result.stdout);
        return result.stderr;
    }

    pub fn stageQuietly(self: *Fixture) !void {
        try testing.expectEqualStrings("", try self.stage(&.{}));
    }

    /// Commits like a server does, without `--allow-empty`: when there is nothing to commit, Git
    /// prints the status, which is one of the ways it looks into nested repositories.
    pub fn commit(self: *Fixture) !void {
        const result = try self.run("work", &.{ "git", "commit", "-m", "test" });
        if (result.term.success()) return;
        for ([_][]const u8{ "nothing to commit", "nothing added to commit", "no changes added to commit" }) |message| {
            if (std.mem.find(u8, result.stdout, message) != null) return;
        }
        std.debug.print("git commit failed: {s}{s}\n", .{ result.stdout, result.stderr });
        return error.CommandFailed;
    }

    // Files.  Paths are relative to the worktree.

    fn inWork(self: *Fixture, path: []const u8) ![]const u8 {
        return self.fmt("work/{s}", .{path});
    }

    pub fn write(self: *Fixture, path: []const u8, data: []const u8) !void {
        const full = try self.inWork(path);
        if (std.fs.path.dirname(full)) |parent| try self.tmp.dir.createDirPath(io, parent);
        try self.tmp.dir.writeFile(io, .{ .sub_path = full, .data = data });
    }

    pub fn mkdir(self: *Fixture, path: []const u8) !void {
        try self.tmp.dir.createDirPath(io, try self.inWork(path));
    }

    pub fn remove(self: *Fixture, path: []const u8) !void {
        try self.tmp.dir.deleteTree(io, try self.inWork(path));
    }

    pub fn symlink(self: *Fixture, target: []const u8, path: []const u8) !void {
        try self.tmp.dir.symLink(io, target, try self.inWork(path), .{});
    }

    pub fn fifo(self: *Fixture, path: []const u8) !void {
        _ = try self.succeed("work", &.{ "mkfifo", "--", path });
    }

    pub fn chmod(self: *Fixture, mode: []const u8, path: []const u8) !void {
        _ = try self.succeed("work", &.{ "chmod", mode, "--", path });
    }

    // Index

    /// The tracked paths, each followed by a newline.
    pub fn files(self: *Fixture) ![]const u8 {
        const output = try self.gitIn("work", &.{ "ls-files", "-z" });
        const lines = try self.arena().dupe(u8, output);
        std.mem.replaceScalar(u8, lines, 0, '\n');
        return lines;
    }

    pub fn expectFiles(self: *Fixture, expected: []const u8) !void {
        try testing.expectEqualStrings(expected, try self.files());
    }

    /// Modes, object IDs and paths of everything in the index.
    pub fn entries(self: *Fixture) ![]const u8 {
        return self.git(&.{ "ls-files", "--stage", "-z" });
    }

    pub fn expectContent(self: *Fixture, path: []const u8, expected: []const u8) !void {
        try testing.expectEqualStrings(expected, try self.git(&.{ "show", try self.fmt(":{s}", .{path}) }));
    }

    // Attacks

    /// A shell command that records that it ran.
    pub fn payload(self: *Fixture, name: []const u8) ![]const u8 {
        return self.fmt("touch '{s}/markers/{s}'", .{ self.root, name });
    }

    /// Creates a repository at `path` with one committed file, "file".
    pub fn nestedRepo(self: *Fixture, path: []const u8) !void {
        try self.write(try self.fmt("{s}/file", .{path}), "x\n");
        const dir = try self.inWork(path);
        _ = try self.gitIn(dir, &.{ "init", "-q" });
        _ = try self.gitIn(dir, &.{ "add", "file" });
        _ = try self.gitIn(dir, &.{ "commit", "-q", "-m", "nested" });
    }

    /// Configures the repository at `path` to run commands whenever Git looks at it.
    pub fn plantAttack(self: *Fixture, path: []const u8) !void {
        const dir = try self.inWork(path);
        const fsmonitor = try self.fmt("{s}; false", .{try self.payload("fsmonitor")});
        const filter = try self.fmt("{s}; cat", .{try self.payload("filter")});
        _ = try self.gitIn(dir, &.{ "config", "core.fsmonitor", fsmonitor });
        _ = try self.gitIn(dir, &.{ "config", "filter.m.clean", filter });
        try self.write(try self.fmt("{s}/.git/info/attributes", .{path}), "* filter=m\n");
        const hook = try self.fmt("#!/bin/sh\n{s}\n", .{try self.payload("hook")});
        for ([_][]const u8{ "post-index-change", "pre-commit", "post-commit", "post-merge" }) |name| {
            const hook_path = try self.fmt("{s}/.git/hooks/{s}", .{ path, name });
            try self.write(hook_path, hook);
            try self.chmod("+x", hook_path);
        }
    }

    /// The names of the payloads that have run, in no particular order.
    pub fn markers(self: *Fixture) !usize {
        var dir = try self.tmp.dir.openDir(io, "markers", .{ .iterate = true });
        defer dir.close(io);
        var iterator = dir.iterate();
        var count: usize = 0;
        while (try iterator.next(io)) |_| count += 1;
        return count;
    }

    pub fn expectNoMarkers(self: *Fixture) !void {
        try testing.expectEqual(0, try self.markers());
    }

    /// What a server does around the tool: commit, merge changes from elsewhere while there are
    /// local changes, and commit again.  `args` are passed to the tool.
    pub fn commitAndMerge(self: *Fixture, args: []const []const u8) !void {
        try self.write("local", "local\n");
        _ = try self.stage(args);
        try self.commit();
        // Once more, with nothing to commit
        try self.commit();

        // A commit on another branch, made without touching the worktree or the index
        try self.tmp.dir.writeFile(io, .{ .sub_path = "side-content", .data = "side\n" });
        const blob = std.mem.trim(u8, try self.git(&.{ "hash-object", "-w", "../side-content" }), "\n");
        try self.env.put("GIT_INDEX_FILE", try self.abs("side-index"));
        _ = try self.git(&.{ "read-tree", "HEAD" });
        _ = try self.git(&.{ "update-index", "--add", "--cacheinfo", try self.fmt("100644,{s},side", .{blob}) });
        const tree = std.mem.trim(u8, try self.git(&.{"write-tree"}), "\n");
        _ = self.env.swapRemove("GIT_INDEX_FILE");
        const commit_id = std.mem.trim(u8, try self.git(&.{ "commit-tree", "-p", "HEAD", "-m", "side", tree }), "\n");

        try self.write("local", "changed locally\n");
        _ = try self.git(&.{ "merge", "-q", "--no-commit", "--no-ff", commit_id });
        try self.write("side", "side\n");
        _ = try self.stage(args);
        try self.commit();
        // Once more, with nothing to commit
        try self.commit();
        _ = try self.git(&.{"status"});
    }
};
