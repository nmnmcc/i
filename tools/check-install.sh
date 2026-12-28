#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installs i from a mirror of 'tools/mirror.sh' as a user does, on Linux or macOS, and uses it: runs an example, adds a
# NuGet package, and upgrades to the made-up next release and back. Without a 'dotnet' on the PATH, it checks first that
# the installer stops, and installs the .NET SDK. It installs into the home directory, so run it on a machine that is
# thrown away.
#
#     tools/check-install.sh <mirror> <repository>

set -euxo pipefail

mirror=$1
repository=$2
# The mirror can still be starting.
version=$(curl -fsSL --retry 30 --retry-delay 1 --retry-connrefused "$mirror/latest/download/VERSION")

if ! command -v dotnet >/dev/null; then
    # Without the .NET SDK, the installer installs nothing, and says where to get it.
    if said=$(curl -fsSL "$mirror/latest/download/install.sh" | I_RELEASE_URL=$mirror bash 2>&1); then
        exit 1
    fi
    [[ $said == *https://dotnet.microsoft.com/download/dotnet/11.0* ]]
    [ ! -e "$HOME/.i" ]
    # One way that a user can get it: into ~/.dotnet, which the installer finds although it is not on the PATH.
    curl -fsSL https://dot.net/v1/dotnet-install.sh | bash -s -- --channel 11.0
fi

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
