// SPDX-License-Identifier: GPL-3.0-or-later

// A generator: it pauses with each number.

(
	count,
	print_all,
)

// count calls 'action' with each number from 'from' to 'to', in ascending order.
count = [N](from : Int, to : Int, action : (Int) <- (..N) -> ()) -> () {
	@if(from <= to, {
		action(from)
		count(from + 1, to, action)
	}, ())
}

// print_all prints each number with which a generator pauses, until it ends.
print_all : (Step[Int, (), ()]) <- (#Console) -> () =
	  (#Done(_)) { () }
	& (#Wait(value, resume)) {
		print(show(value))
		print_all(resume(()))
	}
