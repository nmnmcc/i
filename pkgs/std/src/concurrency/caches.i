// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Caches: values that a function computes for a key, kept for a time and up to a number of them:
//
//     caches.run(
//         (id : Int) { load_book(id) },
//         (books) { books.get(7) },
//         capacity = 10000,
//         lifetime = #Some(time.minutes(5)),
//     )
//
// Calls for a key whose value is being computed wait for it instead of computing it again. A computation belongs to the
// cache, so a caller that is cancelled does not stop it. A failure reaches the callers that wait for it and is not kept,
// so the next call tries again; a function that is to keep its failures returns them as values, such as a 'Result'.
//
// A cache is a value, not a service, so that a program can have several.

(
	(#Map) = std/collections/maps,
	(#Scope) = std/concurrency/scopes,
	std/concurrency/states,
	(#Cancelled) = std/concurrency/tasks,
	(bound, if) = std/core,
	(catch, raise) = std/failures,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	(#Clock) = std/system/clock,
	time = std/system/time,
)

(
	#Cache(..),
	run,
)

#Cache = [K, V, E](
	// The value of the key, which is computed unless it is kept.
	get = (K & Data) <- (#Fail[E]) -> V,
	// Keeps a value for the key, in place of the one that is there.
	set = (K & Data, V) -> (),
	// Forgets the value of the key, so that the next call computes it.
	invalidate = (K & Data) -> (),
	// The number of keys whose values are kept or being computed.
	size = () -> Int,
)

// What a key has: the task that computes its value, or has computed it, and the value that 'set' gave, if it did; the
// number of its use, which says which key was used longest ago; and when it expires, once computed.
#Entry = [V, E](
	number  = Int,
	task    = Option[tasks.#Task[#Ok[V] | #Error[E], Never]],
	value   = Option[V],
	used    = Int,
	expires = Option[Int],
)

#Kept = [K, V, E](entries = #Map[K & Data, #Entry[V, E]], order = #Map[Int, K & Data], next = Int)

// Calls 'body' with a cache of the values that 'lookup' computes. It keeps at most 'capacity' of them, dropping the one
// that was used longest ago, and each for 'lifetime' after it was computed, if that is given. What still computes when
// 'body' returns is cancelled.
run = [K, V, E, A, N, M](
	lookup   : (K & Data) <- (..N, #Fail[E], #Scope) -> V,
	body     : (#Cache[K, V, E]) <- (..M, #Scope) -> A,
	capacity : Int = 1000,
	lifetime : Option[time.#Duration] = #None(),
) <- (clock : #Clock) -> A {
	@if(capacity > 0, (), panic("caches.run: 'capacity' must be greater than 0."))
	start : #Kept[K, V, E] = #Kept(entries = maps.empty(), order = maps.empty(), next = 0)
	states.cell(start, (kept : () -> #Kept[K, V, E], _ : (#Kept[K, V, E]) -> (), change : ((#Kept[K, V, E]) -> #Kept[K, V, E]) -> #Kept[K, V, E]) -> A {
		scopes.run(() <- (scope : #Scope) {
			expiry = () -> Option[Int] { options.map(lifetime, (length : time.#Duration) -> Int { clock.now() + length.milliseconds }) }
			// The state with an entry for the key, used now, in place of the one that was there.
			entered = (all : #Kept[K, V, E], key : K & Data, entry : #Entry[V, E]) -> #Kept[K, V, E] {
				without = dropped(all, key)
				grown = #Kept(
					entries = maps.insert(without.entries, key, #Entry(..entry, used = without.next)),
					order   = maps.insert(without.order, without.next, key),
					next    = without.next + 1,
				)
				maps.size(grown.entries) <= capacity
				|> (#True()) { grown }
				 & (#False()) {
					maps.min(grown.order)
					|> (#Some((_, oldest))) { dropped(grown, oldest) }
					 & (#None()) { grown }
				 }
			}
			// Keeps what a computation has given, unless the key has another entry by now.
			finished = (key : K & Data, number : Int, succeeded : Bool) {
				_ = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] {
					maps.get(all.entries, key)
					|> (#Some(entry) ? entry.number == number) {
						succeeded
						|> (#True()) { #Kept(..all, entries = maps.insert(all.entries, key, #Entry(..entry, expires = expiry()))) }
						 & (#False()) { dropped(all, key) }
					}
					 & (_) { all }
				})
				()
			}
			computed = (key : K & Data, number : Int) <- (_ : #Scope) -> tasks.#Task[#Ok[V] | #Error[E], Never] {
				tasks.start(() -> #Ok[V] | #Error[E] {
					result = catch(() { lookup(key) })
					finished(key, number, result |> (#Ok(_)) { #True() } & (#Error(_)) { #False() })
					result
				})
			}
			// The services of 'lookup' are those of the cache, not those of who asks.
			launch = bound((given : (K & Data, Int)) -> tasks.#Task[#Ok[V] | #Error[E], Never] { computed(given.0, given.1) <- (scope) })
			fresh = (entry : #Entry[V, E]) -> Bool {
				entry.expires |> (#Some(at)) { clock.now() < at } & (#None()) { #True() }
			}
			get = (key : K & Data) <- (_ : #Fail[E]) -> V {
				next = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] {
					maps.get(all.entries, key)
					|> (#Some(entry) ? fresh(entry)) { entered(all, key, entry) }
					 & (_) {
						number = all.next
						task = launch((key, number))
						entered(all, key, #Entry(number = number, task = #Some(task), value = #None(), used = number, expires = #None()))
					 }
				})
				entry = maps.get(next.entries, key) |> (#Some(found)) { found } & (#None()) { panic("caches: the entry is gone.") }
				entry.value
				|> (#Some(value)) { value }
				 & (#None()) {
					entry.task
					|> (#Some(task)) {
						task.await()
						|> (#Ok(#Ok(value))) { value }
						 & (#Ok(#Error(failure))) { raise(failure) }
						 & (#Cancelled()) { panic("caches: the cache is used after 'run' has returned.") }
					}
					 & (#None()) { panic("caches: an entry has neither a value nor a task.") }
				 }
			}
			body(#Cache(
				get = get,
				set = (key : K & Data, value : V) {
					_ = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] {
						entered(all, key, #Entry(number = all.next, task = #None(), value = #Some(value), used = all.next, expires = expiry()))
					})
					()
				},
				invalidate = (key : K & Data) {
					_ = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] { dropped(all, key) })
					()
				},
				size = () -> Int { maps.size(kept().entries) },
			))
		})
	})
}

// The state without the entry of the key.
dropped = [K, V, E](all : #Kept[K, V, E], key : K & Data) -> #Kept[K, V, E] {
	maps.get(all.entries, key)
	|> (#Some(entry)) { #Kept(..all, entries = maps.remove(all.entries, key), order = maps.remove(all.order, entry.used)) }
	 & (#None()) { all }
}
