# Geometry

Shapes and their areas, for [`examples/packages`](..), which shows how a program uses a package by its directory. Add it
with the line below in `i.toml`:

```toml
[dependencies]
geometry = { path = "geometry" }
```

A program that uses it:

```i
(
	(#Circle) = geometry/shapes,
)

main = () { print(show(shapes.area(#Circle(radius = 1.0)))) }
```

| Module | Contents |
|---|---|
| [`shapes`](src/shapes.i) | what the package offers: the shapes and `area` |
| [`shapes/circle`](src/shapes/circle.i) | circles, and their area |
| [`shapes/square`](src/shapes/square.i) | squares, and their area |

`shapes/circle` and `shapes/square` are parts of `shapes`, so other packages import `geometry/shapes`. The parts can
change without a change to a program that uses the package.
