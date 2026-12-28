// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Sessions: what a server remembers of one browser between its requests, such as who has signed in. The browser holds
// the random name of its session in a cookie, and the server keeps the data, so that it can end any session at any time:
//
//     #Account = (name = String)
//
//     page = (request : #Request) <- (session : #Session[#Account]) -> #Response {
//         session.get()
//         |> (#Some(account)) { http.text("Hello, " <> account.name) }
//          & (#None()) { http.text("Who are you?") }
//     }
//
//     main = () {
//         sessions.memory(() { server.listen(sessions.handler(page, @schemas.of[#Account]()), 8080) })
//     }
//
// Call 'start' when somebody signs in: the session gets a new name, so that nobody who has planted a name in the browser
// before can use it (session fixation). The cookie is hidden from scripts, sent only over HTTPS, and not with the
// requests that other sites make (SameSite=Lax), so another site cannot act for the visitor. What the handler changes is
// kept when it has returned, also if it raised its response.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	(cell) = std/concurrency/states,
	(if) = std/core,
	std/data/encoding,
	std/data/hashes,
	std/data/json,
	std/data/math,
	std/data/schemas,
	(catch) = std/failures,
	(#Request, #Response) = std/http,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	(#Random) = std/system/random,
	time = (#Duration, #Instant) = std/system/time,
)

(
	#Session(..),
	#SessionStore(..),
	handler,
	memory,
)

// The session of a request.
#Session = [S](
	// The data of the session, if the request has one that has not ended.
	get = () -> Option[S],
	// Begins a new session with this data, and ends the one of the request. Use it when somebody signs in.
	start = (S) -> (),
	// Changes the data of the session, which keeps its end. Without a session, it begins one.
	put = (S) -> (),
	// Ends the session, such as when somebody signs out.
	end = () -> (),
)

// Where sessions are kept. A store knows a session by a digest of its name, so that nobody who reads the store can take
// a session over. It keeps the data with its end, and 'load' gives it until then. A store that cannot do its work stops
// the program, which fails only the request in a handler.
#SessionStore = (
	load   = (String) -> Option[(String, #Instant)],
	save   = (String, String, #Instant) -> (),
	delete = (String) -> (),
)

// A session while a request is answered.
#Held = [S](key = String, value = S, ends = #Instant)

// What is known of the session of a request: what it is now, which sessions to end, whether to save it, and what the
// response says of the cookie: nothing, a new name, or that it has ended.
#Visit = [S](held = Option[#Held[S]], ended = Array[String], changed = Bool, cookie = Option[Option[String]])

// The handler whose requests have sessions, with data that 'schema' describes. A session ends 'lifetime' after it has
// begun. Without HTTPS, as on a computer of your own, say 'secure = #False()'.
handler = [S, N](
	app      : http.Handler[(..N, #Session[S])],
	schema   : schemas.#Schema[S],
	lifetime : #Duration = time.hours(24),
	secure   : Bool = #True(),
) -> http.Handler[(..N, #SessionStore, #Clock, #Random)] {
	// A browser takes a cookie whose name begins with '__Host-' only from the site itself, over HTTPS.
	name = @if(secure, "__Host-session", "session")
	(request : #Request) <- (store : #SessionStore, clock : #Clock, numbers : #Random) -> #Response {
		given = http.cookie(request, name)
		held = options.flat_map(given, (id : String) -> Option[#Held[S]] {
			key = digest(id)
			options.flat_map(store.load(key), (kept : (String, #Instant)) -> Option[#Held[S]] {
				options.map(read(schema, kept.0), (value : S) -> #Held[S] { #Held(key = key, value = value, ends = kept.1) })
			})
		})
		start : #Visit[S] = #Visit(held = held, ended = arrays.of(), changed = #False(), cookie = #None())
		cell(start, (visit : () -> #Visit[S], keep : (#Visit[S]) -> (), _ : ((#Visit[S]) -> #Visit[S]) -> #Visit[S]) -> #Response {
			forgotten = (current : #Visit[S]) -> Array[String] {
				current.held
				|> (#Some(session)) { arrays.append(current.ended, arrays.of(session.key)) }
				 & (#None()) { current.ended }
			}
			begin = (value : S) {
				id = encoding.to_base64_url(random.bytes(32) <- (numbers))
				session = #Held(key = digest(id), value = value, ends = time.add(time.now() <- (clock), lifetime))
				current = visit()
				keep(#Visit(held = #Some(session), ended = forgotten(current), changed = #True(), cookie = #Some(#Some(id))))
			}
			session = #Session(
				get   = () -> Option[S] { options.map(visit().held, (held : #Held[S]) -> S { held.value }) },
				start = begin,
				put = (value : S) {
					current = visit()
					current.held
					|> (#Some(held)) {
						keep(#Visit(..current, held = #Some(#Held(..held, value = value)), changed = #True()))
					}
					 & (#None()) { begin(value) }
				},
				end = () {
					current = visit()
					cookie : Option[Option[String]] = @if(options.is_some(given) || options.is_some(current.cookie), #Some(#None()), current.cookie)
					keep(#Visit(held = #None(), ended = forgotten(current), changed = #False(), cookie = cookie))
				},
			)
			response = catch(() { app(request) <- (session) })
				|> (#Ok(answer)) { answer }
				 & (#Error(raised : #Response)) { raised }
			last = visit()
			arrays.each(last.ended, (key : String) { store.delete(key) })
			last.held
			|> (#Some(session) ? last.changed) { store.save(session.key, written(schema, session.value), session.ends) }
			 & (_) { () }
			answered = last.cookie
				|> (#None()) { response }
				 & (#Some(#Some(id))) { http.with_cookie(response, name, id, max_age = #Some(lifetime), secure = secure) }
				 & (#Some(#None())) { http.without_cookie(response, name, secure = secure) }
			// A cache must not give what one browser has seen to another one.
			#Response(..answered, headers = arrays.append(answered.headers, arrays.of(("Vary", "Cookie"))))
		})
	}
}

digest = (id : String) -> String { encoding.to_hex(hashes.sha256(id)) }

written = [S](schema : schemas.#Schema[S], value : S) -> String { json.stringify(schemas.encode(schema, value)) }

// The data that was kept, unless it no longer fits the schema, such as after the program has changed.
read = [S](schema : schemas.#Schema[S], text : String) -> Option[S] {
	catch(() { schemas.validate(schema, json.parse(text)) })
	|> (#Ok(#Ok(value))) { #Some(value) }
	 & (_) { #None() }
}

// ---- A store in memory ----

// What a store in memory keeps: each session by its digest, and the number of sessions at which ended ones are removed.
#Kept = (sessions = #Map[String, (String, #Instant)], limit = Int)

// Runs 'body' with a store that keeps sessions in memory, so they end with the program and belong to one server.
memory = [A, N](body : () <- (..N, #SessionStore) -> A) <- (clock : #Clock) -> A {
	cell(#Kept(sessions = maps.empty(), limit = 1000), (kept : () -> #Kept, _ : (#Kept) -> (), change : ((#Kept) -> #Kept) -> #Kept) -> A {
		live = (session : (String, #Instant)) -> Bool { session.1.milliseconds > clock.now() }
		body() <- (#SessionStore(
			load = (key : String) -> Option[(String, #Instant)] { options.filter(maps.get(kept().sessions, key), live) },
			save = (key : String, text : String, ends : #Instant) {
				_ = change((all : #Kept) -> #Kept {
					sessions = maps.insert(all.sessions, key, (text, ends))
					// Ended sessions that nobody has asked for are removed when their number has doubled.
					maps.size(sessions) < all.limit
					|> (#True()) { #Kept(..all, sessions = sessions) }
					 & (#False()) {
						alive = maps.filter(sessions, (_ : String, session : (String, #Instant)) -> Bool { live(session) })
						#Kept(sessions = alive, limit = math.max(1000, maps.size(alive) * 2))
					 }
				})
				()
			},
			delete = (key : String) {
				_ = change((all : #Kept) -> #Kept { #Kept(..all, sessions = maps.remove(all.sessions, key)) })
				()
			},
		))
	})
}
