#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installs i for the current user on Linux and macOS, or installs another version of it:
#
#     curl -fsSL https://github.com/nmnmcc/i/releases/latest/download/install.sh | bash
#     curl -fsSL https://github.com/nmnmcc/i/releases/latest/download/install.sh | bash -s -- 0.1.0
#
# Everything goes into the home directory, and nothing needs root:
#
#     ~/.i/versions/<version>  each installed version; 'current' is a link to the one that runs
#     ~/.i/dotnet              the .NET SDK that i uses: a link to one of the system, or one of its own
#     ~/.local/bin/i           a link to ~/.i/versions/current/i
#
# I_HOME takes the place of ~/.i, and I_RELEASE_URL that of https://github.com/nmnmcc/i/releases, as a mirror with the
# same layout. 'i upgrade' runs this script, so it keeps installing the files of older releases.

set -euo pipefail

say() { printf '%s\n' "$*"; }

fail() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

download() {
    if command -v curl >/dev/null 2>&1; then
        curl --fail --silent --show-error --location --output "$2" "$1"
    elif command -v wget >/dev/null 2>&1; then
        wget --quiet --output-document "$2" "$1"
    else
        fail "The installer needs curl or wget."
    fi
}

checksum() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | cut -d ' ' -f 1
    else
        shasum -a 256 "$1" | cut -d ' ' -f 1
    fi
}

# The name of the build for this computer.
platform() {
    local os arch
    case $(uname -s) in
        Linux) os=linux ;;
        Darwin) os=osx ;;
        *) fail "There is no build for $(uname -s). On Windows, run in PowerShell:
    irm https://github.com/nmnmcc/i/releases/latest/download/install.ps1 | iex" ;;
    esac
    case $(uname -m) in
        x86_64 | amd64) arch=x64 ;;
        arm64 | aarch64) arch=arm64 ;;
        *) fail "There is no build for the architecture $(uname -m)." ;;
    esac
    # A shell that runs under Rosetta on a Mac with Apple silicon reports x64.
    if [ $os = osx ] && [ $arch = x64 ] && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = 1 ]; then
        arch=arm64
    fi
    # What 'ldd' names is the C library of the system; a system with glibc can have musl installed besides.
    if [ $os = linux ] && (ldd --version 2>&1 || true) | grep -q musl; then
        os=linux-musl
    fi
    say "$os-$arch"
}

# The directory of the .NET that has an SDK of version 11 that 'dotnet' finds, or nothing. A preview does not count.
sdk_root() {
    "$1" --list-sdks 2>/dev/null | sed -n 's/^11\.[0-9]*\.[0-9]* \[\(.*\)\/sdk\]$/\1/p' | tail -n 1
}

# Whether the .NET in a directory has what i needs: an SDK of version 11, and the runtimes of .NET and ASP.NET Core.
usable() {
    local runtimes
    [ -x "$1/dotnet" ] && [ -n "$(sdk_root "$1/dotnet")" ] || return 1
    runtimes=$("$1/dotnet" --list-runtimes 2>/dev/null) || return 1
    grep -q '^Microsoft\.NETCore\.App 11\.[0-9]*\.[0-9]* ' <<<"$runtimes" &&
        grep -q '^Microsoft\.AspNetCore\.App 11\.[0-9]*\.[0-9]* ' <<<"$runtimes"
}

# The directory of a usable .NET of the computer, whose 'dotnet' is on the PATH, or nothing.
system_dotnet() {
    local found root
    found=$(command -v dotnet) || return 0
    root=$(sdk_root "$found") || return 0
    # Homebrew keeps each version in a directory of its own, which an upgrade removes; 'opt' links to the current one.
    local homebrew='^(.*)/Cellar/([^/]+)/[^/]+/(.*)$'
    if [[ $root =~ $homebrew ]] && [ -d "${BASH_REMATCH[1]}/opt/${BASH_REMATCH[2]}/${BASH_REMATCH[3]}" ]; then
        root=${BASH_REMATCH[1]}/opt/${BASH_REMATCH[2]}/${BASH_REMATCH[3]}
    fi
    if usable "$root"; then
        say "$root"
    fi
}

# Removes '<home>/dotnet', which is a link to a .NET of the computer, or the .NET of this installation.
remove_dotnet() {
    if [ -L "$1/dotnet" ]; then
        rm "$1/dotnet"
    else
        rm -rf "$1/dotnet"
    fi
}

# Installs the .NET SDK for i into '<home>/dotnet' with the installer of Microsoft. It installs into the work directory
# first, so that an installation that breaks off leaves nothing that looks whole.
install_dotnet() {
    local home=$1 work=$2 architecture=$3
    say "Installing the .NET 11 SDK into $home/dotnet, with the installer of Microsoft..."
    download https://dot.net/v1/dotnet-install.sh "$work/dotnet-install.sh"
    if ! bash "$work/dotnet-install.sh" --channel 11.0 --architecture "$architecture" --install-dir "$work/dotnet" \
        --no-path >"$work/dotnet-install.log" 2>&1 || ! usable "$work/dotnet"; then
        cat "$work/dotnet-install.log" >&2
        fail "The .NET SDK could not be installed."
    fi
    remove_dotnet "$home"
    mv "$work/dotnet" "$home/dotnet"
}

# Provides the .NET SDK that i uses at '<home>/dotnet', where the command 'i' looks for .NET first.
provide_dotnet() {
    local home=$1 work=$2 architecture=$3 found
    if usable "$home/dotnet"; then
        return
    fi
    found=$(system_dotnet)
    if [ -n "$found" ]; then
        remove_dotnet "$home"
        ln -s "$found" "$home/dotnet"
        say "i uses the .NET SDK in $found."
    else
        install_dotnet "$home" "$work" "$architecture"
    fi
}

# Builds and runs a project with the i that was downloaded, so that a version that cannot work here is not installed. A
# project is built by the .NET SDK, which a single file is not. It runs in the directory of the project, so that no
# 'global.json' of the current directory takes part.
check() {
    local work=$1 said
    rm -rf "$work/check"
    mkdir -p "$work/check/src"
    printf 'name = "check"\n' >"$work/check/i.toml"
    printf 'main = () { print("ok") }\n' >"$work/check/src/main.i"
    if said=$(cd "$work/check" && "$work/i/i" run . 2>&1) && [ "$(printf '%s\n' "$said" | tail -n 1)" = ok ]; then
        return 0
    fi
    printf '%s\n' "$said" >&2
    return 1
}

# A function, so that a download of the script that breaks off runs nothing.
main() {
    local version=${1:-}
    local releases=${I_RELEASE_URL:-https://github.com/nmnmcc/i/releases}
    local home=${I_HOME:-$HOME/.i}
    local bin=$HOME/.local/bin
    home=${home%/}

    if [ "$(id -u)" -eq 0 ] && [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        fail "Run the installer without sudo: it installs into your home directory."
    fi
    case $home in
        /*) ;;
        *) fail "I_HOME must be an absolute path, and '$home' is not one." ;;
    esac
    # Another program of the name 'i' is not replaced. The link of this installation can name its home in another way,
    # such as through a symbolic link.
    if { [ -e "$bin/i" ] || [ -L "$bin/i" ]; } && ! [ "$bin/i" -ef "$home/versions/current/i" ]; then
        case $(readlink "$bin/i" || true) in
            "$home"/*) ;;
            *) fail "$bin/i is not of this installation. Move it away, and run the installer again." ;;
        esac
    fi

    local build
    build=$(platform)
    mkdir -p "$home/versions"
    local work
    work=$(mktemp -d "$home/install.XXXXXX")
    # shellcheck disable=SC2064 # The directory is named now, while the variable is in scope.
    trap "rm -rf '$work'" EXIT

    if [ -z "$version" ]; then
        download "$releases/latest/download/VERSION" "$work/VERSION" || fail "The latest release cannot be found at $releases."
        version=$(tr -d ' \r\n' <"$work/VERSION")
    fi
    [[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || fail "'$version' is not a version, such as 0.2.0."

    local archive=i-$build.tar.gz expected
    say "Downloading i $version for $build..."
    download "$releases/download/v$version/SHA256SUMS" "$work/SHA256SUMS" || fail "There is no release v$version."
    expected=$(awk -v name="$archive" '$2 == name { print $1 }' "$work/SHA256SUMS")
    [ -n "$expected" ] || fail "The release v$version has no build for $build."
    download "$releases/download/v$version/$archive" "$work/$archive"
    [ "$(checksum "$work/$archive")" = "$expected" ] || fail "The checksum of $archive does not match."
    # The files belong to who runs the installer, also to root.
    tar -xzof "$work/$archive" -C "$work"

    local architecture=${build##*-}
    provide_dotnet "$home" "$work" "$architecture"
    if ! check "$work"; then
        # The .NET of the computer can lack something that i needs.
        [ -L "$home/dotnet" ] || fail "i cannot build and run a program here. See the message above."
        say "i cannot run with the .NET of the computer, so the installer installs a .NET for i."
        install_dotnet "$home" "$work" "$architecture"
        check "$work" || fail "i cannot build and run a program here. See the message above."
    fi

    local target=$home/versions/$version previous
    previous=$(readlink "$home/versions/current" || true)
    if [ -e "$target" ]; then
        mv "$target" "$work/replaced"
    fi
    if ! mv "$work/i" "$target"; then
        [ ! -e "$work/replaced" ] || mv "$work/replaced" "$target"
        fail "i $version could not be moved into $home/versions."
    fi
    ln -sfn "$version" "$home/versions/current"
    mkdir -p "$bin"
    ln -sfn "$home/versions/current/i" "$bin/i"

    # The version before stays, because programs such as 'i lsp' can still run from it.
    local directory name
    for directory in "$home"/versions/*; do
        name=${directory##*/}
        if [[ $name =~ ^[0-9] ]] && [ "$name" != "$version" ] && [ "$name" != "$previous" ]; then
            rm -rf "$directory"
        fi
    done

    say "i $version is installed."
    case :$PATH: in
        *":$bin:"*)
            local first
            first=$(command -v i || true)
            if [ -n "$first" ] && [ "$first" != "$bin/i" ]; then
                say "Note: 'i' on your PATH is $first, which comes before $bin/i."
            else
                say "Run 'i --help' to start."
            fi
            ;;
        *)
            say "Add $bin to your PATH, such as with:"
            case ${SHELL##*/} in
                fish) say "    fish_add_path $bin" ;;
                zsh) say "    echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc" ;;
                *) say "    echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.profile" ;;
            esac
            ;;
    esac
}

main "$@"
