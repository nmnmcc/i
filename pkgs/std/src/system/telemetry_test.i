// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

(
	std/collections/arrays,
	std/concurrency/scopes,
	std/concurrency/tasks,
	std/failures,
	(#None) = std/options,
	telemetry = (#Span, #Telemetry) = std/system/telemetry,
	std/testing,
)

(
	spans_are_parts_of_each_other,
	a_task_belongs_to_the_span_that_started_it,
	a_failure_marks_the_span_as_failed,
	measurements_are_kept_in_order,
	what_is_recorded_live_goes_through,
)

span = (name : String, parent : String, failed : Bool, attributes : (.. = Data)) -> #Span {
	#Span(name = name, parent = parent, failed = failed, attributes = attributes)
}

spans_are_parts_of_each_other = () {
	recorded = telemetry.capture(() <- (telemetry : #Telemetry) {
		telemetry.span("lend", () {
			telemetry.span("find", () { () }, title = "Emma")
			telemetry.annotate(found = #True())
			telemetry.span("give", () { telemetry.annotate(copies = 1) })
			"done"
		}, book = 3)
	})
	testing.equal(recorded.value, "done")
	testing.equal(
		recorded.spans,
		arrays.of(
			span("find", "lend", #False(), (title = "Emma")),
			span("give", "lend", #False(), (copies = 1)),
			span("lend", "", #False(), (book = 3, found = #True())),
		),
	)
}

a_task_belongs_to_the_span_that_started_it = () {
	recorded = telemetry.capture(() <- (telemetry : #Telemetry) {
		telemetry.span("all", () {
			scopes.run(() {
				first = tasks.start(() { telemetry.span("first", () { () }) })
				second = tasks.start(() { telemetry.span("second", () { () }) })
				_ = (first.await(), second.await())
				()
			})
		})
		// Outside every span again.
		telemetry.span("after", () { () })
	})
	parents = arrays.sort(arrays.map(recorded.spans, (found : #Span) -> String { found.name <> " in " <> found.parent }))
	testing.equal(parents, arrays.of("after in ", "all in ", "first in all", "second in all"))
}

a_failure_marks_the_span_as_failed = () {
	recorded = telemetry.capture(() <- (telemetry : #Telemetry) {
		testing.raises(() {
			telemetry.span("outer", () {
				telemetry.span("inner", () { failures.raise("no") })
			})
		})
	})
	testing.equal(recorded.value, "no")
	testing.equal(recorded.spans, arrays.of(span("inner", "outer", #True(), ()), span("outer", "", #True(), ())))
}

measurements_are_kept_in_order = () {
	recorded = telemetry.capture(() <- (telemetry : #Telemetry) {
		telemetry.count("requests", 1, path = "/a")
		telemetry.record("duration", 0.25)
		telemetry.gauge("waiting", 3.0, queue = "mail")
	})
	testing.equal(
		recorded.measurements,
		arrays.of(("requests", 1, path = "/a"), ("duration", 0.25), ("waiting", 3.0, queue = "mail")),
	)
}

what_is_recorded_live_goes_through = () <- (_ : #Foreign) {
	live = telemetry.live()
	result = live.span("outer", () {
		live.annotate(a = 1, b = "two", c = 0.5, d = #True(), e = (x = 1))
		live.count("c", 2, ok = #False())
		live.record("r", 1.5)
		live.gauge("g", 2.0)
		live.span("inner", () { 7 })
	}, at = "start")
	testing.equal(result, 7)
	testing.equal(testing.raises(() { live.span("s", () { failures.raise(#None()) }) }), #None())
}
