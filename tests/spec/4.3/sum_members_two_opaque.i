// spec: 4.3, 7.1
// expect: compile-error E0239

// A type test sees every opaque type as one type constructor, so a sum of two
// opaque types is an error at the definition.
E1 = Opaque
E2 = Opaque
T = E1 | E2

main = () { () }
