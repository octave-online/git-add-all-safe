# git-add-all-safe

## Motivation

This tool exists for one purpose: to prevent arbitrary code execution when staging files in an untrusted git repository.

`git add` runs arbitrary user code in several different ways, including `core.fsmonitor` and `filter.<name>.clean` in submodules. There is no config option that fully prevents arbitrary code execution.

## Goals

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

## AI-generated README content follows: REWRITE THIS BEFORE FIRST RELEASE

Stage a worktree containing untrusted files without running Git commands,
filters, hooks, fsmonitor programs, or other child processes.

`git add --all` can record a nested repository as a gitlink. On later runs,
Git may inspect that submodule using a child Git process, which can read the
nested repository's configuration and execute attacker-controlled commands.
Disabling a few Git configuration options is not a reliable isolation boundary.

This tool uses [libgit2](https://libgit2.org/) to scan the entire worktree,
write raw blobs, and rebuild the index. It stages additions, changes,
deletions, symlinks, executable bits, and file/directory replacements. The
index is written only after the whole scan succeeds.

## Usage

```
git-add-all-safe [--include-nested-repos] [--remove-gitlinks]
```

Run it inside the trusted repository, in place of `git add --all`. It takes no
paths: it always stages the whole worktree.

A nested repository is a directory below the worktree root that contains a
`.git` file or directory. By default its new files are not staged. Files in it
that are already tracked stay tracked, including changes and deletions.

- `--include-nested-repos` also stages the new files of nested repositories, as
  plain files. `.git` itself is never staged.
- `--remove-gitlinks` removes gitlinks (submodules) from the index. Without it,
  they are kept as they are.

**If you run `git commit`, `git merge` or `git status` afterwards on untrusted
files, use `--remove-gitlinks`.** For a gitlink, those commands look into the
nested repository and can run the commands configured there.

Warnings are written to standard error and do not change the exit code, which
is 0 on success, 1 on failure, and 2 for wrong arguments.

## Installing

Each [release](https://github.com/octave-online/git-add-all-safe/releases) has
statically linked Linux binaries for x86_64 and aarch64 and a `SHA256SUMS`
file. With the [GitHub CLI](https://cli.github.com/):

```sh
gh release download v0.1.0 --repo octave-online/git-add-all-safe \
    --pattern "*-$(uname -m)-linux.tar.gz" --pattern SHA256SUMS
sha256sum --check --ignore-missing SHA256SUMS
tar xzf git-add-all-safe-*.tar.gz
```

## Differences from `git add --all`

- Nested repositories and gitlinks are handled as described above. Gitlinks are
  never added or updated.
- Blob contents are staged exactly as they appear on disk. `.gitattributes`
  filters, Git LFS, `working-tree-encoding`, and line-ending conversions are
  not applied.
- The index is rebuilt. Intent-to-add, skip-worktree, assume-unchanged and
  other index flags are not preserved. Merge conflicts are resolved with the
  file in the worktree.
- A `.gitignore` that is not a regular file (for example a FIFO, a symlink or a
  directory) is not opened. New files in its directory and below are not
  staged, and a warning is printed.
- Ignore rules are matched by libgit2, which ignores some files that Git does
  not. These files are **silently left out**:
  - a `!` rule without wildcards that overrides a rule from another file, such
    as `!keep.log` in a subdirectory when the root `.gitignore` has `*.log`;
  - a symlink to a directory that matches a rule for directories, such as
    `link/`.

## Boundaries

- The parent repository's configuration, ignore files outside the worktree, and
  object database are trusted. Run from the intended parent repository, not
  from inside an untrusted nested repository.
- The worktree and index should not be modified while this runs. A program that
  replaces a `.gitignore` with a FIFO at just the wrong moment can make the
  tool hang, leaving the index unchanged. **Callers should set a time limit.**
- Filesystem errors abort the operation; unreferenced blobs may remain.
- The tool does not read through symlinks, and does not stage special files such as
  sockets or FIFOs. Later Git operations are outside its security boundary.

## Building

Requires [Zig](https://ziglang.org/) 0.17.1. libgit2 is downloaded and compiled
as part of the build, without HTTPS or SSH support.

```sh
zig build -Doptimize=ReleaseSafe
```

The result is a statically linked Linux binary,
`zig-out/bin/git-add-all-safe`. To build for another architecture, add for
example `-Dtarget=x86_64-linux-musl`.

`zig build test` also requires `git`, `strace`, `mkfifo` and `nm`.

## Releasing

1. Set `.version` in `build.zig.zon` and merge it.
2. Push a tag `vX.Y.Z` with that version, or `vX.Y.Z-rc.N` for a pre-release.

The release workflow builds the binaries, tests those exact files on x86_64 and
aarch64, and publishes them. It runs on pull requests too, without publishing.
