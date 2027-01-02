// SPDX-License-Identifier: GPL-3.0-or-later

// Divide a function into a head, which C puts where the function is called, and the rest. A recursive function often begins
// with a simple case, such as an empty tree, and about half of its calls end there. They need no call in C then.

(
	(#Arm, #Arms, #Choose, #Compute, #Do, #Look, #Return, #Test, #Use, Piece, Step) = compiler/emit/code,
)

(
	divide,
)

// The most steps of a head, because each caller has a copy of it.
limit = 6

// A head does not change which slots have a value before it has found its case.
keeps = (p : Piece) -> Bool { p |> (u : #Use) { u.mode != "move" } & (_) { #True() } }

pure = (s : Step) -> Bool {
	s
	|> (_ : #Look) { #True() }
	 & (x : #Compute) { x.test == "" && arrays.all(x.code, keeps) }
	 & (x : #Test) { arrays.all(x.code, keeps) }
	 & (_) { #False() }
}

// simple means that steps only look at values, and then return.
simple = (steps : Array[Step]) -> Bool {
	last = arrays.length(steps) - 1
	last >= 0 && last < limit && arrays.all(arrays.take(steps, last), pure) && { arrays.at(steps, last) |> (_ : #Return) { #True() } & (_) { #False() } }
}

// divide returns the steps of the head and those of the rest, which begins again. The head comes to its end if its case does
// not apply.
divide = (steps : Array[Step]) -> Option[(Array[Step], Array[Step])] {
	last = arrays.length(steps) - 1
	before = arrays.take(steps, last)
	plain = (s : Step) -> Bool { pure(s) && { s |> (_ : #Test) { #False() } & (_) { #True() } } }
	@if(last < 0 || last > limit || not(arrays.all(before, plain)), #None(), {
		arrays.at(steps, last)
		|> (#Choose(test = test, yes = yes, no = #Some(no))) {
			case = (code : Array[Piece], found : Array[Step], other : Array[Step]) {
				#Some((arrays.append(before, arrays.of(#Choose(test = code, yes = found, no = #None()))), arrays.append(before, other)))
			}
			@if(not(arrays.all(test, keeps)), #None(), {
				@if(simple(yes), case(test, yes, no), {
					@if(simple(no), case(arrays.concat(arrays.of(arrays.of("!("), test, arrays.of(")"))), no, yes), #None())
				})
			})
		}
		 & (#Arms(arms = arms, first = first, done = done)) {
			arm = arrays.at(arms, 0)
			@if(arrays.length(arms) == 1, {
				options.map(divide(arm.steps), ((head, rest)) {
					inner = arrays.of[Step](#Arms(arms = arrays.of(#Arm(..arm, steps = rest)), first = first, done = done))
					(arrays.append(before, head), arrays.append(before, inner))
				})
			}, @if(not(simple(arm.steps)), #None(), {
				label = arrays.of[Step](#Do(code = arrays.of(arm.miss <> ":;\n")))
				others = arrays.of[Step](#Arms(arms = arrays.skip(arms, 1), first = first, done = done))
				#Some((arrays.concat(arrays.of(before, arm.steps, label)), arrays.append(before, others)))
			}))
		 }
		 & (_) { #None() }
	})
}
