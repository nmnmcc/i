// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Linked lists. Adding at the head takes constant time, and patterns can take a list apart. Use an array when
// elements are read by their index.

(
	std/collections/arrays,
	std/concurrency/coroutines,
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
	of_array,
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
	forall,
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

#Nil = ()
#Cons = [A](A, List[A])
List = [A] #Nil | #Cons[A]

// The number of elements. It visits each one.
length = [A](list : List[A]) -> Int { fold(list, 0, (total : Int, _ : A) -> Int { total + 1 }) }

is_empty : [A](List[A]) -> Bool = (#Nil()) { #True() } & (#Cons(_, _)) { #False() }

// The first element, if there is one.
head : [A](List[A]) -> Option[A] = (#Nil()) { #None() } & (#Cons(first, _)) { #Some(first) }

// The list without its first element, if there is one.
tail : [A](List[A]) -> Option[List[A]] = (#Nil()) { #None() } & (#Cons(_, rest)) { #Some(rest) }

// The element at an index, counting from 0.
get = [A](list : List[A], index : Int) -> Option[A] {
	list
	|> (#Nil()) { #None() }
	 & (#Cons(first, rest)) { index == 0 |> (#True()) { #Some(first) } & (#False()) { get(rest, index - 1) } }
}

// The elements of an array, in order.
of_array = [A](items : Array[A]) -> List[A] {
	arrays.fold_back(items, #Nil(), (list : List[A], item : A) -> List[A] { #Cons(item, list) })
}

// The elements of a list, in order.
to_array = [A](list : List[A]) -> Array[A] {
	coroutines.collect((emit : (A) -> ()) { each(list, emit) })
}

// The integers from 'first' up to, but not including, 'last'.
range = (first : Int, last : Int) -> List[Int] {
	first < last |> (#True()) { range_onto(first, last - 1, #Nil()) } & (#False()) { #Nil() }
}

range_onto = (first : Int, current : Int, rest : List[Int]) -> List[Int] {
	found = #Cons(current, rest)
	current == first |> (#True()) { found } & (#False()) { range_onto(first, current - 1, found) }
}

// The results of 'change' for each element. 'change' is called in the order of the list.
map = [A, B, N](list : List[A], change : (A) <- (..N) -> B) -> List[B] {
	reverse(fold(list, #Nil(), (found : List[B], item : A) -> List[B] { #Cons(change(item), found) }))
}

// The elements that satisfy 'keep'.
filter = [A, N](list : List[A], keep : (A) <- (..N) -> Bool) -> List[A] {
	reverse(fold(list, #Nil(), (found : List[A], item : A) -> List[A] {
		keep(item) |> (#True()) { #Cons(item, found) } & (#False()) { found }
	}))
}

// The values that 'pick' finds.
choose = [A, B, N](list : List[A], pick : (A) <- (..N) -> Option[B]) -> List[B] {
	reverse(fold(list, #Nil(), (found : List[B], item : A) -> List[B] {
		pick(item) |> (#Some(value)) { #Cons(value, found) } & (#None()) { found }
	}))
}

// The lists that 'expand' makes of each element, joined.
flat_map = [A, B, N](list : List[A], expand : (A) <- (..N) -> List[B]) -> List[B] {
	reverse(fold(list, #Nil(), (found : List[B], item : A) -> List[B] { reverse_onto(expand(item), found) }))
}

// Combines the elements from the first to the last.
fold = [A, S, N](list : List[A], state : S, step : (S, A) <- (..N) -> S) -> S {
	list |> (#Nil()) { state } & (#Cons(first, rest)) { fold(rest, step(state, first), step) }
}

// Combines the elements from the last to the first.
fold_back = [A, S, N](list : List[A], state : S, step : (S, A) <- (..N) -> S) -> S {
	fold(reverse(list), state, step)
}

// Calls 'action' for each element.
each = [A, N](list : List[A], action : (A) <- (..N) -> ()) -> () {
	list |> (#Nil()) { () } & (#Cons(first, rest)) {
		action(first)
		each(rest, action)
	}
}

reverse = [A](list : List[A]) -> List[A] { reverse_onto(list, #Nil()) }

// The elements of 'list' in reverse order, followed by 'rest'.
reverse_onto = [A](list : List[A], rest : List[A]) -> List[A] {
	list |> (#Nil()) { rest } & (#Cons(first, more)) { reverse_onto(more, #Cons(first, rest)) }
}

// The elements of the first list, and then those of the second.
append = [A](first : List[A], second : List[A]) -> List[A] { reverse_onto(reverse(first), second) }

concat = [A](lists : List[List[A]]) -> List[A] {
	fold_back(lists, #Nil(), (found : List[A], list : List[A]) -> List[A] { append(list, found) })
}

// The first element that satisfies 'wanted'.
find = [A, N](list : List[A], wanted : (A) <- (..N) -> Bool) -> Option[A] {
	list
	|> (#Nil()) { #None() }
	 & (#Cons(first, rest)) { wanted(first) |> (#True()) { #Some(first) } & (#False()) { find(rest, wanted) } }
}

// Whether some element satisfies 'wanted'.
exists = [A, N](list : List[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	list |> (#Nil()) { #False() } & (#Cons(first, rest)) { wanted(first) || exists(rest, wanted) }
}

// Whether every element satisfies 'wanted'.
forall = [A, N](list : List[A], wanted : (A) <- (..N) -> Bool) -> Bool {
	list |> (#Nil()) { #True() } & (#Cons(first, rest)) { wanted(first) && forall(rest, wanted) }
}

contains = (list : List[Any], value : Data) -> Bool {
	exists(list, (item : Any) -> Bool { item == value })
}

// The number of elements that satisfy 'wanted'.
count = [A, N](list : List[A], wanted : (A) <- (..N) -> Bool) -> Int {
	fold(list, 0, (total : Int, item : A) -> Int { wanted(item) |> (#True()) { total + 1 } & (#False()) { total } })
}

// The elements in the order of 'compare'. Equal elements keep their order.
sort = [A](list : List[A & Data]) -> List[A] { of_array(arrays.sort(to_array(list))) }

// The elements in the order of their keys.
sort_by = [A, N](list : List[A], key : (A) <- (..N) -> Data) -> List[A] { of_array(arrays.sort_by(to_array(list), key)) }

// The elements in the order that 'order' gives, which returns -1, 0, or 1.
sort_with = [A, N](list : List[A], order : (A, A) <- (..N) -> Int) -> List[A] {
	of_array(arrays.sort_with(to_array(list), order))
}

// The elements that satisfy 'keep', and the others.
partition = [A, N](list : List[A], keep : (A) <- (..N) -> Bool) -> (List[A], List[A]) {
	(yes, no) = fold(list, (#Nil(), #Nil()), (found : (List[A], List[A]), item : A) -> (List[A], List[A]) {
		keep(item) |> (#True()) { (#Cons(item, found.0), found.1) } & (#False()) { (found.0, #Cons(item, found.1)) }
	})
	(reverse(yes), reverse(no))
}

// The first 'number' elements, or all of them if there are fewer.
take = [A](list : List[A], number : Int) -> List[A] { reverse(take_onto(list, number, #Nil())) }

take_onto = [A](list : List[A], number : Int, found : List[A]) -> List[A] {
	list
	|> (#Nil()) { found }
	 & (#Cons(first, rest)) {
		number <= 0 |> (#True()) { found } & (#False()) { take_onto(rest, number - 1, #Cons(first, found)) }
	 }
}

// The list without its first 'number' elements.
skip = [A](list : List[A], number : Int) -> List[A] {
	list
	|> (#Nil()) { #Nil() }
	 & (#Cons(_, rest)) { number <= 0 |> (#True()) { list } & (#False()) { skip(rest, number - 1) } }
}

// The pairs of elements at the same position. The longer list is cut off.
zip = [A, B](first : List[A], second : List[B]) -> List[(A, B)] {
	of_array(arrays.zip(to_array(first), to_array(second)))
}

sum = (list : List[Int]) -> Int { fold(list, 0, (total : Int, item : Int) -> Int { total + item }) }
