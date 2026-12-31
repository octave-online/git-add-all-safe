#!/bin/sh
# Makes the npm package from the static release archives, which hold the tested binaries
# usage: pack.sh <directory of the archives> <tag> <output directory>
set -eu

archives=$1
tag=$2
out=$3
package=$(mktemp -d)
trap 'rm -rf "$package"' EXIT

cp "$(dirname "$0")/package.json" "$(dirname "$0")/index.js" "$package/"
for arch in x86_64 aarch64; do
	name=git-add-all-safe-$tag-$arch-linux
	tar -xzf "$archives/$name.tar.gz" -C "$package"
	mkdir -p "$package/bin/$arch"
	mv "$package/$name/git-add-all-safe" "$package/bin/$arch/"
	# These are the same for both architectures
	cp -r "$package/$name/LICENSE" "$package/$name/README.md" "$package/$name/licenses" "$package/"
	rm -r "${package:?}/$name"
done

(cd "$package" && npm pkg set version="${tag#v}")
mkdir -p "$out"
npm pack "$package" --pack-destination "$out"
