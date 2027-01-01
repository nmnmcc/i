// SPDX-License-Identifier: GPL-3.0-or-later

// The protocol task owns the client state. The analysis task sees only
// a snapshot of the current documents, options and workspace folders.

(
	(#Table, counter, table) = compiler/tables,
	ilsp/diagnostics,
	(#Document, Documents) = ilsp/documents,
	ilsp/framing,
	(Object, failure, get, items, number, reply, text) = ilsp/protocol,
	(#Null, object) = std/data/json,
)

(
	#Session(..),
	#Pending(..),
	create,
	handle,
	snapshot,
	register,
	stopped,
)

// A #Pending request stays in order until answered or cancelled.
#Pending = (serial = Int, id = Json, request = Json)

// A #Session survives edits and analyzer failures.
#Session = (
	version     = String,
	initialized = Bool,
	shutdown    = Bool,
	watches     = Bool,
	registered  = #Table[String, ()],
	serial      = () -> Int,
	folders     = Array[String],
	runs        = Bool,
	documents   = Documents,
	pending     = Array[#Pending],
)

// create starts a session before the initialization handshake.
create = (version : String) -> #Session {
	#Session(
		version     = version,
		initialized = #False(),
		shutdown    = #False(),
		watches     = #False(),
		registered  = table(),
		serial      = counter(),
		folders     = arrays.of(),
		runs        = #False(),
		documents   = maps.empty(),
		pending     = arrays.of(),
	)
}

// register asks for each watch only once, even after an edit.
register = (s : #Session, names : Array[Json]) -> () {
	@if(s.watches, {
		watches = arrays.choose(names, (name) {
			name
			|> (pattern : String ? not(s.registered.has(pattern))) {
				s.registered.put(pattern, ())
				#Some(object(("globPattern", pattern)))
			}
			 & (_) { #None() }
		})
		@if(arrays.is_empty(watches), (), {
			id = "i-watch-" <> show(s.serial())
			entry = object(id = id, method = "workspace/didChangeWatchedFiles", ("registerOptions", object(watchers = watches)))
			framing.write(object(jsonrpc = "2.0", id = id, method = "client/registerCapability", params = object(registrations = arrays.of(entry))))
		})
	}, ())
}

folders = (values : Array[Json]) -> Array[String] {
	arrays.choose(values, (folder) { documents.path(text(folder, "uri")) })
}

initialize = (s : #Session, p : Json) -> #Session {
	caps = get(get(p, "capabilities"), "workspace")
	roots = get(p, "workspaceFolders")
		|> (list : Array[Json]) { folders(list) }
		 & (_) { options.to_array(documents.path(text(p, "rootUri"))) }
	#Session(
		..s,
		initialized = #True(),
		folders     = roots,
		watches     = get(get(caps, "didChangeWatchedFiles"), "dynamicRegistration") == #True(),
		runs        = get(get(p, "initializationOptions"), "runs") == #True(),
	)
}

change = (s : #Session, method : String, p : Json) -> #Session {
	doc = get(p, "textDocument")
	uri = text(doc, "uri")
	documents.path(uri)
	|> (#None()) { s }
	 & (#Some(path) ? method == "textDocument/didClose") {
		framing.write(diagnostics.clear(uri))
		#Session(..s, documents = maps.remove(s.documents, path))
	 }
	 & (#Some(path)) {
		body = options.default_value(arrays.last(items(p, "contentChanges")), doc)
		get(body, "text")
		|> (source : String) {
			version = number(doc, "version", -1)
			saved = maps.get(s.documents, path)
			previous = options.default_value(options.map(saved, (d) { d.version }), -1)
			n = @if(method == "textDocument/didSave" && version < 0, previous, version)
			opened = #Document(uri = uri, version = n, text = source)
			#Session(..s, documents = maps.insert(s.documents, path, opened))
		}
		 & (_) { s }
	 }
}

// snapshot encodes the complete inputs of one analysis.
snapshot = (s : #Session) -> Object {
	docs = arrays.map(maps.values(s.documents), (d : #Document) { object(uri = d.uri, version = d.version, text = d.text) })
	object(folders = s.folders, runs = s.runs, documents = docs)
}

// stopped rejects the pending requests if the analyzer exits unexpectedly.
stopped = (s : #Session) -> #Session {
	arrays.each(s.pending, (item) { framing.write(failure(item.id, -32603, "Analysis stopped.")) })
	#Session(..s, pending = arrays.of())
}

refresh = arrays.of(
	"textDocument/didOpen",
	"textDocument/didChange",
	"textDocument/didClose",
	"textDocument/didSave",
	"workspace/didChangeWatchedFiles",
)

// handle processes a message locally or queues a query for the analyzer.
// Only changes to the analysis inputs require a fresh process.
handle = (s : #Session, message : String) -> (#Session, "keep" | "restart" | "exit") {
	catch(() { json.parse(message) })
	|> (#Error(_)) {
		framing.write(failure(#Null(), -32700, "Invalid JSON."))
		(s, "keep")
	}
	 & (#Ok(request)) {
		method = text(request, "method")
		p = get(request, "params")
		id = get(request, "id")
		asks = options.is_some(json.get(request, "id"))
		method
		|> ("") { (s, "keep") }
		 & ("exit") { (s, "exit") }
		 & ("initialize" ? not(s.initialized)) {
			framing.write(reply(id, protocol.initialize(s.version)))
			(initialize(s, p), "keep")
		 }
		 & (_ ? not(s.initialized) || s.shutdown || method == "initialize") {
			@if(asks, framing.write(failure(id, @if(s.initialized, -32600, -32002), "Unexpected request.")), ())
			(s, "keep")
		 }
		 & ("initialized") {
			register(s, arrays.of("**/*.i", "**/*.c", "**/*.h", "**/i.toml", "**/i.lock"))
			(s, "keep")
		 }
		 & ("shutdown") {
			framing.write(reply(id, #Null()))
			(#Session(..s, shutdown = #True(), pending = arrays.of()), "restart")
		 }
		 & ("$/cancelRequest") {
			cancel = get(p, "id")
			pending = arrays.filter(s.pending, (r) { r.id != cancel })
			@if(arrays.length(pending) != arrays.length(s.pending), framing.write(failure(cancel, -32800, "Request cancelled.")), ())
			(#Session(..s, pending = pending), "keep")
		 }
		 & ("workspace/didChangeWorkspaceFolders") {
			event = get(p, "event")
			removed = folders(items(event, "removed"))
			kept = arrays.filter(s.folders, (path) { not(arrays.contains(removed, path)) })
			roots = arrays.distinct(arrays.append(kept, folders(items(event, "added"))))
			(#Session(..s, folders = roots), "restart")
		 }
		 & (_ ? arrays.contains(refresh, method)) { (change(s, method, p), "restart") }
		 & (_ ? asks) {
			pending = arrays.append(s.pending, arrays.of(#Pending(serial = s.serial(), id = id, request = request)))
			(#Session(..s, pending = pending), "keep")
		 }
		 & (_) { (s, "keep") }
	 }
}
