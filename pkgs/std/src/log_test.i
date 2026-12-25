// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/arrays,
	(#Log, prefixed) = std/log,
	std/testing,
)

(
	messages_are_kept_with_their_level,
	a_prefix_is_added,
	a_silent_log_keeps_nothing,
)

messages_are_kept_with_their_level = () {
	kept = log.capture(() <- (log : #Log) {
		log.debug("a")
		log.info("b")
		log.warn("c")
		log.error("d")
		1
	})
	messages = arrays.of(("debug", "a"), ("info", "b"), ("warn", "c"), ("error", "d"))
	testing.equal(kept, (value = 1, messages = messages))
}

a_prefix_is_added = () {
	kept = log.capture(() <- (log : #Log) {
		prefixed("db: ", () { prefixed("pool: ", () <- (log : #Log) { log.warn("full") }) })
		log.info("done")
	})
	testing.equal(kept.messages, arrays.of(("warn", "db: pool: full"), ("info", "done")))
}

a_silent_log_keeps_nothing = () {
	kept = log.capture(() { log.silent(() <- (log : #Log) { log.error("unheard") }) })
	testing.equal(kept.messages, arrays.of())
}
