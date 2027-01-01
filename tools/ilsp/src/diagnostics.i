// SPDX-License-Identifier: GPL-3.0-or-later

// Link a diagnostic to the specification section that defines it.
// Only the derived anchors are needed by the installed server.

(
	(#Place) = compiler/core,
	(#Fault) = compiler/faults,
	(#Document) = ilsp/documents,
	(Object) = ilsp/protocol,
	(#File, line, span) = ilsp/sources,
	(object) = std/data/json,
)

(
	notice,
	clear,
)

sections = () <- (files : #Files) -> Array[(String, String)] {
	text = files.read("../../SPEC.md")
	arrays.choose(strings.lines(text), (heading) {
		@if(regex.is_match(heading, "^### [0-9]+\\.[0-9]+\\."), {
			body = strings.skip(heading, 4)
			number = arrays.at(strings.split(body, " "), 0)
			rule = strings.take(number, strings.length(number) - 1)
			anchor = regex.replace(strings.to_lower(body), "[^a-z0-9_ -]", "")
			#Some((rule, strings.replace(anchor, " ", "-")))
		}, #None())
	})
}

anchors = maps.from_array(@sections())

length = (s : String) -> Int {
	regex.find(s, "^[#_a-zA-Z0-9]+")
	|> (#Some(match)) { strings.length(match.text) }
	 & (#None() ? s == "") { 0 }
	 & (#None()) {
		c = strings.code_at(s, 0)
		@if(c >= 55296 && c < 56320, 2, 1)
	 }
}

diagnostic = (f : #File, fault : #Fault) -> Option[Object] {
	file = f.module.id
	at = fault.at |> (#Some(p) ? p.file >= 0) { p } & (_) { #Place(file = file, line = 1, column = 1) }
	@if(at.file != file, #None(), {
		tail = strings.skip(line(f, at.line), at.column - 1)
		result = object(
			code     = faults.identifier(fault.rule),
			source   = "i",
			severity = 1,
			message  = fault.message,
			range    = protocol.range(span(at, length(tail))),
		)
		link = maps.get(anchors, fault.rule)
			|> (#None()) { result }
			 & (#Some(anchor)) {
				href = "https://github.com/nmnmcc/i/blob/main/SPEC.md#" <> anchor
				maps.insert(result, "codeDescription", object(href = href))
			 }
		#Some(link)
	})
}

publish = (params : Object) -> Object { protocol.notification("textDocument/publishDiagnostics", params) }

// notice publishes only the diagnostics for the current document version.
notice = (doc : #Document, f : #File, errors : Array[#Fault]) -> Object {
	issues = arrays.choose(errors, (error) { diagnostic(f, error) })
	params = object(uri = doc.uri, diagnostics = issues)
	publish(@if(doc.version < 0, params, maps.insert(params, "version", doc.version)))
}

// clear removes the diagnostics of a closed document.
clear = (uri : String) -> Object { publish(object(uri = uri, diagnostics = arrays.of())) }
