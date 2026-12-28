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
	 & (#Refused(order, message)) { label(order) <> "refused: " <> message }
	 & (#GivenUp(order, attempts)) { label(order) <> "given up" <> after(attempts) }
}

label = (order : #Order) -> String {
	strings.pad_start(show(order.id), 3, " ") <> "  " <> strings.pad_end(order.customer, 9, " ")
}

after = (attempts : Int) -> String {
	attempts == 1 |> (#True()) { "" } & (#False()) { " after " <> show(attempts) <> " attempts" }
}

report = () <- (clock : #Clock) {
	found = config.load(settings, prefix = "DISPATCH_")
	backoff = schedules.exponential(time.milliseconds(found.delay)) |> schedules.limited(found.retries)
	// A program that runs for others sends this to a collector, with the package 'otel'; here the program reads it itself.
	recorded = telemetry.capture(() {
		simulated(outages, (attempts : (Int) -> Int) { dispatch(orders, found.workers, found.waiting, backoff, attempts) })
	})
	outcomes = recorded.value
	arrays.each(outcomes, (outcome : Outcome) { print(line(outcome)) })
	sent = arrays.filter(outcomes, (outcome : Outcome) { outcome |> (#Sent(..)) { #True() } & (_) { #False() } })
	print(show(arrays.length(sent)) <> " of " <> show(arrays.length(outcomes)) <> " orders sent")
	failed = arrays.filter(recorded.spans, (span : telemetry.#Span) -> Bool { span.name == "attempt" && span.failed })
	print(show(arrays.length(failed)) <> " of " <> show(arrays.length(recorded.spans) - arrays.length(outcomes)) <> " attempts failed")
	looked_up = arrays.filter(recorded.measurements, ((name, ..)) { name == "addresses.looked_up" })
	print(show(arrays.length(looked_up)) <> " addresses looked up")
	// The time passes only while every worker waits, to try again, and takes no real time.
	print("waited " <> time.describe(time.milliseconds(clock.ticks())) <> " in all")
}

main = () {
	clock.virtual(0, () {
		catch(report)
		|> (#Ok(_)) { 0 }
		 & (#Error(failure)) {
			console.print_error(schemas.report(failure.issues))
			2
		 }
	})
}
