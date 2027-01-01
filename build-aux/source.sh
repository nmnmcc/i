#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# A Nix build supplies the archive as a fixed input. Verify local copies the same way.
set -eu
name=$1
file=$2
destination=$3
shift 3
read -r digest url <<EOF
$(awk -v key="$name" '$1 == key {print $2, $3}' build-aux/sources)
EOF
[ -n "$url" ] || { echo "Unknown archive: $name" >&2; exit 1; }
case "$destination" in
    bin/cjson|bin/mpdecimal|bin/nghttp2|bin/openssl|bin/pcre2|bin/sqlite|bin/toml|bin/ucontext|bin/zlib) ;;
    *) echo "Invalid archive destination: $destination" >&2; exit 1 ;;
esac
mkdir -p bin
work=$(mktemp -d bin/.source.XXXXXX)
trap 'rm -rf "$work"' EXIT
if [ -z "$file" ]; then
    file=bin/$(basename "$url")
    if [ ! -f "$file" ]; then
        curl -fLsS --retry 3 "$url" -o "$work/download"
        file=$work/download
    fi
fi
if command -v sha256sum >/dev/null; then
    printf '%s  %s\n' "$digest" "$file" | sha256sum -c -
else
    printf '%s  %s\n' "$digest" "$file" | shasum -a 256 -c -
fi
if [ "$file" = "$work/download" ]; then
    file=bin/$(basename "$url")
    mv "$work/download" "$file"
fi
# Never reuse objects or configure results from a previous set of build options.
mkdir "$work/source"
tar -xf "$file" -C "$work/source" --strip-components=1 "$@"
rm -rf "$destination"
mv "$work/source" "$destination"
