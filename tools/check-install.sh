#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Exercise installation, upgrades and failure recovery under a temporary home.
set -euo pipefail

mirror=$1
repository=$(cd "$2" && pwd)
# shellcheck source=install.sh
source "$repository/install.sh"
version=$(curl -fsSL "$mirror/latest/download/VERSION")
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work/test user's home"
export I_CACHE="$work/cache" I_PACKAGES="$work/packages"
unset I_HOME I_LEAKS
mkdir -p "$HOME"

# A translated shell and an Intel Mac both report x86_64. Only the former can use the ARM64 build.
(
    uname() { if [ "$1" = -s ]; then echo Darwin; else echo x86_64; fi; }
    sysctl() { echo "$translated"; }
    translated=1
    [ "$(platform)" = osx-arm64 ]
    translated=0
    if (platform) 2>"$work/error"; then exit 1; fi
    grep -q 'requires Apple silicon' "$work/error"
)

installer=$mirror/latest/download/install.sh
curl -fsSL "$installer" | I_RELEASE_URL=$mirror bash
export PATH=$HOME/.local/bin:$PATH
[ "$(command -v i)" = "$HOME/.local/bin/i" ]
[ "$(i --version)" = "$version" ]

i run "$repository/examples/tour" | diff - "$repository/examples/tour/expected.out"
mkdir -p "$work/app/src" "$work/lib/src"
printf 'name = "app"\n' >"$work/app/i.toml"
printf 'name = "lib"\n' >"$work/lib/i.toml"
printf '(message)\nmessage = () { "ok" }\n' >"$work/lib/src/lib.i"
printf '(lib/lib)\nmain = () { print(lib.message()) }\n' >"$work/app/src/main.i"
cd "$work/app"
i add ../lib jose
i lock
[ "$(i run .)" = ok ]
i publish . -o "$work/program"
[ "$("$work/program/app")" = ok ]

# A compiler that cannot link a program must leave the current release intact.
if curl -fsSL "$installer" | CC=false I_RELEASE_URL=$mirror/next bash >"$work/log" 2>&1; then
    exit 1
fi
grep -q 'cannot build and run' "$work/log"
[ "$(cat "$HOME/.i/versions/current/VERSION")" = "$version" ]

I_RELEASE_URL=$mirror/next i upgrade
[ "$(cat "$HOME/.i/versions/current/VERSION")" = 99.0.0 ]
I_RELEASE_URL=$mirror/next i upgrade "$version"
[ "$(cat "$HOME/.i/versions/current/VERSION")" = "$version" ]
[ "$(i run .)" = ok ]
echo "Installed, compiled, published, upgraded and restored i $version."
