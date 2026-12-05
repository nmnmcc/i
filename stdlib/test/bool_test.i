(
	testlib = (test) = i/test
	i/core
	bool = i/bool
	order = (Less, Equal, Greater) = i/order
)

test("negate_true_test", () {
	assert(
		core.not(bool.not(True())),
	)
	()
})

test("negate_false_test", () {
	assert(bool.not(False()))
	()
})

test("exclusive_or_true_true_test", () {
	assert(
		core.not(bool.xor(True(), True())),
	)
	()
})

test("exclusive_or_false_false_test", () {
	assert(
		core.not(bool.xor(False(), False())),
	)
	()
})

test("exclusive_or_true_false_test", () {
	assert(bool.xor(True(), False()))
	()
})

test("exclusive_or_false_true_test", () {
	assert(bool.xor(False(), True()))
	()
})

test("xnor_false_false_test", () {
	assert(bool.xnor(False(), False()))
	()
})

test("xnor_false_true_test", () {
	assert(
		core.not(bool.xnor(False(), True())),
	)
	()
})

test("xnor_true_false_test", () {
	assert(
		core.not(bool.xnor(True(), False())),
	)
	()
})

test("xnor_true_true_test", () {
	assert(bool.xnor(True(), True()))
	()
})

test("to_string_true_test", () {
	assert(bool.to_string(True()) == "True")
	()
})

test("to_string_false_test", () {
	assert(bool.to_string(False()) == "False")
	()
})

test("compare_test", () {
	assert(bool.compare(False(), True()) == Less())
	assert(bool.compare(True(), True()) == Equal())
	assert(bool.compare(True(), False()) == Greater())
})

test("to_int_test", () {
	assert(bool.to_int(True()) == 1)
	assert(bool.to_int(False()) == 0)
})
