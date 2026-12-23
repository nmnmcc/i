# Packages

A program of two packages. `i.toml` names the packages that a package depends on by their directories, and a module
imports another by its path: the name of the package, then the file under `src`.

| Module | Contents |
|---|---|
| [`main`](src/main.i) | the entry point, which uses the package `geometry` |

```console
$ i run examples/packages
```

The package [`geometry`](geometry) has one module, [`shapes`](geometry/src/shapes.i).
