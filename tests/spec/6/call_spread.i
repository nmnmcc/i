// spec: 6.4, 6.6
// expect: pass
// A call passes the data in its brackets, so a spread may be anywhere in
// it: its positions come next in the numbering.
sum = (a : Int, b : Int, c : Int) { a * 100 + b * 10 + c }

main = () {
	t = (1, 2)
	u = (1, 2, 3)
	assert(sum(0, ..t) == 12)
	assert(sum(..t, 3) == 123)
	assert(sum(..u) == 123)
	assert({ 2 |> sum(..t) } == 212)
	()
}
