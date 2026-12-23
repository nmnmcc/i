// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What every module imports without writing it. A definition or an import with the same name hides an item.

(
	(if, not, show, compare, hash, to_float, to_int) = std/core,
	(print) = std/io,
	(Option, #Some, #None) = std/options,
	(Result, #Ok, #Error) = std/results,
	(raise, catch) = std/failures,
	(Step, #Done, #Wait, start) = std/coroutines,
	(List, #Nil, #Cons) = std/lists,
	(#Map) = std/maps,
	(#Set) = std/sets,
	(#State) = std/states,
	(#Random) = std/random,
	std/arrays,
	std/strings,
	std/math,
	std/testing,
)
