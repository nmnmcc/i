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
	service_name,
	features,
)

// A #Note is a note, by its number.
#Note = (id = Int, title = String, text = String)

// #NoSuchNote says that there is no note with the number.
#NoSuchNote = (id = Int)

// note is the schema of a note, whose title is not empty.
note = @schemas.of[#Note](title = schemas.string |> schemas.min_length(1))

draft = @schemas.of((title = schemas.string |> schemas.min_length(1), text = schemas.default(schemas.string, "")))

missing = rpc.errors(@schemas.of[#NoSuchNote](), status = 404)

// add_note writes a note, and returns it.
add_note = rpc.mutation("add_note", draft, note, summary = "Writes a note")

// find_note returns the note with the number.
find_note = rpc.query("find_note", @schemas.of[(id = Int)](), note, missing, summary = "One note")

// search_notes returns the notes that contain all of the words.
search_notes = rpc.query(
	"search_notes",
	@schemas.of((words = schemas.default(schemas.string, ""))),
	schemas.array(note),
	summary = "The notes that contain all of the words",
)

// follow_notes sends the notes that there are, and then each new one.
follow_notes = rpc.subscription(
	"follow_notes",
	schemas.nothing,
	note,
	summary = "The notes that there are, and then each new one",
)

// endpoints are the places of the procedures in the HTTP interface.
endpoints = arrays.of(
	api.get("/notes{?words}", search_notes),
	api.get("/notes/{id}", find_note),
	api.post("/notes", add_note, status = 201),
	api.get("/news", follow_notes),
)

// service_name is what the service is called with gRPC. A change that breaks its clients would be a 'v2'.
service_name = "notes.v1.Notes"

// features are what the Model Context Protocol offers besides the tools: a note is also a resource.
features = arrays.of(mcp.resource("notes://{id}", find_note))
