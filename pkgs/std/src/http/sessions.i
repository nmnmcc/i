// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Sessions: what a server remembers of one browser between its requests, such as who has signed in. The browser holds
// the random name of its session in a cookie, and the server keeps the data, so that it can end any session at any
// time:
//
//     #Account = (name = String)
//
//     page = (_ : #Request) <- (session : #Session[#Account]) -> #Response {
//         session.get()
//         |> (#Some(account)) { http.text("Hello, " <> account.name) }
//          & (#None()) { http.text("Who are you?") }
//     }
//
//     main = () {
//         sessions.memory(() { server.listen(sessions.handler(page, @schemas.of[#Account]()), 8080) })
//     }
//
// Call 'start' when somebody signs in: the session gets a new name, so that nobody who has planted a name in the
// browser before can use it (session fixation). The cookie is hidden from scripts, sent only over HTTPS, and not with
// the requests that other sites make (SameSite=Lax), so another site cannot act for the visitor. What the handler
// changes is kept when it has returned, also if it raised its response.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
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
	std/system/time,
)

(
	#Session(..),
	#SessionStore(..),
	handler,
	memory,
)

// A #Session is the session of a request, with data of the type 'S'.
#Session = [S](
	// get returns the data of the session, if the request has one that has not ended.
	get = () -> Option[S],
	// start begins a new session with this data, and ends the one of the request. Use it when somebody signs in.
	start = (S) -> (),
	// put changes the data of the session, which keeps its end. Without a session, it begins one.
	put = (S) -> (),
	// end ends the session, such as when somebody signs out.
	end = () -> (),
)

// A #SessionStore is where sessions are kept. It knows a session by a digest of its name, so that nobody who reads the
// store can take a session over. A store that cannot do its work stops the program, which fails only the request in a
// handler.
#SessionStore = (
	// load returns the data of the session with the key and the instant at which it ends, until that instant.
	load = (String) -> Option[(String, time.#Instant)],
	// save keeps the data of the session with the key until the instant at which it ends.
	save = (key : String, data : String, ends : time.#Instant) -> (),
	// delete removes the session with the key, if there is one.
	delete = (String) -> (),
)

// #Held is a session while a request is answered.
#Held = [S](key = String, value = S, ends = time.#Instant)

// CookieChange is what a response says of the cookie of the session.
CookieChange = #Unchanged | #Issued | #Expired

#Unchanged = ()
#Issued = (id = String)
#Expired = ()

// #Visit is what is known of the session of a request: what it is now, which sessions to end, whether to save it, and
// what the response says of the cookie.
#Visit = [S](held = Option[#Held[S]], ended = Array[String], changed = Bool, cookie = CookieChange)

// handler returns 'app' with a session for each request, whose data 'schema' describes. A session ends 'lifetime' after
// it has begun. Without HTTPS, as on a computer of your own, say 'secure = #False()'.
handler = [S, N](
	app      : http.Handler[(..N, #Session[S])],
	schema   : schemas.#Schema[S],
	lifetime : time.#Duration = time.hours(24),
	secure   : Bool = #True(),
) -> http.Handler[(..N, #SessionStore, #Clock, #Random)] {
	// A browser takes a cookie whose name begins with '__Host-' only from the site itself, over HTTPS.
	cookie_name = @if(secure, "__Host-session", "session")
	(request : #Request) <- (session_store : #SessionStore, clock : #Clock, numbers : #Random) -> #Response {
		sent = http.cookie(request, cookie_name)
		held = options.flat_map(sent, (id) {
			key = digest(id)
			options.flat_map(session_store.load(key), ((data, ends)) {
				options.map(parse(schema, data), (value) { #Held(key = key, value = value, ends = ends) })
			})
		})
		initial : #Visit[S] = #Visit(held = held, ended = arrays.of(), changed = #False(), cookie = #Unchanged())
		states.cell(initial, (visit, keep, _) {
			keys_to_end = (current : #Visit[S]) -> Array[String] {
				current.held
				|> (#Some(held)) { arrays.append(current.ended, arrays.of(held.key)) }
				 & (#None()) { current.ended }
			}
			begin = (value : S) {
				id = encoding.to_base64_url(random.bytes(32) <- (numbers))
				new = #Held(key = digest(id), value = value, ends = time.add(time.now() <- (clock), lifetime))
				current = visit()
				keep(#Visit(held = #Some(new), ended = keys_to_end(current), changed = #True(), cookie = #Issued(id = id)))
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
					// The browser has, or is about to get, a cookie.
					has_cookie = sent != #None() || current.cookie != #Unchanged()
					cookie = @if(has_cookie, #Expired(), #Unchanged())
					keep(#Visit(held = #None(), ended = keys_to_end(current), changed = #False(), cookie = cookie))
				},
			)
			response = catch(() { app(request) <- (session) })
				|> (#Ok(returned)) { returned }
				 & (#Error(raised : #Response)) { raised }
			last = visit()
			arrays.each(last.ended, session_store.delete)
			last.held
			|> (#Some(held) ? last.changed) {
				session_store.save(held.key, schemas.stringify(schema, held.value), held.ends)
			}
			 & (_) { () }
			answered = last.cookie
				|> (#Unchanged()) { response }
				 & (#Issued(id)) {
					http.with_cookie(response, cookie_name, id, max_age = #Some(lifetime), secure = secure)
				 }
				 & (#Expired()) { http.without_cookie(response, cookie_name, secure = secure) }
			// A cache must not give what one browser has seen to another one.
			#Response(..answered, headers = arrays.append(answered.headers, arrays.of(("Vary", "Cookie"))))
		})
	}
}

// digest returns the key under which a store keeps the session with the name 'id'.
digest = (id : String) -> String { encoding.to_hex(hashes.sha256(id)) }

// parse returns the data that a store kept, unless it no longer fits the schema, such as after the program has changed.
parse = [S](schema : schemas.#Schema[S], text : String) -> Option[S] {
	catch(() { schemas.validate(schema, json.parse(text)) })
	|> (#Ok(#Ok(value))) { #Some(value) }
	 & (#Ok(#Error(_))) { #None() }
	 & (#Error(_ : json.#InvalidJson)) { #None() }
}

// ---- A store in memory ----

// #Memory is what a store in memory keeps: each session by its digest, and the number of sessions at which ended ones
// are removed.
#Memory = (sessions = #Map[String, (String, time.#Instant)], sweep_at = Int)

// memory runs 'body' with a store that keeps sessions in memory, so they end with the program and belong to one server.
memory = [A, N](body : () <- (..N, #SessionStore) -> A) <- (clock : #Clock) -> A {
	states.cell(#Memory(sessions = maps.empty(), sweep_at = 1000), (read, _, change) {
		body() <- (#SessionStore(
			load = (key : String) {
				options.filter(maps.get(read().sessions, key), ((_, ends)) { ends.milliseconds > clock.now() })
			},
			save = (key : String, data : String, ends : time.#Instant) {
				now = clock.now()
				_ = change((before) {
					sessions = maps.insert(before.sessions, key, (data, ends))
					// Ended sessions that nobody has asked for are removed when their number has doubled.
					@if(maps.size(sessions) < before.sweep_at, #Memory(..before, sessions = sessions), {
						alive = maps.filter(sessions, (_, (_, end)) { end.milliseconds > now })
						#Memory(sessions = alive, sweep_at = math.max(1000, maps.size(alive) * 2))
					})
				})
				()
			},
			delete = (key : String) {
				_ = change((before) { #Memory(..before, sessions = maps.remove(before.sessions, key)) })
				()
			},
		))
	})
}
