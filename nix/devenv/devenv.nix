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
    # The toolchain knows its Clang. Git fetches packages and pkg-config
    # finds any C libraries that a project explicitly requests.
    packages = [
      cfg.package
      pkgs.git
      pkgs.pkg-config
    ];

    # 'git-hooks.hooks.i-fmt.enable = true' formats the files of i that a commit changes.
    git-hooks.hooks.i-fmt = {
      name = "i fmt";
      entry = "${lib.getExe cfg.package} fmt";
      files = "\\.i$";
    };
  };
}
