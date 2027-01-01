#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Use the devenv module in a new project to build, run, and publish a program.
# CI runs this check with devenv, jq, and the sources tracked by Git.

set -euo pipefail

repository=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

# The nixpkgs of the development of i, so that the check changes only with its lock.
revision=$(jq --raw-output '.nodes["nixpkgs"].locked.rev' "$repository/devenv.lock")
cat >devenv.yaml <<EOF
inputs:
  nixpkgs:
    url: github:cachix/devenv-nixpkgs/$revision
  i:
    url: git+file://$repository?shallow=1
    flake: false
imports:
  - i/nix/devenv
EOF
printf '{ ... }:\n{\n  languages.i.enable = true;\n}\n' >devenv.nix
mkdir src
printf 'name = "check"\n' >i.toml
printf 'main = () { print("ok") }\n' >src/main.i

# shellcheck disable=SC2016 # The new shell expands these commands.
devenv shell -- bash -euo pipefail -c '
    [ "$(i run .)" = ok ]
    i publish . -o out >/dev/null
    [ "$(./out/check)" = ok ]
'
echo "The devenv module builds, runs, and publishes a program."
