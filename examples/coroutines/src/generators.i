// SPDX-License-Identifier: GPL-3.0-or-later

// A generator: the body pauses with each number.

(
	count,
	print_all,
)

count = (from : Int, to : Int, yield : (Int) -> ()) {
	from > to |> (#True()) { () } & (#False()) {
		yield(from)
		count(from + 1, to, yield)
	}
}

print_all : (Step[Int, (), ()]) <- (#Console) -> () = (#Done(_)) { () } & (#Wait(value, resume)) {
	print(show(value))
	print_all(resume(()))
}
