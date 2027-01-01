# SPDX-License-Identifier: GPL-3.0-or-later
#
# Builds a project of i into a program. A project's Git dependencies are fetched by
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
  cacert,
  gitMinimal,
  pkg-config,
  i,
}:

{
  pname,
  version,
  src,
  depsHash ? null,
  # The directory of the project in 'src'.
  projectRoot ? ".",
  meta ? { },
  nativeBuildInputs ? [ ],
  ...
}@args:

let
  environment = ''
    export HOME=$TMPDIR/home
    export I_CACHE=off
    mkdir -p "$HOME"
  '';

  # The files that decide what a project depends on. The build compares those of 'src' with those that the dependencies
  # were fetched with, so that a stale 'depsHash' cannot pass unnoticed.
  decisive = [
    "i.toml"
    "i.lock"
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
      export I_PACKAGES=$out/git
      mkdir -p "$out/git" "$out/decisive"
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
      pkg-config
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
          export I_PACKAGES=$TMPDIR/git
        ''}
        i build ${lib.escapeShellArg projectRoot} --release -o "$TMPDIR/program" || {
          ${lib.optionalString (depsHash == null) ''
            if grep -q 'git *=' ${lib.escapeShellArg projectRoot}/i.toml; then
              echo "hint: the project has Git dependencies, so set depsHash, to lib.fakeHash at first." >&2
            fi
          ''}
          exit 1
        }
        runHook postBuild
      '';

    installPhase =
      args.installPhase or ''
        runHook preInstall
        mkdir -p "$out/bin"
        install -m755 "$TMPDIR/program/"* "$out/bin/"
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
