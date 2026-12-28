// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Linked lists. Adding at the head takes constant time, and patterns can take a list apart. Use an array when
// elements are read by their index.
//
//     numbers = lists.from_array(arrays.of(3, 1, 2))
//     numbers |> (#Cons(first, _)) { first } & (#Nil()) { 0 } // 3
//
// Unless a function says otherwise, it calls a function that it receives once for each element, in the order of the
// list.

(
	std/collections/arrays,
	std/concurrency/coroutines,
	(if) = std/core,
	(#None, #Some, Option) = std/options,
)

(
	List,
	#Nil(..),
	#Cons(..),
	length,
	is_empty,
	head,
	tail,
	get,
	from_array,
	to_array,
	range,
	map,
	filter,
	choose,
	flat_map,
	fold,
	fold_back,
	each,
	reverse,
	append,
	concat,
	find,
	exists,
	all,
	contains,
	count,
	sort,
	sort_by,
	sort_with,
	partition,
	take,
	skip,
	zip,
	sum,
)

// List is a linked list: '#Nil' is the empty list, and '#Cons' holds the first element and the rest.
List = [A] #Nil | #Cons[A]

#Nil = ()
#Cons = [A](A, List[A])

// length returns the number of elements. It visits each one.
length = [A](list : List[A]) -> Int { fold(list, 0, (total, _) { total + 1 }) }

// is_empty reports whether the list has no elements.
is_empty : [A](List[A]) -> Bool = (#Nil()) { #True() } & (#Cons(_, _)) { #False() }

// head returns the first element, if there is one.
head : [A](List[A]) -> Option[A] = (#Nil()) { #None() } & (#Cons(first, _)) { #Some(first) }

// tail returns the list without its first element, if there is one.
tail : [A](List[A]) -> Option[List[A]] = (#Nil()) { #None() } & (#Cons(_, rest)) { #Some(rest) }

// get returns the element at 'index', which counts from 0, if there is one.
get = [A](list : List[A], index : Int) -> Option[A] {
	list
	|> (#Nil()) { #None() }
	 & (#Cons(first, rest)) { @if(index == 0, #Some(first), get(rest, index - 1)) }
}

// from_array returns the elements of an array as a list, in order.
from_array = [A](items : Array[A]) -> List[A] {
	arrays.fold_back(items, #Nil(), (list : List[A], item) -> List[A] { #Cons(item, list) })
}

// to_array returns the elements of a list, in order.
to_array = [A](list : List[A]) -> Array[A] {
	coroutines.collect((emit : (A) -> ()) { each(list, emit) })
}

// range returns the integers from 'first' up to, but not including, 'last', and none when 'last' is not above 'first'.
range = (first : Int, last : Int) -> List[Int] {
	@if(first < last, range_onto(first, last - 1, #Nil()), #Nil())
}

// The integers from 'first' to 'current', followed by 'rest'.
range_onto = (first : Int, current : Int, rest : List[Int]) -> List[Int] {
	longer = #Cons(current, rest)
	@if(current == first, longer, range_onto(first, current - 1, longer))
}

// map returns the results of 'change' for each element, in order.
map = [A, B, N](list : List[A], change : (A) <- (..N) -> B) -> List[B] {
	reverse(fold(list, #Nil(), (changed : List[B], item) -> List[B] { #Cons(change(item), changed) }))
}

// filter returns the elements that satisfy 'keep', in order.
filter = [A, N](list : List[A], keep : (A) <- (..N) -> Bool) -> List[A] {
	reverse(fold(list, #Nil(), (kept : List[A], item) -> List[A] { @if(keep(item), #Cons(item, kept), kept) }))
}

// choose returns the values that 'pick' finds in the elements, in order.
choose = [A, B, N](list : List[A], pick : (A) <- (..N) -> Option[B]) -> List[B] {
	reverse(fold(list, #Nil(), (picked : List[B], item) -> List[B] {
		pick(item) |> (#Some(value)) { #Cons(value, picked) } & (#None()) { picked }
	}))
}

// flat_map returns the lists that 'expand' makes of each element, joined in order.
flat_map = [A, B, N](list : List[A], expand : (A) <- (..N) -> List[B]) -> List[B] {
	reverse(fold(list, #Nil(), (joined : List[B], item) -> List[B] { reverse_onto(expand(item), joined) }))
}

// fold combines the elements from the first to the last.
fold = [A, S, N](list : List[A], state : S, step : (S, A) <- (..N) -> S) -> S {
	list
	|> (#Nil()) { state }
	 & (#Cons(first, rest)) { fold(rest, step(state, first), step) }
}

// fold_back combines the elements from the last to the first.
fold_back = [A, S, N](list : List[A], state : S, step : (S, A) <- (..N) -> S) -> S {
	fold(reverse(list), state, step)
}

// each calls 'action' for each element, in order.
each = [A, N](list : List[A], action : (A) <- (..N) -> ()) -> () {
	list
	|> (#Nil()) { () }
	 & (#Cons(first, rest)) {
		action(first)
		each(rest, action)
	 }
}

// reverse returns the elements in the opposite order.
reverse = [A](list : List[A]) -> List[A] { reverse_onto(list, #Nil()) }

// The elements of 'list' in reverse order, followed by 'rest'.
reverse_onto = [A](list : List[A], rest : List[A]) -> List[A] {
	list
	|> (#Nil()) { rest }
	 & (#Cons(first, more)) { reverse_onto(more, #Cons(first, rest)) }
}

// append returns the elements of 'first', and then those of 'second'.
append = [A](first : List[A], second : List[A]) -> List[A] { reverse_onto(reverse(first), second) }

// concat returns the elements of all the lists, in order.
concat = [A](lists : List[List[A]]) -> List[A] {
	fold_back(lists, #Nil(), (joined : List[A], list) -> List[A] { append(list, joined) })
}

// find returns the first element that satisfies 'wanted', if there is one, and calls 'wanted' for no element after it.
find = [A, N](list : List[A], wanted : (A) <- (..N) -> Bool) -> Option[A] {
	list
	|> (#Nil()) { #None() }
	 & (#Cons(first, rest)) { @if(wanted(first), #Some(first), find(rest, wanted)) }
}

// exists reports whether some element satisfies 'wanted'. It stops at the first that does.
exists = [A, N](list : List[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	list
	|> (#Nil()) { #False() }
	 & (#Cons(first, rest)) { wanted(first) || exists(rest, wanted) }
}

// all reports whether every element satisfies 'wanted'. It stops at the first that does not, and is true for no
// elements.
all = [A, N](list : List[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	list
	|> (#Nil()) { #True() }
	 & (#Cons(first, rest)) { wanted(first) && all(rest, wanted) }
}

// contains reports whether an element equals 'value'.
contains = (list : List[Any], value : Data) -> Bool {
	exists(list, (item) { item == value })
}

// count returns the number of elements that satisfy 'wanted'.
count = [A, N](list : List[A], wanted : (A) <- (..N) -> Bool) -> Int {
	fold(list, 0, (total, item) { @if(wanted(item), total + 1, total) })
}

// sort returns the elements in the order of 'compare'. Equal elements keep their order.
sort = [A](list : List[A & Data]) -> List[A] { from_array(arrays.sort(to_array(list))) }

// sort_by returns the elements in the order of their keys. Equal keys keep their order.
sort_by = [A, N](list : List[A], key : (A) <- (..N) -> Data) -> List[A] { from_array(arrays.sort_by(to_array(list), key)) }

// sort_with returns the elements in the order that 'order' gives, which returns -1, 0, or 1. Equal elements keep their
// order.
sort_with = [A, N](list : List[A], order : (A, A) <- (..N) -> Int) -> List[A] {
	from_array(arrays.sort_with(to_array(list), order))
}

// partition returns the elements that satisfy 'keep', and the others, both in order.
partition = [A, N](list : List[A], keep : (A) <- (..N) -> Bool) -> (List[A], List[A]) {
	start : (List[A], List[A]) = (#Nil(), #Nil())
	(kept, others) = fold(list, start, ((kept, others), item) {
		@if(keep(item), (#Cons(item, kept), others), (kept, #Cons(item, others)))
	})
	(reverse(kept), reverse(others))
}

// take returns the first 'count' elements, or all of them if there are fewer.
take = [A](list : List[A], count : Int) -> List[A] { reverse(take_onto(list, count, #Nil())) }

// The first 'count' elements of 'list' in reverse order, followed by 'taken'.
take_onto = [A](list : List[A], count : Int, taken : List[A]) -> List[A] {
	list
	|> (#Nil()) { taken }
	 & (#Cons(first, rest)) { @if(count <= 0, taken, take_onto(rest, count - 1, #Cons(first, taken))) }
}

// skip returns the list without its first 'count' elements.
skip = [A](list : List[A], count : Int) -> List[A] {
	list
	|> (#Nil()) { #Nil() }
	 & (#Cons(_, rest)) { @if(count <= 0, list, skip(rest, count - 1)) }
}

// zip returns the pairs of elements at the same position. The longer list is cut off.
zip = [A, B](first : List[A], second : List[B]) -> List[(A, B)] {
	from_array(arrays.zip(to_array(first), to_array(second)))
}

// sum returns the sum of the integers, 0 for none.
sum = (list : List[Int]) -> Int { fold(list, 0, (total, item) { total + item }) }
