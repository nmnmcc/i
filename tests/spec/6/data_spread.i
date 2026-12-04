// spec: 6.4
// expect: pass
// A spread gives the parts of its value where it is written: its positions
// come next in the numbering, and its labels are added. A label written
// after a spread may replace a label of that spread.
main = () {
	pair = (1, 2)
	assert((0, ..pair, 3) == (0, 1, 2, 3))
	assert((..pair, ..pair).3 == 2)
	t = (a = 1, b = "b")
	assert((c = 0, ..t) == (a = 1, b = "b", c = 0))
	assert((..t, b = "c") == (a = 1, b = "c"))
	()
}
