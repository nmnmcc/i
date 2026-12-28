// SPDX-License-Identifier: GPL-3.0-or-later

// The substitution, which is what the inference has learned so far.

(
	(#Infinite, #Mismatch) = type_inference/errors,
	(#Arrow, #Variable, Type, free) = type_inference/types,
)

(
	#Inference(..),
	fresh,
	resolve,
	unify,
)

#Inference = (next = Int, substitution = #Map[Int, Type])

fresh = () <- (state : #State[#Inference]) -> Type {
	inference = state.get()
	state.put(#Inference(..inference, next = inference.next + 1))
	#Variable(inference.next)
}

// The type with every known variable replaced.
resolve = (t : Type) <- (state : #State[#Inference]) -> Type {
	t
	|> (#Variable(v)) {
		maps.get(state.get().substitution, v) |> (#Some(known)) { resolve(known) } & (#None()) { t }
	}
	 & (#Arrow(parameter, result)) { #Arrow(resolve(parameter), resolve(result)) }
	 & (_) { t }
}

bind = (v : Int, t : Type) <- (state : #State[#Inference]) -> () {
	@if(sets.contains(free(t), v), raise(#Infinite(#Variable(v), t)), {
		inference = state.get()
		state.put(#Inference(..inference, substitution = maps.insert(inference.substitution, v, t)))
	})
}

unify = (first : Type, second : Type) -> () {
	(resolve(first), resolve(second))
	|> ((#Variable(v), #Variable(w)) ? v == w) { () }
	 & ((#Variable(v), t)) { bind(v, t) }
	 & ((t, #Variable(v))) { bind(v, t) }
	 & ((#Arrow(p, r), #Arrow(q, s))) {
		unify(p, q)
		unify(r, s)
	 }
	 & ((first, second)) { @if(first == second, (), raise(#Mismatch(first, second))) }
}
