//! Stages a worktree of untrusted files, like `git add --all`, without starting processes.
//!
//! Messages are written with libc instead of `std.Io`, so that the binary contains no code that
//! can start a process.

const std = @import("std");
const c = @import("c");
const Allocator = std.mem.Allocator;
const linux = std.os.linux;

pub const panic = std.debug.simple_panic;
pub const std_options: std.Options = .{
    .enable_segfault_handler = false,
    .signal_stack_size = null,
    .unexpected_error_tracing = false,
};
pub const std_options_debug_threaded_io: ?*std.Io.Threaded = null;
pub const std_options_debug_io: std.Io = .failing;

const usage = "usage: git-add-all-safe [--include-nested-repos] [--remove-gitlinks]\n";

const Options = struct {
    include_nested_repos: bool = false,
    remove_gitlinks: bool = false,
};

/// The reason has already been printed.
const Error = error{ Failed, OutOfMemory };

pub fn main(init: std.process.Init.Minimal) u8 {
    var options: Options = .{};
    var args = init.args.iterate();
    _ = args.skip();
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--include-nested-repos")) {
            options.include_nested_repos = true;
        } else if (std.mem.eql(u8, arg, "--remove-gitlinks")) {
            options.remove_gitlinks = true;
        } else {
            writeStderr(usage);
            return 2;
        }
    }

    if (c.git_libgit2_init() < 0) {
        writeStderr("git-add-all-safe: cannot initialize libgit2\n");
        return 1;
    }
    defer _ = c.git_libgit2_shutdown();

    stage(std.heap.c_allocator, options) catch |err| {
        if (err == error.OutOfMemory) writeStderr("git-add-all-safe: out of memory\n");
        return 1;
    };
    return 0;
}

fn stage(gpa: Allocator, options: Options) Error!void {
    var repo: ?*c.git_repository = null;
    try check(c.git_repository_open_ext(&repo, ".", 0, null), "open repository");
    defer c.git_repository_free(repo);

    const workdir = c.git_repository_workdir(repo) orelse {
        writeStderr("git-add-all-safe: bare repository\n");
        return error.Failed;
    };

    var index_new: ?*c.git_index = null;
    try check(c.git_repository_index(&index_new, repo), "open index");
    defer c.git_index_free(index_new);

    var index_old: ?*c.git_index = null;
    const index_path = c.git_index_path(index_new) orelse {
        writeStderr("git-add-all-safe: the repository has no index file\n");
        return error.Failed;
    };
    try check(c.git_index_open(&index_old, index_path), "read index");
    defer c.git_index_free(index_old);

    var odb: ?*c.git_odb = null;
    try check(c.git_repository_odb(&odb, repo), "open object database");
    defer c.git_odb_free(odb);

    var config: ?*c.git_config = null;
    try check(c.git_repository_config(&config, repo), "open config");
    defer c.git_config_free(config);

    var filemode: c_int = 1;
    const found = c.git_config_get_bool(&filemode, config, "core.filemode");
    if (found != c.GIT_ENOTFOUND) try check(found, "read core.filemode");

    try check(c.git_index_clear(index_new), "clear index");

    const root = c.open(workdir, c.O_RDONLY | c.O_DIRECTORY | c.O_NOFOLLOW | c.O_CLOEXEC);
    if (root < 0) return failErrno("open worktree");

    var scanner: Scanner = .{
        .gpa = gpa,
        .options = options,
        .repo = repo.?,
        .index_new = index_new.?,
        .index_old = index_old.?,
        .odb = odb.?,
        .filemode = filemode != 0,
    };
    try scanner.scanDirectory(root, "", true);

    // Only now is the index on disk replaced, so a failure above leaves it as it was
    try check(c.git_index_write(index_new), "write index");
}

const Scanner = struct {
    gpa: Allocator,
    options: Options,
    repo: *c.git_repository,
    index_new: *c.git_index,
    index_old: *c.git_index,
    odb: *c.git_odb,
    filemode: bool,

    /// Takes ownership of `fd`.  `prefix` is empty for the worktree root and otherwise ends
    /// with a slash.  Unless `add_new` is true, only files that are already tracked are staged.
    fn scanDirectory(self: *Scanner, fd: c_int, prefix: []const u8, add_new: bool) Error!void {
        const dir = c.fdopendir(fd) orelse {
            const err = failErrnoPath("open directory", prefix);
            _ = c.close(fd);
            return err;
        };
        defer _ = c.closedir(dir);

        const add_here = add_new and try self.checkIgnoreFile(fd, prefix);

        while (true) {
            std.c._errno().* = 0;
            const item = c.readdir(dir) orelse {
                if (std.c._errno().* != 0) return failErrnoPath("read directory", prefix);
                return;
            };
            const name = std.mem.sliceTo(@as([*:0]const u8, @ptrCast(&item.*.d_name)), 0);
            if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..") or
                std.ascii.eqlIgnoreCase(name, ".git")) continue;

            const path = try std.mem.concatWithSentinel(self.gpa, u8, &.{ prefix, name }, 0);
            defer self.gpa.free(path);
            const name_z: [*:0]const u8 = path[prefix.len..].ptr;

            const st = switch (lstat(fd, name_z)) {
                .found => |st| st,
                .failed => |err| return failPath("stat", path, err),
            };

            switch (st.mode & linux.S.IFMT) {
                linux.S.IFDIR => try self.visitDirectory(fd, name_z, path, add_here),
                linux.S.IFREG, linux.S.IFLNK => try self.visitFile(fd, name_z, path, &st, add_here),
                // Git cannot store sockets, FIFOs or devices
                else => {},
            }
        }
    }

    /// libgit2 opens `.gitignore` files itself, which blocks forever on a FIFO and follows
    /// symlinks.  Returns false if the one in this directory must not be opened, in which case
    /// nothing below this directory may be passed to `git_ignore_path_is_ignored`.
    fn checkIgnoreFile(self: *Scanner, fd: c_int, prefix: []const u8) Error!bool {
        const st = switch (lstat(fd, ".gitignore")) {
            .found => |st| st,
            .failed => |err| if (err == .NOENT) return true else return failPath("stat .gitignore in", prefix, err),
        };
        if (st.mode & linux.S.IFMT == linux.S.IFREG) return true;

        const path = try std.mem.concat(self.gpa, u8, &.{ prefix, ".gitignore" });
        defer self.gpa.free(path);
        try self.warn(path, "not a regular file; new files in its directory are not staged");
        return false;
    }

    fn visitDirectory(
        self: *Scanner,
        parent: c_int,
        name: [*:0]const u8,
        path: [:0]const u8,
        add_new: bool,
    ) Error!void {
        if (self.oldEntry(path)) |old| {
            if (old.mode == c.GIT_FILEMODE_COMMIT and !self.options.remove_gitlinks) {
                try self.keepEntry(old, path);
                try self.warn(path, "keeping a gitlink; later git commands may run commands configured inside it");
                return;
            }
        }

        const fd = c.openat(parent, name, c.O_RDONLY | c.O_DIRECTORY | c.O_NOFOLLOW | c.O_CLOEXEC);
        if (fd < 0) return failErrnoPath("open directory", path);
        var owned = true;
        defer if (owned) {
            _ = c.close(fd);
        };

        const child = try std.mem.concatWithSentinel(self.gpa, u8, &.{ path, "/" }, 0);
        defer self.gpa.free(child);

        const nested = switch (lstat(fd, ".git")) {
            .found => true,
            .failed => |err| if (err == .NOENT) false else return failPath("look for .git in", path, err),
        };

        var add_child = add_new and !try self.isIgnored(child);
        if (add_child and nested and !self.options.include_nested_repos) {
            add_child = false;
            try self.warn(path, "nested Git repository; its new files are not staged");
        }
        if (!add_child and !self.hasTracked(child)) return;

        owned = false;
        try self.scanDirectory(fd, child, add_child);
    }

    fn visitFile(
        self: *Scanner,
        dir: c_int,
        name: [*:0]const u8,
        path: [:0]const u8,
        st: *const linux.Statx,
        add_new: bool,
    ) Error!void {
        const old = self.oldEntry(path);
        // Ignore rules do not apply to tracked files
        if (old == null and (!add_new or try self.isIgnored(path))) return;

        var entry = std.mem.zeroes(c.git_index_entry);
        entry.path = path.ptr;

        if (st.mode & linux.S.IFMT == linux.S.IFLNK) {
            try self.writeSymlink(&entry, dir, name, path, st);
        } else {
            try self.writeFile(&entry, dir, name, path, st, old);
        }
        try check(c.git_index_add(self.index_new, &entry), path);
    }

    fn writeSymlink(
        self: *Scanner,
        entry: *c.git_index_entry,
        dir: c_int,
        name: [*:0]const u8,
        path: [:0]const u8,
        st: *const linux.Statx,
    ) Error!void {
        var size: usize = 256;
        while (true) : (size *= 2) {
            const target = try self.gpa.alloc(u8, size);
            defer self.gpa.free(target);
            const len = c.readlinkat(dir, name, target.ptr, target.len);
            if (len < 0) return failErrnoPath("read symlink", path);
            if (len == size) continue;
            try check(c.git_odb_write(&entry.id, self.odb, target.ptr, @intCast(len), c.GIT_OBJECT_BLOB), path);
            break;
        }
        setStat(entry, st);
        entry.mode = c.GIT_FILEMODE_LINK;
    }

    fn writeFile(
        self: *Scanner,
        entry: *c.git_index_entry,
        dir: c_int,
        name: [*:0]const u8,
        path: [:0]const u8,
        before: *const linux.Statx,
        old: ?c.git_index_entry,
    ) Error!void {
        const fd = c.openat(dir, name, c.O_RDONLY | c.O_NOFOLLOW | c.O_NONBLOCK | c.O_CLOEXEC);
        if (fd < 0) return failErrnoPath("open", path);
        defer _ = c.close(fd);

        const st = switch (fstat(fd)) {
            .found => |st| st,
            .failed => |err| return failPath("stat", path, err),
        };
        if (st.mode & linux.S.IFMT != linux.S.IFREG or device(&st) != device(before) or st.ino != before.ino) {
            return failMessage(path, "file was replaced while being staged");
        }

        var stream: ?*c.git_odb_stream = null;
        try check(c.git_odb_open_wstream(&stream, self.odb, @intCast(st.size), c.GIT_OBJECT_BLOB), path);
        defer c.git_odb_stream_free(stream);

        var buffer: [64 * 1024]u8 = undefined;
        while (true) {
            const len = c.read(fd, &buffer, buffer.len);
            if (len < 0) return failErrnoPath("read", path);
            if (len == 0) break;
            try check(c.git_odb_stream_write(stream, &buffer, @intCast(len)), path);
        }
        // Fails if the size is no longer what it was when we opened the stream
        try check(c.git_odb_stream_finalize_write(&entry.id, stream), path);

        // The stat data is from before reading, so that Git rereads a file modified meanwhile
        setStat(entry, &st);
        entry.mode = if (st.mode & 0o111 != 0) c.GIT_FILEMODE_BLOB_EXECUTABLE else c.GIT_FILEMODE_BLOB;
        if (!self.filemode) {
            entry.mode = c.GIT_FILEMODE_BLOB;
            if (old) |o| {
                if (o.mode == c.GIT_FILEMODE_BLOB_EXECUTABLE) entry.mode = o.mode;
            }
        }
    }

    /// The entry for a tracked path.  For a conflicted path, "ours" is preferred.
    fn oldEntry(self: *Scanner, path: [:0]const u8) ?c.git_index_entry {
        for ([_]c_int{ 0, 2, 3, 1 }) |stage_number| {
            const entry = c.git_index_get_bypath(self.index_old, path.ptr, stage_number);
            if (entry != null) return entry.*;
        }
        return null;
    }

    /// Whether any tracked path is below `directory`, which ends with a slash.
    fn hasTracked(self: *Scanner, directory: [:0]const u8) bool {
        return c.git_index_find_prefix(null, self.index_old, directory.ptr) == 0;
    }

    fn keepEntry(self: *Scanner, old: c.git_index_entry, path: [:0]const u8) Error!void {
        var entry = old;
        entry.path = path.ptr;
        entry.flags &= ~@as(@TypeOf(entry.flags), c.GIT_INDEX_ENTRY_STAGEMASK);
        try check(c.git_index_add(self.index_new, &entry), path);
    }

    /// `path` ends with a slash if it is a directory.
    fn isIgnored(self: *Scanner, path: [:0]const u8) Error!bool {
        var ignored: c_int = 0;
        try check(c.git_ignore_path_is_ignored(&ignored, self.repo, path.ptr), path);
        return ignored != 0;
    }

    fn warn(self: *Scanner, path: []const u8, message: []const u8) Error!void {
        const quoted = try escape(self.gpa, path);
        defer self.gpa.free(quoted);
        for ([_][]const u8{ "git-add-all-safe: warning: \"", quoted, "\": ", message, "\n" }) |part| {
            writeStderr(part);
        }
    }
};

const Stat = union(enum) { found: linux.Statx, failed: linux.E };

/// `statx` is used because `struct stat` of musl cannot be translated to Zig.
fn statAt(fd: c_int, name: [*:0]const u8, flags: u32) Stat {
    var st: linux.Statx = undefined;
    const result = linux.statx(fd, name, flags, linux.STATX.BASIC_STATS, &st);
    return switch (linux.errno(result)) {
        .SUCCESS => .{ .found = st },
        else => |err| .{ .failed = err },
    };
}

fn lstat(dir: c_int, name: [*:0]const u8) Stat {
    return statAt(dir, name, linux.AT.SYMLINK_NOFOLLOW);
}

fn fstat(fd: c_int) Stat {
    return statAt(fd, "", linux.AT.EMPTY_PATH);
}

/// The device number in the layout of `st_dev`.
fn device(st: *const linux.Statx) u64 {
    const major: u64 = st.dev_major;
    const minor: u64 = st.dev_minor;
    return (minor & 0xff) | ((major & 0xfff) << 8) | ((minor & ~@as(u64, 0xff)) << 12) |
        ((major & ~@as(u64, 0xfff)) << 32);
}

fn setStat(entry: *c.git_index_entry, st: *const linux.Statx) void {
    // The index stores only the low 32 bits of each of these
    entry.ctime.seconds = @truncate(st.ctime.sec);
    entry.ctime.nanoseconds = @intCast(st.ctime.nsec);
    entry.mtime.seconds = @truncate(st.mtime.sec);
    entry.mtime.nanoseconds = @intCast(st.mtime.nsec);
    entry.dev = @truncate(device(st));
    entry.ino = @truncate(st.ino);
    entry.uid = st.uid;
    entry.gid = st.gid;
    entry.file_size = @truncate(st.size);
}

/// Makes a string that a file name cannot use to forge log lines or control a terminal.
fn escape(gpa: Allocator, text: []const u8) Allocator.Error![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (text) |byte| {
        if (byte >= ' ' and byte < 0x7f and byte != '"' and byte != '\\') {
            try out.append(gpa, byte);
        } else {
            const hex = "0123456789abcdef";
            try out.appendSlice(gpa, &.{ '\\', 'x', hex[byte >> 4], hex[byte & 15] });
        }
    }
    return out.toOwnedSlice(gpa);
}

fn writeStderr(text: []const u8) void {
    var rest = text;
    while (rest.len > 0) {
        const len = c.write(2, rest.ptr, rest.len);
        // There is nowhere to report a failure to write an error message
        if (len <= 0) return;
        rest = rest[@intCast(len)..];
    }
}

/// Prints `git-add-all-safe: <context>: <message>`.  Both parts can contain file names.
fn failMessage(context: []const u8, message: []const u8) Error {
    const gpa = std.heap.c_allocator;
    const quoted_context = try escape(gpa, context);
    defer gpa.free(quoted_context);
    const quoted_message = try escape(gpa, message);
    defer gpa.free(quoted_message);
    for ([_][]const u8{ "git-add-all-safe: ", quoted_context, ": ", quoted_message, "\n" }) |part| {
        writeStderr(part);
    }
    return error.Failed;
}

fn failErrno(context: []const u8) Error {
    return failMessage(context, std.mem.span(c.strerror(std.c._errno().*)));
}

fn failErrnoPath(action: []const u8, path: []const u8) Error {
    return failPath(action, path, @fromBackingInt(@intCast(std.c._errno().*)));
}

fn failPath(action: []const u8, path: []const u8, err: linux.E) Error {
    const message = std.mem.span(c.strerror(@intCast(@backingInt(err))));
    const gpa = std.heap.c_allocator;
    const context = try std.mem.concat(gpa, u8, &.{ action, " ", path });
    defer gpa.free(context);
    return failMessage(context, message);
}

fn check(code: c_int, context: []const u8) Error!void {
    if (code >= 0) return;
    const err = c.git_error_last();
    return failMessage(context, if (err != null) std.mem.span(err.*.message) else "unknown error");
}
