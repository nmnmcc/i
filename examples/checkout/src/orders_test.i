// SPDX-License-Identifier: GPL-3.0-or-later

// The tests of 'orders', with a database in memory, a clock that the test moves, and the simulated shop.

(
	(#Order) = checkout/orders,
	checkout/shops,
)

(
	an_order_goes_on_where_it_stopped,
	a_declined_payment_releases_the_goods,
)

// Runs the jobs of the orders until none is due, and then a week later, and returns what happened in the shop.
happened = (item : String, total : Float) <- (clock : #Clock) -> Array[String] {
	said = queues.unbounded[String]()
	sqlite.memory(() {
		jobs.prepare()
		shops.simulated(said.offer, () {
			_ = jobs.add(orders.queue, #Order(item = item, count = 1, total = total, email = "ada@example.org"))
			_ = jobs.drain(orders.queue, orders.fulfil)
			clock.sleep(time.seconds(1).milliseconds)
			_ = jobs.drain(orders.queue, orders.fulfil)
			clock.sleep(time.days(7).milliseconds)
			_ = jobs.drain(orders.queue, orders.fulfil)
			()
		})
	})
	said.close()
	queues.drain(said)
}

an_order_goes_on_where_it_stopped = () {
	log.silent(() {
		testing.equal(
			happened("Emma", 15.95),
			arrays.of(
				"reserved 1 of Emma",
				"charged 15.95 for order-1",
				"mail to ada@example.org: thank you, your receipt is receipt-order-1",
				"mail to ada@example.org: how do you like Emma?",
			),
		)
	})
}

a_declined_payment_releases_the_goods = () {
	log.silent(() {
		testing.equal(
			happened("Ulysses", 640.0),
			arrays.of(
				"reserved 1 of Ulysses",
				"released 1 of Ulysses",
				"mail to ada@example.org: the payment was declined",
			),
		)
	})
}
