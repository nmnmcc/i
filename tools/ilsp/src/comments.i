// SPDX-License-Identifier: GPL-3.0-or-later

// A declaration takes the contiguous comment above it. The first
// separate comment after the license describes the whole module.

(
	(#Module) = compiler/modules,
	(#Node, part) = compiler/syntax,
	compiler/typing,
	(#File, line) = ilsp/sources,
	ilsp/views,
)

(
	above,
	header,
	union_of,
	documentation,
)

comment = (f : #File, n : Int) -> Option[String] {
	text = strings.trim_start(line(f, n))
	@if(strings.starts_with(text, "//"), #Some(strings.skip(text, @if(strings.starts_with(text, "// "), 3, 2))), #None())
}

// above preserves the relative indentation of code examples.
above = (f : #File, n : Int) -> String {
	block = (k : Int, parts : List[String]) -> String {
		comment(f, k)
		|> (#None()) { strings.join(lists.to_array(parts), "\n") }
		 & (#Some(s)) { block(k - 1, #Cons(s, parts)) }
	}
	block(n - 1, #Nil())
}

// header skips a license and stops at the first declaration or import.
header = (f : #File) -> String {
	find = (n : Int, reading : Bool) -> String {
		n
		|> (_ ? n > arrays.length(f.lines)) { "" }
		 & (_ ? options.is_some(comment(f, n))) { find(n + 1, #True()) }
		 & (_ ? strings.trim(line(f, n)) != "") { "" }
		 & (_ ? reading) {
			body = above(f, n)
			@if(strings.contains(body, "SPDX-License-Identifier"), find(n + 1, #False()), body)
		 }
		 & (_) { find(n + 1, #False()) }
	}
	find(1, #False())
}

contains = (t : #Node, name : String) -> Bool {
	t.form
	|> ("named") { t.name == name }
	 & ("choice") { arrays.exists(t.parts, (member) { contains(member, name) }) }
	 & (_) { #False() }
}

// union_of finds the documented union that gives a constructor its meaning.
union_of = (f : #File, name : String) -> Option[#Node] {
	arrays.find(f.module.tree.body.parts, (x) {
		x.form == "define" && part(x, 0).form == "choice" && contains(part(x, 0), name) && above(f, x.token.at.line) != ""
	})
}

declaration = (m : #Module, target : #Node) -> String {
	f = views.file(m)
	own = above(f, target.token.at.line)
	@if(own != "" || target.form != "define" || not(strings.starts_with(target.name, "#")), own, {
		parent = union_of(f, target.name)
		parent |> (#Some(x)) { above(f, x.token.at.line) } & (#None()) { "" }
	})
}

// documentation uses a union's doc comment for its constructors when
// they have no comment of their own.
documentation = (target : #Node) -> String {
	at = target.token.at
	target.form
	|> ("input") { modules.find(target.token.text) |> (#Some(m)) { header(views.file(m)) } & (#None()) { "" } }
	 & (_ ? not(typing.known(target)) || at.file < 0 || at.line < 1) { "" }
	 & (_) { declaration(modules.module(at.file), target) }
}
