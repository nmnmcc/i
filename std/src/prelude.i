// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What every module imports without writing it. A definition or an import with the same name hides an item.

(
	(if, not, show, compare, hash, to_float, to_int) = std/core,
	(print, #Console) = std/console,
	(#Files) = std/files,
	(#Clock) = std/clock,
	(#Random) = std/random,
	(#Process) = std/process,
	(#Log) = std/log,
	(Option, #Some, #None) = std/options,
	(Result, #Ok, #Error) = std/results,
	(raise, catch, ensure) = std/failures,
	(Step, #Done, #Wait, start) = std/coroutines,
	(List, #Nil, #Cons) = std/lists,
	(#Map) = std/maps,
	(#Set) = std/sets,
	(#State) = std/states,
	std/arrays,
	std/strings,
	std/math,
	std/testing,
	std/syntax,
)
