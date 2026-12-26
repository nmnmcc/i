# i for Visual Studio Code

Highlighting for i and for the regions of `csharp`, `fsharp`, and `html`, and a client of `i lsp`.

| In | Diagnostics | Completion | Hover | Go to definition | References and rename |
|---|---|---|---|---|---|
| i code | all errors | yes | yes | yes | yes, also in the regions that call a function |
| C# and F# regions | all errors | yes | yes | in the region, and to the i definitions that it calls | of i functions |
| regions of a language that is written in i | all errors | of the i code in them | of the i names in them | yes | yes, with the i code |
| `html` regions | | through the HTML support of Visual Studio Code | | | |

In i code, this works for every name, wherever it is written: imports, exports, labels, types, patterns, macros, and
what `std` defines. There is also:

- Completion offers names that the file does not import yet, and adds the import.
- Rename tries the change first. It refuses a name that would cause an error or give another name a new meaning, and
  says why.
- A module has the path of its file. When you rename or move a file or a directory in the explorer, the imports follow.
- Quick fixes import a missing name, remove an unused import, and mark an unused parameter with `_`. To remove all
  unused imports, select **Organize Imports**.
- **Run** above an entry point and **Run test** above a test start `i run` and `i test` in the terminal.
- Names have the color of what they denote. While you hold Ctrl+Alt (Ctrl+Option on macOS), the editor shows the types
  that the compiler inferred.
- The code of an error is a link to the section of the specification that explains it.

The extension formats a `.i` file when you save it, in the [one layout](../../src/I.Cli/README.md#layout) of `i fmt`,
and indents with tabs.

Refactoring and code fixes in regions, analyzers, and debugging are not provided.

The extension turns off color decorators in `.i` files. Visual Studio Code otherwise takes a name such as `#Add` or
`#Face` for a color.

## Run from the repository

The extension is a package of the pnpm workspace at the root of the repository, and does not start without its
dependencies. The development environment installs them when you enter it; without it, run `pnpm install`.

```console
$ dotnet build
$ code --extensionDevelopmentPath="$PWD/editors/vscode" examples
```

To install the extension from the repository instead, also on a remote machine, run **Developer: Install Extension from
Location...** and choose this directory.

In the development environment, `i` is the compiler of the repository, so the default `i.server.command` works when the
direnv extension loads the environment. Without it, set `i.server.command` to
`["dotnet", "<repository>/src/I.Cli/bin/Debug/net11.0/i.dll", "lsp"]`.

A language that is written in i needs nothing for the editor: it says where its syntax comes from, with `parse` and `at` of
`#Compiler` (Section 7.1 of the [specification](../../SPEC.md)). Completion offers the names of i, and not the words of the
language itself. The extension does not color these words either.

The server checks the program on every change. Macros and languages run when it does, so the server does not
start in an untrusted workspace.
