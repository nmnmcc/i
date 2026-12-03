// spec: 7.1
// expect: compile-error E0510
// A labelled part of a constructor's data is matched only by its label:
// there is no shorthand for `name = name`.
User = (name = String, age = Int)
age_of = (User(age, name)) { age }
main = () { () }
