# A ray tracer

Draws three spheres in ASCII, after *Ray Tracing in One Weekend*. It shows nominal types taken apart by patterns, a
union of materials with one branch of a function for each, `Option` for a ray that hits nothing, and pseudo-random
numbers as a service, so that no function passes the generator along by hand. The same seed gives the same picture.

| Module | Contents |
|---|---|
| [`vectors`](src/vectors.i) | vectors and the operations on them |
| [`chance`](src/chance.i) | random numbers that the caller provides |
| [`scene`](src/scene.i) | what is in the picture, and how light meets it |
| [`picture`](src/picture.i) | the rays of the camera |
| [`main`](src/main.i) | the entry point, which provides the generator |

```console
$ i run examples/raytracer
```
