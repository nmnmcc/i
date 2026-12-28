// SPDX-License-Identifier: GPL-3.0-or-later

// Reads the settings, dispatches a day's orders to a gateway that is not always there, and reports what happened.

(
	dispatch/dispatcher,
	dispatch/gateways,
	(#GivenUp, #Order, #Refused, #Sent, Outcome) = dispatch/model,
)

customers = arrays.of("Ada", "Barbara", "Claude", "Donald", "Edsger", "Frances", "Grace", "Hedy")

orders = arrays.init(24, (index) -> #Order {
	// Every eleventh order has nothing to pay.
	total = @if(index % 11 == 7, 0.0, to_float(index * 7 % 13 + 1) * 4.5)
	#Order(id = index + 1, customer = arrays.at(customers, index % arrays.length(customers)), total = total)
})

// outages returns how often the gateway is unavailable for an order: not at all for most, and for one too often.
outages = (id : Int) -> Int { @if(id == 13, 100, @if(id % 5 == 0, 2, 0)) }

line = (outcome : Outcome) -> String {
	outcome
	|> (#Sent(order, attempts)) { label(order) <> "sent" <> suffix(attempts) }
	 & (#Refused(order, message)) { label(order) <> "refused: " <> message }
	 & (#GivenUp(order, attempts)) { label(order) <> "given up" <> suffix(attempts) }
}

label = (order : #Order) -> String {
	strings.pad_start(show(order.id), 3, " ") <> "  " <> strings.pad_end(order.customer, 9, " ")
}

suffix = (attempts : Int) -> String { @if(attempts == 1, "", " after " <> show(attempts) <> " attempts") }

report = () <- (clock : #Clock) {
	chosen = config.load(model.settings, prefix = "DISPATCH_")
	backoff = schedules.exponential(time.milliseconds(chosen.delay)) |> schedules.limited(chosen.retries)
	// A program that runs for others sends this to a collector, with the package 'otel'; here the program reads it
	// itself.
	recorded = telemetry.capture(() {
		gateways.simulated(outages, (attempts) {
			dispatcher.dispatch(orders, chosen.workers, chosen.waiting, backoff, attempts)
		})
	})
	outcomes = recorded.value
	arrays.each(outcomes, (outcome) { print(line(outcome)) })
	sent = arrays.filter(outcomes, model.is_sent)
	print(show(arrays.length(sent)) <> " of " <> show(arrays.length(outcomes)) <> " orders sent")
	failed = arrays.filter(recorded.spans, (span) { span.name == "attempt" && span.failed })
	attempted = arrays.length(recorded.spans) - arrays.length(outcomes)
	print(show(arrays.length(failed)) <> " of " <> show(attempted) <> " attempts failed")
	looked_up = arrays.filter(recorded.measurements, ((name, ..)) { name == "addresses.looked_up" })
	print(show(arrays.length(looked_up)) <> " addresses looked up")
	// The time passes only while every worker waits, to try again, and takes no real time.
	print("waited " <> time.describe(time.milliseconds(clock.ticks())) <> " in all")
}

main = () {
	clock.virtual(0, () {
		catch(report)
		|> (#Ok(_)) { 0 }
		 & (#Error(failure : schemas.#Invalid)) {
			console.print_error(schemas.report(failure.issues))
			2
		 }
	})
}
