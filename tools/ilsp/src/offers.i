// SPDX-License-Identifier: GPL-3.0-or-later

// Suggestions are emitted in priority order. Keep the first occurrence
// of a name so that a local declaration wins over an automatic import.

(
	(#Module) = compiler/modules,
	(#Node) = compiler/syntax,
	(#Table, table) = compiler/tables,
	(known, none) = compiler/typing,
	ilsp/catalog,
	ilsp/comments,
	(#Context) = ilsp/context,
	ilsp/imports,
	(Object) = ilsp/protocol,
	(#Span) = ilsp/sources,
	ilsp/symbols,
	ilsp/views,
	(object) = std/data/json,
)

(
	#Offers,
	collect,
	wanted,
	offer,
	value,
	exports,
)

// An #Offers service belongs to one completion request.
#Offers = (context = #Context, seen = #Table[String, ()], emit = (Object) -> ())

// collect builds the completion list in the order of the offers.
collect = [N](c : #Context, fill : () <- (..N, #Offers) -> ()) -> Object {
	items = coroutines.collect((emit : (Object) -> ()) {
		fill() <- (#Offers(context = c, seen = table(), emit = emit))
	})
	object(("isIncomplete", not(c.prose)), items = items)
}

// wanted allows a caller to skip unused documentation and import edits.
wanted = (name : String) <- (out : #Offers) -> Bool {
	name != "" && not(out.seen.has(name)) && catalog.matches(name, out.context.prefix)
}

// offer emits a completion with an optional source, type and import edit.
offer = (
	name    : String,
	kind    : Int,
	rank    : Int = 1,
	path    : String = "",
	extra   : Option[Object] = #None(),
	detail  : String = "",
	comment : String = "",
	word    : Option[#Span] = #None(),
) <- (out : #Offers) -> () {
	@if(wanted(name), {
		out.seen.put(name, ())
		area = options.default_value(word, out.context.word)
		entry = object(("sortText", show(rank) <> name), ("textEdit", protocol.edit(area, name)), label = name, kind = kind)
		source = @if(path == "", entry, maps.insert(entry, "labelDetails", object(description = path)))
		edits = extra |> (#Some(edit)) { maps.insert(source, "additionalTextEdits", arrays.of(edit)) } & (#None()) { source }
		typed = @if(detail == "", edits, maps.insert(edits, "detail", detail))
		out.emit(@if(comment == "", typed, maps.insert(typed, "documentation", protocol.markdown("", comment))))
	}, ())
}

// value filters type names and values according to the cursor position.
value = (
	name     : String,
	target   : #Node,
	path     : String = "",
	extra    : Option[Object] = #None(),
	rank     : Int = 1,
	comment  : String = "",
	function : Bool = #False(),
	all      : Bool = #False(),
) <- (out : #Offers) -> () {
	@if(wanted(name), {
		nominal = strings.starts_with(name, "#")
		type = nominal || strings.contains("ABCDEFGHIJKLMNOPQRSTUVWXYZ", strings.take(name, 1))
		@if(all || nominal || type == out.context.type, {
			fn = function || { known(target) && symbols.kind(target) == "function" }
			kind = @if(fn, 3, @if(type, 7, 6))
			doc = @if(comment == "", comments.documentation(target), comment)
			offer(name, kind, rank, path, extra, symbols.detail(target), doc)
		}, ())
	}, ())
}

item = (m : #Module, name : String, extra : Option[Object], rank : Int, all : Bool) -> () {
	@if(m.id >= 0, value(name, symbols.local(m, name), m.path, extra, rank, all = all), {
		arrays.find(catalog.declarations(m), (pair) { pair.0.name == name })
		|> (#Some((target, kind))) {
			doc = comments.above(views.file(m), target.token.at.line)
			value(name, target, m.path, extra, rank, doc, kind == "function", all)
		}
		 & (#None()) { value(name, none, m.path, extra, rank, all = all) }
	})
}

// exports offers names in a header, after a dot or as new imports.
exports = (m : #Module, mode : "qualified" | "module" | "name" | "header") <- (out : #Offers) -> () {
	c = out.context
	arrays.each(m.tree.exports, (entry) {
		name = entry.name
		visible = c.type || mode == "header" || entry.constructor || not(strings.starts_with(name, "#"))
		@if(visible && wanted(name), {
			mode
			|> ("name") { options.each(imports.add(c.file, m.path, name), (edit) { item(m, name, #Some(edit), 3, #False()) }) }
			 & ("module") { options.each(imports.add(c.file, m.path), (edit) { item(m, name, #Some(edit), 1, #False()) }) }
			 & (_) { item(m, name, #None(), 1, mode == "header") }
		}, ())
	})
}
