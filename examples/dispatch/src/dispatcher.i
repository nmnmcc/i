// SPDX-License-Identifier: GPL-3.0-or-later

// Sends the orders with several workers at once. A producer puts the orders into a queue that holds only a few, and
// each worker takes the next one as soon as it is free.

(
	(#Gateway, #Rejected, #Unavailable) = dispatch/gateway,
	(#GivenUp, #Order, #Refused, #Sent, Outcome) = dispatch/model,
)

(
	dispatch,
)

// What became of every order, in the order of their ids, whichever worker was first.
dispatch = (
	orders   : Array[#Order],
	workers  : Int,
	waiting  : Int,
	backoff  : schedules.Schedule[()],
	attempts : (Int) -> Int,
) -> Array[Outcome] {
	queue = queues.bounded[#Order](waiting)
	outcomes = queues.unbounded[Outcome]()
	// Every order of a customer goes to the same address, which is looked up once, also when several workers want it.
	look_up = (customer : String) <- (gateway : #Gateway, telemetry : #Telemetry) -> String {
		telemetry.count("addresses.looked_up", 1)
		gateway.address(customer)
	}
	caches.run(look_up, (addresses) {
		work = () {
			queues.each(queue, (order : #Order) {
				outcomes.offer(send(order, addresses.get(order.customer), backoff, attempts))
			})
		}
		_ = tasks.all(arrays.of(
			() {
				arrays.each(orders, queue.offer)
				queue.close()
			},
			() {
				_ = tasks.replicate(workers, work)
				outcomes.close()
			},
		))
		()
	})
	queues.drain(outcomes) |> arrays.sort_by((outcome : Outcome) -> Int { id_of(outcome) })
}

// Tries while the gateway is unavailable, for as long as the schedule says. The order has a span, and each attempt one
// that is a part of it, which fails with the attempt.
send = (order : #Order, address : String, backoff : schedules.Schedule[()], attempts : (Int) -> Int) <- (
	gateway   : #Gateway,
	telemetry : #Telemetry,
) -> Outcome {
	telemetry.span("send", () {
		attempt = () { telemetry.span("attempt", () { gateway.send(order, address) }) }
		outcome = catch(() {
			schedules.retry(attempt, backoff, again = (error : #Unavailable | #Rejected) {
				error |> (#Unavailable(..)) { #True() } & (#Rejected(..)) { #False() }
			})
		})
		|> (#Ok(_)) { #Sent(order = order, attempts = attempts(order.id)) }
		 & (#Error(#Rejected(message))) { #Refused(order = order, message = message) }
		 & (#Error(#Unavailable(..))) { #GivenUp(order = order, attempts = attempts(order.id)) }
		telemetry.count("orders", 1, sent = outcome |> (#Sent(..)) { #True() } & (_) { #False() })
		outcome
	}, order = order.id)
}

id_of = (outcome : Outcome) -> Int {
	outcome
	|> (#Sent(order, ..)) { order.id }
	 & (#Refused(order, ..)) { order.id }
	 & (#GivenUp(order, ..)) { order.id }
}
