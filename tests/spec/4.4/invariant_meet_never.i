// spec: 4.4
// expect: pass

// Two forms of one type constructor whose parameter does not change meet
// in `Never` when the arguments are not equal; this is not an error and
// does not make the arguments equal (T12). Only a union of them is.
Inv(A) = (put = (A) -> A)

written = (x : { Inv(Int) & Inv(String) }) { 1 }

int = (x : Inv(Int)) { x }

string = (x : Inv(String)) { x }

inferred = (x) {
	int(x)
	string(x)
}

main = () {
	assert(written == written)
	assert(inferred == inferred)
}
