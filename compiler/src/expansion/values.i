// SPDX-License-Identifier: GPL-3.0-or-later

// Data crosses the expansion boundary in source form. Resolve references
// against the compiler's declarations before returning to the caller, so
// an unrelated local variable cannot capture a constructor or library name.

(
	compiler/access,
	(#Bindings, binding) = compiler/bindings,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/parser,
	(#Node, part, unary) = compiler/syntax,
)

(
	read,
)

data = (x : #Node) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> #Node {
	at = x.token.at
	x.form
	|> ("var" ? strings.starts_with(x.name, "#C")) {
		found = arrays.find(bindings.globals(), (id) { x.name == "#C" <> show(binding(id).constructor) })
		found
		|> (#Some(id)) { #Node(..x, binding = id, name = binding(id).target.name) }
		 & (#None()) { fail("7.1", at, "Unknown constructor in the result of expansion.") }
	}
	 & ("get" ? part(x, 0).form == "var") {
		alias = part(x, 0).name
		path = @if(alias == "arrays", "std/collections/", "std/data/") <> alias
		id = modules.find(path) |> (#Some(m)) { bindings.lookup(access.scope_of(m), x.name) } & (#None()) { 0 }
		@if(id == 0, fail("7.1", at, "Unknown reference '" <> alias <> "." <> x.name <> "' in the result of expansion."), ())
		#Node(..x, binding = id)
	 }
	 & ("var") { fail("7.1", at, "Unexpected name '" <> x.name <> "' in data.") }
	 & (_) { #Node(..x, generated = #True(), parts = arrays.map(x.parts, data)) }
}

// read keeps the result type of the call, including its inferred arguments.
read = (text : String, call : #Node, result : #Node, definitions : Bool) <- (_ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> #Node {
	at = call.token.at
	body = parser.parse(at.file, text).body
	@if(arrays.length(body.parts) != 1 || part(body, 0).form != "bind", fail("7.1", at, "Invalid compile-time result."), ())
	v = data(part(part(body, 0), 1))
	@if(definitions, fail("7.1", at, "Expected the syntax of a list of definitions."), ())
	#Node(..unary("frozen", call.token, v), annotation = #Some(result))
}
