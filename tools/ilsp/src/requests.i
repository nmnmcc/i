// SPDX-License-Identifier: GPL-3.0-or-later

// Route each editor query to the view that owns its document.

(
	(#Place) = compiler/core,
	compiler/formatting,
	ilsp/actions,
	ilsp/catalog,
	ilsp/completion,
	ilsp/context,
	ilsp/display,
	ilsp/documents,
	ilsp/moves,
	(#Problem, Object, get, text) = ilsp/protocol,
	ilsp/references,
	ilsp/rename,
	ilsp/signature,
	(#File, #Span) = ilsp/sources,
	ilsp/views,
	ilsp/workspace,
)

(
	reply,
)

// Keep unchanged complete lines outside the replacement so that client
// selections, breakpoints and folded definitions survive formatting.
format = (f : #File) -> Array[Object] {
	old = f.module.text
	catch(() { formatting.format(old) })
	|> (#Ok(result) ? result != old) {
		before = strings.split(old, "\n")
		after = strings.split(result, "\n")
		n = arrays.length(before)
		m = arrays.length(after)
		prefix = (k : Int) -> Int {
			@if(k + 1 < n && k + 1 < m && arrays.at(before, k) == arrays.at(after, k), prefix(k + 1), k)
		}
		first = prefix(0)
		suffix = (a : Int, b : Int) -> (Int, Int) {
			@if(a > first && b > first && arrays.at(before, a) == arrays.at(after, b), suffix(a - 1, b - 1), (a + 1, b + 1))
		}
		(a, b) = suffix(n - 1, m - 1)
		line = (i : Int) { #Place(file = f.module.id, line = i + 1, column = 1) }
		end = @if(a == n, sources.end(f), line(a))
		body = strings.join(arrays.slice(after, first, b - first), "\n") <> @if(b < m, "\n", "")
		arrays.of(protocol.edit(#Span(start = line(first), end = end), body))
	}
	 & (_) { arrays.of() }
}

unknown = (method : String) <- (_ : #Fail[#Problem]) -> Never { raise(#Problem(code = -32601, message = "Unknown method '" <> method <> "'.")) }

query = (f : #File, method : String, params : Json) <- (_ : #Fail[#Problem]) -> Json {
	index = views.index_of(f)
	cursor = protocol.place(f.module.id, get(params, "position"))
	use = sources.lookup(index, cursor)
	method
	|> ("textDocument/documentSymbol") { display.outline(f, index) }
	 & ("textDocument/inlayHint") { display.hints(index, get(params, "range")) }
	 & ("textDocument/semanticTokens/full") { display.colors(index) }
	 & ("textDocument/codeLens") { display.lenses(f, index) }
	 & ("textDocument/signatureHelp") { signature.help(context.at(f, index, cursor)) }
	 & ("textDocument/codeAction") { actions.actions(f, index, params) }
	 & ("textDocument/completion") { completion.complete(context.at(f, index, cursor)) }
	 & ("textDocument/hover") { display.hover(use) }
	 & ("textDocument/definition") { display.definition(use) }
	 & ("textDocument/references") { references.references(f, use, get(get(params, "context"), "includeDeclaration") == #True()) }
	 & ("textDocument/prepareRename") { rename.rename(f, use, #None()) }
	 & ("textDocument/rename") { rename.rename(f, use, #Some(text(params, "newName"))) }
	 & ("textDocument/documentHighlight") { references.highlights(f, use) }
	 & (_) { unknown(method) }
}

answer = (request : Json) <- (_ : #Fail[#Problem]) -> Json {
	method = text(request, "method")
	params = get(request, "params")
	doc = get(params, "textDocument")
	file = options.flat_map(documents.path(text(doc, "uri")), workspace.find)
	method
	|> ("completionItem/resolve") { params }
	 & ("workspace/willRenameFiles") { moves.will_rename(protocol.items(params, "files")) }
	 & ("workspace/symbol") { catalog.search(text(params, "query")) }
	 & (_) {
		file
		|> (#Some((_, f)) ? method == "textDocument/formatting") { format(f) }
		 & (#Some((view, f))) { views.run(view, () { query(f, method, params) }) }
		 & (#None() ? options.is_some(json.get(params, "textDocument"))) { raise(#Problem(code = -32602, message = "Open the i document first.")) }
		 & (#None()) { unknown(method) }
	 }
}

// reply returns either the requested result or a JSON-RPC error.
reply = (request : Json) -> Object {
	id = get(request, "id")
	catch(() { answer(request) })
	|> (#Ok(result)) { protocol.reply(id, result) }
	 & (#Error(problem)) { protocol.failure(id, problem.code, problem.message) }
}
