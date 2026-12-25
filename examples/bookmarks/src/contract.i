// SPDX-License-Identifier: GPL-3.0-or-later

// What the service offers, described once: its procedures, and where each of them is in the HTTP interface. The server
// answers them, the client calls them, and the OpenAPI document lists them.

(
	#Bookmark(..),
	#NotFound(..),
	#AlreadySaved(..),
	#Unauthorized(..),
	list_bookmarks,
	find_bookmark,
	add_bookmark,
	remove_bookmark,
	endpoints,
)

#Bookmark = (id = Int, url = String, title = String, tags = Array[String])

#NotFound = (id = Int)

#AlreadySaved = (url = String)

#Unauthorized = ()

bookmark = @schema.of(#Bookmark(
	id    = schema.int,
	url   = schema.string |> schema.pattern("^https?://"),
	title = schema.string |> schema.min_length(1),
	tags  = schema.array(schema.string),
))

draft = @schema.of((
	url   = schema.string |> schema.pattern("^https?://"),
	title = schema.string |> schema.min_length(1),
	tags  = schema.default(schema.array(schema.string), arrays.of()),
))

numbered = @schema.of((id = schema.int))

missing = rpc.errors(@schema.of(#NotFound(id = schema.int)), status = 404)

refused = rpc.errors(@schema.of(#AlreadySaved(url = schema.string), #Unauthorized()), arrays.of(("AlreadySaved", 409), ("Unauthorized", 401)))

not_removed = rpc.errors(@schema.of(#NotFound(id = schema.int), #Unauthorized()), arrays.of(("NotFound", 404), ("Unauthorized", 401)))

list_bookmarks = rpc.query(
	"list_bookmarks",
	@schema.of((tag = schema.optional(schema.string))),
	schema.array(bookmark),
	summary = "All bookmarks, or those with a tag",
)

find_bookmark = rpc.query("find_bookmark", numbered, bookmark, missing, summary = "One bookmark")

add_bookmark = rpc.mutation("add_bookmark", draft, bookmark, refused, summary = "Saves a bookmark")

remove_bookmark = rpc.mutation("remove_bookmark", numbered, schema.nothing, not_removed, summary = "Removes a bookmark")

endpoints = arrays.of(
	api.get("/bookmarks", list_bookmarks),
	api.get("/bookmarks/{id}", find_bookmark),
	api.post("/bookmarks", add_bookmark, status = 201),
	api.delete("/bookmarks/{id}", remove_bookmark),
)
