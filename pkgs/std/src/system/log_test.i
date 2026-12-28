// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/states,
	(#Log, annotated, prefixed) = std/system/log,
	std/testing,
)

(
	messages_are_kept_with_their_level,
	messages_have_fields,
	a_message_is_a_line,
	a_prefix_is_added,
	fields_are_added_to_every_message,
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

messages_have_fields = () {
	kept = log.capture(() <- (log : #Log) {
		log.info("connected", user = 3, path = "/books")
		// The text of a message has no name, so a field can have any.
		log.error("refused", message = "no")
	})
	testing.equal(
		kept.messages,
		arrays.of(("info", "connected", path = "/books", user = 3), ("error", "refused", message = "no")),
	)
}

a_message_is_a_line = () {
	written = (verbose : Bool) {
		(_, lines) = states.run("", () <- (lines : states.#State[String]) {
			add = (line : String) {
				_ = lines.update((before) { before <> line })
				()
			}
			speak() <- (log.to(add, verbose = verbose))
		})
		lines
	}
	testing.equal(
		written(verbose = #True()),
		"debug: asked id=1\ninfo: connected path=\"/a b\" user=3\nwarning: slow\nerror: lost\n",
	)
	testing.equal(written(verbose = #False()), "info: connected path=\"/a b\" user=3\nwarning: slow\nerror: lost\n")
}

speak = () <- (log : #Log) {
	log.debug("asked", id = 1)
	log.info("connected", user = 3, path = "/a b")
	log.warn("slow")
	log.error("lost")
}

a_prefix_is_added = () {
	kept = log.capture(() <- (log : #Log) {
		prefixed("db: ", () { prefixed("pool: ", () <- (log : #Log) { log.warn("full", size = 8) }) })
		log.info("done")
	})
	testing.equal(kept.messages, arrays.of(("warn", "db: pool: full", size = 8), ("info", "done")))
}

fields_are_added_to_every_message = () {
	kept = log.capture(() {
		annotated((request = 7, user = 1), () {
			annotated((user = 2), () <- (log : #Log) {
				log.info("read")
				log.info("changed", request = 8)
			})
		})
	})
	testing.equal(kept.messages, arrays.of(("info", "read", request = 7, user = 2), ("info", "changed", request = 8, user = 2)))
}

a_silent_log_keeps_nothing = () {
	kept = log.capture(() { log.silent(() <- (log : #Log) { log.error("unheard") }) })
	testing.equal(kept.messages, arrays.of())
}
