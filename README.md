# git-add-all-safe

[![CI](https://github.com/octave-online/git-add-all-safe/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/octave-online/git-add-all-safe/actions/workflows/ci.yml)
[![npm](https://img.shields.io/npm/v/git-add-all-safe)](https://www.npmjs.com/package/git-add-all-safe)

## Motivation

This tool exists for one purpose: to prevent arbitrary code execution when staging files in an untrusted git repository.

`git add` runs arbitrary user code in several different ways, including `core.fsmonitor` and `filter.<name>.clean` in submodules. There is no config option that fully prevents arbitrary code execution.

## What it does

`git-add-all-safe` is a replacement for `git add --all` that never runs another
program: no Git commands, filters, hooks or fsmonitor programs. It saves new,
changed and deleted files to the index, including symlinks and executable bits.

It reads the worktree with [libgit2](https://libgit2.org/) instead of Git.

## Installing

Each [release](https://github.com/octave-online/git-add-all-safe/releases) has
two kinds of Linux binaries for x86_64 and aarch64:

- **Static** (`...-linux.tar.gz`): runs on any distribution and needs no other
  libraries. It gets libgit2 fixes only with a new release of this tool.
- **Dynamic** (`...-el9.tar.gz` and so on): uses your operating system's
  libgit2, so it gets fixes with your system updates.

| Dynamic binary | For | Install first |
|---|---|---|
| `el9`, `el10` | AlmaLinux, Rocky Linux, RHEL | `libgit2` from [EPEL](https://docs.fedoraproject.org/en-US/epel/) |
| `ubuntu-22.04` | Ubuntu 22.04 | `libgit2-1.1` |
| `ubuntu-24.04` | Ubuntu 24.04 | `libgit2-1.7` |
| `ubuntu-26.04` | Ubuntu 26.04 | `libgit2-1.9` |

The static binaries are also on npm, for Node.js programs:

```sh
npm install --save-exact git-add-all-safe
```

`getStaticBinaryPath()` returns the path of the binary for this machine:

```js
const { execFile } = require("child_process");
const { getStaticBinaryPath } = require("git-add-all-safe");

execFile(getStaticBinaryPath(), ["--remove-gitlinks"], { cwd: repository, timeout: 30000 }, callback);
```

To download the static binary with the [GitHub CLI](https://cli.github.com/):

```sh
gh release download v0.1.2 --repo octave-online/git-add-all-safe \
    --pattern "*-$(uname -m)-linux.tar.gz" --pattern SHA256SUMS
sha256sum --check --ignore-missing SHA256SUMS
tar xzf git-add-all-safe-*.tar.gz
```

For a dynamic binary, change the pattern, for example to
`"*-$(uname -m)-el9.tar.gz"`.

## Usage

Inside your repository, run this in place of `git add --all`:

```sh
git-add-all-safe --remove-gitlinks
git commit -m "Save files"
```

It always stages the whole worktree, so it takes no file names.

| Option | Effect |
|---|---|
| `--remove-gitlinks` | Remove gitlinks (submodules) from the index. Without it, they are kept as they are. |
| `--include-nested-repos` | Also stage the new files of nested repositories. |

**Use `--remove-gitlinks` if you run other Git commands afterwards**, unless you
trust every submodule. For a gitlink, `git commit`, `git merge` and
`git status` look into the nested repository and can run the commands configured
there.

### Nested repositories

A nested repository is a directory below the top of your repository that has its
own `.git`. Its new files are skipped, with a warning:

```
git-add-all-safe: warning: "sub": nested Git repository; its new files are not staged
```

Files in it that are already tracked stay tracked, and their changes and
deletions are staged. With `--include-nested-repos`, its new files are staged as
ordinary files. Nothing inside `.git` is ever staged.

### Exit codes

| Code | Meaning |
|---|---|
| 0 | Success. There may be warnings on standard error. |
| 1 | Failure. The index is unchanged. |
| 2 | Wrong arguments. |

## Differences from `git add --all`

- Submodules are not supported: gitlinks are never added or updated.
- `.gitattributes` is not applied. Files are staged exactly as they are on disk,
  with no filters, Git LFS, encoding or line-ending conversion.
- Intent-to-add, skip-worktree, assume-unchanged and other index flags are lost.
  Merge conflicts are resolved with the file in the worktree.
- A `.gitignore` that is not a regular file, such as a symlink, is not read. New
  files in its directory and below are skipped, with a warning.
- Some files are ignored that Git would stage, **without a warning**:
  - files matched by a `!` rule without wildcards that overrides a rule from
    another file, such as `!keep.log` in a subdirectory when the top
    `.gitignore` has `*.log`;
  - symlinks to directories that match a directory rule, such as `link/`.
- Special files, such as sockets and FIFOs, are skipped.

## Using it safely

- Run it from a repository you trust, not from inside a nested repository that
  you don't. It trusts your Git directory and the ignore files outside the
  worktree.
- **Set a time limit.** A program that changes the worktree while the tool runs
  can make it hang.
- It only makes staging safe. Securing the other Git commands you run is up to
  you.

## Building from source

With [Zig](https://ziglang.org/) 0.17.1:

```sh
zig build -Doptimize=ReleaseSafe
```

The result is `zig-out/bin/git-add-all-safe`, which needs no other libraries.

To use your operating system's libgit2 instead, so that its updates apply to the
tool, add `-fsys=libgit2`. On AlmaLinux, Rocky Linux and RHEL 9 and 10, first
install it from [EPEL](https://docs.fedoraproject.org/en-US/epel/):

```sh
sudo dnf install epel-release
sudo dnf install libgit2-devel pkgconf-pkg-config
zig build -Doptimize=ReleaseSafe -fsys=libgit2
```

## Contributing

[DESIGN.md](DESIGN.md) explains how the tool works and why, and how to test and
release it.

This tool was primarily written and reviewed by GitHub Copilot, Claude Opus 5.6,
Claude Sonnet 5.6, and Gemini Pro Latest.
