#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Run the suite against the installed files of the archive, outside the build tree.
set -euo pipefail
cd "$(dirname "$0")/.."
build=$1
# The package must reproduce even outside a Nix shell.
unset ZERO_AR_DATE
tools/package.sh dist "$build"
python3 tools/check-release.py dist "$build"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -xzf "dist/i-$build.tar.gz" -C "$work"
export I_COMPILER="$work/i/bin/i" I_LEAKS=1
make -s -j"${JOBS:-8}" test

# Start again with only the installed executable. Compare the generated
# C first, then the complete installations without tar and gzip metadata.
cp bin/bootstrap/installed.c bin/bootstrap/installed-service.c "$work/"
unset I_COMPILER
export BOOTSTRAP="$work/i/bin/i"
make -s -j"${JOBS:-8}" bootstrap
cmp "$work/installed.c" bin/bootstrap/second.c
cmp "$work/installed-service.c" bin/compiler/service.c
tools/package.sh "$work/rebuilt" "$build"
tar -xzf "$work/rebuilt/i-$build.tar.gz" -C "$work/rebuilt"
diff -qr "$work/i" "$work/rebuilt/i"
