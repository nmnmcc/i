# SPDX-License-Identifier: GPL-3.0-or-later
#
# The i toolchain, built from the sources of this repository. 'deps.json' records the NuGet packages of the build. After
# a change of those, write it again in the root of the repository:
#
#     nix build .#default.fetch-deps && ./result nix/deps.json
{
  lib,
  stdenv,
  callPackage,
  buildDotnetModule,
  dotnetCorePackages,
  sqlite,
  tzdata,
  # The commit of the sources, if known. It is part of the version, as in a release.
  sourceCommit ? null,
}:

let
  # 'i' runs 'dotnet' to build programs, so it needs the SDK, not only a runtime.
  sdk =
    dotnetCorePackages.sdk_11_0
      or (throw "i needs the .NET 11 SDK, which this version of nixpkgs does not have.");

  version = lib.head (
    builtins.match ".*<Version>([^<]*)</Version>.*" (builtins.readFile ../src/I.Cli/I.Cli.fsproj)
  );
in
buildDotnetModule (finalAttrs: {
  pname = "i";
  version = version + lib.optionalString (sourceCommit != null) "+${sourceCommit}";

  src = lib.cleanSourceWith {
    name = "i-source";
    src = lib.fileset.toSource {
      root = ../.;
      fileset = lib.fileset.unions [
        ../.editorconfig
        ../Directory.Build.props
        ../Directory.Build.targets
        ../Directory.Packages.props
        ../LICENSE
        ../RUNTIME-EXCEPTION
        ../THIRD-PARTY-NOTICES.md
        ../SPEC.md
        ../pkgs
        ../src
        ../tools/pm
      ];
    };
    # Outputs of builds in the working tree.
    filter =
      path: type:
      !(
        type == "directory"
        && lib.elem (baseNameOf path) [
          "bin"
          "obj"
        ]
      );
  };

  # The packages of 'deps.json' record no content hash, which NuGet would compare with that of the lock of the package
  # manager. Nix checks each package against 'deps.json', and NuGet still takes the versions that the lock records.
  postPatch = ''
    sed -i 's|"contentHash": "[^"]*"|"contentHash": ""|' tools/pm/packages.lock.json
  '';

  projectFile = "src/I.Cli/I.Cli.fsproj";
  nugetDeps = ./deps.json;
  dotnet-sdk = sdk;
  # The same files as the SDK, without the hooks for builds of nixpkgs, which would add perl to the toolchain.
  dotnet-runtime = sdk.unwrapped;

  # Compiled ahead of time, as a release is, so that it starts faster.
  dotnetFlags = [ "-p:PublishReadyToRun=true" ];

  executables = [ "i" ];

  # The driver of SQLite, which programs load while they run.
  runtimeDeps = [ sqlite ];

  # NixOS and other systems have the time zones in different places.
  makeWrapperArgs = lib.optionals stdenv.hostPlatform.isLinux [
    "--set-default"
    "TZDIR"
    "${tzdata}/share/zoneinfo"
  ];

  postInstall = ''
    cp LICENSE RUNTIME-EXCEPTION THIRD-PARTY-NOTICES.md "$out/lib/i/"
  '';

  passthru.buildProgram = callPackage ./build-program.nix { i = finalAttrs.finalPackage; };

  meta = {
    description = "A statically typed language for .NET";
    homepage = "https://github.com/nmnmcc/i";
    changelog = "https://github.com/nmnmcc/i/releases";
    license = lib.licenses.gpl3Plus;
    mainProgram = "i";
    platforms = [
      "x86_64-linux"
      "aarch64-linux"
      "aarch64-darwin"
    ];
  };
})
