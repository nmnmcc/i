// SPDX-License-Identifier: GPL-3.0-or-later

// What the service offers, described once. The server answers these endpoints, the client calls them, and the
// OpenAPI document lists them.

(
	#Bookmark(..),
	#NotFound(..),
	#AlreadySaved(..),
	#Unauthorized(..),
	bookmark,
	list,
	find,
	add,
	remove,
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

id = @schema.of((id = schema.int))

not_found = @schema.of(#NotFound(id = schema.int))

refusal = @schema.of(#AlreadySaved(url = schema.string), #Unauthorized())

list = api.get("/bookmarks", schema.array(bookmark))
	|> api.parameters(@schema.of((tag = schema.optional(schema.string))))
	|> api.summary("All bookmarks, or those with a tag")

find = api.get("/bookmarks/{id}", bookmark)
	|> api.parameters(id)
	|> api.failing(not_found, status = 404)
	|> api.summary("One bookmark")

add = api.post("/bookmarks", draft, bookmark)
	|> api.status(201)
	|> api.failing(refusal, statuses = arrays.of(("AlreadySaved", 409), ("Unauthorized", 401)))
	|> api.summary("Saves a bookmark")

remove = api.delete("/bookmarks/{id}", schema.nothing)
	|> api.parameters(id)
	|> api.failing(@schema.of(#NotFound(id = schema.int), #Unauthorized()), status = 404)
	|> api.summary("Removes a bookmark")
