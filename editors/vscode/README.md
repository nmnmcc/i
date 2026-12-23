# i for Visual Studio Code

Highlighting for i and for the C#, F#, and HTML regions, and a client of `i lsp`.

| In | Diagnostics | Completion | Hover | Go to definition |
|---|---|---|---|---|
| i code | first error | top-level names | types of top-level names | top-level definitions |
| C# and F# regions | first error | yes | yes | in the region, and to the i definitions that it calls |
| HTML regions | | through the HTML support of Visual Studio Code | | |

The extension formats a `.i` file when you save it, in the [one layout](../../src/I.Cli/README.md#layout) of `i fmt`,
and indents with tabs.

Refactoring, code fixes, analyzers, and debugging are not provided.

The extension turns off color decorators in `.i` files. Visual Studio Code otherwise takes a name such as `#Add` or
`#Face` for a color.

## Run from the repository

```console
$ dotnet build
$ cd editors/vscode && npm install
$ code --extensionDevelopmentPath="$PWD" ../../examples
```

Set `i.server.command` to `["dotnet", "<repository>/src/I.Cli/bin/Debug/net11.0/i.dll", "lsp"]`.

The server checks the program on every change. Macros and language plug-ins run when it does, so the server does not
start in an untrusted workspace.
