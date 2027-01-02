// SPDX-License-Identifier: GPL-3.0-or-later

// Data shared by the C writer. A program owns its declarations and tables.
// A frame owns the temporary values of one function until it moves them
// into a call, a result or a field.

(
	(#Bindings) = compiler/bindings,
	(#Assign, #Compute, #Function, #Global, #Raw, #Set, #Slot, Code, Kind, Place, Result, Step, Value, give, number) = compiler/emit/code,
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
	#Fields(..),
	#Shape(..),
	#Target(..),
	#Variant(..),
	#Generator(..),
	#Frame(..),
	Expression,
	buffer,
	fields,
	create,
	fresh,
	global,
	frame,
	add,
	reserve,
	within,
	missing,
	traced,
	temp,
	store,
	compute,
	called,
	whole,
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
// an entry that takes up to four statically placed arguments. That entry takes arguments of these 'kinds', and its type
// allows a 'result' of a kind. A 'free' one needs no services, so its callers pass none.
#Target = (
	id      = String,
	any     = String,
	name    = String,
	binding = Int,
	keys    = #Node,
	layout  = #Fields,
	names   = Array[String],
	packed  = #State[Bool],
	higher  = Bool,
	native  = String,
	scalar  = Bool,
	kinds   = Array[Kind],
	result  = Kind,
	free    = Bool,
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
	functions        = #State[List[#Function]],
	bodies           = #Buffer,
	init             = #Buffer,
	globals          = #Table[Int, Value],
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
		functions        = cell(#Nil()),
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
global = (id : Int) <- (g : #Generator) -> Value {
	g.globals.find(id)
	|> (#Some(v)) { v }
	 & (#None()) {
		index = g.count.get()
		value = #Global(index = index)
		g.globals.put(id, value)
		g.count.put(index + 1)
		value
	 }
}

// A #Frame records the steps, locals and captures of a function being written. 'inside' has the functions whose bodies are
// written as a part of it, because they are called where they stand. 'result' is the kind of word that the type of the
// function allows for its result.
#Frame = (
	outer     = Option[#Frame],
	fn        = #Node,
	inside    = List[Int],
	branch    = #Node,
	callbacks = #Map[Int, #Node],
	steps     = #State[List[Step]],
	bindings  = #Table[Int, Result],
	captures  = #State[List[Result]],
	slots     = #State[Int],
	result    = Kind,
)

// frame starts the initializer or a nested function.
frame = (outer : Option[#Frame] = #None(), fn : #Node = none, result : Kind = "value") -> #Frame {
	#Frame(outer = outer, fn = fn, inside = #Nil(), branch = none, callbacks = maps.empty(), steps = cell(#Nil()), bindings = table(), captures = cell(#Nil()), slots = cell(0), result = result)
}

// add appends a step to the function.
add = (f : #Frame, step : Step) -> () { f.steps.put(#Cons(step, f.steps.get())) }

// within returns the steps that 'body' adds, instead of appending them to the function.
within = [N](f : #Frame, body : () <- (..N) -> ()) -> Array[Step] {
	before = f.steps.get()
	f.steps.put(#Nil())
	body()
	steps = lists.to_array(lists.reverse(f.steps.get()))
	f.steps.put(before)
	steps
}

// reserve allocates a contiguous range of slots.
reserve = (f : #Frame, count : Int = 1) -> Int {
	first = f.slots.get()
	f.slots.put(first + count)
	first
}

// missing reports a broken C binding that returns neither a value nor an error.
missing = "if(i_leaving.why==I_STAYS)i_panic(\"A C function returned no value.\");\n"

// traced reports where a call has failed, if the place is known.
traced = (site : String) -> String { @if(site == "", "", "i_trace(" <> site <> ");") }

// temp stores a result. On failure a common exit drops everything still in the frame.
temp = (f : #Frame, code : Code, site : String = "", external : Bool = #False(), from : String = @if(external, "?", "")) -> Place {
	target = #Slot(index = reserve(f))
	report = @if(external, missing, "") <> traced(site)
	add(f, #Set(target = target, code = code, report = report, from = from))
	target
}

// store puts a result into a place that is empty, or into a variable.
store = (f : #Frame, target : Place | #Raw, value : Result) -> () {
	target
	|> (r : #Raw) { add(f, #Compute(target = r, code = arrays.of(number(value, r.kind)), test = "", report = "")) }
	 & (place) { add(f, #Assign(target = place, value = give(value))) }
}

// compute puts a number or a Boolean into a variable of its own. A 'test' is a C function that can fail.
compute = (f : #Frame, kind : Kind, code : Code, test : String = "", site : String = "") -> Result {
	target = #Raw(index = reserve(f), kind = kind)
	add(f, #Compute(target = target, code = code, test = test, report = traced(site)))
	target
}

// called stores the result of a function of i, whose type allows a kind. 'from' is its entry, or "?" if it is not known.
called = (f : #Frame, code : Code, site : String, from : String = "?", kind : Kind = "value") -> Result {
	index = reserve(f)
	target = @if(kind == "value", #Slot(index = index), #Raw(index = index, kind = kind))
	add(f, #Set(target = target, code = code, report = traced(site), from = from))
	target
}

// whole makes a value of a result, for code that looks at one.
whole = (f : #Frame, v : Result) -> Value {
	v |> (r : #Raw) { temp(f, arrays.of(give(r))) } & (value) { value }
}

// Expression writes code for an expression. The Boolean indicates a tail position.
Expression = (#Frame, #Node, Bool) <- (#Generator, #Bindings, #Typing, #Modules, #Fail[#Fault]) -> Result
