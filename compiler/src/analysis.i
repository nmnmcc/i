// SPDX-License-Identifier: GPL-3.0-or-later

// The phases of one compilation. An unresolved reference cannot tell a caller
// anything about the type of a name. Keep the declaration for navigation, but
// leave that statement and its dependent statements out of type checking.

(
	(#Bindings, #Unit, invalid, invalidate) = compiler/bindings,
	compiler/checking,
	(#Coverage) = compiler/coverage,
	(#Fault, #Faults) = compiler/faults,
	(#Store) = compiler/interfaces,
	(Evaluate) = compiler/invocations,
	(#Modules) = compiler/modules,
	compiler/resolution,
	(#Node) = compiler/syntax,
	compiler/tables,
	(#Typing) = compiler/typing,
)

(
	analyze,
)

prune = () <- (defs : #Bindings, _ : #Modules) -> () {
	order = modules.order()
	mark = () -> () {
		changed = tables.cell[Bool](#False())
		arrays.each(order, (m) {
			arrays.each(defs.units.get(m.id).body.parts, (s) {
				@if(not(defs.invalid.has(s.id)) && invalid(s.id), {
					invalidate(s.id)
					changed.put(#True())
				}, ())
			})
		})
		@if(changed.get(), mark(), ())
	}
	mark()
	arrays.each(order, (m) {
		unit = defs.units.get(m.id)
		valid = arrays.filter(unit.body.parts, (s) { not(defs.invalid.has(s.id)) })
		defs.units.put(m.id, #Unit(..unit, body = #Node(..unit.body, parts = valid)))
	})
}

// analyze loads the requested modules, resolves names and checks the program.
// The caller supplies a fresh set of bindings and type decisions. With a store, a module
// that was checked before can keep just the types of its definitions.
analyze = (path : String, all : Bool, testing : Bool, evaluate : Evaluate, points : Option[#Coverage] = #None(), store : Option[#Store] = #None()) <- (
	_ : #Bindings,
	_ : #Modules,
	_ : #Typing,
	_ : #Files,
	_ : #Foreign,
	_ : #Faults,
	_ : #Fail[#Fault],
) -> () {
	modules.load(path, all)
	options.each(points, coverage.collect)
	@if(testing && faults.count() == 0, {
		_ = modules.runner()
		()
	}, ())
	resolution.resolve(evaluate)
	@if(faults.count() == 0, (), prune())
	checking.check(store)
}
