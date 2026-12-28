// SPDX-License-Identifier: GPL-3.0-or-later

// Takes two orders and fulfils them, with a database in memory and a clock that the program moves, so that a week
// passes at once. The simulated payment service cannot be reached the first time, and declines the second order.

(
	(#Order) = checkout/orders,
	checkout/shops,
)

main = () {
	start = time.instant(2026, 3, 2) |> options.or_panic
	clock.virtual(start.milliseconds, () {
		say = core.bound((text : String) { print(time.format(time.now(), "yyyy-MM-dd") <> " " <> text) })
		sqlite.memory(() {
			jobs.prepare()
			shops.simulated(say, () {
				emma = #Order(item = "Emma", count = 2, total = 31.9, email = "ada@example.org")
				ulysses = #Order(item = "Ulysses", count = 40, total = 640.0, email = "grace@example.org")
				_ = jobs.add(orders.queue, emma)
				_ = jobs.add(orders.queue, ulysses)
				log.silent(() {
					scopes.run(() {
						_ = tasks.start(() { jobs.work(orders.queue, orders.fulfil, poll = time.hours(1)) })
						time.sleep(time.days(8))
					})
				})
			})
		})
	})
}
