// SPDX-License-Identifier: GPL-3.0-or-later

// The portable text of compiler/core. Assign numbers to names on first use.
// A recursive test refers to a named question before its body is written.

(
	(#Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(#Table, cell, counter, table) = compiler/tables,
	compiler/types,
	(layout) = compiler/types/placements,
)

(
	#Writer,
	create,
	flag,
	optional,
	array,
	key,
	fresh,
	symbol,
	site,
	question,
	tests,
)

// A #Writer numbers names and questions within a single export.
#Writer = (
	next      = () -> Int,
	names     = #Table[Int, String],
	files     = #Table[Int, Int],
	questions = #State[Array[#Node]],
)

// create assigns file numbers in dependency order.
create = () <- (_ : #Modules) -> #Writer {
	files = table[Int, Int]()
	arrays.each_indexed(modules.order(), (i, m) { files.put(m.id, i) })
	#Writer(next = counter(), names = table(), files = files, questions = cell(arrays.of()))
}

// flag spells a Boolean.
flag = (value : Bool) -> String { @if(value, "True", "False") }

// optional writes a nonempty term as a present value.
optional = (value : String) -> String { @if(value == "", "None", "(Some " <> value <> ")") }

// array writes a sequence of terms on one line.
array = (items : Array[String]) -> String {
	@if(arrays.is_empty(items), "(Array)", "(Array " <> strings.join(items, " ") <> ")")
}

// key writes a field label or its zero-based position.
key = (item : #Node, position : Int) -> String { @if(item.label == "", show(position), show(item.label)) }

// fresh assigns another number even to two names with the same spelling.
fresh = (name : String) <- (w : #Writer) -> String { show(name <> "." <> show(w.next())) }

// symbol qualifies a global by its module path.
symbol = (id : Int) <- (w : #Writer, _ : #Bindings, _ : #Modules) -> String {
	w.names.find(id)
	|> (#Some(name)) { name }
	 & (#None()) {
		b = binding(id)
		path = @if(b.global == 0, "", modules.module(b.target.token.at.file).path)
		result = fresh(b.target.name <> @if(path == "", "", "~" <> path))
		w.names.put(id, result)
		result
	 }
}

// site uses the number of the module in dependency order.
site = (x : #Node) <- (w : #Writer) -> String {
	p = x.token.at
	w.files.find(p.file)
	|> (#Some(i)) { "(Place " <> show(i) <> " " <> show(p.line) <> " " <> show(p.column) <> ")" }
	 & (#None()) { "(Place -1 0 0)" }
}

set_test = (constructor : Int, keys : #Node) <- (_ : #Writer, _ : #Bindings, _ : #Fail[#Fault]) -> String {
	l = layout(keys)
	items = arrays.map_indexed(l.indices, (i, index) {
		item = part(keys, index)
		q = question(item)
		@if(item.rest == "single", "(" <> key(item, i) <> " " <> q <> ")", q)
	})
	parts = l.positions + l.labels
	positions = l.rest % 2 == 1
	labels = l.rest % 4 >= 2
	extra = @if(l.rest >= 4, "(Anything)", @if(positions, arrays.at(items, parts), ""))
	named = @if(l.rest >= 4, "(Anything)", @if(labels, arrays.at(items, parts + @if(positions, 1, 0)), ""))
	"(IsSet " <> show(constructor) <> " " <> array(arrays.take(items, parts)) <> " " <> optional(extra) <> " " <> optional(named) <> ")"
}

named = (type : #Node) <- (w : #Writer) -> String {
	before = w.questions.get()
	id = arrays.find_index(before, (other) { types.equal(other, type) })
		|> (#Some(i)) { i }
		 & (#None()) {
			w.questions.put(arrays.append(before, arrays.of(type)))
			arrays.length(before)
		 }
	"(Named \"t" <> show(id) <> "\")"
}

// question writes a type test that remains after checking the program [4.8].
question = (t : #Node) <- (_ : #Writer, _ : #Bindings, _ : #Fail[#Fault]) -> String {
	t.form
	|> ("hole") { "(Anything)" }
	 & ("literal") { "(IsLiteral " <> t.name <> ")" }
	 & ("arrow") { "(IsFunction)" }
	 & (_ : "choice" | "both" | "except") {
		a = question(part(t, 0))
		b = question(part(t, 1))
		name = @if(t.form == "choice", "AnyOf", "AllOf")
		"(" <> name <> " " <> array(arrays.of(a, @if(t.form == "except", "(Not " <> b <> ")", b))) <> ")"
	 }
	 & ("keys") { set_test(0, t) }
	 & ("named") {
		t.name
		|> ("Array") { "(IsArray " <> question(arrays.at(t.arguments, 0)) <> ")" }
		 & ("Never") { "(Nothing)" }
		 & (_ : "Int" | "Float" | "String" | "Bytes" | "Handle" | "Data") { "(Is" <> t.name <> ")" }
		 & (_ ? t.binding == 0) { "(Anything)" }
		 & (_) { named(t) }
	 }
	 & (_) { fail("4.8", t.token.at, "This type cannot be tested at run time.") }
}

// tests follows references to further questions until no new names remain.
tests = () <- (w : #Writer, _ : #Bindings, _ : #Fail[#Fault]) -> String {
	next = (i : Int, before : List[String]) -> String {
		arrays.get(w.questions.get(), i)
		|> (#None()) { array(lists.to_array(lists.reverse(before))) }
		 & (#Some(t)) {
			n = binding(t.binding).constructor
			body = @if(n == 0, question(types.expand(t)), set_test(n, types.structure(t)))
			next(i + 1, #Cons("(\"t" <> show(i) <> "\" " <> body <> ")", before))
		 }
	}
	next(0, #Nil())
}
