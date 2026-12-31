#!/usr/bin/env bash
set -euo pipefail

tool="$(cd -- "$(dirname -- "$0")" && pwd)/git-add-all-safe"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
export HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/xdg" GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME" "$tmp/work"
cd "$tmp/work"
g() { git -c core.fsmonitor=false -c core.hooksPath=/dev/null -c filter.m.clean=cat "$@"; }
g init -q
g config user.email test@example.invalid
g config user.name test

mkdir nested
g -C nested init -q
g -C nested config user.email test@example.invalid
g -C nested config user.name test
printf '*.txt filter=m\n' > nested/.gitattributes
printf 'nested\n' > nested/file.txt
g -C nested add .gitattributes file.txt
g -C nested commit -qm nested
oid="$(g -C nested rev-parse HEAD)"
g update-index --add --cacheinfo "160000,$oid,nested"

printf 'old\n' > swap
mkdir to-file
printf 'old\n' > to-file/child
mkdir tracked-dir
printf 'old\n' > tracked-dir/file
printf 'old\n' > deleted
printf 'old\n' > 'tracked ignored'
g add swap to-file/child deleted 'tracked ignored' tracked-dir/file
g commit -qm initial

rm swap deleted to-file/child
rmdir to-file
mkdir swap
printf 'new\n' > 'swap/file with spaces'
printf 'replacement\n' > to-file
printf 'modified\n' > 'tracked ignored'
printf 'modified\n' > tracked-dir/file
printf 'tracked ignored\ntracked-dir/\nignored/\n*.skip\n' > .gitignore
mkdir ignored
printf 'ignored\n' > ignored/file
printf 'ignored\n' > new.skip
printf '*.txt filter=m\n' > .gitattributes
printf 'raw\r\n' > 'new file.txt'
printf 'newline\n' > $'line\nbreak'
ln -s 'swap/file with spaces' link
printf '#!/bin/sh\n' > executable
chmod +x executable
mkdir nested-file
printf 'gitdir: /does/not/exist\n' > nested-file/.git
printf 'not staged\n' > nested-file/payload
printf 'modified\n' > nested/file.txt
cat >> nested/.git/config <<EOF
[core]
	fsmonitor = touch "$tmp/nested-fsmonitor"
	hooksPath = $tmp/hooks
[filter "m"]
	clean = touch "$tmp/nested-filter"
EOF
cat >> .git/config <<EOF
[core]
	fsmonitor = touch "$tmp/root-fsmonitor"
	hooksPath = $tmp/hooks
[filter "m"]
	clean = touch "$tmp/root-filter"
EOF
mkdir "$tmp/hooks"
printf '#!/bin/sh\ntouch "%s"\n' "$tmp/hook" > "$tmp/hooks/pre-commit"
chmod +x "$tmp/hooks/pre-commit"

"$tool"
printf '%s\0' .gitattributes .gitignore executable $'line\nbreak' link \
	'new file.txt' 'swap/file with spaces' to-file tracked-dir/file 'tracked ignored' | sort -z > "$tmp/expected"
g ls-files -z | sort -z > "$tmp/actual"
cmp "$tmp/expected" "$tmp/actual"
test "$(g ls-files --stage -- executable | cut -d' ' -f1)" = 100755
test "$(g ls-files --stage -- link | cut -d' ' -f1)" = 120000
test "$(g show :link)" = 'swap/file with spaces'
g show ':new file.txt' > "$tmp/blob"
cmp 'new file.txt' "$tmp/blob"
for marker in nested-fsmonitor nested-filter root-fsmonitor root-filter hook; do
	test ! -e "$tmp/$marker"
done

g ls-files --stage -z > "$tmp/first-index"
(cd swap && "$tool")
g ls-files --stage -z > "$tmp/second-index"
cmp "$tmp/first-index" "$tmp/second-index"
printf 'new content\n' > to-file
touch .git/index.lock
if "$tool" 2>/dev/null; then
	echo "expected a locked index to fail" >&2
	exit 1
fi
rm .git/index.lock
g ls-files --stage -z > "$tmp/locked-index"
cmp "$tmp/second-index" "$tmp/locked-index"
echo "All tests passed."
