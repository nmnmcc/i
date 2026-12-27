#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds the files of a release into a directory: an archive of i for each platform, the version, the checksums, and the
# installers. It runs in the shell of 'devenv.nix', or with the .NET 11 SDK, 'zip', and 'sha256sum':
#
#     tools/package.sh <directory> [platform...]

set -euo pipefail

[ $# -ge 1 ] || {
    echo "usage: tools/package.sh <directory> [platform...]" >&2
    exit 1
}
mkdir -p "$1"
out=$(cd "$1" && pwd)
shift
platforms=("$@")
[ ${#platforms[@]} -gt 0 ] ||
    platforms=(linux-x64 linux-arm64 linux-musl-x64 linux-musl-arm64 osx-x64 osx-arm64 win-x64 win-arm64)
cd "$(dirname "$0")/.."

version=$(dotnet msbuild src/I.Cli -getProperty:Version)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The apphost that an SDK brings for its own platform can run on that system only, as that of Nix does. Without it, the
# SDK takes the one of Microsoft from NuGet, which runs on every system of the platform.
sdk=$(dotnet --list-sdks | tail -n 1 | sed 's/^[^[]*\[\(.*\)\]$/\1/')
mkdir "$work/packs"
for pack in "$sdk"/../packs/*; do
    [[ ${pack##*/} == Microsoft.NETCore.App.Host.* ]] || ln -s "$(cd "$pack" && pwd)" "$work/packs/"
done

# A build for another platform cannot run here, so the package manager is compiled with a build for this computer.
dotnet build src/I.Cli -c Release -v quiet --nologo
compiler=$PWD/src/I.Cli/bin/Release/net11.0/i.dll

for platform in "${platforms[@]}"; do
    echo "Building i $version for $platform..."
    dotnet publish src/I.Cli -c Release -r "$platform" --self-contained false -p:IRelease=true \
        -p:NetCoreTargetingPackRoot="$work/packs" -p:PackageManagerCompiler="$compiler" -o "$work/$platform/i" \
        -v quiet --nologo
    cp LICENSE RUNTIME-EXCEPTION THIRD-PARTY-NOTICES.md "$work/$platform/i/"
    echo "$version" >"$work/$platform/i/VERSION"
    case $platform in
        win-*)
            rm -f "$out/i-$platform.zip"
            (cd "$work/$platform" && zip -qr "$out/i-$platform.zip" i)
            ;;
        # The files belong to whoever extracts them, not to the computer that built them.
        *) tar --owner=0 --group=0 --numeric-owner -czf "$out/i-$platform.tar.gz" -C "$work/$platform" i ;;
    esac
done

cp install.sh install.ps1 "$out/"
echo "$version" >"$out/VERSION"
(cd "$out" && sha256sum i-* >SHA256SUMS)
