# The i language server

Run `make -j8` in the repository root, then start `bin/i lsp` from an editor. The
[Visual Studio Code extension](../../editors/vscode) does this in a trusted workspace.
Opening a project can fetch its dependencies and run its macros.

## One compilation per snapshot

- [The server](src/server.i) owns the open documents and the queue of requests. It reads
  JSON-RPC over standard input. The [framing code](src/framing.i) counts UTF-8 bytes.
  [A C function](src/framing.c) waits for a chunk of bytes with the runtime scheduler.
- [The analyzer](src/worker.i) runs in a child process. It uses the compiler's
  [package loader](../../compiler/src/packages.i), [analysis](../../compiler/src/analysis.i)
  and [formatter](../../compiler/src/formatting.i). A [file service](src/documents.i)
  overlays the open documents on disk, including new files and folders.
- A change ends the scope of the previous analyzer, including its child processes and
  queues. Pending requests follow the latest version. An expansion has ten seconds to run.
- [The index](src/index.i) records the source positions of definitions and uses, including
  names that disappear in an expansion. Positions count UTF-16 code units. The
  [protocol](src/protocol.i) converts the compiler's one-based positions to zero-based ones.
- [Rename](src/rename.i) finds references by the file and position of a definition.
  [A second view](src/recheck.i) checks the edits for errors and name capture before the
  client receives them. Neither renaming nor [completing a field](src/members.i) edits a file.
- [Diagnostic links](src/diagnostics.i) come from the headings of [the specification](../../SPEC.md).
  The compiler reads the headings when it builds the server.

## Tests

Run `bin/i test tools/ilsp --fresh` for framing and document tests and
`python3 tests/editor.py` for the public protocol. The [index test](../../tests/inspection)
checks the names in the repository against the scanner.
