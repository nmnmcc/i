// spec: 4.3
// expect: compile-error E0239

// Data of one shape is one type constructor, also after names are expanded.
Two = { (String, String) }
P = (Int, Int) | Two

main = () { () }
