// SPDX-License-Identifier: GPL-3.0-or-later

// The steps of a function, between the syntax tree and the C text. A step names the places that it uses and says what
// happens to the reference in each: 'read' only looks at the value, 'keep' takes another reference, 'give' needs one and
// leaves the choice to a later pass, and 'move' takes the one that the place has. So a pass can decide about ownership
// without reading C.

(
	(flags) = compiler/emit/slots,
	(cell, table) = compiler/tables,
)

(
	Place,
	#Slot(..),
	#Argument(..),
	#Captured(..),
	#Global(..),
	#Boxed(..),
	#Field(..),
	#Borrowed(..),
	#Self(..),
	Value,
	Kind,
	#Raw(..),
	Result,
	#Use(..),
	Piece,
	Code,
	Step,
	#Do(..),
	#Set(..),
	#Assign(..),
	#Compute(..),
	#Look(..),
	#Drop(..),
	#Take(..),
	#Test(..),
	#Choose(..),
	#Arms(..),
	#Arm(..),
	#Return(..),
	#Jump(..),
	#Enter(..),
	#Supply(..),
	#Leave(..),
	#Function(..),
	#Results(..),
	read,
	give,
	hand,
	lend,
	number,
	word,
	owner,
	member,
	raw,
	text,
	root,
	reads,
	change,
	pieces,
	clear,
	visit,
	write,
)

// A #Slot has a value that the function owns.
#Slot = (index = Int)

// An #Argument is a value that the caller owns, and keeps until the function returns.
#Argument = (index = Int)

// A #Captured value belongs to the running function value.
#Captured = (index = Int)

// A #Global is a top-level value that is made when the program starts.
#Global = (index = Int)

// A #Boxed value is in a cell, because functions that refer to each other need it before it exists.
#Boxed = (cell = Place)

// A #Field belongs to a value that stays in its place. A constant can have fields too.
#Field = (of = Value, index = Int)

// #Self is the running function value.
#Self = ()

// A #Borrowed value is a part of a value that stays in its place for as long as the part is used.
#Borrowed = (index = Int, of = Place)

Place = #Slot | #Argument | #Captured | #Global | #Boxed | #Field | #Borrowed | #Self

// A Value is a C expression that needs no reference, or the place of a value that is counted.
Value = String | Place

// A Kind says what a word holds: a counted value, or an integer, a floating-point number or a Boolean itself.
Kind = "value" | "int" | "float" | "bool"

// A #Raw result is a number or a Boolean in a C variable of its own, which needs no memory and no reference.
#Raw = (index = Int, kind = Kind)

// A Result is what an expression leaves.
Result = Value | #Raw

// A #Use says what happens to the reference in a place. 'to' is the function and the parameter that a call gives it to.
// If 'kind' is not "value", only the number or the Boolean that the value stands for is needed. 'packed' puts that into a
// word, as an argument.
#Use = (place = Place, mode = Mode, to = Option[(String, Int)], kind = Kind, packed = Bool)

Mode = "read" | "keep" | "give" | "move"

// A Piece is C text or the use of a place.
Piece = String | #Use

// Code is C text that contains uses of places.
Code = Array[Piece]

// #Do runs code that always continues with the next step, or fails by itself.
#Do = (code = Code)

// #Set fills a slot. Without a result the function fails, after it has run 'report'. 'from' is the entry of i that the
// code calls, "?" for an unknown one, and "" if the code cannot come back to i. If it has a
// number itself, it is the call of a C function with plain values.
#Set = (target = Place | #Raw, code = Code, report = String, from = String)

// #Assign puts a value into a place that is empty.
#Assign = (target = Place, value = Piece)

// #Compute puts a number or a Boolean into a variable. With the name of a 'test', that C function computes it from the
// code, or fails.
#Compute = (target = #Raw, code = Code, test = String, report = String)

// #Look remembers a borrowed part, to load it just once.
#Look = (target = #Borrowed)

// #Drop ends the use of a slot.
#Drop = (index = Int)

// #Take fills slots from 'first' on with the parts of a value, or goes on with the next branch if it has other keys.
#Take = (plan = String, from = Piece, first = Int, count = Int, miss = String)

// #Test goes on with the next branch of the function if the condition holds.
#Test = (code = Code, miss = String)

// #Choose runs one of two lists of steps.
#Choose = (test = Code, yes = Array[Step], no = Option[Array[Step]])

// An #Arm is one branch of a match. Its tests go on with the next arm at the label 'miss', and those of the last arm leave
// the function at a label of its own.
#Arm = (steps = Array[Step], miss = String)

// #Arms tries one arm after the other, until one runs to its end, and goes on at the label 'done'. An arm uses the slots
// from 'first' on for itself.
#Arms = (arms = Array[#Arm], first = Int, done = String)

// #Return ends the function with a result of a kind.
#Return = (value = Piece, kind = Kind)

// #Jump calls a function in place of this one. 'free' means that it needs no services, and 'never' that it does not return
// a result.
#Jump = (site = Int, id = String, self = Piece, values = Array[Piece], free = Bool, never = Bool)

// #Enter begins to change the services. It stores those of before in a slot, unless the function ends with them.
#Enter = (before = Option[Place])

// #Supply replaces one service.
#Supply = (service = Int, value = Piece)

// #Leave brings back the services that #Enter has stored.
#Leave = (before = Place)

// A #Function has all its steps, but is not C yet. 'id' is its entry. The first slots are its arguments. An open function
// can also be called as a value, by code that gives a reference to each argument. 'closure' means that it has captures,
// which it releases with itself. 'free' means that it needs no services. 'kinds' are those of its arguments, and 'result'
// is the kind that its type allows for its result.
#Function = (
	id        = String,
	name      = String,
	arguments = Int,
	slots     = Int,
	steps     = Array[Step],
	open      = Bool,
	closure   = Bool,
	free      = Bool,
	kinds     = Array[Kind],
	result    = Kind,
)

// #Results answers in which kind a function returns its result.
#Results = (kind = (String) -> Kind)

// A #Use names this parameter if it lends a value to a C function.
borrower = ("", 0)

// reads answers whether a parameter belongs to a C function that borrows it.
reads = (p : (String, Int)) -> Bool { p == borrower }

// A Step is one action of a function.
Step = #Do | #Set | #Assign | #Compute | #Look | #Drop | #Take | #Test | #Choose | #Arms | #Return | #Jump | #Enter | #Supply | #Leave

use = (v : Value, mode : Mode, to : Option[(String, Int)] = #None()) -> Piece {
	v |> (code : String) { code } & (place) { #Use(place = place, mode = mode, to = to, kind = "value", packed = #False()) }
}

// raw names the variable of a number or a Boolean.
raw = (r : #Raw) -> String { @if(r.kind == "int", "n", @if(r.kind == "float", "x", "t")) <> show(r.index) }

// boxed makes a value of a number or a Boolean. It is a new reference.
boxed = (r : #Raw) -> String { "i_" <> r.kind <> "(" <> raw(r) <> ")" }

// read looks at a value.
read = (v : Value) -> Piece { use(v, "read") }

// give hands over a reference to a value. A part of a record stays in the record, which can need it again.
give = (v : Result) -> Piece { v |> (r : #Raw) { boxed(r) } & (s : #Slot) { use(s, "give") } & (other) { use(other, "keep") } }

// hand gives a value to code that can change it in place if nothing else has it. So the last use of a part of a record
// takes the record apart.
hand = (v : Result, to : Option[(String, Int)] = #None()) -> Piece { v |> (r : #Raw) { boxed(r) } & (other) { use(other, "give", to) } }

// lend shows a value to a C function that borrows it.
lend = (v : Value) -> Piece { hand(v, to = #Some(borrower)) }

// number reads the number or the Boolean that a value stands for, and needs no reference.
number = (v : Result, kind : Kind) -> Piece {
	v
	|> (r : #Raw) { raw(r) }
	 & (other) { give(other) |> (code : String) { "i_to_" <> kind <> "(" <> code <> ")" } & (u) { #Use(..u, kind = kind) } }
}

// word gives an argument of a kind.
word = (v : Result, kind : Kind) -> Piece {
	number(v, kind) |> (code : String) { "i_word_" <> kind <> "(" <> code <> ")" } & (u) { #Use(..u, packed = #True()) }
}

// member is a field of a value that stays in its place.
member = (of : Value, index : Int) -> Value {
	field = #Field(of = of, index = index)
	of |> (_ : String) { text(field) } & (_) { field }
}

// text names a value in C.
text = (v : Value) -> String {
	v
	|> (code : String) { code }
	 & (#Slot(index = i)) { "v[" <> show(i) <> "]" }
	 & (#Argument(index = i)) { "a" <> show(i) }
	 & (#Captured(index = i)) { "I_CAPTURED(self," <> show(i) <> ")" }
	 & (#Global(index = i)) { "globals[" <> show(i) <> "]" }
	 & (#Boxed(cell = place)) { "((Cell*)" <> text(place) <> ")->value" }
	 & (#Field(of = of, index = i)) { "I_FIELD(" <> text(of) <> "," <> show(i) <> ")" }
	 & (#Borrowed(index = i, ..)) { "b" <> show(i) }
	 & (#Self()) { "self" }
}

// root finds the slot that has to keep its value for as long as a place is used.
root = (v : Value) -> Option[Int] {
	v
	|> (#Slot(index = i)) { #Some(i) }
	 & (#Field(of = of, ..)) { root(of) }
	 & (#Borrowed(of = of, ..)) { root(of) }
	 & (#Boxed(cell = cell)) { root(cell) }
	 & (_) { #None() }
}

// change replaces the uses in a step, but not those in the arms of a choice.
change = (s : Step, by : (#Use) -> Piece) -> Step {
	one = (p : Piece) -> Piece { p |> (code : String) { code } & (u : #Use) { by(u) } }
	all = (code : Code) -> Code { arrays.map(code, one) }
	s
	|> (x : #Do) { #Do(code = all(x.code)) }
	 & (x : #Set) { #Set(..x, code = all(x.code)) }
	 & (x : #Assign) { #Assign(..x, value = one(x.value)) }
	 & (x : #Compute) { #Compute(..x, code = all(x.code)) }
	 & (x : #Take) { #Take(..x, from = one(x.from)) }
	 & (x : #Test) { #Test(..x, code = all(x.code)) }
	 & (x : #Choose) { #Choose(..x, test = all(x.test)) }
	 & (x : #Return) { #Return(..x, value = one(x.value)) }
	 & (x : #Jump) { #Jump(..x, self = one(x.self), values = all(x.values)) }
	 & (x : #Supply) { #Supply(..x, value = one(x.value)) }
	 & (x) { x }
}

// pieces lists what a step is made of, but not the arms of a choice.
pieces = (s : Step) -> Code {
	s
	|> (x : #Do | #Set | #Compute | #Test) { x.code }
	 & (x : #Assign | #Return | #Supply) { arrays.of(x.value) }
	 & (x : #Take) { arrays.of(x.from) }
	 & (x : #Look) { arrays.of(read(x.target.of)) }
	 & (x : #Choose) { x.test }
	 & (x : #Jump) { arrays.append(x.values, arrays.of(x.self)) }
	 & (_) { arrays.of() }
}

// visit goes through the steps of a function, including those in arms.
visit = (steps : Array[Step], by : (Step) -> ()) -> () {
	arrays.each(steps, (s) {
		by(s)
		s
		|> (#Choose(yes = yes, no = no, ..)) {
			visit(yes, by)
			options.each(no, (items) { visit(items, by) })
		}
		 & (#Arms(arms = arms, ..)) { arrays.each(arms, (arm) { visit(arm.steps, by) }) }
		 & (_) { () }
	})
}

// clear releases the indicated slots in the same order as i_clear.
// Explicit addresses let Clang keep individual values in registers.
clear = (slots : Array[Int]) -> String {
	strings.concat(arrays.map(arrays.reverse(slots), (i) {
		v = text(#Slot(index = i))
		"if(" <> v <> ")i_drop(" <> v <> ");\n"
	}))
}

// owner is the slot whose reference moves with a place. A field takes that of its record with it, so that a value which
// only the record has can change in place. What is in a cell stays there.
owner = (v : Value) -> Option[Int] {
	v
	|> (#Slot(index = i)) { #Some(i) }
	 & (#Field(of = of, ..)) { owner(of) }
	 & (#Borrowed(of = of, ..)) { owner(of) }
	 & (_) { #None() }
}

taken = (v : Value) -> String {
	v
	|> (#Field(of = of, index = i)) { "i_field(" <> taken(of) <> "," <> show(i) <> ")" }
	 & (#Borrowed(of = of, ..)) { taken(of) }
	 & (_) { "i_move(&" <> text(v) <> ")" }
}

slot = (target : Place | #Raw) -> Option[Int] { target |> (#Slot(index = i)) { #Some(i) } & (_) { #None() } }

// ends means that nothing comes after these steps, because the function ends with them.
ends = (steps : Array[Step]) -> Bool {
	arrays.last(steps)
	|> (#Some(_ : #Return | #Jump)) { #True() }
	 & (#Some(#Choose(yes = yes, no = #Some(no), ..))) { ends(yes) && ends(no) }
	 & (#Some(#Arms(arms = arms, ..))) { arrays.all(arms, (arm) { ends(arm.steps) }) }
	 & (_) { #False() }
}

// write turns steps into C. The slots of 'given' have values when the steps begin. A function that returns or jumps
// releases exactly the slots that can have a value there. It returns the slots that a failure can leave behind.
write = (steps : Array[Step], given : Array[Int], slots : Int, closure : Bool, result : Kind, results : #Results, add : (String) -> ()) -> Array[Int] {
	// The slots that can have a value at this point, on any path to it. After the end of the function there are none.
	filled = flags(slots)
	used = flags(slots)
	missed = table[String, Array[Int]]()
	note = (name : String) {
		state = filled.read()
		options.each(missed.find(name), filled.join)
		missed.put(name, filled.read())
		filled.put(state)
	}
	release = (first : Int) {
		arrays.each(arrays.reverse(arrays.filter(filled.all(), (i) { i >= first })), (i) {
			add("i_release(&v[" <> show(i) <> "]);\n")
			filled.clear(i)
		})
	}
	fill = (i : Int) {
		used.set(i)
		filled.set(i)
	}
	own = @if(closure, "i_drop(self);", "")
	put = (target : Place | #Raw) { options.each(slot(target), fill) }
	piece = (p : Piece) -> () {
		p
		|> (code : String) { add(code) }
		 & (u : #Use ? u.packed) {
			add("i_word_" <> u.kind <> "(")
			piece(#Use(..u, packed = #False()))
			add(")")
		 }
		 & (u : #Use ? u.kind != "value") {
			add(@if(u.mode == "move", "i_use_", "i_to_") <> u.kind <> "(")
			piece(#Use(..u, mode = @if(u.mode == "move", "move", "read"), kind = "value"))
			add(")")
		 }
		 & (#Use(place = place, mode = mode, ..)) {
			name = text(place)
			mode
			|> ("read") { add(name) }
			 & (_ : "keep" | "give") { add("i_keep(" <> name <> ")") }
			 & ("move") {
				options.each(owner(place), filled.clear)
				add(taken(place))
			 }
		 }
	}
	all = (code : Code) -> () { arrays.each(code, piece) }
	// How a caller that expects a word of a kind sees that a call has failed.
	lost = (kind : Kind) -> String { @if(kind == "value", "0", "I_LOST") }
	gone = (name : String, kind : Kind) -> String { @if(kind == "value", "!" <> name, "i_gone(" <> name <> ")") }
	quit = (report : String) -> String { @if(report == "", "goto failed;\n", "{" <> report <> "goto failed;}\n") }
	step = (s : Step) -> () {
		s
		|> (#Do(code = code)) { all(code) }
		 & (#Set(target = target, code = code, report = report, from = from)) {
			target
			|> (r : #Raw) {
				kind = results.kind(from)
				(before, after) = @if(from == "", ("const int *why=i_steady();\n" <> raw(r) <> "=", "i_fails(why)"), ("I w=", gone("w", kind)))
				add("{" <> before)
				all(code)
				add(";\nif(" <> after <> ")" <> quit(report))
				add(@if(from == "", "}\n", raw(r) <> "=" <> @if(kind == "value", "i_use_", "i_raw_") <> r.kind <> "(w);}\n"))
			}
			 & (place) {
				name = text(place)
				add(name <> "=")
				all(code)
				add(";\nif(!" <> name <> ")" <> quit(report))
				put(place)
			 }
		 }
		 & (#Compute(target = target, code = code, test = test, report = report)) {
			add(@if(test == "", raw(target) <> "=", "if(!" <> test <> "("))
			all(code)
			add(@if(test == "", ";\n", ",&" <> raw(target) <> "))" <> quit(report)))
		 }
		 & (#Assign(target = target, value = value)) {
			// Tasks can run already while the program makes its constants.
			shared = target |> (_ : #Global) { #True() } & (_) { #False() }
			add(text(target) <> @if(shared, "=i_shared(", "="))
			piece(value)
			add(@if(shared, ");\n", ";\n"))
			put(target)
		 }
		 & (#Look(target = target)) { add("I " <> text(target) <> "=" <> text(target.of) <> ";\n") }
		 & (#Drop(index = i)) {
			add("i_release(&v[" <> show(i) <> "]);\n")
			filled.clear(i)
		 }
		 & (#Take(plan = plan, from = from, first = first, count = count, miss = miss)) {
			add("if(!i_take(&" <> plan <> ",")
			piece(from)
			add(",v+" <> show(first) <> "))goto " <> miss <> ";\n")
			arrays.each(arrays.range(first, first + count), fill)
			note(miss)
		 }
		 & (#Test(code = code, miss = miss)) {
			add("if(")
			all(code)
			add(")goto " <> miss <> ";\n")
			note(miss)
		 }
		 & (#Choose(test = test, yes = yes, no = no)) {
			add("if(")
			all(test)
			add("){\n")
			before = filled.read()
			arrays.each(yes, step)
			after = filled.read()
			filled.put(before)
			options.each(no, (items) {
				add("}else{\n")
				arrays.each(items, step)
			})
			filled.join(after)
			add("}\n")
		 }
		 & (#Arms(arms = arms, first = first, done = done)) {
			after = cell(arrays.of[Array[Int]]())
			arrays.each_indexed(arms, (i, arm) {
				last = i == arrays.length(arms) - 1
				add("{\n")
				arrays.each(arm.steps, step)
				@if(ends(arm.steps), (), {
					release(first)
					after.put(arrays.append(after.get(), arrays.of(filled.read())))
					@if(last, (), add("goto " <> done <> ";\n"))
				})
				add("}\n")
				filled.reset()
				@if(last, (), {
					options.each(missed.find(arm.miss), filled.put)
					add(arm.miss <> ":;\n")
					release(first)
				})
			})
			arrays.each(after.get(), filled.join)
			@if(arrays.length(after.get()) == 0, (), add(done <> ":;\n"))
		 }
		 & (#Return(value = value, kind = kind)) {
			add("{I result=" <> @if(kind == "value", "", @if(result == "value", "i_", "i_word_") <> kind <> "("))
			piece(value)
			add(@if(kind == "value", ";\n", ");\n"))
			release(0)
			add(own <> "i_drop_services(s);return result;}\n")
			filled.reset()
		 }
		 & (#Jump(site = site, id = id, self = self, values = values, free = free, ..)) {
			@if(site == 0, (), add("sites=(sites<<32)|" <> show(site) <> "u;\n"))
			add("{I callee=")
			piece(self)
			arrays.each_indexed(values, (i, value) {
				add(",p" <> show(i) <> "=")
				piece(value)
			})
			add(";\n" <> clear(filled.all()) <> own <> @if(free, "i_drop_services(s);", "") <> "\n")
			call = id <> "(callee,p0,p1,p2,p3," <> @if(free, "0", "s") <> ",sites)"
			kind = results.kind(id)
			// A function whose result is another kind of word never comes back to this one in place of itself, so calling
			// it adds one frame at most.
			@if(kind == result, add("I_TAIL " <> call <> ";}\n"), {
				back = @if(result == "value", "i_" <> kind <> "(i_raw_" <> kind <> "(w))", "I_LOST")
				add("I w=" <> call <> ";\nreturn " <> gone("w", kind) <> "?" <> lost(result) <> ":" <> back <> ";}\n")
			})
			filled.reset()
		 }
		 & (#Enter(before = before)) {
			options.each(before, (target) {
				add(text(target) <> "=(I)i_keep_services(s);\n")
				put(target)
			})
			add("s=i_writable(s,I_SERVICES);\n")
		 }
		 & (#Supply(service = service, value = value)) {
			add("i_supply(s," <> show(service) <> ",")
			piece(value)
			add(");\n")
		 }
		 & (#Leave(before = before)) {
			add("i_drop_services(s);s=(Services*)i_move(&" <> text(before) <> ");\n")
			options.each(slot(before), filled.clear)
		 }
	}
	arrays.each(given, fill)
	arrays.each(steps, step)
	used.all()
}
