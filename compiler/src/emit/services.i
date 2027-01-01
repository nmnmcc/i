// SPDX-License-Identifier: GPL-3.0-or-later

// Install a set of services [4.14]. A tail call passes on the table.
// Other calls keep the previous table among the owned values of the frame,
// so that failure and cancellation also release it exactly once.

(
	(#Bindings, binding) = compiler/bindings,
	(positional) = compiler/construction,
	(service) = compiler/emit/shapes,
	(#Frame, #Generator, #Value, Expression, move, reserve, slot, stored) = compiler/emit/storage,
	(#Fault, fail) = compiler/faults,
	(#Modules) = compiler/modules,
	(#Node, part) = compiler/syntax,
	(expand) = compiler/types,
	(#Typing, inferred) = compiler/typing,
)

(
	provide,
)

// provide evaluates a provider only when its effects or its value are needed.
provide = (expression : Expression, f : #Frame, x : #Node, tail : Bool) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> #Value {
	given = part(x, 1)
	t = expand(inferred(given))
	@if(t.form != "keys", fail("4.14", given.token.at, "Expected a fixed set of services."), ())
	values = @if(positional(given), {
		arrays.map(given.parts, (item) {
			@if(item.id == 0 || g.selection.live.has(item.id), move(expression(f, item, #False())), "")
		})
	}, {
		set = expression(f, given, #False())
		arrays.map_indexed(t.parts, (i, _) { "i_keep(I_FIELD(" <> set.code <> "," <> show(i) <> "))" })
	})
	@if(arrays.all(values, (v) { v == "" }), expression(f, part(x, 0), tail), {
		before = @if(tail, "", {
			name = slot(reserve(f))
			f.code.add(name <> "=(I)i_keep_services(s);\n")
			name
		})
		f.code.add("s=i_writable(s,I_SERVICES);\n")
		arrays.each_indexed(values, (i, value) {
			@if(value == "", (), {
				v = expand(part(t, i))
				@if(v.binding == 0 || binding(v.binding).constructor == 0, fail("4.14", given.token.at, "Expected a constructed service."), ())
				f.code.add("i_supply(s," <> show(service(v.binding)) <> "," <> value <> ");\n")
			})
		})
		result = expression(f, part(x, 0), tail)
		@if(tail, (), f.code.add("i_drop_services(s);s=(Services*)" <> move(stored(before)) <> ";\n"))
		result
	})
}
