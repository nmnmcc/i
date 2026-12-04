// spec: 4.8, 9.2
// expect: compile-error E0515

// N is rigid in a written polymorphic type (§4.6). It may carry Clock and it
// does not state Clock, so providing Clock here would replace the Clock that
// the caller passes in N (§4.8 rule 5b).
Clock = (now = () -> Int)
f : <N>(() <- N -> Int) <- N -> Int = (body) { body() <- (Clock(now = () { 1 })) }
