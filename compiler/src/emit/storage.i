// SPDX-License-Identifier: GPL-3.0-or-later

// Data shared by the C writer. A program owns its declarations and tables.
// A frame owns the temporary values of one function until it moves them
// into a call, a result or a field.

(
	(#Bindings) = compiler/bindings,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Selection) = compiler/reachability,
	(#Node, part) = compiler/syntax,
	(#Table, cell, counter, dense, table) = compiler/tables,
	(layout) = compiler/types/placements,
	(#Typing, none) = compiler/typing,
)

(
	#Buffer(..),
	#Value(..),
	#Fields(..),
	#Shape(..),
	#Target(..),
	#Variant(..),
	#Generator(..),
	#Frame(..),
	Expression,
	buffer,
	fixed,
	stored,
	move,
	keep,
	fields,
	create,
	fresh,
	global,
	frame,
	slot,
	reserve,
	clear,
	missing,
	temp,
)

// A #Buffer collects fragments of one part of a translation unit.
#Buffer = (add = (String) -> (), text = () -> String)

// buffer collects a list to copy the fragments into a string just once.
buffer = () -> #Buffer {
	items = cell[List[String]](#Nil())
	#Buffer(
		add  = (s : String) { items.put(#Cons(s, items.get())) },
		text = () { strings.concat(lists.to_array(lists.reverse(items.get()))) },
	)
}

// A #Value is either an immutable C expression or the location of an owned value.
#Value = (code = String, constant = Bool, transfers = Option[#Table[String, ()]])

// fixed makes an expression that needs no ownership operations.
fixed = (code : String) -> #Value { #Value(code = code, constant = #True(), transfers = #None()) }

// stored names a value in a slot, a capture or a global.
stored = (code : String, transfers : Option[#Table[String, ()]] = #None()) -> #Value {
	#Value(code = code, constant = #False(), transfers = transfers)
}

// move transfers ownership out of a temporary slot and clears the slot.
move = (v : #Value) -> String {
	options.each(v.transfers, (slots) { slots.put(v.code, ()) })
	@if(v.constant, v.code, "i_move(&" <> v.code <> ")")
}

// keep takes a reference to a borrowed value.
keep = (v : #Value) -> String { @if(v.constant, v.code, "i_keep(" <> v.code <> ")") }

// A #Fields gives the physical order and the mask for the rest of a set.
#Fields = (indices = Array[Int], items = Array[#Node], positions = Int, labels = Int, rest = Int)

// fields orders positions before labels, followed by any rest fields.
fields = (keys : #Node) -> #Fields {
	l = layout(keys)
	#Fields(indices = l.indices, items = arrays.map(l.indices, (i) { part(keys, i) }), positions = l.positions, labels = l.labels, rest = l.rest)
}

// A #Shape describes a set that can occur in the running program.
#Shape = (id = Int, index = Int, positions = Int, labels = Array[String], name = String)

// A #Target has an entry for a call through a value and, when possible,
// an entry that takes up to four statically placed arguments.
#Target = (
	id      = String,
	any     = String,
	name    = String,
	binding = Int,
	keys    = #Node,
	layout  = #Fields,
	names   = Array[String],
	packed  = #State[Bool],
	last    = Option[#Map[Int, ()]],
	higher  = Bool,
	native  = String,
	scalar  = Bool,
)

// A #Variant keeps the closure arguments of a direct call. Only their
// code addresses are known. Each invocation supplies its own captures.
#Variant = (id = String, target = #Target, callbacks = #Map[Int, #Node])

// A #Generator holds the decisions and output of one emission.
#Generator = (
	selection        = #Selection,
	variants         = #Table[(Int, Array[(Int, Int)]), String],
	pending          = #State[List[#Variant]],
	evaluation       = Bool,
	next             = () -> Int,
	declarations     = #Buffer,
	constants        = #Buffer,
	bodies           = #Buffer,
	init             = #Buffer,
	globals          = #Table[Int, #Value],
	count            = #State[Int],
	shapes           = #Table[(Int, Int, Array[String]), #Shape],
	labels           = #Table[String, ()],
	strings          = #Table[String, Int],
	floats           = #Table[String, Int],
	integers         = #Table[String, Int],
	sets             = #Table[String, Int],
	sites            = #State[List[String]],
	site_count       = () -> Int,
	services         = #Table[Int, Int],
	tests            = #Table[Int, (#Node, String)],
	predicates       = #State[List[(#Node, String)]],
	targets          = #Table[Int, #Target],
	externals        = #State[List[(Int, String, String)]],
	static_functions = #State[List[#Node]],
	active           = #Table[Int, ()],
	forward          = #Table[Int, ()],
)

// create keeps unrelated emissions independent, including compile-time calls.
create = (selection : #Selection, evaluation : Bool) -> #Generator {
	#Generator(
		selection        = selection,
		variants         = table(),
		pending          = cell(#Nil()),
		evaluation       = evaluation,
		next             = counter(),
		declarations     = buffer(),
		constants        = buffer(),
		bodies           = buffer(),
		init             = buffer(),
		globals          = dense(),
		count            = cell(0),
		shapes           = table(),
		labels           = table(),
		strings          = table(),
		floats           = table(),
		integers         = table(),
		sets             = table(),
		sites            = cell(#Nil()),
		site_count       = counter(),
		services         = table(),
		tests            = table(),
		predicates       = cell(#Nil()),
		targets          = dense(),
		externals        = cell(#Nil()),
		static_functions = cell(#Nil()),
		active           = table(),
		forward          = table(),
	)
}

// fresh produces a distinct C identifier.
fresh = (prefix : String) <- (g : #Generator) -> String { prefix <> show(g.next()) }

// global reserves a writable slot only when an initializer has to run at startup.
global = (id : Int) <- (g : #Generator) -> #Value {
	g.globals.find(id)
	|> (#Some(v)) { v }
	 & (#None()) {
		index = g.count.get()
		value = stored("globals[" <> show(index) <> "]")
		g.globals.put(id, value)
		g.count.put(index + 1)
		value
	 }
}

// A #Frame records the code, locals and captures of a function being written.
#Frame = (
	outer     = Option[#Frame],
	fn        = #Node,
	branch    = #Node,
	callbacks = #Map[Int, #Node],
	last      = #Map[Int, ()],
	code      = #Buffer,
	bindings  = #Table[Int, #Value],
	captures  = #State[List[String]],
	slots     = #State[Int],
	transfers = #Table[String, ()],
)

// frame starts the initializer or a nested function.
frame = (outer : Option[#Frame] = #None(), fn : #Node = none) -> #Frame {
	#Frame(outer = outer, fn = fn, branch = none, callbacks = maps.empty(), last = maps.empty(), code = buffer(), bindings = table(), captures = cell(#Nil()), slots = cell(0), transfers = table())
}

// slot names a temporary in the current frame.
slot = (index : Int) -> String { "v[" <> show(index) <> "]" }

// reserve allocates a contiguous range of slots.
reserve = (f : #Frame, count : Int = 1) -> Int {
	first = f.slots.get()
	f.slots.put(first + count)
	first
}

// clear releases the indicated slots in the same order as i_clear.
// Explicit addresses let Clang keep individual values in registers.
clear = (slots : Array[String]) -> String {
	strings.concat(arrays.map(arrays.reverse(slots), (v) { "if(" <> v <> ")i_drop(" <> v <> ");\n" }))
}

// missing reports a broken C binding that returns neither a value nor an error.
missing = "if(i_leaving.why==I_STAYS)i_panic(\"A C function returned no value.\");\n"

// temp stores a result. On failure a common exit drops everything still in the frame.
temp = (f : #Frame, code : String, site : String = "", external : Bool = #False()) -> #Value {
	name = slot(reserve(f))
	report = @if(external, missing, "") <> @if(site == "", "", "i_trace(" <> site <> ");")
	failure = @if(report == "", "goto failed;", "{" <> report <> "goto failed;}")
	f.code.add(name <> "=" <> code <> ";\nif(!" <> name <> ")" <> failure <> "\n")
	stored(name, #Some(f.transfers))
}

// Expression writes code for an expression. The Boolean indicates a tail position.
Expression = (#Frame, #Node, Bool) <- (#Generator, #Bindings, #Typing, #Modules, #Fail[#Fault]) -> #Value
