// SPDX-License-Identifier: GPL-3.0-or-later

// A browser without a browser. It keeps the cookie of the session, sends the forms of the guestbook, and loads the
// page.

(
	visit,
)

// visit writes a message without signing in, signs in, writes one, signs out, loads the page, and writes once more. It
// prints each request with its status, and the items and forms of the page.
visit = () <- (client : #Http) -> () {
	_ = states.run("", () <- (cookie : #State[String]) {
		// Loads a page or sends a form, and keeps the cookie that comes back.
		send = (method : String, path : String, form : String = "") {
			headers = arrays.of(("Content-Type", "application/x-www-form-urlencoded"), ("Cookie", cookie.get()))
			response = client.send(http.request(method, "http://guestbook" <> path, form, headers))
			arrays.each(http.header_values(response, "Set-Cookie"), (line : String) {
				cookie.put(arrays.at(strings.split(line, ";"), 0))
			})
			reason = @if(response.status >= 400, " " <> http.body_text(response), "")
			print(method <> " " <> path <> " " <> form <> " -> " <> show(response.status) <> reason)
			response
		}
		_ = send("POST", "/messages", "text=Hello")
		_ = send("POST", "/sign-in", "name=Ada")
		_ = send("POST", "/messages", "text=Hello%2C+%3Cworld%3E%21")
		_ = send("POST", "/sign-out")
		response = send("GET", "/")
		arrays.each(strings.lines(http.body_text(response)), (line : String) {
			@if(strings.starts_with(line, "<li>") || strings.starts_with(line, "<form"), print("  " <> line), ())
		})
		_ = send("POST", "/messages", "text=Again")
		()
	})
	()
}
