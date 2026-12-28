// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	(not, show) = std/core,
	std/data/schemas,
	std/data/strings,
	(raise) = std/failures,
	(#Request, #Response) = std/http,
	(#Session, #SessionStore) = std/http/sessions,
	(#None, #Some, Option) = std/options,
	(#Clock) = std/system/clock,
	std/system/time,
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

// site is a handler that keeps in the session the name of a visitor and how often they came.
site = (request : #Request) <- (session : #Session[#Account]) -> #Response {
	name = options.default_value(http.query(request, "name"), "")
	count_visit = () {
		session.get()
		|> (#Some(visitor)) { session.put(#Account(..visitor, visits = visitor.visits + 1)) }
		 & (#None()) { session.put(#Account(name = name, visits = 1)) }
	}
	summary = () {
		session.get()
		|> (#Some(visitor)) { visitor.name <> " " <> show(visitor.visits) }
		 & (#None()) { "nobody" }
	}
	http.path(request)
	|> ("/sign-in") {
		session.start(#Account(name = name, visits = 0))
		http.redirect("/", status = 303)
	}
	 & ("/count") {
		count_visit()
		http.text(summary())
	 }
	 & ("/sign-out") {
		session.end()
		http.text(summary())
	 }
	 & ("/refused") {
		count_visit()
		raise(http.empty(status = 403))
	 }
	 & (_) { http.text(summary()) }
}

// visit returns the body of the answer to a request that sends these cookies, and the cookie that it sets, if it sets
// one.
visit = (path : String, ..cookies : String) -> (String, Option[String]) {
	headers = arrays.map(arrays.of(..cookies), (cookie) { ("Cookie", cookie) })
	response = http.get("http://site" <> path, headers = headers)
	(http.body_text(response), arrays.get(http.header_values(response, "Set-Cookie"), 0))
}

// cookie_set_by returns the cookie that the answer to such a request sets.
cookie_set_by = (path : String, ..cookies : String) -> String { options.or_panic(visit(path, ..cookies).1) }

// sent_back returns what the browser sends back of a cookie that was set.
sent_back = (set : String) -> String { arrays.at(strings.split(set, ";"), 0) }

// browsing runs 'body' with a client of 'site', whose sessions are kept in memory.
browsing = [A, N](body : () <- (..N, http.#Http, #SessionStore) -> A) -> A {
	sessions.memory(() { http.fixed(sessions.handler(site, account), body) })
}

a_session_begins_at_sign_in = () {
	browsing(() {
		testing.equal(visit("/"), ("nobody", #None()))
		set = cookie_set_by("/sign-in?name=Ada")
		testing.check(strings.starts_with(set, "__Host-session="), "The cookie has no prefix '__Host-': " <> set)
		testing.check(
			strings.ends_with(set, "; Path=/; Max-Age=86400; Secure; HttpOnly; SameSite=Lax"),
			"The cookie has other attributes: " <> set,
		)
		testing.equal(visit("/", sent_back(set)), ("Ada 0", #None()))
		response = http.get("http://site/", headers = arrays.of(("Cookie", sent_back(set))))
		testing.equal(http.header_values(response, "Vary"), arrays.of("Cookie"))
	})
}

signing_in_again_begins_a_new_session = () {
	browsing(() {
		first = sent_back(cookie_set_by("/sign-in?name=Ada"))
		second = sent_back(cookie_set_by("/sign-in?name=Bea", first))
		testing.not_equal(second, first)
		testing.equal((visit("/", first).0, visit("/", second).0), ("nobody", "Bea 0"))
	})
}

put_changes_what_the_session_keeps = () {
	browsing(() {
		(body, set) = visit("/count?name=Ada")
		testing.equal(body, "Ada 1")
		line = options.or_panic(set)
		testing.check(strings.starts_with(line, "__Host-session="), "The cookie has no prefix '__Host-': " <> line)
		cookie = sent_back(line)
		testing.equal(visit("/count", cookie), ("Ada 2", #None()))
		testing.equal(visit("/", cookie), ("Ada 2", #None()))
	})
}

signing_out_ends_the_session = () {
	browsing(() {
		cookie = sent_back(cookie_set_by("/sign-in?name=Ada"))
		(body, forgotten) = visit("/sign-out", cookie)
		testing.equal(body, "nobody")
		testing.equal(forgotten, #Some("__Host-session=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax"))
		testing.equal(visit("/", cookie).0, "nobody")
		testing.equal(visit("/sign-out"), ("nobody", #None()))
	})
}

a_session_ends_after_its_lifetime = () <- (clock : #Clock) {
	sessions.memory(() {
		http.fixed(sessions.handler(site, account, lifetime = time.minutes(10)), () {
			cookie = sent_back(cookie_set_by("/sign-in?name=Ada"))
			clock.sleep(9 * 60000)
			// A change does not make it last longer.
			testing.equal(visit("/count", cookie).0, "Ada 1")
			clock.sleep(60000)
			testing.equal(visit("/", cookie).0, "nobody")
		})
	})
}

a_raised_response_keeps_the_changes = () {
	browsing(() {
		cookie = sent_back(cookie_set_by("/refused?name=Ada"))
		testing.equal(visit("/", cookie).0, "Ada 1")
	})
}

a_name_that_is_not_known_has_no_session = () {
	browsing(() {
		cookie = sent_back(cookie_set_by("/sign-in?name=Ada"))
		testing.equal(visit("/", "__Host-session=forged").0, "nobody")
		testing.equal(visit("/", "session=" <> strings.skip(cookie, strings.length("__Host-session="))).0, "nobody")
	})
}

a_cookie_without_https_is_not_secure = () {
	sessions.memory(() {
		http.fixed(sessions.handler(site, account, secure = #False()), () {
			set = cookie_set_by("/sign-in?name=Ada")
			testing.check(strings.starts_with(set, "session="), "The cookie is not 'session': " <> set)
			testing.check(not(strings.contains(set, "Secure")), "The cookie is only for HTTPS: " <> set)
			testing.equal(visit("/", sent_back(set)).0, "Ada 0")
		})
	})
}

many_sessions_are_kept_in_memory = () <- (clock : #Clock) {
	sessions.memory(() <- (session_store : #SessionStore) {
		end = time.add(time.now(), time.seconds(1))
		arrays.each(arrays.range(0, 1500), (index) { session_store.save("old " <> show(index), "", end) })
		clock.sleep(1000)
		later = time.add(time.now(), time.seconds(1))
		arrays.each(arrays.range(0, 1500), (index) { session_store.save("new " <> show(index), show(index), later) })
		testing.equal(
			(session_store.load("old 0"), session_store.load("new 0"), session_store.load("new 1499")),
			(#None(), #Some(("0", later)), #Some(("1499", later))),
		)
		session_store.delete("new 0")
		testing.equal(session_store.load("new 0"), #None())
	})
}
