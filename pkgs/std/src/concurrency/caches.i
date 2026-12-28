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
// cache, so a caller that is cancelled does not stop it, and it has the services and surroundings of 'run', not those
// of who asks: it is not part of a transaction that a caller is in. A failure reaches the callers that wait for it and
// is not kept, so the next call tries again; a function that is to keep its failures returns them as values, such as a
// 'Result'.
//
// A cache is a value, not a service, so that a program can have several.

(
	(#Map) = std/collections/maps,
	(#Scope) = std/concurrency/scopes,
	std/concurrency/states,
	(#Cancelled) = std/concurrency/tasks,
	(bound, if, not) = std/core,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
	(#Clock) = std/system/clock,
	std/system/time,
)

(
	#Cache(..),
	run,
)

// A #Cache keeps the values that a function computes for keys. 'run' provides one.
#Cache = [K, V, E](
	// Returns the value of the key, which is computed unless it is kept. It raises what computing it raises.
	get = (K & Data) <- (#Fail[E]) -> V,
	// Keeps a value for the key, in place of the one that is there.
	set = (K & Data, V) -> (),
	// Forgets the value of the key, so that the next call computes it.
	invalidate = (K & Data) -> (),
	// Returns the number of keys whose values are kept or being computed.
	size = () -> Int,
)

--- csharp pure
using System;
using System.Threading;
using System.Threading.Tasks;

// The values that .NET carries from a caller to what it calls, such as the transaction that a database is in.
public static object Surroundings() => ExecutionContext.Capture();

// Calls 'body' with 'surroundings' in place of those of the caller.
public static ValueTask<R> RunWithin<R>(object surroundings, Func<ValueTask<R>> body)
{
    if (surroundings is not ExecutionContext captured) return body();
    var result = default(ValueTask<R>);
    ExecutionContext.Run(captured, _ => result = body(), null);
    return result;
}

--- i

// Where the value of an entry comes from: 'set' gave it, or a task computes it or has computed it.
#Given = [V](V)
#Computing = [V, E](tasks.#Task[Result[V, E], Never])
Source = [V, E] #Given[V] | #Computing[V, E]

// What a key has: where its value comes from; the number of its use, which says which key was used longest ago; whether
// it has a value or a failure by now, so that it can be dropped to make room; and when it expires, once computed.
#Entry = [V, E](
	number  = Int,
	source  = Source[V, E],
	used    = Int,
	done    = Bool,
	expires = Option[Int],
)

// The entries, the keys of those that are done by their last use, the number of the next use, and whether 'body' runs.
#Store = [K, V, E](
	entries = #Map[K & Data, #Entry[V, E]],
	order   = #Map[Int, K & Data],
	next    = Int,
	open    = Bool,
)

// run calls 'body' with a cache of the values that 'lookup' computes. It keeps at most 'capacity' of them, dropping the
// one that was used longest ago, and each for 'lifetime' after it was computed, if that is given. A value that is being
// computed is not dropped, and what still computes when 'body' returns is cancelled. A 'capacity' below 1 stops the
// program, and so does asking for a value that is not kept after 'run' has returned.
run = [K, V, E, A, N, M](
	lookup   : (K & Data) <- (..N, #Fail[E], #Scope) -> V,
	body     : (#Cache[K, V, E]) <- (..M, #Scope) -> A,
	capacity : Int = 1000,
	lifetime : Option[time.#Duration] = #None(),
) <- (clock : #Clock) -> A {
	@if(capacity > 0, (), panic("caches.run: 'capacity' must be greater than 0."))
	empty : #Store[K, V, E] = #Store(entries = maps.empty(), order = maps.empty(), next = 0, open = #True())
	states.cell(empty, (read, _, change) -> A {
		scopes.run(() <- (scope : #Scope) {
			expiry = () -> Option[Int] {
				options.map(lifetime, (length) -> Int { clock.ticks() + length.milliseconds })
			}
			// The store with an entry for the key, used now, in place of the one that was there.
			enter = (store : #Store[K, V, E], key : K & Data, entry : #Entry[V, E]) -> #Store[K, V, E] {
				without = drop(store, key)
				grown = #Store(
					..without,
					entries = maps.insert(without.entries, key, #Entry(..entry, used = without.next)),
					order   = @if(entry.done, maps.insert(without.order, without.next, key), without.order),
					next    = without.next + 1,
				)
				trim(grown, capacity)
			}
			// Keeps what a computation has given, unless the key has another entry by now.
			finish = (key : K & Data, number : Int, succeeded : Bool) {
				expires = expiry()
				_ = change((store) {
					maps.get(store.entries, key)
					|> (#Some(entry) ? entry.number == number && succeeded) {
						done = #Entry(..entry, done = #True(), expires = expires)
						entries = maps.insert(store.entries, key, done)
						trim(#Store(..store, entries = entries, order = maps.insert(store.order, done.used, key)), capacity)
					}
					 & (#Some(entry) ? entry.number == number) { drop(store, key) }
					 & (_) { store }
				})
				()
			}
			// Forgets a computation that ends without a result, because it was cancelled.
			abandon = (key : K & Data, number : Int) {
				_ = change((store) {
					maps.get(store.entries, key)
					|> (#Some(entry) ? entry.number == number && not(entry.done)) { drop(store, key) }
					 & (_) { store }
				})
				()
			}
			compute = (key : K & Data, number : Int) <- (_ : #Scope) -> tasks.#Task[Result[V, E], Never] {
				tasks.start(() -> Result[V, E] {
					scopes.ensure(
						() -> Result[V, E] {
							result = catch(() { lookup(key) })
							finish(key, number, results.is_ok(result))
							result
						},
						() { abandon(key, number) },
					)
				})
			}
			// The services and surroundings of 'lookup' are those of the cache, not those of who asks.
			outside = surroundings()
			launch = bound(((key : K & Data, number : Int)) -> tasks.#Task[Result[V, E], Never] {
				run_within(outside, () { compute(key, number) <- (scope) })
			})
			is_fresh = (entry : #Entry[V, E], now : Int) -> Bool {
				entry.expires |> (#Some(end)) { now < end } & (#None()) { #True() }
			}
			get = (key : K & Data) <- (_ : #Fail[E]) -> V {
				now = clock.ticks()
				updated = change((store) {
					maps.get(store.entries, key)
					|> (#Some(entry) ? is_fresh(entry, now)) { enter(store, key, entry) }
					 & (_) {
						@if(store.open, (), panic("caches.get: the cache is used after 'run' has returned."))
						number = store.next
						// The task starts here, so that whoever asks next finds it. Starting a task does not wait.
						source = #Computing(launch((key, number)))
						entry = #Entry(number = number, source = source, used = number, done = #False(), expires = #None())
						enter(store, key, entry)
					 }
				})
				entry = maps.get(updated.entries, key)
					|> (#Some(current)) { current }
					 & (#None()) { panic("caches.get: the entry is gone.") }
				entry.source
				|> (#Given(value)) { value }
				 & (#Computing(task)) {
					task.await()
					|> (#Ok(#Ok(value))) { value }
					 & (#Ok(#Error(failure))) { raise(failure) }
					 // Those who wait for a computation that ends as a cancelled task does, such as because it
					 // joined one, end the same way. The end of 'run' cancels what still computes, which only a
					 // mistake of the caller waits for.
					 & (#Cancelled()) {
						@if(read().open, (), panic("caches.get: the cache is used after 'run' has returned."))
						results.or_raise(task.join())
					 }
				 }
			}
			cache = #Cache(
				get = get,
				set = (key : K & Data, value : V) {
					expires = expiry()
					_ = change((store) {
						entry = #Entry(
							number  = store.next,
							source  = #Given(value),
							used    = store.next,
							done    = #True(),
							expires = expires,
						)
						enter(store, key, entry)
					})
					()
				},
				invalidate = (key : K & Data) {
					_ = change((store) { drop(store, key) })
					()
				},
				size = () -> Int { maps.size(read().entries) },
			)
			scopes.ensure(
				() { body(cache) },
				() {
					_ = change((store) { #Store(..store, open = #False()) })
					()
				},
			)
		})
	})
}

// The store without the entries that are done and were used longest ago, down to the capacity.
trim = [K, V, E](store : #Store[K, V, E], capacity : Int) -> #Store[K, V, E] {
	@if(
		maps.size(store.order) <= capacity,
		store,
		maps.min(store.order)
		|> (#Some((_, oldest))) { trim(drop(store, oldest), capacity) }
		 & (#None()) { store },
	)
}

// The store without the entry of the key.
drop = [K, V, E](store : #Store[K, V, E], key : K & Data) -> #Store[K, V, E] {
	maps.get(store.entries, key)
	|> (#Some(entry)) {
		#Store(..store, entries = maps.remove(store.entries, key), order = maps.remove(store.order, entry.used))
	}
	 & (#None()) { store }
}
