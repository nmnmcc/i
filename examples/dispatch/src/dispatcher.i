// SPDX-License-Identifier: GPL-3.0-or-later

// Sends the orders with several workers at once. A producer puts the orders into a queue that holds only a few, and
// each worker takes the next one as soon as it is free.

(
	(#Gateway) = dispatch/gateways,
	(#GivenUp, #Order, #Refused, #Sent, Outcome) = dispatch/model,
)

(
	dispatch,
)

// dispatch sends the orders with 'workers' workers at once, for which 'waiting' orders can wait, and returns what
// became of each order, in the order of their ids. It sends again after the delays of 'backoff', and 'attempts' tells
// how often an order has been sent.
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
			queues.each(queue, (order) {
				outcomes.offer(send(order, addresses.get(order.customer), backoff, attempts))
			})
		}
		_ = tasks.both(
			() {
				arrays.each(orders, queue.offer)
				queue.close()
			},
			() {
				_ = tasks.replicate(workers, work)
				outcomes.close()
			},
		)
		()
	})
	queues.drain(outcomes) |> arrays.sort_by((outcome) { outcome.order.id })
}

// send tries to send the order while the gateway is unavailable, for as long as the schedule says. The order has a
// span, and each attempt one that is a part of it, which fails with the attempt.
send = (order : #Order, address : String, backoff : schedules.Schedule[()], attempts : (Int) -> Int) <- (
	gateway   : #Gateway,
	telemetry : #Telemetry,
) -> Outcome {
	telemetry.span("send", () {
		attempt = () { telemetry.span("attempt", () { gateway.send(order, address) }) }
		outcome = catch(() { schedules.retry(attempt, backoff, again = gateways.is_temporary) })
			|> (#Ok(_)) { #Sent(order = order, attempts = attempts(order.id)) }
			 & (#Error(gateways.#Rejected(message))) { #Refused(order = order, message = message) }
			 & (#Error(gateways.#Unavailable(..))) { #GivenUp(order = order, attempts = attempts(order.id)) }
		telemetry.count("orders", 1, sent = model.is_sent(outcome))
		outcome
	}, order = order.id)
}
