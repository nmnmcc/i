# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds a project of i into a program. The packages that it depends on, from git repositories and NuGet, are fetched by
# a derivation of their own, whose hash is 'depsHash', as 'vendorHash' of 'buildGoModule' is:
#
#     i.buildProgram {
#       pname = "hello";
#       version = "1.0.0";
#       src = ./.;
#       depsHash = lib.fakeHash; # Build once, and take the hash that the error names. 'null' without dependencies.
#     }
{
  lib,
  stdenvNoCC,
  makeWrapper,
  cacert,
  gitMinimal,
  dotnetCorePackages,
  icu,
  sqlite,
  tzdata,
  i,
}:

{
  pname,
  version,
  src,
  depsHash,
  # The directory of the project in 'src'.
  projectRoot ? ".",
  meta ? { },
  nativeBuildInputs ? [ ],
  ...
}@args:

let
  runtime = dotnetCorePackages.aspnetcore_11_0;

  # MSBuild reads properties from the environment. NuGet asks its sources for known vulnerabilities, which a sandbox
  # cannot reach.
  environment = ''
    export HOME=$TMPDIR/home
    export NuGetAudit=false
    mkdir -p "$HOME"
  '';

  # The files that decide what a project depends on. The build compares those of 'src' with those that the dependencies
  # were fetched with, so that a stale 'depsHash' cannot pass unnoticed.
  decisive = [
    "i.toml"
    "i.lock"
    "packages.lock.json"
  ];

  dependencies = stdenvNoCC.mkDerivation {
    name = "${pname}-${version}-dependencies";
    inherit src;

    nativeBuildInputs = [
      i
      cacert
      gitMinimal
    ];

    dontConfigure = true;

    buildPhase = ''
      runHook preBuild
      ${environment}
      export I_PACKAGES=$out/git NUGET_PACKAGES=$out/nuget
      mkdir -p "$out/git" "$out/nuget" "$out/decisive"
      i fetch ${lib.escapeShellArg projectRoot}
      for file in ${toString decisive}; do
        if [ -f ${lib.escapeShellArg projectRoot}/$file ]; then cp ${lib.escapeShellArg projectRoot}/$file "$out/decisive/"; fi
      done
      runHook postBuild
    '';

    dontInstall = true;
    # A derivation with a fixed output cannot refer to the store.
    dontFixup = true;

    impureEnvVars = lib.fetchers.proxyImpureEnvVars;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = depsHash;
  };
in
stdenvNoCC.mkDerivation (
  removeAttrs args [
    "depsHash"
    "projectRoot"
    "meta"
  ]
  // {
    nativeBuildInputs = nativeBuildInputs ++ [
      i
      makeWrapper
    ];

    dontConfigure = args.dontConfigure or true;

    buildPhase =
      args.buildPhase or ''
        runHook preBuild
        ${environment}
        ${lib.optionalString (depsHash != null) ''
          for file in ${toString decisive}; do
            if ! cmp -s ${lib.escapeShellArg projectRoot}/$file ${dependencies}/decisive/$file \
              && { [ -f ${lib.escapeShellArg projectRoot}/$file ] || [ -f ${dependencies}/decisive/$file ]; }; then
              echo "error: $file changed since the dependencies were fetched. Set depsHash to lib.fakeHash, and take the hash that the next build names." >&2
              exit 1
            fi
          done
          cp -r --no-preserve=mode ${dependencies}/git "$TMPDIR/git"
          cp -r --no-preserve=mode ${dependencies}/nuget "$TMPDIR/nuget"
          export I_PACKAGES=$TMPDIR/git NUGET_PACKAGES=$TMPDIR/nuget
        ''}
        i build ${lib.escapeShellArg projectRoot} --release -o "$TMPDIR/program" || {
          ${lib.optionalString (depsHash == null) ''
            if grep -q '^\[dependencies\]' ${lib.escapeShellArg projectRoot}/i.toml; then
              echo "hint: the project has dependencies, so set depsHash, to lib.fakeHash at first." >&2
            fi
          ''}
          exit 1
        }
        runHook postBuild
      '';

    installPhase =
      args.installPhase or ''
        runHook preInstall
        mkdir -p "$out/lib/$pname" "$out/bin"
        cp -r "$TMPDIR/program/." "$out/lib/$pname/"
        # The assembly of the program is the one that says which runtime it runs on. It is named as the project is.
        for configuration in "$out/lib/$pname"/*.runtimeconfig.json; do
          name=$(basename "$configuration" .runtimeconfig.json)
          rm -f "$out/lib/$pname/$name"
          makeWrapper ${runtime}/bin/dotnet "$out/bin/$name" \
            --add-flags "$out/lib/$pname/$name.dll" \
            --set DOTNET_ROOT ${runtime}/share/dotnet \
            --suffix LD_LIBRARY_PATH : ${
              lib.makeLibraryPath [
                sqlite
                icu
              ]
            } ${lib.optionalString stdenvNoCC.hostPlatform.isLinux "--set-default TZDIR ${tzdata}/share/zoneinfo"}
        done
        runHook postInstall
      '';

    meta = {
      mainProgram = pname;
      inherit (i.meta) platforms;
    }
    // meta;

    passthru = (args.passthru or { }) // {
      inherit dependencies;
    };
  }
)
