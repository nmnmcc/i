# SPDX-License-Identifier: GPL-3.0-or-later
{
  pkgs,
  lib,
  config,
  ...
}:

{
  # Builds on macOS use the Clang and SDK from the Command Line Tools.
  apple.sdk = null;

  # The setup of a standard environment exports CC, also over a value in env.
  stdenv = lib.mkIf pkgs.stdenv.isLinux pkgs.clangStdenv;

  languages.javascript = {
    enable = true;
    package = pkgs.nodejs_26;
    pnpm = {
      enable = true;
      install.enable = true;
    };
  };

  packages = with pkgs; [
    curl
    git
    gnumake
    jq
    mariadb-connector-c
    nixfmt
    perl
    pkg-config
    postgresql
    python3
  ];

  env = lib.optionalAttrs pkgs.stdenv.isLinux {
    TZDIR = "${pkgs.tzdata}/share/zoneinfo";
    # Otherwise the compiler of Nix adds flags of its own, such as -O2. They make the tests of a large package take
    # minutes instead of seconds to build, and programs slower than elsewhere.
    NIX_HARDENING_ENABLE = "";
  };

  scripts.i = {
    description = "Build the local compiler, then run i.";
    exec = ''
      set -euo pipefail
      root=${lib.escapeShellArg config.devenv.root}
      make -s -j8 -C "$root" all >&2
      exec "$root/bin/i" "$@"
    '';
  };
}
