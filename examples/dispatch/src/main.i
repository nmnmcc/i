// SPDX-License-Identifier: GPL-3.0-or-later

// Reads the settings, dispatches a day's orders to a gateway that is not always there, and reports what happened.

(
	(dispatch) = dispatch/dispatcher,
	(simulated) = dispatch/gateway,
	(#GivenUp, #Order, #Refused, #Sent, Outcome, settings) = dispatch/model,
)

customers = arrays.of("Ada", "Barbara", "Claude", "Donald", "Edsger", "Frances", "Grace", "Hedy")

orders = arrays.init(24, (index : Int) -> #Order {
	// Every eleventh order has nothing to pay.
	total = index % 11 == 7 |> (#True()) { 0.0 } & (#False()) { to_float(index * 7 % 13 + 1) * 4.5 }
	#Order(id = index + 1, customer = arrays.at(customers, index % arrays.length(customers)), total = total)
})

// How often the gateway is unavailable for an order: not at all for most, and for one too long.
outages = (id : Int) -> Int {
	id == 13 |> (#True()) { 100 } & (#False()) { id % 5 == 0 |> (#True()) { 2 } & (#False()) { 0 } }
}

line = (outcome : Outcome) -> String {
	outcome
	|> (#Sent(order, attempts)) { label(order) <> "sent" <> after(attempts) }
	 & (#Refused(order, reason)) { label(order) <> "refused: " <> reason }
	 & (#GivenUp(order, attempts)) { label(order) <> "given up" <> after(attempts) }
}

label = (order : #Order) -> String {
	strings.pad_start(show(order.id), 3, " ") <> "  " <> strings.pad_end(order.customer, 9, " ")
}

after = (attempts : Int) -> String {
	attempts == 1 |> (#True()) { "" } & (#False()) { " after " <> show(attempts) <> " attempts" }
}

report = () <- (clock : #Clock, fail : #Fail[schema.#Invalid]) {
	found = config.load(settings, prefix = "DISPATCH_")
	backoff = schedules.exponential(time.milliseconds(found.delay)) |> schedules.limited(found.retries)
	outcomes = simulated(outages, (attempts : (Int) -> Int) {
		dispatch(orders, found.workers, found.waiting, backoff, attempts)
	})
	arrays.each(outcomes, (outcome : Outcome) { print(line(outcome)) })
	sent = arrays.filter(outcomes, (outcome : Outcome) { outcome |> (#Sent(..)) { #True() } & (_) { #False() } })
	print(show(arrays.length(sent)) <> " of " <> show(arrays.length(outcomes)) <> " orders sent")
	// The clock only moves while a worker waits to try again, and takes no real time.
	print("waited " <> time.describe(time.milliseconds(clock.ticks())) <> " in all")
}

main = () {
	clock.fixed(0, () {
		catch(report)
		|> (#Ok(_)) { 0 }
		 & (#Error(failure)) {
			console.print_error(schema.report(failure.issues))
			2
		 }
	})
}
