// SPDX-License-Identifier: GPL-3.0-or-later

// What happens to an order, from the reservation of the goods to the question how they are a week later. Each order is
// a job whose steps are kept, so a payment service that cannot be reached does not reserve the goods twice, and a
// program that stops goes on where it was.

(
	(#Declined, #Shop, #Unavailable) = checkout/shops,
)

(
	#Order(..),
	queue,
	fulfil,
)

// An #Order is some copies of a book, what they cost, and where the customer's mail goes.
#Order = (item = String, count = Int, total = Float, email = String)

// queue holds a job for each order.
queue = jobs.queue("orders", @schemas.of[#Order]())

// fulfil reserves the goods of an order, takes the payment, sends the receipt, and a week later asks how the goods are.
// A declined payment releases the goods. It raises '#Unavailable' if the payment service cannot be reached, so that the
// job is tried again.
fulfil = (order : #Order) <- (shop : #Shop, steps : jobs.#Steps, attempt : jobs.#Attempt) -> () {
	goods = show(order.count) <> " of " <> order.item
	steps.run("reserve", () { shop.reserve(goods) })
	// The number of the job is the same on every attempt, so a repeat of the request is not a second payment.
	catch(() { steps.keep("charge", schemas.string, () { shop.charge("order-" <> show(attempt.job), order.total) }) })
	|> (#Ok(receipt)) {
		steps.run("receipt", () { shop.mail(order.email, "thank you, your receipt is " <> receipt) })
		steps.sleep("a week", time.days(7))
		steps.run("review", () { shop.mail(order.email, "how do you like " <> order.item <> "?") })
	}
	 & (#Error(#Declined(..))) {
		// What was done before is undone.
		steps.run("release", () { shop.release(goods) })
		steps.run("decline", () { shop.mail(order.email, "the payment was declined") })
	 }
	 & (#Error(#Unavailable(..))) { raise(#Unavailable()) }
}
