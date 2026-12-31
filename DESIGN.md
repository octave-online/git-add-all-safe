# Design

Why `git-add-all-safe` is built the way it is, and what a change must not break.
For how to use it, see the [README](README.md).

## Goals

This section describes the "north star" guiding the project, not necesarily what is actually implemented.

Requirements:

- Airtight against arbitrary code execution, assuming all content in the repo is untrusted
- Obey `.gitignore` rules (at least as well as libgit2 does)

Nice-to-haves:

- Drop-in replacement for `git add --all`
- Avoid walking symlinks
- Obey `.gitattributes` rules

Non-Goals:

- Complete feature parity with `git add`
- Support for submodules

## Problem

A server runs Git on files that its users control. A user can put a Git
repository among them, with settings that name commands to run. `git add --all`
records that repository as a gitlink, and later Git commands start Git inside
it, which runs those commands.

Turning settings off is not enough: a file filter can have any name, and a
`.gitmodules` file written by the user can turn submodule checks back on.

## Threat model

| Trusted | Untrusted |
|---|---|
| The git directory: config, `info/exclude`, index, objects | Everything in the worktree, including file names |
| Ignore files outside the worktree, such as `core.excludesFile` | `.git` directories and files below the worktree root |
| Arguments and environment from the caller | `.gitignore`, `.gitattributes`, `.gitmodules` |

The goal is that staging untrusted files runs nothing, and that the index it
leaves behind does not lead a later `git commit` or `git merge` to run anything.
The second part needs `--remove-gitlinks`.

Out of scope: a program that changes the worktree while the tool runs (it can
make the tool hang), and Git commands other than staging, which the caller has
to secure.

## Invariants

The tests cover these. Keep it that way.

1. **No processes.** Nothing in the tool or in libgit2 as we build it starts
   one. With `-fsys=libgit2`, this depends on how the OS built it.
2. **Nothing inside a nested `.git` is read.** The tool only checks whether
   `.git` exists, and never stages it.
3. **No gitlink is ever created or updated.** One that exists is kept unread or
   removed.
4. **Tracked files stay tracked,** even inside a nested repository or an ignored
   directory. A user running `git init` must not delete their saved files.
5. **libgit2 is only asked about a path when every `.gitignore` above it is a
   regular file or absent.** It opens them itself, which blocks on a FIFO and
   follows symlinks.
6. **All or nothing.** The index is written last, so a failure leaves it as it
   was. Objects already written stay, unreferenced.
7. **File names cannot forge output.** Messages escape anything that is not
   printable ASCII.

## How it works

`src/main.zig` is the whole tool. It keeps a copy of the old index, empties the
index, and walks the worktree once.

Each directory is scanned with an `add_new` flag. An ignored directory, a nested
repository and a `.gitignore` that is not a regular file all turn it off in the
same way: only tracked files are staged below, and directories without any are
not entered. A new reason to skip files should use this flag too.

Files are opened relative to their directory without following symlinks, and
regular files are checked again after opening. Contents are written to the
object database as they are, with no filters. File times and sizes go into the index so that Git does
not see unchanged files as modified.

By default the binary is linked statically with musl, and libgit2 is compiled as
part of the build, without HTTPS or SSH support. With `-fsys=libgit2`, the OS's
libgit2 is linked dynamically and the archive is not downloaded.

## Decisions

| Decision | Reason | Rejected |
|---|---|---|
| Use libgit2 for objects, the index and ignore rules | Reads Git's formats without running Git | A script around Git commands: every command is another way into a nested repository |
| Let libgit2 match ignore rules, despite its differences from Git | Owning an ignore implementation is too much for a tool this narrow | A matcher in Zig; patching libgit2 |
| Keep gitlinks unless asked | Submodules are legitimate in a trusted worktree | Removing them by default; never removing them |
| Skip new files of nested repositories by default | `git add --all` does not save their contents either | Refusing to run, which stops the user from saving anything |
| Release a binary linked statically with musl | One file that runs on any Linux distribution | Only binaries per OS version |
| Also release binaries using each OS's libgit2 | Servers get its fixes with OS updates | Only the static binary; only the OS builds |
| Put both static binaries in one npm package | `npm ci` installs a pinned binary, the same one in development and production | Asking users to put it on `PATH`; an install script that downloads it |
| Build libgit2 from a pinned archive, without HTTPS, SSH or `process.c` | Controls what is in the binary and when it gets security fixes | A third-party Zig package of libgit2, which lagged behind |

## Things that look odd but are deliberate

- Messages are written with libc `write`, and `std_options` in `main.zig` turns
  off stack traces and signal handling. Zig's standard I/O would put
  process-spawning code in the binary.
- `statx` is called directly because Zig cannot translate musl's `struct stat`.
- The tests commit without `--allow-empty`. When there is nothing to commit,
  `git commit` prints the status, which is one way it looks into nested
  repositories.
- A test asserts that `git commit` after a kept gitlink *does* run the planted
  commands, and another that `git add --all` does. They show that the attacks in
  the other tests work.

## Testing

`zig build test` needs `git`, `strace`, `mkfifo` and `nm`. To build for another
architecture, add for example `-Dtarget=x86_64-linux-musl`.

The release workflow also tests with `-fsys=libgit2` on each OS it releases for.
That skips the test for process-starting functions, because libgit2 is not part
of the binary. To check a system library, look through `nm --dynamic --undefined-only` on it for `exec`,
`fork`, `posix_spawn`, `popen` and `system`.

## Releasing

1. Set `.version` in `build.zig.zon` and merge it.
2. Push a tag `vX.Y.Z` with that version, or `vX.Y.Z-rc.N` for a pre-release.

The release workflow builds the binaries, tests those exact files on x86_64 and
aarch64, and publishes them. It runs on pull requests and pushes to `main` too,
without publishing.

The release has the npm package as a `.tgz`, made by `npm/pack.sh` from the
tested static binaries. Publishing it to npm is a manual step: download it and
run `npm publish` on the file. A pre-release needs `--tag rc`.

Dynamic binaries are built with `-Dcpu=baseline`; without it Zig targets the CPU
of the build machine. To add or drop an OS, change the `system` matrix, the file
count in the `collect` job, and the table in the README.

## Updating libgit2

The static binaries, including those on npm, get libgit2's fixes only through a
new release, so watch for its security releases.

1. Change the URL and hash in `build.zig.zon`.
2. Compare `build/sources.zig` with the sources its CMake build selects, and
   leave out `src/util/unix/process.c`.
3. Run `zig build test`. If the test of known ignore differences fails, update
   it and the README.
4. Check that the upstream code still behaves as invariant 5 assumes.
