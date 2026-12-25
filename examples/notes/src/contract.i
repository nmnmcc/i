// SPDX-License-Identifier: GPL-3.0-or-later

// What the program offers, whoever calls it and however the call arrives. Nothing here knows a protocol, except for the
// endpoints, which say where the procedures are in the HTTP interface, the features, which say what is more than a tool
// for a model, and the name of the service.

(
	#Note(..),
	#NoSuchNote(..),
	note,
	add_note,
	find_note,
	search_notes,
	follow_notes,
	endpoints,
	features,
	service_name,
)

#Note = (id = Int, title = String, text = String)

#NoSuchNote = (id = Int)

note = @schema.of(#Note(id = schema.int, title = schema.string |> schema.min_length(1), text = schema.string))

draft = @schema.of((title = schema.string |> schema.min_length(1), text = schema.default(schema.string, "")))

missing = rpc.errors(@schema.of(#NoSuchNote(id = schema.int)), status = 404)

add_note = rpc.mutation("add_note", draft, note, summary = "Writes a note")

find_note = rpc.query("find_note", @schema.of((id = schema.int)), note, missing, summary = "One note")

search_notes = rpc.query(
	"search_notes",
	@schema.of((words = schema.default(schema.string, ""))),
	schema.array(note),
	summary = "The notes that contain all of the words",
)

follow_notes = rpc.subscription(
	"follow_notes",
	schema.nothing,
	note,
	summary = "The notes that there are, and then each new one",
)

endpoints = arrays.of(
	api.get("/notes{?words}", search_notes),
	api.get("/notes/{id}", find_note),
	api.post("/notes", add_note, status = 201),
	api.get("/news", follow_notes),
)

// What the service is called with gRPC. A change that breaks its clients would be a 'v2'.
service_name = "notes.v1.Notes"

features = arrays.of(mcp.resource("notes://{id}", find_note))
