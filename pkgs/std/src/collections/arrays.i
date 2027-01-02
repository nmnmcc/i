// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Arrays: values in order, read by their index in constant time. Arrays cannot change, so 'set' and 'append' return a
// new array, which takes time in proportion to its length. An array has no literal: 'of' makes one.
//
//     squares = arrays.init(4, (index) { index * index })
//     arrays.sum(squares) // 14
//
// Unless a function says otherwise, it calls a function that it receives once for each element, in order.

(
	(compare, if, not) = std/core,
	(#None, #Some, Option) = std/options,
	(array_push) = std/primitives/values,
)

(
	of,
	length,
	at,
	init,
	range,
	map,
	filter,
	flat_map,
	fold,
	scan,
	each,
	append,
	concat,
	slice,
	skip,
	reverse,
	set,
	insert,
	remove,
	sort_with,
	partition,
	find_index,
	sum,
	sum_float,
	is_empty,
	get,
	first,
	last,
	repeat,
	map_indexed,
	choose,
	fold_back,
	reduce,
	each_indexed,
	find,
	contains,
	exists,
	all,
	count,
	take,
	take_while,
	skip_while,
	sort,
	sort_descending,
	sort_by,
	distinct,
	group_by,
	zip,
	unzip,
	indexed,
	chunks,
	windows,
	min,
	max,
	min_by,
	max_by,
)

// of returns the elements of a positional set.
of = [A](..items : A) -> Array[A] { values[A](items) }

// map returns the results of 'change' for each element, in order.
map = [A, B, N](items : Array[A], change : (A) <- (..N) -> B) -> Array[B] {
	map_from(items, change, 0, room(length(items)))
}

map_from = [A, B, N](items : Array[A], change : (A) <- (..N) -> B, index : Int, result : Array[B]) -> Array[B] {
	@if(index == length(items), result, map_from(items, change, index + 1, array_push(result, change(at(items, index)))))
}

// flat_map returns the arrays that 'expand' makes of each element, joined in order.
flat_map = [A, B, N](items : Array[A], expand : (A) <- (..N) -> Array[B]) -> Array[B] {
	concat(map(items, expand))
}

// each calls 'action' for each element, in order.
each = [A, N](items : Array[A], action : (A) <- (..N) -> ()) -> () {
	each_from(items, action, 0)
}

each_from = [A, N](items : Array[A], action : (A) <- (..N) -> (), index : Int) -> () {
	@if(index == length(items), (), {
		action(at(items, index))
		each_from(items, action, index + 1)
	})
}

// append returns the elements of 'first', and then those of 'second'.
append = [A](first : Array[A], second : Array[A]) -> Array[A] { concat(of(first, second)) }

// skip returns the elements after the first 'count', and all of them when 'count' is below 1.
skip = [A](items : Array[A], count : Int) -> Array[A] {
	@if(count < 1, items, slice(items, count, length(items)))
}

// reverse returns the elements in the opposite order.
reverse = [A](items : Array[A]) -> Array[A] { init(length(items), (i) { at(items, length(items) - 1 - i) }) }

// find_index returns the index of the first element that satisfies 'wanted', and calls 'wanted' for no element after
// it.
find_index = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Option[Int] {
	search(items, wanted, 0)
}

search = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool, index : Int) -> Option[Int] {
	@if(index == length(items), #None(), @if(wanted(at(items, index)), #Some(index), search(items, wanted, index + 1)))
}

// sum returns the sum of the integers, 0 for none. A sum outside the range of Int stops the program.
sum = (items : Array[Int]) -> Int { fold(items, 0, (a, b) { a + b }) }

// sum_float returns the sum of the numbers, 0.0 for none.
sum_float = (items : Array[Float]) -> Float { fold(items, 0.0, (a, b) { a + b }) }

// arrange sorts the elements by 'compare'.
arrange : [A](items : Array[A & Data], descending : Bool) -> Array[A] = @extern("i_p_array_sort", pure = #True())

arrange_by_keys = [A](keys : Array[Data], items : Array[A]) -> Array[A] {
	order = sort_with(range(0, length(items)), (a, b) { compare(at(keys, a), at(keys, b)) })
	map(order, (index) { at(items, index) })
}

drop_repeats = [A](items : Array[A & Data]) -> Array[A] {
	fold(items, of(), (seen, item) { @if(contains(seen, item), seen, append(seen, of(item))) })
}

groups = [A, K, N](items : Array[A], key : (A) <- (..N) -> { K & Data }) -> Array[(K, Array[A])] {
	keys = map(items, key)
	map(distinct(keys), (k) {
		(k, choose(indexed(items), ((index, item)) { @if(at(keys, index) == k, #Some(item), #None()) }))
	})
}

// partition returns the elements that satisfy 'keep', and the others. It calls 'keep' once for each element.
partition = [A, N](items : Array[A], keep : (A) <- (..N) -> Bool) -> (Array[A], Array[A]) {
	matches = map(items, keep)
	(
		choose(indexed(items), ((i, x)) { @if(at(matches, i), #Some(x), #None()) }),
		choose(indexed(items), ((i, x)) { @if(at(matches, i), #None(), #Some(x)) }),
	)
}

values : [A]((..A)) -> Array[A] = @extern("i_p_set_values", pure = #True())

// length returns the number of elements.
length : [A](items : Array[A]) -> Int = @extern("i_n_array_length", pure = #True(), plain = #True())

// at returns the element at 'index', which counts from 0. An index outside the array stops the program.
at : [A](items : Array[A], index : Int) -> A = @extern("i_n_array_at", pure = #True(), plain = #True())
// range returns the integers from first up to but excluding last.
range : (first : Int, last : Int) -> Array[Int] = @extern("i_p_array_range", pure = #True())

// init returns an array of 'count' elements, each made by 'make' from its index, in order. A 'count' below 0 stops the
// program.
init = [A, N](count : Int, make : (Int) <- (..N) -> A) -> Array[A] { init_from(count, make, 0, room(count)) }

init_from = [A, N](count : Int, make : (Int) <- (..N) -> A, index : Int, result : Array[A]) -> Array[A] {
	@if(index == count, result, init_from(count, make, index + 1, array_push(result, make(index))))
}

// room returns an empty array that can receive 'count' elements without moving.
room : [A](count : Int) -> Array[A] = @extern("i_p_array_room", pure = #True())

// filter returns the elements that satisfy 'keep', in order.
filter = [A, N](items : Array[A], keep : (A) <- (..N) -> Bool) -> Array[A] {
	filter_from(items, keep, 0, of())
}

filter_from = [A, N](items : Array[A], keep : (A) <- (..N) -> Bool, index : Int, result : Array[A]) -> Array[A] {
	@if(index == length(items), result, {
		item = at(items, index)
		filter_from(items, keep, index + 1, @if(keep(item), array_push(result, item), result))
	})
}

// fold combines the elements from the first to the last, as in
// 'arrays.fold(prices, 0, (total, price) { total + price })'.
fold = [A, S, N](items : Array[A], state : S, step : (S, A) <- (..N) -> S) -> S {
	fold_from(items, state, step, 0)
}

fold_from = [A, S, N](items : Array[A], state : S, step : (S, A) <- (..N) -> S, index : Int) -> S {
	@if(index == length(items), state, fold_from(items, step(state, at(items, index)), step, index + 1))
}

// scan returns every state of 'fold', from the initial one to the last.
scan = [A, S, N](items : Array[A], state : S, step : (S, A) <- (..N) -> S) -> Array[S] {
	scan_from(items, step, 0, of(state))
}

scan_from = [A, S, N](items : Array[A], step : (S, A) <- (..N) -> S, index : Int, states : Array[S]) -> Array[S] {
	@if(index == length(items), states, {
		next = step(at(states, index), at(items, index))
		scan_from(items, step, index + 1, array_push(states, next))
	})
}

// concat returns the elements of all the parts, in order.
concat : [A](parts : Array[Array[A]]) -> Array[A] = @extern("i_p_array_join", pure = #True())

// slice returns up to 'count' elements from the index 'start'. Parts outside the array are left out.
slice : [A](items : Array[A], start : Int, count : Int) -> Array[A] = @extern("i_p_array_slice", pure = #True())

// set returns a copy with 'value' at 'index'. An index outside the array stops the program.
set : [A](items : Array[A], index : Int, value : A) -> Array[A] = @extern("i_p_array_set", pure = #True())

// insert returns the elements with 'value' before the one at 'index', or at the end if 'index' is the length. Any other
// index outside the array stops the program.
insert : [A](items : Array[A], index : Int, value : A) -> Array[A] = @extern("i_p_array_insert", pure = #True())

// remove returns the elements without the one at 'index'. An index outside the array stops the program.
remove : [A](items : Array[A], index : Int) -> Array[A] = @extern("i_p_array_remove", pure = #True())

// sort_with returns the elements in the order that 'order' gives, which returns -1, 0, or 1. Equal elements keep their
// order.
sort_with : [A, N](items : Array[A], order : (A, A) <- (..N) -> Int) <- (..N) -> Array[A] =
	@extern("i_p_array_sort_with", pure = #True())

// is_empty reports whether the array has no elements.
is_empty = [A](items : Array[A]) -> Bool { length(items) == 0 }

// get returns the element at 'index', which counts from 0, if the array has one.
get = [A](items : Array[A], index : Int) -> Option[A] {
	@if(index >= 0 && index < length(items), #Some(at(items, index)), #None())
}

// first returns the first element, if there is one.
first = [A](items : Array[A]) -> Option[A] { get(items, 0) }

// last returns the last element, if there is one.
last = [A](items : Array[A]) -> Option[A] { get(items, length(items) - 1) }

// repeat returns an array of 'count' copies of 'value'. A 'count' below 0 stops the program.
repeat = [A](value : A, count : Int) -> Array[A] { init(count, (_) { value }) }

// map_indexed is 'map' with the index of each element.
map_indexed = [A, B, N](items : Array[A], change : (Int, A) <- (..N) -> B) -> Array[B] {
	map_indexed_from(items, change, 0, room(length(items)))
}

map_indexed_from = [A, B, N](items : Array[A], change : (Int, A) <- (..N) -> B, index : Int, result : Array[B]) -> Array[B] {
	@if(index == length(items), result, {
		next = array_push(result, change(index, at(items, index)))
		map_indexed_from(items, change, index + 1, next)
	})
}

// choose returns the values that 'pick' finds in the elements, in order.
choose = [A, B, N](items : Array[A], pick : (A) <- (..N) -> Option[B]) -> Array[B] {
	flat_map(items, (item) { options.to_array(pick(item)) })
}

// fold_back combines the elements from the last to the first.
fold_back = [A, S, N](items : Array[A], state : S, step : (S, A) <- (..N) -> S) -> S {
	fold(reverse(items), state, step)
}

// reduce combines the elements with each other, from the first to the last, if there are any.
reduce = [A, N](items : Array[A], step : (A, A) <- (..N) -> A) -> Option[A] {
	@if(is_empty(items), #None(), #Some(fold(skip(items, 1), at(items, 0), step)))
}

// each_indexed calls 'action' with the index and each element, in order.
each_indexed = [A, N](items : Array[A], action : (Int, A) <- (..N) -> ()) -> () {
	each(indexed(items), ((index, item)) { action(index, item) })
}

// find returns the first element that satisfies 'wanted', and calls 'wanted' for no element after it.
find = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Option[A] {
	options.map(find_index(items, wanted), (index) { at(items, index) })
}

// contains reports whether an element equals 'value'.
contains = (items : Array[Any], value : Data) -> Bool {
	exists(items, (item) { item == value })
}

// exists reports whether some element satisfies 'wanted'. It calls 'wanted' for no element after the first that does.
exists = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	options.is_some(find_index(items, wanted))
}

// all reports whether every element satisfies 'wanted'. It stops at the first that does not, and is true for no
// elements.
all = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	not(exists(items, (item) { not(wanted(item)) }))
}

// count returns the number of elements that satisfy 'wanted'.
count = [A, N](items : Array[A], wanted : (A) <- (..N) -> Bool) -> Int {
	fold(items, 0, (total, item) { @if(wanted(item), total + 1, total) })
}

// take returns the first 'count' elements, or all of them if there are fewer.
take = [A](items : Array[A], count : Int) -> Array[A] { slice(items, 0, count) }

// take_while returns the elements before the first one that does not satisfy 'keep'.
take_while = [A, N](items : Array[A], keep : (A) <- (..N) -> Bool) -> Array[A] {
	find_index(items, (item) { not(keep(item)) })
	|> (#Some(index)) { take(items, index) }
	 & (#None()) { items }
}

// skip_while returns the elements from the first one that does not satisfy 'drop'.
skip_while = [A, N](items : Array[A], drop : (A) <- (..N) -> Bool) -> Array[A] {
	find_index(items, (item) { not(drop(item)) })
	|> (#Some(index)) { skip(items, index) }
	 & (#None()) { of() }
}

// sort returns the elements in the order of 'compare'. Equal elements keep their order.
sort = [A](items : Array[A & Data]) -> Array[A] { arrange(items, #False()) }

// sort_descending returns the elements from the greatest to the least by 'compare'. Equal elements keep their order.
sort_descending = [A](items : Array[A & Data]) -> Array[A] { arrange(items, #True()) }

// sort_by returns the elements in the order of their keys. Equal keys keep their order. It calls 'key' once for each
// element.
sort_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Array[A] {
	arrange_by_keys(map(items, key), items)
}

// distinct returns the elements without those that are equal to an earlier one.
distinct = [A](items : Array[A & Data]) -> Array[A] { drop_repeats(items) }

// group_by returns the elements in groups of equal keys, in the order in which each key first appears. It calls 'key'
// once for each element.
group_by = [A, K, N](items : Array[A], key : (A) <- (..N) -> { K & Data }) -> Array[(K, Array[A])] {
	groups(items, key)
}

// zip returns the pairs of elements at the same index. The longer array is cut off.
zip = [A, B](first : Array[A], second : Array[B]) -> Array[(A, B)] {
	shorter = @if(length(first) < length(second), length(first), length(second))
	init(shorter, (index) { (at(first, index), at(second, index)) })
}

// unzip returns the first parts of the pairs, and the second parts.
unzip = [A, B](pairs : Array[(A, B)]) -> (Array[A], Array[B]) {
	(map(pairs, ((first, _)) { first }), map(pairs, ((_, second)) { second }))
}

// indexed returns each element with its index.
indexed = [A](items : Array[A]) -> Array[(Int, A)] {
	init(length(items), (index) { (index, at(items, index)) })
}

// chunks returns consecutive parts of 'size' elements. The last part can be shorter. A 'size' below 1 stops the
// program.
chunks = [A](items : Array[A], size : Int) -> Array[Array[A]] {
	@if(size > 0, (), panic("arrays.chunks: the size must be positive."))
	rest = @if(length(items) % size == 0, 0, 1)
	init(length(items) / size + rest, (index) { slice(items, index * size, size) })
}

// windows returns every run of 'size' consecutive elements, in order, and none when there are fewer than 'size'
// elements. A 'size' below 1 stops the program.
windows = [A](items : Array[A], size : Int) -> Array[Array[A]] {
	@if(size > 0, (), panic("arrays.windows: the size must be positive."))
	total = length(items) - size + 1
	init(@if(total > 0, total, 0), (index) { slice(items, index, size) })
}

// min returns the least element by 'compare', if there is one, and the first of equal ones.
min = [A](items : Array[A & Data]) -> Option[A] {
	reduce(items, (first, second) { @if(compare(second, first) < 0, second, first) })
}

// max returns the greatest element by 'compare', if there is one, and the first of equal ones.
max = [A](items : Array[A & Data]) -> Option[A] {
	reduce(items, (first, second) { @if(compare(second, first) > 0, second, first) })
}

// min_by returns the first element with the least key, if there is one. It calls 'key' twice for each comparison.
min_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Option[A] {
	reduce(items, (first, second) { @if(compare(key(second), key(first)) < 0, second, first) })
}

// max_by returns the first element with the greatest key, if there is one. It calls 'key' twice for each comparison.
max_by = [A, N](items : Array[A], key : (A) <- (..N) -> Data) -> Option[A] {
	reduce(items, (first, second) { @if(compare(key(second), key(first)) > 0, second, first) })
}
