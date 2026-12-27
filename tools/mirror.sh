#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Lays out the files of a release for one platform as GitHub serves them, to test its installation: 'latest/download' and
# 'download/v<version>' have the release, and 'next' is a second mirror, whose latest release is a made-up version 99.0.0
# that differs from this one only in its version, for 'i upgrade'.
#
#     tools/mirror.sh <release> <mirror> <platform>

set -euo pipefail

release=$(cd "$1" && pwd)
mkdir -p "$2"
mirror=$(cd "$2" && pwd)
platform=$3
version=$(cat "$release/VERSION")
python=$(command -v python3 || command -v python)

checksums() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum i-*
    else
        shasum -a 256 i-*
    fi
}

archive=$(cd "$release" && ls "i-$platform".*)
for directory in latest/download "download/v$version" "next/download/v$version"; do
    mkdir -p "$mirror/$directory"
    cp "$release"/{VERSION,SHA256SUMS,install.sh,install.ps1} "$release/$archive" "$mirror/$directory/"
done

next=$mirror/next/latest/download
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$next"
cp "$release"/{install.sh,install.ps1} "$next/"
echo 99.0.0 >"$next/VERSION"
case $archive in
    *.zip)
        "$python" -m zipfile -e "$release/$archive" "$work"
        echo 99.0.0 >"$work/i/VERSION"
        (cd "$work" && "$python" -m zipfile -c "$next/$archive" i)
        ;;
    *)
        tar -xzf "$release/$archive" -C "$work"
        echo 99.0.0 >"$work/i/VERSION"
        tar -czf "$next/$archive" -C "$work" i
        ;;
esac
(cd "$next" && checksums >SHA256SUMS)
mkdir -p "$mirror/next/download/v99.0.0"
cp "$next"/* "$mirror/next/download/v99.0.0/"
