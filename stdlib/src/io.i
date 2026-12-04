//// The standard service. A program that prints imports `Io` from
//// this module and takes it from the environment of its entry point.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#iio--new.
(
	Io(..)
)

/// The host service that prints: `print` writes the text and a line feed
/// to the standard output. `i run`, `i test`, and the WASI target give it;
/// any other host gives it like any host service.
@import("i:io/v1", "now")
Io = (print = (String) -> ())
