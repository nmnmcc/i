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

--- csharp pure
using System;
using System.Threading;
using System.Threading.Tasks;

// The values that .NET carries from a caller to what it calls, such as the transaction that a database is in.
public static object Surroundings() => ExecutionContext.Capture();

// Calls 'body' with 'surroundings' in place of those of the caller.
public static ValueTask<R> Within<R>(object surroundings, Func<ValueTask<R>> body)
{
    if (surroundings is not ExecutionContext captured) return body();
    var result = default(ValueTask<R>);
    ExecutionContext.Run(captured, _ => result = body(), null);
    return result;
}

--- i
// What a key has: the task that computes its value, or has computed it, and the value that 'set' gave, if it did; the
// number of its use, which says which key was used longest ago; whether it has a value or a failure by now, so that it
// can be dropped to make room; and when it expires, once computed.
#Entry = [V, E](
	number  = Int,
	task    = Option[tasks.#Task[#Ok[V] | #Error[E], Never]],
	value   = Option[V],
	used    = Int,
	done    = Bool,
	expires = Option[Int],
)

// The entries, the keys of those that are done by their last use, the number of the next use, and whether 'body' runs.
#Kept = [K, V, E](
	entries = #Map[K & Data, #Entry[V, E]],
	order   = #Map[Int, K & Data],
	next    = Int,
	open    = Bool,
)

// Calls 'body' with a cache of the values that 'lookup' computes. It keeps at most 'capacity' of them, dropping the one
// that was used longest ago, and each for 'lifetime' after it was computed, if that is given. A value that is being
// computed is not dropped, and what still computes when 'body' returns is cancelled.
run = [K, V, E, A, N, M](
	lookup   : (K & Data) <- (..N, #Fail[E], #Scope) -> V,
	body     : (#Cache[K, V, E]) <- (..M, #Scope) -> A,
	capacity : Int = 1000,
	lifetime : Option[time.#Duration] = #None(),
) <- (clock : #Clock) -> A {
	@if(capacity > 0, (), panic("caches.run: 'capacity' must be greater than 0."))
	start : #Kept[K, V, E] = #Kept(entries = maps.empty(), order = maps.empty(), next = 0, open = #True())
	states.cell(start, (kept : () -> #Kept[K, V, E], _ : (#Kept[K, V, E]) -> (), change : ((#Kept[K, V, E]) -> #Kept[K, V, E]) -> #Kept[K, V, E]) -> A {
		scopes.run(() <- (scope : #Scope) {
			expiry = () -> Option[Int] {
				options.map(lifetime, (length : time.#Duration) -> Int { clock.ticks() + length.milliseconds })
			}
			// The state with an entry for the key, used now, in place of the one that was there.
			entered = (all : #Kept[K, V, E], key : K & Data, entry : #Entry[V, E]) -> #Kept[K, V, E] {
				without = dropped(all, key)
				grown = #Kept(
					..without,
					entries = maps.insert(without.entries, key, #Entry(..entry, used = without.next)),
					order   = @if(entry.done, maps.insert(without.order, without.next, key), without.order),
					next    = without.next + 1,
				)
				trimmed(grown, capacity)
			}
			// Keeps what a computation has given, unless the key has another entry by now.
			finished = (key : K & Data, number : Int, succeeded : Bool) {
				_ = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] {
					maps.get(all.entries, key)
					|> (#Some(entry) ? entry.number == number) {
						succeeded
						|> (#True()) {
							done = #Entry(..entry, done = #True(), expires = expiry())
							entries = maps.insert(all.entries, key, done)
							trimmed(#Kept(..all, entries = entries, order = maps.insert(all.order, done.used, key)), capacity)
						}
						 & (#False()) { dropped(all, key) }
					}
					 & (_) { all }
				})
				()
			}
			// Forgets a computation that ends without a result, because it was cancelled.
			abandoned = (key : K & Data, number : Int) {
				_ = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] {
					maps.get(all.entries, key)
					|> (#Some(entry) ? entry.number == number && not(entry.done)) { dropped(all, key) }
					 & (_) { all }
				})
				()
			}
			computed = (key : K & Data, number : Int) <- (_ : #Scope) -> tasks.#Task[#Ok[V] | #Error[E], Never] {
				tasks.start(() -> #Ok[V] | #Error[E] {
					scopes.ensure(
						() -> #Ok[V] | #Error[E] {
							result = catch(() { lookup(key) })
							finished(key, number, result |> (#Ok(_)) { #True() } & (#Error(_)) { #False() })
							result
						},
						() { abandoned(key, number) },
					)
				})
			}
			// The services and surroundings of 'lookup' are those of the cache, not those of who asks.
			outside = surroundings()
			launch = bound(((key : K & Data, number : Int)) -> tasks.#Task[#Ok[V] | #Error[E], Never] {
				within(outside, () { computed(key, number) <- (scope) })
			})
			fresh = (entry : #Entry[V, E]) -> Bool {
				entry.expires |> (#Some(at)) { clock.ticks() < at } & (#None()) { #True() }
			}
			get = (key : K & Data) <- (_ : #Fail[E]) -> V {
				next = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] {
					maps.get(all.entries, key)
					|> (#Some(entry) ? fresh(entry)) { entered(all, key, entry) }
					 & (_) {
						@if(all.open, (), panic("caches: the cache is used after 'run' has returned."))
						number = all.next
						task = launch((key, number))
						new = #Entry(number = number, task = #Some(task), value = #None(), used = number, done = #False(), expires = #None())
						entered(all, key, new)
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
						 // Those who wait for a computation that ends as a cancelled task does, such as because it
						 // joined one, end the same way. The end of 'run' cancels what still computes, which only a
						 // mistake of the caller waits for.
						 & (#Cancelled()) {
							@if(kept().open, (), panic("caches: the cache is used after 'run' has returned."))
							task.join() |> (#Ok(value)) { value } & (#Error(failure)) { raise(failure) }
						 }
					}
					 & (#None()) { panic("caches: an entry has neither a value nor a task.") }
				 }
			}
			cache = #Cache(
				get = get,
				set = (key : K & Data, value : V) {
					_ = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] {
						new = #Entry(number = all.next, task = #None(), value = #Some(value), used = all.next, done = #True(), expires = expiry())
						entered(all, key, new)
					})
					()
				},
				invalidate = (key : K & Data) {
					_ = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] { dropped(all, key) })
					()
				},
				size = () -> Int { maps.size(kept().entries) },
			)
			scopes.ensure(
				() { body(cache) },
				() {
					_ = change((all : #Kept[K, V, E]) -> #Kept[K, V, E] { #Kept(..all, open = #False()) })
					()
				},
			)
		})
	})
}

// The state without the entries that are done and were used longest ago, down to the capacity.
trimmed = [K, V, E](all : #Kept[K, V, E], capacity : Int) -> #Kept[K, V, E] {
	maps.size(all.order) <= capacity
	|> (#True()) { all }
	 & (#False()) {
		maps.min(all.order)
		|> (#Some((_, oldest))) { trimmed(dropped(all, oldest), capacity) }
		 & (#None()) { all }
	 }
}

// The state without the entry of the key.
dropped = [K, V, E](all : #Kept[K, V, E], key : K & Data) -> #Kept[K, V, E] {
	maps.get(all.entries, key)
	|> (#Some(entry)) { #Kept(..all, entries = maps.remove(all.entries, key), order = maps.remove(all.order, entry.used)) }
	 & (#None()) { all }
}
