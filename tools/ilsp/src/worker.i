// SPDX-License-Identifier: GPL-3.0-or-later

// The analyzer reads one immutable document snapshot. The private channel
// carries one JSON value per line. Only the protocol process speaks LSP.

(
	(#Toolchain) = compiler/driver/toolchain,
	ilsp/diagnostics,
	(#Document) = ilsp/documents,
	(get, items, number, text) = ilsp/protocol,
	ilsp/requests,
	(#Workspace) = ilsp/workspace,
	(object) = std/data/json,
)

(
	run,
)

snapshot = (tc : #Toolchain, data : Json) -> #Workspace {
	files = arrays.choose(items(data, "documents"), (doc) {
		uri = text(doc, "uri")
		documents.path(uri)
		|> options.map((file) { (file, #Document(uri = uri, text = text(doc, "text"), version = number(doc, "version", -1))) })
	})
	folders = arrays.choose(items(data, "folders"), (item) { item |> (s : String) { #Some(s) } & (_) { #None() } })
	workspace.create(tc, folders, get(data, "runs") == #True(), maps.from_array(files))
}

send = (message : Json) -> () { print(json.stringify(message)) }

publish = (w : #Workspace) -> () {
	names = arrays.filter(maps.keys(w.inputs.read()), (file) { not(maps.contains_key(w.documents, file)) })
	patterns = arrays.concat(arrays.map(names, (file) {
		pattern = "**/" <> regex.replace(paths.name(file), "[*?{}\\[\\]!,]", "?")
		arrays.of(pattern, pattern <> "/*")
	}))
	@if(arrays.is_empty(patterns), (), send(object(watchers = patterns)))
	arrays.each(maps.to_array(w.files.read()), ((file, (view, source))) {
		doc = options.or_panic(maps.get(w.documents, file))
		send(diagnostics.notice(doc, source, view.errors))
	})
	send(object(ready = #True()))
}

answer = () <- (input : #Console, _ : #Workspace) -> () {
	input.read_line()
	|> (#None()) { () }
	 & (#Some(line)) {
		request = json.parse(line)
		send(console.silent(() { requests.reply(request) }))
		answer()
	 }
}

analyze = (w : #Workspace) -> () {
	console.silent(() { workspace.load() <- (w) })
	publish(w)
	answer() <- (w)
}

// run limits editor expansions to ten seconds. The command line has
// no such timeout. Any output of the compiler stays off the channel.
run = (tc : #Toolchain) <- (input : #Console) -> Int {
	catch(() {
		data = json.parse(options.default_value(input.read_line(), ""))
		w = snapshot(#Toolchain(..tc, expansion_seconds = 10), data)
		analyze(w) <- (documents.overlay(w.documents))
	}) |> (#Ok(_)) { 0 } & (#Error(_)) { 1 }
}
