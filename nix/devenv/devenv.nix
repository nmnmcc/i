# SPDX-License-Identifier: GPL-3.0-or-later
#
# The devenv module of i. A project imports it from an input of this repository; see the README.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.languages.i;
in
{
  options.languages.i = {
    enable = lib.mkEnableOption "the i toolchain";

    package = lib.mkOption {
      type = lib.types.package;
      # Built from the sources of the input, with the packages of the project.
      default = pkgs.callPackage ../package.nix { };
      defaultText = lib.literalMD "the toolchain of the input that the module comes from";
      description = "The i toolchain.";
    };
  };

  config = lib.mkIf cfg.enable {
    # git fetches packages. 'i publish' links with clang and zlib: without a compiler of its own, the shell would use
    # that of the system, and a native program would be linked against other libraries than those that the shell has.
    # macOS uses the Command Line Tools of Xcode.
    packages = [
      cfg.package
      pkgs.git
    ]
    ++ lib.optionals pkgs.stdenv.isLinux [
      pkgs.clang
      pkgs.zlib
    ];

    # The Apple SDK of Nix has no 'xcodebuild', which 'i publish' needs. A project that needs it can set it again.
    apple.sdk = lib.mkDefault null;

    # 'git-hooks.hooks.i-fmt.enable = true' formats the files of i that a commit changes.
    git-hooks.hooks.i-fmt = {
      name = "i fmt";
      entry = "${lib.getExe cfg.package} fmt";
      files = "\\.i$";
    };
  };
}
