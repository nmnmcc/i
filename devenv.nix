{ pkgs, lib, config, inputs, ... }:

{
  apple.sdk = null;

  languages.dotnet = {
    enable = true;
    lsp.enable = true;

    version = "11_0";
  };

  languages.javascript = {
    enable = true;
    package = pkgs.nodejs_26;
    pnpm = {
      enable = true;
      install.enable = true;
    };
  };

  # What programs load while they run: the driver of SQLite and the time zones. NixOS has these in no common place, and a
  # native program that is linked here does not look for libraries in those of other systems. macOS brings its own.
  env = lib.optionalAttrs pkgs.stdenv.isLinux {
    LD_LIBRARY_PATH = lib.makeLibraryPath [ pkgs.sqlite ];
    TZDIR = "${pkgs.tzdata}/share/zoneinfo";
  };

  # The compiler in this repository. The command builds it first; an up-to-date build takes about a second.
  scripts.i = {
    description = "Compile, run, and check i programs.";
    exec = ''
      set -euo pipefail
      root=${lib.escapeShellArg config.devenv.root}
      dotnet build "$root/src/I.Cli" -c Release -v quiet --nologo -clp:NoSummary >&2
      exec dotnet "$root/src/I.Cli/bin/Release/net11.0/i.dll" "$@"
    '';
  };

  # 'i publish' links with clang, or with gcc where there is no clang. Without one of its own, the shell would use that of
  # the system, and a native program would be linked against other libraries than those that the shell has. macOS uses
  # the Command Line Tools of Xcode.
  # 'tools/package.sh' writes the archives for Windows with zip.
  packages = [ pkgs.git pkgs.nixfmt pkgs.zip ] ++ lib.optionals pkgs.stdenv.isLinux [ pkgs.clang ];
}
