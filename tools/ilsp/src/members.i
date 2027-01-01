// SPDX-License-Identifier: GPL-3.0-or-later

// Complete a field selection with the same visibility and union checks
// as ordinary field access [4.13]. Types never escape their own view.

(
	compiler/check/records,
	compiler/modules,
	(#Node, part) = compiler/syntax,
	compiler/types,
	(inferred, known, none) = compiler/typing,
	ilsp/comments,
	(#Context, token) = ilsp/context,
	(#Document) = ilsp/documents,
	ilsp/sources,
	ilsp/symbols,
	(#View) = ilsp/views,
	(#Workspace) = ilsp/workspace,
)

(
	#Field(..),
	fields,
)

// A #Field carries the text to show in one suggestion.
#Field = (name = String, detail = String, comment = String)

names = (type : #Node) -> Array[String] {
	t = types.structure(type)
	t.form
	|> (_ : "choice" | "except") { names(part(t, 0)) }
	 & ("both") { arrays.append(names(part(t, 0)), names(part(t, 1))) }
	 & ("keys") { arrays.choose(t.parts, (p) { @if(p.label == "", #None(), #Some(p.label)) }) }
	 & (_) { arrays.of() }
}

list = (file : Int, type : #Node) -> Array[#Field] {
	catch(() {
		records.visible(file, type, type)
		arrays.choose(arrays.distinct(names(type)), (name) {
			catch(() { records.member(type, type, -1, name, #True()) })
			|> (#Ok(t) ? known(t)) {
				target = symbols.member(type, name)
				#Some(#Field(name = name, detail = symbols.describe(t), comment = comments.documentation(target)))
			}
			 & (_) { #None() }
		})
	}) |> (#Ok(found)) { found } & (#Error(_)) { arrays.of() }
}

receiver = (c : #Context) -> #Node {
	last = token(c.file, c.before - 1)
	sources.lookup(c.index, last.at)
	|> (#Some(u) ? known(inferred(u.expression))) { inferred(u.expression) }
	 & (#Some(u) ? u.kind != "namespace" && known(u.target)) { symbols.type_of(u.target) }
	 & (_ ? last.kind == "name" && token(c.file, c.before - 2).text != ".") {
		symbols.type_of(context.visible(c, last.text))
	 }
	 & (_) { none }
}

// Close only the brackets around the cursor. An unknown field still
// leaves the receiver's type in the checker, including nested calls.
trial = (c : #Context) <- (w : #Workspace, v : #View) -> Array[#Field] {
	f = c.file
	start = c.word.start
	before = arrays.take(f.lines, start.line - 1)
	prefix = strings.take(sources.line(f, start.line), start.column - 1)
	open = arrays.filter(arrays.take(f.tokens, c.before), (t) { t.close > c.before })
	closing = arrays.map(arrays.reverse(open), (t) { t.text |> ("(") { ")" } & ("[") { "]" } & (_) { "}" } })
	text = strings.join(arrays.append(before, arrays.of(prefix <> "i_completion" <> strings.concat(closing))), "\n") <> "\n"
	doc = #Document(uri = "", version = -1, text = text)
	files = documents.overlay(maps.from_array(arrays.of((paths.normalize(f.module.file), doc))))
	view = views.open(w.toolchain, v.root) <- (files)
	views.run(view, () {
		modules.find(f.module.path)
		|> (#Some(m)) {
			index = views.index_of(views.file(m))
			sources.lookup(index, start)
			|> (#Some(u) ? u.expression.form == "get") { list(m.id, inferred(part(u.expression, 0))) }
			 & (_) { arrays.of() }
		}
		 & (#None()) { arrays.of() }
	})
}

// fields first consults the existing graph. Recheck only an incomplete
// selection whose receiver has no type yet.
fields = (c : #Context) -> Array[#Field] {
	t = receiver(c)
	last = token(c.file, c.before - 1)
	@if(known(t), list(c.file.module.id, t), {
		@if(last.kind == "name" || last.text == ")", trial(c), arrays.of())
	})
}
