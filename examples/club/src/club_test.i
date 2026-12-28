// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of 'club' and 'mail'. Each has a database of its own in memory, a clock that moves by itself, and a mail
// server that writes down what it sends.

(
	club/club,
	(#Mailer, #NoSuchAddress, #Unavailable) = club/mail,
)

(
	a_new_member_is_welcomed_once,
	a_name_that_is_taken_sends_no_mail,
	a_mail_that_cannot_be_sent_now_is_sent_later,
	a_mail_to_no_address_is_not_sent_again,
)

// Runs 'body' with a new club, and a mail server that cannot take the first 'refusals' mails and knows no address
// without a '@'. 'body' receives a function that tells which addresses have been sent to.
opened = [A, N](refusals : Int, body : (() -> Array[String]) <- (..N, #Sql, #Mailer) -> A) -> A {
	sent = queues.unbounded[String]()
	sqlite.memory(() {
		club.prepare()
		states.cell(refusals, (_, _, update) -> A {
			send = (_request : String, address : String, _text : String) -> () {
				@if(strings.contains(address, "@"), (), raise(#NoSuchAddress(address = address)))
				@if(update((left) { left - 1 }) >= 0, raise(#Unavailable()), ())
				sent.offer(address)
			}
			body(() {
				sent.close()
				queues.drain(sent)
			}) <- (#Mailer(send = send))
		})
	})
}

send_all = () { jobs.drain(mail.welcomes, mail.welcome, again = mail.is_temporary) }

a_new_member_is_welcomed_once = () {
	opened(0, (sent) {
		club.sign_up("Ada", "ada@example.org")
		testing.equal((send_all(), send_all()), (1, 0))
		testing.equal(sent(), arrays.of("ada@example.org"))
	})
}

a_name_that_is_taken_sends_no_mail = () {
	opened(0, (_) {
		club.sign_up("Ada", "ada@example.org")
		testing.equal(testing.raises(() { club.sign_up("Ada", "ada@example.com") }), club.#Taken(name = "Ada"))
		testing.equal(jobs.backlog(mail.welcomes), 1)
	})
}

a_mail_that_cannot_be_sent_now_is_sent_later = () <- (clock : #Clock) {
	log.silent(() {
		opened(1, (sent) {
			club.sign_up("Ada", "ada@example.org")
			testing.equal(send_all(), 1)
			testing.equal(jobs.backlog(mail.welcomes), 1)
			clock.sleep(1000)
			testing.equal(send_all(), 1)
			testing.equal(sent(), arrays.of("ada@example.org"))
		})
	})
}

a_mail_to_no_address_is_not_sent_again = () {
	log.silent(() {
		opened(0, (_) {
			club.sign_up("Edsger", "edsger")
			testing.equal(send_all(), 1)
			testing.equal(jobs.backlog(mail.welcomes), 0)
			failed = arrays.map(jobs.failures(mail.welcomes), (job) { job.value })
			testing.equal(failed, arrays.of(#Some((name = "Edsger", address = "edsger"))))
		})
	})
}
