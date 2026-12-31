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

This tool uses libgit2 to scan the entire worktree, write raw blobs, and rebuild
the index. It skips any directory containing a `.git` file or directory, never
enters `.git` metadata, and removes existing gitlinks. It does not invoke Git
or apply attributes, filters, hooks, or fsmonitor. Git ignore rules are used for
untracked files; tracked files are still staged even if ignored. It stages
additions, changes, deletions, symlinks, executable bits, and file/directory
replacements. The index is written only after the scan succeeds.

## Build and use

Requires a POSIX system, a C compiler, `make`, `pkg-config`, and libgit2
development headers (for example, `libgit2-dev` on Debian/Ubuntu).

```sh
make
cd /path/to/trusted/repository
/path/to/git-add-all-safe/git-add-all-safe
```

Run `make test` from this project directory; tests also require Git and Bash.

## Important differences and boundaries

- This is not a complete replacement for Git's index features. It rebuilds the
  index and does not preserve conflict stages, intent-to-add, skip-worktree,
  assume-unchanged, or other index flags. Existing gitlinks are **removed**;
  nested repositories are skipped entirely.
- Blob contents are staged exactly as they appear on disk. In particular,
  `.gitattributes` filters, Git LFS, `working-tree-encoding`, and line-ending
  conversions are not applied.
- Run from the intended, trusted parent repository, not from inside an
  untrusted nested repository. The parent repository's configuration and
  object database are assumed trusted. Support for repository/index formats
  depends on the installed libgit2; unsupported formats fail.
- The worktree and index must not be modified concurrently while this runs.
  Stopping concurrent writers is necessary for a consistent snapshot and to
  prevent index updates from being overwritten. Filesystem access errors
  abort the operation; already-written, unreferenced blobs may remain.
- The tool deliberately never follows worktree symlinks and does not stage
  special files such as sockets or FIFOs. Later Git operations are outside this
  tool's security boundary and must be secured separately.
