// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The standard library. It is an ordinary block that encloses the files of a program.

// Optional values and results.
#Some(A) = (A)
#None = ()
Option(A) = #Some(A) | #None
#Ok(A) = (A)
#Error(E) = (E)

// Lists.
#Nil = ()
#Cons(A) = (A, List(A))
List(A) = #Nil | #Cons(A)

// Coroutines [5.4].
#Done(A) = (A)
#Wait(O, I, A) = (O, (I) -> Step(O, I, A))
Step(O, I, A) = #Done(A) | #Wait(O, I, A)

start = <O, I, A, N>(body : ((O) -> I) <- (..N) -> A) -> Step(O, I, A) {
	coroutine : <X, Y, Z, R, M>(((X) -> Y) <- (..M) -> Z, (Z) -> R, (X, (Y) -> R) -> R) <- (..M) -> R = @extern("i.coroutine")
	coroutine(
		body,
		(value : A) -> Step(O, I, A) { #Done(value) },
		(output : O, resume : (I) -> Step(O, I, A)) -> Step(O, I, A) { #Wait(output, resume) })
}

// Failures [5.5].
raise = <E>(error : E) <- (fail : #Fail(E)) { fail.raise(error) }

catch = <A, E, N>(body : () <- (..N, #Fail(E)) -> A) -> #Ok(A) | #Error(E) {
	escape : <X, R, M>(((X) -> Never) <- (..M) -> R, (X) -> R) <- (..M) -> R = @extern("i.escape")
	escape(
		(exit : (E) -> Never) -> #Ok(A) | #Error(E) { #Ok(body() <- (#Fail(raise = exit))) },
		(error : E) -> #Ok(A) | #Error(E) { #Error(error) })
}

// Arrays.
array = {
	map : <A, B, N>(Array(A), (A) <- (..N) -> B) <- (..N) -> Array(B) = @extern("i.map")
	fold : <A, B, N>(Array(A), B, (B, A) <- (..N) -> B) <- (..N) -> B = @extern("i.fold")
	length : <A>(Array(A)) -> Int = @extern("i.length")
	at : <A>(Array(A), Int) -> A = @extern("i.at")
	append : <A>(Array(A), Array(A)) -> Array(A) = @extern("i.append")
	slice : <A>(Array(A), Int, Int) -> Array(A) = @extern("i.slice")
	range : (Int, Int) -> Array(Int) = @extern("i.range")
	get = <A>(items : Array(A), index : Int) -> Option(A) {
		index >= 0 && index < length(items) |> (#True()) { #Some(at(items, index)) } & (#False()) { #None() }
	}
	(map = map, fold = fold, length = length, get = get, append = append, slice = slice, range = range)
}

// Text and numbers.
text = {
	codes : (String) -> Array(Int) = @extern("i.code")
	fromCodes : (Array(Int)) -> String = @extern("i.text")
	(codes = codes, fromCodes = fromCodes)
}

show : <A>(A) -> String = @extern("i.show")
toFloat : (Int) -> Float = @extern("i.toFloat")
toInt : (Float) -> Int = @extern("i.toInt")
print : (String) -> () = @extern("System.Console.WriteLine")
