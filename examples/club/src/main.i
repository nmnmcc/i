// SPDX-License-Identifier: GPL-3.0-or-later

// Signs up some members and sends their welcomes, with a database in memory and a clock that moves by itself. With the
// URL of a database, such as 'postgresql://user@localhost/club', it uses that one and the real clock. Several of these
// programs can then run at the same time, and share the mails.

(
	club/club,
	(#Mailer, #NoSuchAddress, #Unavailable) = club/mail,
	mysql/mysql,
	postgresql/postgresql,
)

// A mail server that is not always there: it cannot take the first request that it gets, and no address that ends in
// '@nowhere' exists. 'body' receives a function that tells what it has sent. Its count and its mails are its own, so
// they are not a service that 'body' would see.
simulated = [A, N](body : (() -> Array[String]) <- (..N, #Mailer) -> A) -> A {
	sent = queues.unbounded[String]()
	states.cell(0, (_, _, count) -> A {
		send = (_request : String, address : String, text : String) -> () {
			@if(strings.ends_with(address, "@nowhere"), raise(#NoSuchAddress(address = address)), ())
			@if(count((requests) { requests + 1 }) == 1, raise(#Unavailable()), ())
			sent.offer("to " <> address <> ": " <> text)
		}
		body(() {
			sent.close()
			queues.drain(sent)
		}) <- (#Mailer(send = send))
	})
}

run = () {
	club.prepare()
	sign_ups = arrays.of(
		("Ada", "ada@example.org"),
		("Grace", "grace@example.org"),
		("Edsger", "edsger@nowhere"),
		("Ada", "ada@example.com"),
	)
	arrays.each(sign_ups, ((name, address)) {
		catch(() { club.sign_up(name, address) })
		|> (#Ok(_)) { print(name <> " signed up") }
		 & (#Error(club.#Taken(..))) { print("the name " <> name <> " is taken") }
		 & (#Error(other)) { raise(other) }
	})
	simulated((sent) {
		log.silent(() {
			scopes.run(() {
				// One worker, so that the mails go in the order of the sign-ups.
				_ = tasks.start(() { jobs.work(mail.welcomes, mail.welcome, again = mail.is_temporary) })
				wait_until_sent()
			})
		})
		arrays.each(sent(), print)
	})
	arrays.each(jobs.failures(mail.welcomes), (job) { print("not delivered: " <> job.error) })
}

// Waits until no mail is to be sent, by this program or another.
wait_until_sent = () {
	@if(jobs.backlog(mail.welcomes) == 0, (), {
		time.sleep(time.seconds(1))
		wait_until_sent()
	})
}

// #UnknownDatabase says that the program knows no database of the URL.
#UnknownDatabase = (url = String)

// The scheme of a URL, such as "postgresql".
scheme = (url : String) -> String { arrays.at(strings.split(url, ":"), 0) }

main = () <- (process : #Process) {
	// An argument whose scheme is empty, such as an empty argument, stands for no database, as no argument does.
	arrays.get(process.arguments(), 0)
	|> options.filter((url) { scheme(url) != "" })
	|> (#None()) { clock.virtual(0, () { sqlite.memory(run) }) }
	 & (#Some(url)) {
		scheme(url)
		|> ("postgresql") { postgresql.open(url, run) }
		 & (_ : "mysql" | "mariadb") { mysql.open(url, run) }
		 & (_) { raise(#UnknownDatabase(url = url)) }
	 }
}
