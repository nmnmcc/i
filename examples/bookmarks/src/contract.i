// SPDX-License-Identifier: GPL-3.0-or-later

// What the service offers, described once: its procedures, and where each of them is in the HTTP interface. The server
// answers them, the client calls them, and the OpenAPI document lists them.

(
	#Bookmark(..),
	#NotFound(..),
	#AlreadySaved(..),
	#Unauthorized(..),
	#WrongPassword(..),
	sign_in,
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

#WrongPassword = ()

url = schema.string |> schema.pattern("^https?://")

title = schema.string |> schema.min_length(1)

bookmark = @schema.of[#Bookmark](url = url, title = title)

draft = @schema.of((
	url   = url,
	title = title,
	tags  = schema.default(schema.array(schema.string), arrays.of()),
))

numbered = @schema.of[(id = Int)]()

missing = rpc.errors(@schema.of[#NotFound](), status = 404)

refused = rpc.errors(@schema.of[#AlreadySaved | #Unauthorized](), arrays.of(("AlreadySaved", 409), ("Unauthorized", 401)))

not_removed = rpc.errors(@schema.of[#NotFound | #Unauthorized](), arrays.of(("NotFound", 404), ("Unauthorized", 401)))

// Signing in gives a token, which the requests that change something carry.
sign_in = rpc.mutation(
	"sign_in",
	@schema.of((password = schema.string)),
	@schema.of((token = schema.string)),
	rpc.errors(@schema.of[#WrongPassword](), status = 401),
	summary = "Signs in as the owner",
)

list_bookmarks = rpc.query(
	"list_bookmarks",
	@schema.of[(tag = Option[String])](),
	schema.array(bookmark),
	summary = "All bookmarks, or those with a tag",
)

find_bookmark = rpc.query("find_bookmark", numbered, bookmark, missing, summary = "One bookmark")

// Only the owner may change something, so these two need to know who calls.
add_bookmark = rpc.mutation("add_bookmark", draft, bookmark, refused, summary = "Saves a bookmark", authenticated = #True())

remove_bookmark = rpc.mutation(
	"remove_bookmark",
	numbered,
	schema.nothing,
	not_removed,
	summary       = "Removes a bookmark",
	authenticated = #True(),
)

endpoints = arrays.of(
	api.post("/session", sign_in),
	api.get("/bookmarks", list_bookmarks),
	api.get("/bookmarks/{id}", find_bookmark),
	api.post("/bookmarks", add_bookmark, status = 201),
	api.delete("/bookmarks/{id}", remove_bookmark),
)
