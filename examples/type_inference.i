// SPDX-License-Identifier: GPL-3.0-or-later

// Hindley-Milner type inference (Algorithm W) for a lambda calculus with 'let'. The program demonstrates recursive
// data, and two services that keep the algorithm close to its description on paper: a state holds the substitution
// and the next type variable, and a failure ends the inference at the first type error.

// ---- types ----

#IntType = ()
#BoolType = ()
#Variable = (Int)
#Arrow = (Type, Type)   // parameter and result
Type = #IntType | #BoolType | #Variable | #Arrow

// A type that is generic in some of its variables, such as the type of a 'let'-bound function.
#Scheme = (generic = #Set(Int), body = Type)
Environment = #Map(String, #Scheme)

// ---- expressions ----

#Integer = (Int)
#Boolean = (Bool)
#Name = (String)
#Lambda = (String, Expression)
#Apply = (Expression, Expression)
#Let = (String, Expression, Expression)
Expression = #Integer | #Boolean | #Name | #Lambda | #Apply | #Let

// ---- errors ----

#Unbound = (String)
#Mismatch = (Type, Type)
#Infinite = (Type, Type)   // a variable and a type that contains it
TypeError = #Unbound | #Mismatch | #Infinite

// ---- the substitution ----

#Inference = (next = Int, substitution = #Map(Int, Type))

fresh = () <- (state : #State(#Inference)) -> Type {
	inference = state.get()
	state.put(#Inference(..inference, next = inference.next + 1))
	#Variable(inference.next)
}

// The type with every known variable replaced.
resolve = (t : Type) <- (state : #State(#Inference)) -> Type {
	t
	|> (#Variable(v)) {
		maps.get(state.get().substitution, v) |> (#Some(known)) { resolve(known) } & (#None()) { t }
	}
	& (#Arrow(parameter, result)) { #Arrow(resolve(parameter), resolve(result)) }
	& (_) { t }
}

// The variables of a type, from left to right.
variables : (Type) -> Array(Int) = (#Variable(v)) { [v] }
& (#Arrow(parameter, result)) { arrays.append(variables(parameter), variables(result)) }
& (_) { [] }

free = (t : Type) { sets.of_array(variables(t)) }

bind = (v : Int, t : Type) <- (state : #State(#Inference), fail : #Fail(TypeError)) -> () {
	@if(sets.contains(free(t), v), raise(#Infinite(#Variable(v), t)), {
		inference = state.get()
		state.put(#Inference(..inference, substitution = maps.insert(inference.substitution, v, t)))
	})
}

unify = (first : Type, second : Type) <- (state : #State(#Inference), fail : #Fail(TypeError)) -> () {
	(resolve(first), resolve(second))
	|> ((#Variable(v), #Variable(w)) ? v == w) { () }
	& ((#Variable(v), t)) { bind(v, t) }
	& ((t, #Variable(v))) { bind(v, t) }
	& ((#Arrow(p, r), #Arrow(q, s))) {
		unify(p, q)
		unify(r, s)
	}
	& ((a, b)) { @if(a == b, (), raise(#Mismatch(a, b))) }
}

// ---- Algorithm W ----

// Replaces the generic variables of a scheme with fresh ones.
instantiate = (scheme : #Scheme) <- (state : #State(#Inference)) -> Type {
	renaming = sets.fold(scheme.generic, maps.empty(), (found, v) {
		maps.insert(found, v, fresh())
	})
	rename(scheme.body, renaming)
}

rename = (t : Type, renaming : #Map(Int, Type)) -> Type {
	t
	|> (#Variable(v)) { maps.get_or(renaming, v, t) }
	& (#Arrow(parameter, result)) { #Arrow(rename(parameter, renaming), rename(result, renaming)) }
	& (_) { t }
}

// Makes a type generic in the variables that the environment does not mention.
generalize = (environment : Environment, t : Type) <- (state : #State(#Inference)) -> #Scheme {
	used = maps.fold(environment, sets.empty(), (found, _, scheme) {
		sets.union(found, sets.difference(free(resolve(scheme.body)), scheme.generic))
	})
	body = resolve(t)
	#Scheme(generic = sets.difference(free(body), used), body = body)
}

monomorphic = (t : Type) { #Scheme(generic = sets.empty(), body = t) }

infer = (environment : Environment, expression : Expression)
	<- (state : #State(#Inference), fail : #Fail(TypeError)) -> Type {
	expression
	|> (#Integer(_)) { #IntType() }
	& (#Boolean(_)) { #BoolType() }
	& (#Name(name)) {
		maps.get(environment, name)
		|> (#Some(scheme)) { instantiate(scheme) }
		& (#None()) { raise(#Unbound(name)) }
	}
	& (#Lambda(name, body)) {
		parameter = fresh()
		#Arrow(parameter, infer(maps.insert(environment, name, monomorphic(parameter)), body))
	}
	& (#Apply(function, argument)) {
		function_type = infer(environment, function)
		argument_type = infer(environment, argument)
		result = fresh()
		unify(function_type, #Arrow(argument_type, result))
		result
	}
	& (#Let(name, value, body)) {
		scheme = generalize(environment, infer(environment, value))
		infer(maps.insert(environment, name, scheme), body)
	}
}

// ---- printing ----

// Variables are named 'a', 'b', and so on, by their position in 'order'.
render = (t : Type, order : Array(Int)) -> String {
	t
	|> (#IntType()) { "Int" }
	& (#BoolType()) { "Bool" }
	& (#Variable(v)) {
		position = options.get(arrays.find_index(order, (w) { w == v }))
		strings.at("abcdefghijklmnopqrstuvwxyz", position)
	}
	& (#Arrow(parameter, result)) {
		left = parameter
			|> (#Arrow(_, _)) { "(" <> render(parameter, order) <> ")" }
			& (_) { render(parameter, order) }
		left <> " -> " <> render(result, order)
	}
}

// Renders types that belong together, so that a variable has the same name in each of them.
render_together = (types : Array(Type)) -> Array(String) {
	order = arrays.distinct(arrays.flat_map(types, variables))
	arrays.map(types, (t) { render(t, order) })
}

describe = (#Unbound(name)) { "unbound name " <> name }
& (#Mismatch(a, b)) { "cannot unify " <> strings.join(render_together([a, b]), " with ") }
& (#Infinite(a, b)) { "infinite type " <> strings.join(render_together([a, b]), " = ") }

// The principal type of a closed expression, or the first type error.
type_of = (expression : Expression) -> String {
	catch(() {
		initial = #Inference(next = 0, substitution = maps.empty())
		(t, _) = states.run(initial, () <- (state : #State(#Inference)) { resolve(infer(maps.empty(), expression)) })
		t
	})
	|> (#Ok(t)) { render(t, arrays.distinct(variables(t))) }
	& (#Error(error)) { "error: " <> describe(error) }
}

main = () {
	identity = #Lambda("x", #Name("x"))
	// fun f g x -> f x (g x)
	s_combinator = #Lambda("f", #Lambda("g", #Lambda("x",
		#Apply(#Apply(#Name("f"), #Name("x")), #Apply(#Name("g"), #Name("x"))))))
	// id id 1, which needs 'id' at two different types
	self_application = #Apply(#Apply(#Name("id"), #Name("id")), #Integer(1))

	examples = [
		("fun x -> x", identity),
		("fun x y -> x", #Lambda("x", #Lambda("y", #Name("x")))),
		("fun f g x -> f x (g x)", s_combinator),
		("fun f -> let g = f in g 3", #Lambda("f", #Let("g", #Name("f"), #Apply(#Name("g"), #Integer(3))))),
		("let id = fun x -> x in id id 1", #Let("id", identity, self_application)),
		("(fun id -> id id 1) (fun x -> x)", #Apply(#Lambda("id", self_application), identity)),
		("fun f -> let y = f true in f 1", #Lambda("f",
			#Let("y", #Apply(#Name("f"), #Boolean(#True())), #Apply(#Name("f"), #Integer(1))))),
		("1 2", #Apply(#Integer(1), #Integer(2))),
		("missing", #Name("missing")),
	]
	arrays.each(examples, (example) {
		(source, expression) = example
		print(strings.pad_end(source, 34, " ") <> type_of(expression))
	})
}
