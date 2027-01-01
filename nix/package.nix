# SPDX-License-Identifier: GPL-3.0-or-later
{
  lib,
  clangStdenv,
  callPackage,
  fetchurl,
  perl,
  tzdata,
  sourceCommit ? null,
  bootstrapCompiler ? null,
}:

let
  platform = clangStdenv.hostPlatform;
  fromSource = bootstrapCompiler == null;
  cc = "${clangStdenv.cc}/bin/clang";
  lines = lib.splitString "\n" (builtins.readFile ../build-aux/sources);
  archives = builtins.filter (line: line != "" && !(lib.hasPrefix "#" line)) lines;
  fetch =
    line:
    let
      fields = lib.splitString " " line;
      name = builtins.elemAt fields 0;
      sha256 = builtins.elemAt fields 1;
      url = builtins.elemAt fields 2;
    in
    lib.nameValuePair "${name}_SOURCE" (fetchurl {
      inherit url sha256;
    });
  inputs = builtins.listToAttrs (map fetch archives);
  sources = lib.fileset.fileFilter (
    file:
    file.name == "i.toml"
    || builtins.any file.hasExt [
      "c"
      "h"
      "i"
    ]
  );
in
clangStdenv.mkDerivation (finalAttrs: {
  pname = "i";
  version =
    lib.removeSuffix "\n" (builtins.readFile ../VERSION)
    + lib.optionalString (sourceCommit != null) "+${sourceCommit}";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../Makefile
      ../build-aux
      ../LICENSE
      ../RUNTIME-EXCEPTION
      ../THIRD-PARTY-NOTICES.md
      ../SPEC.md
      ../VERSION
      (
        if fromSource then
          sources ../compiler
        else
          lib.fileset.difference (sources ../compiler) (lib.fileset.maybeMissing ../compiler/seed)
      )
      (sources ../runtime)
      (sources ../pkgs)
      (sources ../tools/pm)
      (sources ../tools/ilsp)
    ];
  };

  nativeBuildInputs = [ perl ];
  enableParallelBuilding = true;
  dontConfigure = true;
  env = removeAttrs inputs (lib.optional (!platform.isMusl) "UCONTEXT_SOURCE") // {
    I_CACHE = "off";
  };
  makeFlags = [
    "CC=${cc}"
    "DEFAULT_CC=${cc}"
    "PREFIX=$(out)"
    "MUSL=${if platform.isMusl then "yes" else "no"}"
  ]
  ++ lib.optional (!fromSource) "BOOTSTRAP=${lib.getExe bootstrapCompiler}"
  ++ lib.optional platform.isLinux "ZONEINFO=${tzdata}/share/zoneinfo"
  ++ lib.optionals platform.isGnu [
    "STATIC_LIBC=yes"
    "STATIC_LIBDIR=${clangStdenv.cc.libc.static}/lib"
  ];

  # The previous compiler is a build input only.
  disallowedReferences = lib.optional (!fromSource) bootstrapCompiler;
  doCheck = true;
  checkTarget = "reproduce";

  # The Darwin strip hook runs ranlib again without -D. Its archive
  # indexes would otherwise record the user that ran this build.
  postFixup = lib.optionalString platform.isDarwin ''
    "$RANLIB" -D "$out"/lib/i/bin/*.a
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck
    echo 'main = () { print("ok") }' > "$TMPDIR/hello.i"
    "$out/bin/i" build "$TMPDIR/hello.i" -o "$TMPDIR/program"
    test "$("$TMPDIR/program/hello")" = ok
    ${lib.optionalString platform.isLinux ''
      for binary in "$out/bin/i" "$out/lib/i/bin/ilsp" "$TMPDIR/program/hello"; do
        readelf -l "$binary" > "$TMPDIR/headers"
        if grep -q INTERP "$TMPDIR/headers"; then
          echo "Expected a static executable at $binary" >&2
          exit 1
        fi
      done
    ''}
    runHook postInstallCheck
  '';

  passthru.buildProgram = callPackage ./build-program.nix { i = finalAttrs.finalPackage; };

  meta = {
    description = "Native compiler and tools for the i programming language";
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
