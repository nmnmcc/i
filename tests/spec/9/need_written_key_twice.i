// spec: 3, 9.2
// expect: compile-error E0228

// A written need has each key once; only inference merges needs. Two
// `Clock` items in one written need are an error, as two `Clock` items in a
// service pattern are.
Clock = (now = () -> Int)
f : () <- (Clock, Clock) -> Int = () <- (c : Clock) { c.now() }
