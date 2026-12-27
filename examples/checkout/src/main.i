// SPDX-License-Identifier: GPL-3.0-or-later

// Takes two orders and fulfils them, with a database in memory and a clock that the program moves, so that a week
// passes at once. The simulated payment service cannot be reached the first time, and declines the second order.

(
	(fulfil, orders) = checkout/orders,
	(simulated) = checkout/shop,
	(bound) = std/core,
)

main = () {
	// The second of March 2026.
	clock.virtual(1772409600000, () {
		say = bound((text : String) { print(time.format(time.now(), "yyyy-MM-dd") <> " " <> text) })
		sqlite.memory(() {
			jobs.prepare()
			simulated(say, () {
				_ = jobs.add(orders, (item = "Emma", count = 2, total = 31.9, email = "ada@example.org"))
				_ = jobs.add(orders, (item = "Ulysses", count = 40, total = 640.0, email = "grace@example.org"))
				log.silent(() {
					scopes.run(() {
						_ = tasks.start(() { jobs.work(orders, fulfil, poll = time.hours(1)) })
						time.sleep(time.days(8))
					})
				})
			})
		})
	})
}
