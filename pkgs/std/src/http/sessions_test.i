// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(if, not, show) = std/core,
	std/data/schemas,
	std/data/strings,
	std/failures,
	(#Request, #Response) = std/http,
	sessions = (#Session, #SessionStore) = std/http/sessions,
	(#None, #Some) = std/options,
	(#Clock) = std/system/clock,
	time = std/system/time,
	std/testing,
)

(
	a_session_begins_at_sign_in,
	signing_in_again_begins_a_new_session,
	put_changes_what_the_session_keeps,
	signing_out_ends_the_session,
	a_session_ends_after_its_lifetime,
	a_raised_response_keeps_the_changes,
	a_name_that_is_not_known_has_no_session,
	a_cookie_without_https_is_not_secure,
	many_sessions_are_kept_in_memory,
)

#Account = (name = String, visits = Int)

account = @schemas.of[#Account]()

site = (request : #Request) <- (session : #Session[#Account]) -> #Response {
	given = http.query(request, "name") |> (#Some(name)) { name } & (#None()) { "" }
	counted = () {
		session.get()
		|> (#Some(found)) { session.put(#Account(..found, visits = found.visits + 1)) }
		 & (#None()) { session.put(#Account(name = given, visits = 1)) }
	}
	shown = () {
		session.get()
		|> (#Some(found)) { found.name <> " " <> show(found.visits) }
		 & (#None()) { "nobody" }
	}
	http.path(request)
	|> ("/sign-in") {
		session.start(#Account(name = given, visits = 0))
		http.redirect("/", status = 303)
	}
	 & ("/count") {
		counted()
		http.text(shown())
	 }
	 & ("/sign-out") {
		session.end()
		http.text(shown())
	 }
	 & ("/refused") {
		counted()
		failures.raise(http.empty(403))
	 }
	 & (_) { http.text(shown()) }
}

// The body of the answer to a request with a cookie, and the cookie that it sets.
visit = (path : String, cookie : String = "") -> (String, String) {
	headers = @if(cookie == "", arrays.of(), arrays.of(("Cookie", cookie)))
	response = http.get("http://site" <> path, headers)
	set = arrays.get(http.header_values(response, "Set-Cookie"), 0) |> (#Some(line)) { line } & (#None()) { "" }
	(http.body_text(response), set)
}

// What the browser sends back of a cookie that was set.
kept = (set : String) -> String { arrays.at(strings.split(set, ";"), 0) }

browsing = [A, N](body : () <- (..N, http.#Http, #SessionStore) -> A) -> A {
	sessions.memory(() { http.fixed(sessions.handler(site, account), body) })
}

a_session_begins_at_sign_in = () {
	browsing(() {
		testing.equal(visit("/"), ("nobody", ""))
		(_, set) = visit("/sign-in?name=Ada")
		testing.check(strings.starts_with(set, "__Host-session="), "The cookie is for this site only.")
		testing.check(strings.ends_with(set, "; Path=/; Max-Age=86400; Secure; HttpOnly; SameSite=Lax"), set)
		testing.equal(visit("/", kept(set)), ("Ada 0", ""))
		response = http.get("http://site/", arrays.of(("Cookie", kept(set))))
		testing.equal(http.header_values(response, "Vary"), arrays.of("Cookie"))
	})
}

signing_in_again_begins_a_new_session = () {
	browsing(() {
		(_, first) = visit("/sign-in?name=Ada")
		(_, second) = visit("/sign-in?name=Bea", kept(first))
		testing.check(kept(first) != kept(second), "The name is new.")
		testing.equal((visit("/", kept(first)).0, visit("/", kept(second)).0), ("nobody", "Bea 0"))
	})
}

put_changes_what_the_session_keeps = () {
	browsing(() {
		(body, set) = visit("/count?name=Ada")
		testing.equal((body, strings.starts_with(set, "__Host-session=")), ("Ada 1", #True()))
		testing.equal(visit("/count", kept(set)), ("Ada 2", ""))
		testing.equal(visit("/", kept(set)), ("Ada 2", ""))
	})
}

signing_out_ends_the_session = () {
	browsing(() {
		(_, set) = visit("/sign-in?name=Ada")
		(body, forgotten) = visit("/sign-out", kept(set))
		testing.equal(body, "nobody")
		testing.equal(forgotten, "__Host-session=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax")
		testing.equal(visit("/", kept(set)).0, "nobody")
		testing.equal(visit("/sign-out"), ("nobody", ""))
	})
}

a_session_ends_after_its_lifetime = () <- (clock : #Clock) {
	sessions.memory(() {
		http.fixed(sessions.handler(site, account, lifetime = time.minutes(10)), () {
			(_, set) = visit("/sign-in?name=Ada")
			clock.sleep(9 * 60000)
			// A change does not make it last longer.
			testing.equal(visit("/count", kept(set)).0, "Ada 1")
			clock.sleep(60000)
			testing.equal(visit("/", kept(set)).0, "nobody")
		})
	})
}

a_raised_response_keeps_the_changes = () {
	browsing(() {
		(_, set) = visit("/refused?name=Ada")
		testing.equal(visit("/", kept(set)).0, "Ada 1")
	})
}

a_name_that_is_not_known_has_no_session = () {
	browsing(() {
		(_, set) = visit("/sign-in?name=Ada")
		testing.equal(visit("/", "__Host-session=forged").0, "nobody")
		testing.equal(visit("/", "session=" <> strings.skip(kept(set), strings.length("__Host-session="))).0, "nobody")
	})
}

a_cookie_without_https_is_not_secure = () {
	sessions.memory(() {
		http.fixed(sessions.handler(site, account, secure = #False()), () {
			(_, set) = visit("/sign-in?name=Ada")
			testing.check(strings.starts_with(set, "session=") && not(strings.contains(set, "Secure")), set)
			testing.equal(visit("/", kept(set)).0, "Ada 0")
		})
	})
}

many_sessions_are_kept_in_memory = () <- (clock : #Clock) {
	sessions.memory(() <- (store : #SessionStore) {
		end = time.since_epoch(time.milliseconds(time.now().milliseconds + 1000))
		arrays.each(arrays.range(0, 1500), (number : Int) { store.save("old " <> show(number), "", end) })
		clock.sleep(1000)
		later = time.since_epoch(time.milliseconds(time.now().milliseconds + 1000))
		arrays.each(arrays.range(0, 1500), (number : Int) { store.save("new " <> show(number), show(number), later) })
		testing.equal((store.load("old 0"), store.load("new 0"), store.load("new 1499")), (#None(), #Some(("0", later)), #Some(("1499", later))))
		store.delete("new 0")
		testing.equal(store.load("new 0"), #None())
	})
}
