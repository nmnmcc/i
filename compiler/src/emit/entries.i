// SPDX-License-Identifier: GPL-3.0-or-later

// Choose a direct entry for a common fixed layout of at most four fields.
// An indirect caller passes a set. Generate an adapter only when a call or
// a use as a value can reach that entry.

(
	(#Bindings, binding) = compiler/bindings,
	compiler/emit/arguments,
	compiler/emit/callbacks,
	(plan, shape) = compiler/emit/shapes,
	(#Generator, #Target, fields, fresh) = compiler/emit/storage,
	(#Fault) = compiler/faults,
	(#Node, part) = compiler/syntax,
	compiler/tables,
	(same) = compiler/types/placements,
	(#Typing, known, none, position_names, specialized) = compiler/typing,
)

(
	describe,
	target,
	prepare,
	begin,
	open,
	adapter,
	value,
	foreign,
	wrapper,
	constructor,
)

identifier = (name : String) -> String {
	plain = arrays.all(strings.codes(name), (c) {
		{ c >= 97 && c <= 122 } || { c >= 65 && c <= 90 } || { c >= 48 && c <= 57 } || c == 95
	})
	@if(plain, name, "generated")
}

// A single scalar operation on variables or literals has no calls that
// can read the service table. Check the parameters and needs separately.
leaf = (fn : #Node) -> Bool {
	@if(fn.form == "function" && arrays.length(fn.parts) == 1, {
		block = part(part(fn, 0), 1)
		@if(block.form == "block" && arrays.length(block.parts) == 1, {
			x = part(block, 0)
			x.form == "op" && arrays.all(x.parts, (item) { item.form == "var" || item.form == "literal" })
		}, #False())
	}, #False())
}

// describe finds the layout of the arguments and the names of the entries.
describe = (fn : #Node) <- (_ : #Generator, _ : #Bindings, _ : #Typing) -> #Target {
	name = @if(fn.binding != 0, binding(fn.binding).target.name, @if(fn.form == "define", fn.name, "lambda"))
	id = fresh("fn") <> "_" <> identifier(name)
	keys = fn.form
		|> ("function") { part(part(fn, 0), 0) }
		 & ("foreign") { part(options.or_panic(binding(fn.binding).target.annotation), 0) }
		 & (_) { part(fn, 0) }
	names = position_names(@if(fn.form == "function", fn, keys))
	l = fields(keys)
	direct = l.rest == 0 && arrays.length(l.items) <= 4 && {
		fn.form != "function" || arrays.all(arrays.skip(fn.parts, 1), (b) { same(keys, part(b, 0)) })
	}
	plain = direct && fn.form == "function" && callbacks.plain(fn)
	scalar = plain && arrays.is_empty(part(fn, 0).needs) && leaf(fn)
	#Target(
		id      = id,
		any     = @if(direct, id <> "_any", id),
		name    = name,
		binding = fn.binding,
		keys    = @if(direct, keys, none),
		layout  = l,
		names   = names,
		packed  = tables.cell(#False()),
		native  = @if(direct && fn.form == "foreign" && fn.binding != 0 && binding(fn.binding).global != 0, fn.name, ""),
		scalar  = scalar,
		higher  = plain && fn.binding != 0 && binding(fn.binding).global != 0 && arrays.exists(l.items, callbacks.callback),
	)
}

// target declares the function before visiting any of its calls.
target = (original : #Node) <- (g : #Generator, _ : #Bindings, _ : #Typing) -> #Target {
	g.targets.find(original.id)
	|> (#Some(t)) { t }
	 & (#None()) {
		t = describe(specialized(original))
		g.targets.put(original.id, t)
		@if(callbacks.deferred(t), (), {
			kind = @if(t.scalar, "static inline __attribute__((always_inline)) Entry ", "static Entry ")
			g.declarations.add(kind <> t.id <> ";\n")
		})
		t
	 }
}

// prepare knows every direct call before deciding whether its callee needs
// a second entry that takes a set.
prepare = () <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	arrays.each(lists.to_array(lists.reverse(g.selection.calls.get())), ((fn, args)) {
		t = target(fn)
		@if(known(t.keys) && options.is_none(arguments.direct(t, arguments.flatten(args).keys)), {
			@if(callbacks.deferred(t), g.declarations.add("static Entry " <> t.id <> ";\n"), ())
			t.packed.put(#True())
		}, ())
	})
}

called_only = (t : #Target) <- (g : #Generator, _ : #Bindings) -> Bool {
	t.binding != 0 && binding(t.binding).global != 0 && not(g.selection.addressed.has(t.binding))
}

// begin writes the shared C calling convention of an entry point.
begin = (id : String) <- (g : #Generator) -> () {
	g.bodies.add("static I " <> id <> "(I self,I a0,I a1,I a2,I a3,Services *s,Sites sites){\n")
}

// open means that a function can be called as a value or by the host, and not only by calls that name it.
open = (t : #Target) <- (g : #Generator, _ : #Bindings) -> Bool {
	t.packed.get() || t.binding == g.selection.run || not(called_only(t))
}

// adapter writes the entry for a set of arguments, and any immutable code and function objects.
adapter = (t : #Target, captures : Int) <- (g : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> () {
	l = t.layout
	direct = known(t.keys)
	called = called_only(t)
	declare = g.declarations.add
	@if(direct && { t.packed.get() || not(called) }, {
		place = plan(0, l, t.names)
		declare("static Entry " <> t.any <> ";\n")
		begin(t.any)
		g.bodies.add("I v[4]={0};\nif(!i_take(&" <> place <> ",a0,v)){i_drop(self);i_drop(a0);i_drop_services(s);return i_panic(\"Invalid arguments to " <> t.name <> ".\");}\n")
		g.bodies.add("i_drop(a0);\nI_TAIL " <> t.id <> "(self,v[0],v[1],v[2],v[3],s,sites);\n}\n")
	}, ())
	@if(called, (), {
		positional = direct && l.labels == 0
		code = @if(positional, t.id, "NULL")
		n = @if(positional, show(l.positions), "-1")
		declare("static const Code " <> t.id <> "_code={" <> code <> "," <> t.any <> "," <> n <> "," <> show(captures) <> ",\"" <> t.name <> "\"};\n")
		@if(captures == 0, declare("static const Function " <> t.id <> "_value={{-1,I_FUNCTION,0,0},&" <> t.id <> "_code};\n"), ())
	})
}

// entry starts a function that is written at once.
entry = (t : #Target) <- (_ : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> () {
	adapter(t, 0)
	begin(t.id)
}

// value constructs a closure or returns the address of a static function.
value = (t : #Target, captures : Int = 0) <- (_ : #Generator, _ : #Bindings) -> String {
	@if(called_only(t), "", @if(captures == 0, "((I)&" <> t.id <> "_value)", "i_function(&" <> t.id <> "_code)"))
}

// foreign writes the exact prototype that Clang also checks against the
// definition in the module's C companion [6.1].
foreign = (x : #Node, fn : #Node) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> () {
	t = target(fn)
	count = arrays.length(t.layout.items)
	prototype = "extern I " <> fn.name <> "(" <> strings.concat(arrays.repeat("I,", count)) <> "Services *);\n"
	g.declarations.add(prototype)
	g.externals.put(#Cons((x.token.at.file, fn.name, prototype), g.externals.get()))
	@if(callbacks.deferred(t), (), wrapper(t, fn.name))
}

// wrapper adapts an external function to the common tail-call ABI.
// A direct non-tail call already has both the arguments and the services.
wrapper = (t : #Target, symbol : String) <- (g : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> () {
	count = arrays.length(t.layout.items)
	direct = known(t.keys)
	entry(t)
	args = arrays.init(count, (i) { @if(direct, "a" <> show(i) <> ",", "v[" <> show(i) <> "],") })
	out = g.bodies.add
	out("i_drop(self);\n")
	@if(direct, (), {
		place = plan(0, t.layout, t.names)
		out("I v[" <> show(count + 1) <> "]={0};\nif(!i_take(&" <> place <> ",a0,v)){i_drop(a0);i_drop_services(s);return i_panic(\"Invalid arguments to " <> t.name <> ".\");}\ni_drop(a0);\n")
	})
	out("I result=" <> symbol <> "(" <> strings.concat(args) <> "s);\ni_drop_services(s);\n")
	out("if(!result){" <> storage.missing <> "trace_tail(sites);}\nreturn result;\n}\n")
}

// constructor makes a first-class function for a constructor used as data.
constructor = (def : #Node) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Fail[#Fault]) -> String {
	t = target(def)
	l = t.layout
	entry(t)
	out = g.bodies.add
	out("i_drop(self);i_drop_services(s);\n")
	direct = known(t.keys)
	@if(direct, (), out("if(!i_has(a0," <> shape(0, l) <> ")){i_drop(a0);return i_panic(\"Invalid keys for " <> def.name <> ".\");}\n"))
	out("I result=i_set(" <> shape(def.id, l) <> ");\n")
	arrays.each_indexed(l.items, (i, _) {
		n = show(i)
		right = @if(direct, "a" <> n, "i_keep(I_FIELD(a0," <> n <> "))")
		out("I_FIELD(result," <> n <> ")=" <> right <> ";\n")
	})
	@if(direct, (), out("i_drop(a0);\n"))
	out("return result;\n}\n")
	value(t)
}
