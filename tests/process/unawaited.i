// SPDX-License-Identifier: GPL-3.0-or-later

failing = (name : String) {
	() {
		time.sleep(time.milliseconds(10))
		raise(name)
	}
}

main = () {
	scopes.run(() {
		_ = tasks.start(failing("nobody waits"))
		awaited = tasks.start(failing("somebody waits"))
		print(show(awaited.await()))
		cancelled = tasks.start(failing("cancelled first"))
		cancelled.cancel()
		time.sleep(time.milliseconds(100))
	})
}
