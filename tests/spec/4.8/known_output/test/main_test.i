// spec: 4.8
// expect: pass

// literal-types decision 7: hidden inputs make literal facts whole at every depth.
(
	testlib = (test) = i/test
	list = i/list
	option = (Option, Some, None) = i/option
	result = i/result
	control = i/control
)

Box(A) = (value = A)

Sink(A) = (put = (A) -> ())

capture = <A>(x : A, f : ((A) -> ()) -> ()) -> A {
	control.boundary((b) {
		f((a) {
			control.suspend(b, (k) {
				control.cancel(k)
				a
			})
		})
		x
	})
}

capture2 = <A>(x : A, f : (Sink(A)) -> ()) -> A {
	capture(x, (k) { f(Sink(put = k)) })
}

make = <S>(init : S) { (f : (S) -> S) { f(init) } }

State(S) = (get = () -> S)

cur = <S>(seed : S) <- (st : State(S)) { st.get() }

test("hidden", () {
	assert(capture(0, (k) { k(5) }) == 5)
	assert(capture((0, 0), (k) { k((5, 5)) }).0 == 5)
	assert(capture2(0, (s) { s.put(5) }) == 5)
	assert(capture2((0, 0), (s) { s.put((5, 5)) }).0 == 5)
	assert(make(0)((n) { n + 1 }) == 1)
	assert(make((0, 0))((p) { (p.0 + 1, p.1) }).0 == 1)
	g = make(0)
	assert(g((n) { n + 1 }) == 1)
	assert(cur(0) == 5) <- (State(get = () { 5 }))
})

test("folds", () {
	xs = [3, 4, 5, 6, 7]
	assert(
		list.fold(xs, 0, (n, _) {
			{ n == 3 } |> (True()) { n } & (False()) { n + 1 }
		}) ==
			3,
	)
	assert(
		list.fold(
			xs,
			0,
			{ (n, _) { { n == 3 } |> (True()) { n } & (False()) { n + 1 } } },
		) ==
			3,
	)
	flag = True()
	assert(
		list.fold(
			xs,
			0,
			flag |>
				(True()) {
					(n, _) { { n == 3 } |> (True()) { n } & (False()) { n + 1 } }
				}
				& (False()) { (n, _) { n + 1 } },
		) ==
			3,
	)
	assert(
		list.fold(xs, (0, 0), (p, x) {
			{ p.0 == 3 } |> (True()) { p } & (False()) { (p.0 + 1, x) }
		}).0 ==
			3,
	)
	assert(
		list.fold(xs, Box(value = 0), (s, _) {
			Box(value = s.value + 1)
		}).value ==
			5,
	)
	acc = list.fold([3, 4, 5], [], (acc, x) {
		acc |>
			([h, ..]) { { h == 3 } |> (True()) { acc } & (False()) { [x, ..acc] } }
			& ([]) { [x] }
	})
	assert(acc == [3])
	assert(
		list.fold(xs, None(), (acc, x) {
			acc |>
				(Some(p : (Int, Int))) { Some((p.0 + 1, x)) }
				& (None()) { Some((0, x)) }
		}) ==
			Some((4, 7)),
	)
	assert(result.unwrap(Ok(1), default = 50) == 1)
})

// Decision 7: a service argument and a parameter of a parameter are hidden.
Feed(A) = (put = (A) -> ())

with_feed = <A>(seed : A, body : () <- (Feed(A)) -> ()) -> A {
	capture(seed, (put) { body() <- (Feed(put = put)) })
}

loop = <S>(init : S, body : (S, (S) -> ()) -> ()) -> () {
	again = (s : S) { body(s, again) }
	again(init)
}

test("hidden_service_and_setter", () {
	assert(with_feed(0, () <- (feed : Feed(Int)) { feed.put(5) }) == 5)
	loop(0, (n, again) {
		{ n == 3 } |> (True()) { () } & (False()) { again(n + 1) }
	})
})
