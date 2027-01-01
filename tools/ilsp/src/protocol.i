// SPDX-License-Identifier: GPL-3.0-or-later

// The JSON boundary of the language server. Keep editor coordinates
// zero-based here. The rest of the server uses compiler positions [3.1].

(
	(#Place) = compiler/core,
	(Documents) = ilsp/documents,
	(#Span) = ilsp/sources,
	(#Null, object) = std/data/json,
)

(
	Object,
	#Problem(..),
	get,
	text,
	number,
	items,
	members,
	position,
	place,
	range,
	location,
	edit,
	changes,
	markdown,
	reply,
	failure,
	notification,
	initialize,
)

// Object is a JSON object.
Object = #Map[String, Json]

// A #Problem rejects one request.
#Problem = (code = Int, message = String)

// get treats a missing member as null.
get = (value : Json, name : String) -> Json { options.default_value(json.get(value, name), #Null()) }

// text reads an optional string member.
text = (value : Json, name : String) -> String { get(value, name) |> (s : String) { s } & (_) { "" } }

// number reads an integer member.
number = (value : Json, name : String, fallback : Int = 0) -> Int { get(value, name) |> (n : Int) { n } & (_) { fallback } }

// items reads an optional array member.
items = (value : Json, name : String) -> Array[Json] { get(value, name) |> (a : Array[Json]) { a } & (_) { arrays.of() } }

// members treats a value with no members as an empty object.
members : (Json) -> Object = (o : Object) { o } & (_) { object() }

// position converts a compiler position to an LSP position.
position = (p : #Place) -> Object { object(line = math.max(0, p.line - 1), character = math.max(0, p.column - 1)) }

// place converts an LSP position to a compiler position.
place = (file : Int, p : Json) -> #Place {
	offset = (name : String) { math.min(2147483647, math.max(0, number(p, name))) + 1 }
	#Place(file = file, line = offset("line"), column = offset("character"))
}

// range converts a compiler span to an LSP range.
range = (s : #Span) -> Object { object(start = position(s.start), end = position(s.end)) }

// location identifies a range in a document.
location = (docs : Documents, path : String, s : #Span) -> Object {
	object(uri = documents.uri(docs, path), range = range(s))
}

// edit replaces a range in one document.
edit = (s : #Span, value : String) -> Object { object(("newText", value), range = range(s)) }

// changes groups edits by URI.
changes = (edits : Array[(String, Object)]) -> Object {
	grouped = arrays.group_by(edits, (item) { item.0 })
	object(changes = maps.from_array(arrays.map(grouped, ((uri, rows)) { (uri, arrays.map(rows, (item) { item.1 })) })))
}

// markdown combines a signature with its doc comment.
markdown = (signature : String, comment : String) -> Object {
	code = @if(signature == "", "", "```i\n" <> signature <> "\n```")
	separator = @if(code == "" || comment == "", "", "\n\n")
	object(kind = "markdown", value = code <> separator <> comment)
}

// reply answers a successful request.
reply = (id : Json, result : Json) -> Object { object(jsonrpc = "2.0", id = id, result = result) }

// failure answers a request that the server could not fulfill.
failure = (id : Json, code : Int, message : String) -> Object {
	object(jsonrpc = "2.0", id = id, error = object(code = code, message = message))
}

// notification is a message with no reply.
notification = (method : String, params : Json) -> Object { object(jsonrpc = "2.0", method = method, params = params) }

// initialize advertises only the requests handled by this server.
initialize = (version : String) -> Object {
	legend = object(
		("tokenTypes", arrays.of("namespace", "type", "function", "variable", "parameter", "property")),
		("tokenModifiers", arrays.of("declaration")),
	)
	filters = arrays.of(
		object(scheme = "file", pattern = object(glob = "**/*.i", matches = "file")),
		object(scheme = "file", pattern = object(glob = "**/src/**", matches = "folder")),
	)
	workspace = object(
		("workspaceFolders", object(("changeNotifications", #True()), supported = #True())),
		("fileOperations", object(("willRename", object(filters = filters)))),
	)
	capabilities = object(
		("positionEncoding", "utf-16"),
		("textDocumentSync", object(("openClose", #True()), change = 1, save = #True())),
		("completionProvider", object(("triggerCharacters", arrays.of(".", "#", "/")), ("resolveProvider", #True()))),
		("signatureHelpProvider", object(("triggerCharacters", arrays.of("(", ",")))),
		("hoverProvider", #True()),
		("definitionProvider", #True()),
		("referencesProvider", #True()),
		("documentHighlightProvider", #True()),
		("documentSymbolProvider", #True()),
		("workspaceSymbolProvider", #True()),
		("renameProvider", object(("prepareProvider", #True()))),
		("codeActionProvider", object(("codeActionKinds", arrays.of("quickfix", "source.organizeImports")))),
		("codeLensProvider", object(("resolveProvider", #False()))),
		("inlayHintProvider", #True()),
		("semanticTokensProvider", object(legend = legend, full = #True())),
		("documentFormattingProvider", #True()),
		workspace = workspace,
	)
	object(("serverInfo", object(name = "i", version = version)), capabilities = capabilities)
}
