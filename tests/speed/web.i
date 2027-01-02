// SPDX-License-Identifier: GPL-3.0-or-later

// A server that answers every request with a short text, until it is stopped.

(
	std/http,
	std/http/server,
	std/system/time,
)

main = () {
	server.serve((_) { http.text("Hello, world!") }, (address) {
		print(address)
		time.sleep(time.hours(1))
	})
}
