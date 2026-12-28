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

// A #Bookmark is a saved address, with its number, its title, and its tags.
#Bookmark = (id = Int, url = String, title = String, tags = Array[String])

// #NotFound says that there is no bookmark with the number.
#NotFound = (id = Int)

// #AlreadySaved says that the address is saved already.
#AlreadySaved = (url = String)

// #Unauthorized says that the caller does not show the token of the owner.
#Unauthorized = ()

// #WrongPassword says that the password is not the one of the owner.
#WrongPassword = ()

url = schemas.string |> schemas.pattern("^https?://")

title = schemas.string |> schemas.min_length(1)

bookmark = @schemas.of[#Bookmark](url = url, title = title)

draft = @schemas.of((
	url   = url,
	title = title,
	tags  = schemas.default(schemas.array(schemas.string), arrays.of()),
))

numbered = @schemas.of[(id = Int)]()

missing = rpc.errors(@schemas.of[#NotFound](), status = 404)

not_added = rpc.errors(
	@schemas.of[#AlreadySaved | #Unauthorized](),
	arrays.of(("AlreadySaved", 409), ("Unauthorized", 401)),
)

not_removed = rpc.errors(@schemas.of[#NotFound | #Unauthorized](), arrays.of(("NotFound", 404), ("Unauthorized", 401)))

// sign_in gives the owner, who shows the password, a token, which the requests that change something carry.
sign_in = rpc.mutation(
	"sign_in",
	@schemas.of((password = schemas.string)),
	@schemas.of((token = schemas.string)),
	rpc.errors(@schemas.of[#WrongPassword](), status = 401),
	summary = "Signs in as the owner",
)

// list_bookmarks returns every bookmark, or those with a tag.
list_bookmarks = rpc.query(
	"list_bookmarks",
	@schemas.of[(tag = Option[String])](),
	schemas.array(bookmark),
	summary = "All bookmarks, or those with a tag",
)

// find_bookmark returns the bookmark with the number.
find_bookmark = rpc.query("find_bookmark", numbered, bookmark, missing, summary = "One bookmark")

// add_bookmark saves a bookmark, and returns it. Only the owner may change something, so this needs to know who calls.
add_bookmark = rpc.mutation(
	"add_bookmark",
	draft,
	bookmark,
	not_added,
	summary       = "Saves a bookmark",
	authenticated = #True(),
)

// remove_bookmark removes the bookmark with the number. Only the owner may do it.
remove_bookmark = rpc.mutation(
	"remove_bookmark",
	numbered,
	schemas.nothing,
	not_removed,
	summary       = "Removes a bookmark",
	authenticated = #True(),
)

// endpoints are the places of the procedures in the HTTP interface.
endpoints = arrays.of(
	api.post("/session", sign_in),
	api.get("/bookmarks", list_bookmarks),
	api.get("/bookmarks/{id}", find_bookmark),
	api.post("/bookmarks", add_bookmark, status = 201),
	api.delete("/bookmarks/{id}", remove_bookmark),
)
