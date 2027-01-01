// SPDX-License-Identifier: GPL-3.0-or-later

// A signal delivered on another thread must wake the sleeping scheduler.

--- c
interrupt : () -> () = test_interrupt
finish : () -> () = test_finish_interrupt

--- i
main = () <- (clock : #Clock) {
	ensure(() {
		interrupt()
		clock.sleep(600000)
		print("slept through the signal")
	}, () {
		finish()
		print("cleaned up")
	})
}
