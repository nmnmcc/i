// SPDX-License-Identifier: GPL-3.0-or-later

// HTTP: messages, the client and its test double, the server over the loopback interface, and described interfaces.
// Ports differ from run to run, so no address is printed.

(
	(#Request, #Response) = std/http,
)

#Book = (id = Int, title = String)
#NoSuchBook = (id = Int)
#TitleTaken = (title = String)
#Anonymous = ()

book = @schema.of(#Book(id = schema.int, title = schema.string |> schema.min_length(1)))
draft = @schema.of((title = schema.string |> schema.min_length(1)))
missing = @schema.of(#NoSuchBook(id = schema.int))
refused = @schema.of(#NoSuchBook(id = schema.int), #TitleTaken(title = schema.string))

get_book = api.get("/books/{id}", book)
	|> api.parameters(@schema.of((id = schema.int)))
	|> api.failing(missing, status = 404)
	|> api.summary("One book")

list_books = api.get("/books", schema.array(book))
	|> api.parameters(@schema.of((
		title = schema.optional(schema.string),
		tag   = schema.default(schema.array(schema.string), arrays.of()),
	)))

add_book = api.post("/books", draft, book)
	|> api.status(201)
	|> api.failing(refused, statuses = arrays.of(("TitleTaken", 409), ("NoSuchBook", 404)))

remove_book = api.delete("/books/{id}", schema.nothing) |> api.parameters(@schema.of((id = schema.int)))

whoami = api.get("/whoami", schema.string) |> api.failing(@schema.of(#Anonymous()), status = 401)

// Answers with what it was given, to show that every value comes through the address as it was.
echo = api.get("/echo/{word}", schema.string)
	|> api.parameters(@schema.of((
		word  = schema.string,
		tags  = schema.array(schema.string),
		limit = schema.optional(schema.int),
	)))

routes = () <- (books : #State[#Map[Int, String]]) {
	arrays.of(
		api.handle(get_book, (found, _) {
			maps.get(books.get(), found.id)
			|> (#Some(title)) { #Book(id = found.id, title = title) }
			 & (#None()) { raise(#NoSuchBook(id = found.id)) }
		}),
		api.handle(list_books, (found, _) {
			maps.to_array(books.get())
			|> arrays.map((pair : (Int, String)) -> #Book { #Book(id = pair.0, title = pair.1) })
			|> arrays.filter((each : #Book) -> Bool {
				found.title |> (#Some(part)) { strings.contains(each.title, part) } & (#None()) { #True() }
			})
		}),
		api.handle(add_book, (_, content) {
			taken = arrays.contains(maps.values(books.get()), content.title)
			@if(taken, raise(#TitleTaken(title = content.title)), ())
			id = maps.size(books.get()) + 1
			_ = books.update((before : #Map[Int, String]) -> #Map[Int, String] { maps.insert(before, id, content.title) })
			#Book(id = id, title = content.title)
		}),
		api.handle(remove_book, (found, _) {
			_ = books.update((before : #Map[Int, String]) -> #Map[Int, String] { maps.remove(before, found.id) })
			()
		}),
		api.handle(echo, (found, _) { show(found) }),
		api.handle(whoami, (_, _) <- (message : #Request) {
			http.header(message, "Authorization")
			|> (#Some(name)) { name }
			 & (#None()) { raise(#Anonymous()) }
		}),
	)
}

// Calls every endpoint of the library at 'base'.
exercise = (base : String) <- (client : #Http) {
	print(show(api.call(add_book, base, (), (title = "Emma"))))
	print(show(api.call(add_book, base, (), (title = "Dune & more/é"))))
	print(show(catch(() { api.call(add_book, base, (), (title = "Emma")) })))
	print(show(api.call(get_book, base, (id = 2), ())))
	print(show(catch(() { api.call(get_book, base, (id = 9), ()) })))
	print(show(api.call(list_books, base, (title = #Some("Dune"), tag = arrays.of("a", "b")), ())))
	api.call(remove_book, base, (id = 1), ())
	print(show(api.call(list_books, base, (title = #None(), tag = arrays.of()), ())))
	print(show(catch(() { api.call(whoami, base, (), ()) })))
	signed = http.map_request(client, (message : #Request) { http.with_header(message, "Authorization", "Ada") })
	print(api.call(whoami, base, (), ()) <- (signed))
	print(api.call(echo, base, (word = "a/b c,d?#é", tags = arrays.of("x,y", "z&=", ""), limit = #Some(3)), ()))
	print(api.call(echo, base, (word = "w", tags = arrays.of(), limit = #None()), ()))
	shown = (response : #Response) { print(show(response.status) <> " " <> http.body_text(response)) }
	shown(http.get(base <> "/books/abc"))
	shown(http.post(base <> "/books", "{\"title\": \"\"}"))
	shown(http.post(base <> "/books", "not json"))
	shown(http.put(base <> "/books", ""))
	shown(http.get(base <> "/nothing"))
}

interface = () {
	_ = states.run(maps.empty(), () <- (books : #State[#Map[Int, String]]) {
		http.fixed(api.router(..routes()), () { exercise("http://library") })
	})
	_ = states.run(maps.empty(), () <- (books : #State[#Map[Int, String]]) {
		handler = api.router(..routes(), api.described("Library", "1.0", ..routes()))
		server.serve(handler, (address : String) {
			http.online(() {
				exercise(address)
				document = json.parse(http.body_text(http.get(address <> "/openapi.json")))
				print(json.stringify(document, "  "))
			})
		})
	})
	()
}

depth = (n : Int) -> Int { n |> (0) { 0 } & (_) { 1 + depth(n - 1) } }

// Answers by the first part of the path, and records each handler that was left while it waited.
answer = (message : #Request) <- (clock : #Clock, hits : #State[Int], log : #Log) -> #Response {
	_ = hits.update((count : Int) -> Int { count + 1 })
	http.segments(message)
	|> arrays.get(0)
	|> (#None()) { http.text("root " <> message.method <> " " <> http.body_text(message)) }
	 & (#Some("slow")) {
		clock.sleep(20)
		http.text("slow")
	 }
	 & (#Some("forever")) {
		ensure(
			() {
				clock.sleep(60000)
				http.text("late")
			},
			() { log.info("The handler was left.") },
		)
	 }
	 & (#Some("deep")) { http.text(show(depth(100000))) }
	 & (#Some("reverse")) { http.bytes(reversed(http.body_bytes(message)), kind = "image/png") }
	 & (#Some("what")) {
		// A body that has been taken whole is kept, so it can be taken again.
		http.text(http.body_text(message) <> " " <> show(bytes.length(http.body_bytes(message))))
	 }
	 & (#Some("teapot")) { raise(http.text("short and stout", status = 418)) }
	 & (#Some(_)) { http.text(show(http.queries(message, "q")), status = 404) }
}

reversed = (data : Bytes) -> Bytes { bytes.of_array(arrays.reverse(bytes.to_array(data))) }

// Bytes go both ways as they are, and the body of a request is read when the handler asks for it.
binaries = (address : String) <- (client : #Http) {
	answered = http.post(address <> "/reverse", bytes.of_array(arrays.of(0, 1, 255, 128)))
	print(show(answered.body) <> " " <> show(http.header(answered, "content-type")))
	large = bytes.of_array(arrays.init(1000000, (n : Int) -> Int { n % 251 }))
	print(show(http.post(address <> "/reverse", large).body == reversed(large)))
	json_body = arrays.of(("Content-Type", "application/vnd.x+json; charset=utf-8"))
	print(http.body_text(http.post(address <> "/what", "{\"é\":1}", headers = json_body)))
	print(http.body_text(http.post(address <> "/what", "plain")))
	print(http.body_text(http.post(address <> "/what", bytes.of_array(arrays.of(104, 105)))))
	print(http.body_text(http.get(address <> "/what")))
}

serving = () {
	(_, total) = states.run(0, () <- (hits : #State[Int]) {
		logged = log.capture(() {
			server.serve(answer, (address : String) {
				http.online(() {
					shown = (response : #Response) { print(show(response.status) <> " " <> http.body_text(response)) }
					shown(http.get(address))
					shown(http.post(address, "data"))
					shown(http.get(address <> "/x?q=a+b%26&q=c"))
					shown(http.get(address <> "/teapot"))
					shown(http.get(address <> "/deep"))
					binaries(address)
					// The requests wait at the same time.
					start = clock.ticks()
					statuses = tasks.map(
						arrays.range(0, 100),
						(_ : Int) { http.get(address <> "/slow").status },
						limit = 100,
					)
					print(show(arrays.sum(statuses)) <> " " <> show(clock.ticks() - start < 1000))
					// A client that gives up leaves the handler.
					print(show(tasks.timeout(time.milliseconds(100), () { http.get(address <> "/forever") })))
					clock.sleep(200)
				})
			})
		})
		print(show(logged.messages))
	})
	print("answered " <> show(total))
}

failures = () {
	catch(() { http.online(() { http.get("http://127.0.0.1:1/") }) })
	|> (#Ok(_)) { print("connected") }
	 & (#Error(problem)) {
		problem |> (http.#Unreachable(url = url, ..)) { print("unreachable " <> url) } & (other) { print(show(other)) }
	 }
	catch(() { http.online(() { http.get("not an address") }) })
	|> (#Ok(_)) { print("sent") }
	 & (#Error(problem)) { print(show(problem)) }
}

// A server that waits for the program to end stops when its task is cancelled.
listening = () {
	(value, messages) = log.capture(() {
		tasks.timeout(time.milliseconds(200), () { server.listen((_ : #Request) { http.empty() }, 0) })
	})
	print(show(value))
	print(show(arrays.map(messages, (message : (String, String)) -> Bool {
		strings.starts_with(message.1, "Listening on http://127.0.0.1:")
	})))
}

main = () {
	interface()
	serving()
	failures()
	listening()
}
