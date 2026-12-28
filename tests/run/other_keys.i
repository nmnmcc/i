// SPDX-License-Identifier: GPL-3.0-or-later

// Takes, passes on, and tells apart sets whose keys are not all written.

name_of = (thing : (name = String, ..)) { thing.name }
greet = (name = person : String, ..) { "Hello, " <> person }
info = (message : String, .. = fields : Any) { message <> " " <> show(fields) }
wrapped = (message : String, .. = fields : Any) { info("> " <> message, ..fields, level = 3) }
older = [R](person : R & (age = Int, ..)) { (..person, age = person.age + 1) }
address = (host : String, port : Int = 80, ..) { host <> ":" <> show(port) }
mixed = (first : Int, ..more : Int, last = final : Int = 0, .. = others : String) { show((first, more, final, others)) }

kind = (thing : Any) {
	thing
	|> (_ : (name = String, ..)) { "named" }
	 & (_ : (.. = Int)) { "numbers" }
	 & (_ : (..Int)) { "positions" }
	 & (_ : (Any, ..)) { "first" }
	 & (_ : (..)) { "set" }
	 & (_) { "other" }
}

rest = (thing : (name = String, ..)) {
	thing
	|> ((name = _, age = age : Int, ..)) { "age " <> show(age) }
	 & ((name = value, .. = others)) { value <> show(others) }
	 & ((..more, name = _)) { show(more) }
	 & (_) { "both" }
}

main = () {
	print(name_of((name = "Ada", age = 36)) <> " " <> greet(name = "Bob", age = 3))
	print(info("connected", user = 3, path = "/books"))
	print(info("connected", message = 3))
	print(info("nothing"))
	print(wrapped("deep", user = 3, level = 1))
	print(show(older((name = "Ada", age = 36))))
	print(address("a") <> " " <> address(host = "b", port = 81, more = 3) <> " " <> address("c", 82, 83))
	print(mixed(1, 2, 3, last = 4, a = "x", b = "y") <> " " <> mixed(1))
	(title = heading, .. = shown) = (title = "Emma", year = 1815, pages = 400)
	print(show((heading, shown, shown.year)))
	things = arrays.of[Any](
		(name = "a", b = 1),
		(a = 1, b = 2),
		(),
		(1, 2),
		("a", b = 1),
		(a = "x"),
		(name = 1),
		3,
		#Some(1),
	)
	print(strings.join(arrays.map(things, kind), " "))
	print(rest((name = "a", age = 3)) <> ", " <> rest((name = "a", age = "3", b = 1)))
	print(rest((1, 2, name = "a")) <> ", " <> rest((1, name = "a", b = 1)))
	print(show(maps.to_array(maps.of(..shown, title = heading))))
}
