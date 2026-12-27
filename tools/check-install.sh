#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installs i from a mirror of 'tools/mirror.sh' as a user does, on Linux or macOS, and uses it: runs an example, adds a
# NuGet package, and upgrades to the made-up next release and back. It installs into the home directory, so run it on a
# machine that is thrown away.
#
#     tools/check-install.sh <mirror> <repository>

set -euxo pipefail

mirror=$1
repository=$2
# The mirror can still be starting.
version=$(curl -fsSL --retry 30 --retry-delay 1 --retry-connrefused "$mirror/latest/download/VERSION")

curl -fsSL "$mirror/latest/download/install.sh" | I_RELEASE_URL=$mirror bash
export PATH=$HOME/.local/bin:$PATH
[[ $(i --version) == "$version"* ]]

work=$(mktemp -d)
cp -R "$repository/examples/tour" "$work/tour"
i run "$work/tour" | diff - "$repository/examples/tour/expected.out"

mkdir -p "$work/app/src"
printf 'name = "app"\n' >"$work/app/i.toml"
printf 'main = () { print("ok") }\n' >"$work/app/src/main.i"
cd "$work/app"
i add Newtonsoft.Json
[ "$(i run .)" = ok ]

I_RELEASE_URL=$mirror/next i upgrade
[ "$(cat "$HOME/.i/versions/current/VERSION")" = 99.0.0 ]
I_RELEASE_URL=$mirror/next i upgrade "$version"
[ "$(cat "$HOME/.i/versions/current/VERSION")" = "$version" ]
[ "$(i run .)" = ok ]
