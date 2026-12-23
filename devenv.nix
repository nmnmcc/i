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

  packages = [ pkgs.git pkgs.nixfmt ];
}
