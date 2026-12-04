// spec: 4.4
// expect: compile-error E0501

// A parameter whose upper bounds meet in `Never` takes no value: giving it
// a value of one of the forms is a type error at the call (T12).
Inv(A) = (put = (A) -> A)

int = (x : Inv(Int)) { x }

string = (x : Inv(String)) { x }

inferred = (x) {
	int(x)
	string(x)
}

main = () {
	value : Inv(Int) = Inv(put = (n : Int) { n })
	inferred(value)
	()
}
