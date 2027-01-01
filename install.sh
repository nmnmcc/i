#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installs i for the current user on Linux and macOS, or installs another version of it:
#
#     curl -fsSL https://github.com/nmnmcc/i/releases/latest/download/install.sh | bash
#     curl -fsSL https://github.com/nmnmcc/i/releases/latest/download/install.sh | bash -s -- 0.1.0
#
# Compilation requires Clang, the system C headers and a linker. The installer writes to:
#
#     ~/.i/versions/<version>  each installed version
#     ~/.local/bin/i           a link to ~/.i/versions/current/bin/i
#
# I_HOME overrides ~/.i. I_RELEASE_URL can name a mirror with the layout of GitHub Releases.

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
        *) fail "There is no build for $(uname -s). On Windows, use Linux in WSL." ;;
    esac
    case $(uname -m) in
        x86_64 | amd64) arch=x64 ;;
        arm64 | aarch64) arch=arm64 ;;
        *) fail "There is no build for the architecture $(uname -m)." ;;
    esac
    # A shell that runs under Rosetta on a Mac with Apple silicon reports x64.
    if [ "$os" = osx ] && [ "$arch" = x64 ]; then
        [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = 1 ] || fail "i requires Apple silicon on macOS."
        arch=arm64
    fi
    # What 'ldd' names is the C library of the system; a system with glibc can have musl installed besides.
    if [ $os = linux ] && (ldd --version 2>&1 || true) | grep -q musl; then
        os=linux-musl
    fi
    say "$os-$arch"
}

# Exercise the entire native toolchain before changing the active version.
check() {
    local work=$1 said
    mkdir -p "$work/check/src"
    printf 'name = "check"\n' >"$work/check/i.toml"
    printf 'main = () { print("ok") }\n' >"$work/check/src/main.i"
    if said=$(cd "$work/check" && I_CACHE=off "$work/i/bin/i" run . 2>&1) && [ "$(printf '%s\n' "$said" | tail -n 1)" = ok ]; then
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
    if { [ -e "$bin/i" ] || [ -L "$bin/i" ]; } && ! [ "$bin/i" -ef "$home/versions/current/bin/i" ]; then
        case $(readlink "$bin/i" || true) in
            "$home"/*) ;;
            *) fail "$bin/i is not of this installation. Move it away, and run the installer again." ;;
        esac
    fi

    local build
    build=$(platform)
    command -v "${CC:-clang}" >/dev/null 2>&1 ||
        fail "Install Clang, the C development headers and a linker, then run the installer again."
    mkdir -p "$home/versions"
    work=$(mktemp -d "$home/install.XXXXXX")
    trap 'rm -rf "$work"' EXIT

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

    [ -x "$work/i/bin/i" ] && [ "$(cat "$work/i/VERSION")" = "$version" ] ||
        fail "The archive does not contain the native toolchain for i $version."
    if ! check "$work"; then
        fail "i cannot build and run a program here. Check Clang, the C headers and the linker. See the message above."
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
    ln -sfn "$home/versions/current/bin/i" "$bin/i"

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
                fish) say "    fish_add_path \"\$HOME/.local/bin\"" ;;
                zsh) say "    echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc" ;;
                *) say "    echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.profile" ;;
            esac
            ;;
    esac
}

# The release scripts source this file for platform and checksum.
if [[ -z ${BASH_SOURCE[0]:-} || ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
