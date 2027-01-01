#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build the release for the current host. CI checks the resulting archive on that host.
set -euo pipefail

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "usage: tools/package.sh <directory> [expected-platform]" >&2
    exit 1
fi
mkdir -p "$1"
out=$(cd "$1" && pwd)
cd "$(dirname "$0")/.."
source ./install.sh
build=$(platform)
if [ "$build" != "${2:-$build}" ]; then
    fail "Expected $2 but this machine builds $build."
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
echo "Building i $(cat VERSION) for $build..."
make -s -j"${JOBS:-8}" install DESTDIR="$work" PREFIX=/i
bin=$work/i/lib/i/bin
# Keep the checkout's debug information out of both the tools and the objects
# that will be linked into programs. The compiler and package manager
# were already built with 'publish'.
if [[ $build = linux-* ]]; then
    strip "$bin/ilsp"
    strip -S "$bin/libi.a" "$bin/libexpand.a"
else
    /usr/bin/strip -S "$bin/ilsp" "$bin/libi.a" "$bin/libexpand.a"
fi
cp VERSION "$work/i/"
cp install.sh VERSION "$out/"
archive=i-$build.tar.gz
if [[ $(tar --version) == *"GNU tar"* ]]; then
    owner=(--owner=0 --group=0 --numeric-owner)
else
    owner=(--uid 0 --gid 0 --numeric-owner)
fi
COPYFILE_DISABLE=1 tar "${owner[@]}" -czf "$out/$archive" -C "$work" i
cd "$out"
for file in i-*.tar.gz; do
    printf '%s  %s\n' "$(checksum "$file")" "$file"
done >SHA256SUMS
