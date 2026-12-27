// SPDX-License-Identifier: GPL-3.0-or-later

// Signs up some members and sends their welcomes, with a database in memory and a clock that moves by itself. With the URL
// of a database, such as 'postgresql://user@localhost/club', it uses that one and the real clock. Several of these programs
// can then run at the same time, and share the mails.

(
	(#Taken, prepare, sign_up) = club/club,
	(#Mailer, #NoSuchAddress, #Unavailable, welcome, welcomes, worth_another_try) = club/mail,
	mysql/mysql,
	postgresql/postgresql,
)

(
	main,
)

// A mail server that is not always there: it cannot take the first request that it gets, and no address that ends in
// '@nowhere' exists. 'body' receives a function that tells what it has sent.
//
// Its count and its mails are its own, so they are a 'states.cell' and not a service that 'body' would see.
simulated = [A, N](body : (() -> Array[String]) <- (..N, #Mailer) -> A) -> A {
	states.cell((requests = 0, sent = arrays.of[String]()), (
		get    : () -> (requests = Int, sent = Array[String]),
		_      : ((requests = Int, sent = Array[String])) -> (),
		update : (((requests = Int, sent = Array[String])) -> (requests = Int, sent = Array[String])) -> (requests = Int, sent = Array[String]),
	) -> A {
		send = (_ : String, address : String, text : String) <- (fail : #Fail[#Unavailable | #NoSuchAddress]) -> () {
			@if(strings.ends_with(address, "@nowhere"), fail.raise(#NoSuchAddress(address = address)), ())
			after = update((before) { (..before, requests = before.requests + 1) })
			@if(after.requests == 1, fail.raise(#Unavailable()), ())
			_ = update((before) { (..before, sent = arrays.append(before.sent, arrays.of("to " <> address <> ": " <> text))) })
			()
		}
		body(() { get().sent }) <- (#Mailer(send = send))
	})
}

run = () {
	prepare()
	new_members = arrays.of(
		("Ada", "ada@example.org"),
		("Grace", "grace@example.org"),
		("Edsger", "edsger@nowhere"),
		("Ada", "ada@example.com"),
	)
	arrays.each(new_members, ((name, address)) {
		catch(() { sign_up(name, address) })
		|> (#Ok(_)) { print(name <> " signed up") }
		 & (#Error(#Taken(..))) { print("the name " <> name <> " is taken") }
		 & (#Error(other)) { raise(other) }
	})
	simulated((sent) {
		log.silent(() {
			scopes.run(() {
				// One worker, so that the mails go in the order of the sign-ups.
				_ = tasks.start(() { jobs.work(welcomes, welcome, again = worth_another_try) })
				until_sent()
			})
		})
		arrays.each(sent(), print)
	})
	arrays.each(jobs.failed(welcomes), (job) { print("not delivered: " <> job.error) })
}

// Waits until no mail is to be sent, by this program or another.
until_sent = () {
	@if(jobs.waiting(welcomes) == 0, (), {
		time.sleep(time.seconds(1))
		until_sent()
	})
}

// The URL is of no database that this program knows.
#UnknownDatabase = (url = String)

main = () <- (process : #Process) {
	url = arrays.get(process.arguments(), 0) |> options.default_value("")
	arrays.at(strings.split(url, ":"), 0)
	|> ("") { clock.virtual(0, () { sqlite.memory(run) }) }
	 & ("postgresql") { postgresql.open(url, run) }
	 & (_ : "mysql" | "mariadb") { mysql.open(url, run) }
	 & (_) { raise(#UnknownDatabase(url = url)) }
}
