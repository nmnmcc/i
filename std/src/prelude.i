// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What every module imports without writing it. A definition or an import with the same name hides an item.

(
	std/arrays,
	(#Clock) = std/clock,
	std/config,
	(#Console, print) = std/console,
	(compare, hash, if, not, show, to_float, to_int) = std/core,
	(#Done, #Wait, Step, start) = std/coroutines,
	std/encoding,
	(catch, ensure, raise) = std/failures,
	(#Files) = std/files,
	(Json) = std/json,
	(#Cons, #Nil, List) = std/lists,
	(#Log) = std/log,
	(#Map) = std/maps,
	std/math,
	(#None, #Some, Option) = std/options,
	std/paths,
	(#Process) = std/process,
	std/queues,
	(#Random) = std/random,
	std/regex,
	(#Error, #Ok, Result) = std/results,
	std/schedules,
	(#Schema) = std/schema,
	(#Set) = std/sets,
	(#State) = std/states,
	std/strings,
	std/syntax,
	std/tasks,
	std/testing,
	std/time,
)
