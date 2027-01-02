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
  stdenv = if pkgs.stdenv.isLinux then pkgs.clangStdenv else pkgs.stdenv;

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
