# Changelog

Writes the notes of the next release at the top of `CHANGELOG.md`: what the commits since the last tag add and fix, from
subjects that follow [Conventional Commits](https://www.conventionalcommits.org). Without an argument, it works on a
small repository that it makes in a temporary directory.

## What it demonstrates

- **A command line described once.** The options of [`main`](src/main.i) are a schema, and the program is a procedure
  of `std/rpc`: from them `std/rpc/cli` makes the parser, the help, the messages about wrong arguments, and the completions
  of the shell.
- **Other programs as a service.** [`git`](src/git.i) asks Git through `#Commands`, so its type shows that it runs a
  program, and a test answers in place of Git with `commands.fixed`. A status that means something, such as that of
  `git describe` when there is no tag, is a case of the failure that `output` raises.
- **Files and temporary directories.** A directory of `files.temporary_directory` is removed with its contents when the
  scope ends, and the changelog is written beside its place and moved there.
- **A core without effects.** [`notes`](src/notes.i) computes text from text, and its tests need no services.

## Modules

| Module | Contents |
|---|---|
| [`main`](src/main.i) | reading the repository and writing the changelog |
| [`git`](src/git.i) | what the program asks of Git |
| [`notes`](src/notes.i) | the section of a release, the next version, and where the section goes |
| [`demo`](src/demo.i) | a repository with a release and the commits after it |

It needs `git`.

```console
$ i run examples/changelog
$ i run examples/changelog -- --dry-run path/to/a/repository
$ i run examples/changelog -- --help
$ i test examples/changelog
```
