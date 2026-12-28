# SPDX-License-Identifier: GPL-3.0-or-later
#
# i for Nix. See the README for how to use it.
{
  description = "i, a statically typed language for .NET";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;

      # The systems of Nix for which nixpkgs has the .NET SDK. Nix does not run on Windows, for which there is the
      # installer.
      systems = [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ];
      forEachSystem = f: lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});

      toolchain =
        pkgs:
        pkgs.callPackage ./nix/package.nix {
          sourceCommit = self.shortRev or self.dirtyShortRev or null;
        };
    in
    {
      packages = forEachSystem (pkgs: {
        default = toolchain pkgs;
      });

      overlays.default = final: _: {
        i-lang = toolchain final;
        buildIProgram = final.i-lang.buildProgram;
      };

      # The toolchain, and a program that it builds, with a dependency on NuGet, which does what its tests expect. Both
      # come from the overlay, as in a project that takes it.
      checks = forEachSystem (
        pkgs:
        let
          inherit (pkgs.extend self.overlays.default) i-lang buildIProgram;
          bookmarks = buildIProgram {
            pname = "bookmarks";
            version = "0";
            src = lib.fileset.toSource {
              root = ./.;
              fileset = lib.fileset.unions [
                ./examples/bookmarks/i.toml
                ./examples/bookmarks/src
                ./examples/bookmarks/expected.out
              ];
            };
            projectRoot = "examples/bookmarks";
            depsHash = "sha256-nPUy2da7mTKkoMETufYiVIa5OFb4XZafMGhiKEagugM=";
          };
        in
        {
          toolchain = i-lang;
          program = pkgs.runCommand "i-program-check" { } ''
            ${lib.getExe bookmarks} >said
            diff said ${bookmarks.src}/examples/bookmarks/expected.out
            touch $out
          '';
        }
      );
    };
}
