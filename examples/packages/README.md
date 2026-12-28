# Packages

A program of two packages. `i.toml` names the packages that a package depends on by their directories, and a module
imports another by its path: the name of the package, then the file under `src`.

| Module | Contents |
|---|---|
| [`main`](src/main.i) | the entry point, which uses the package `geometry` |

```console
$ i run examples/packages
```

The package [`geometry`](geometry) shows how a module grows. `shapes` is the module that others import, and the
directory of the same name beside it has its parts. `shapes` exports what is meant for others, including names that it
imports from the parts, so the parts can change without a change to `main`.
