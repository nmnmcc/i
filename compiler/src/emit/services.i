// SPDX-License-Identifier: GPL-3.0-or-later

// Install a set of services [4.14]. A tail call passes on the table.
// Other calls keep the previous table among the owned values of the frame,
// so that failure and cancellation also release it exactly once.

(
	(#Bindings, binding) = compiler/bindings,
	(positional) = compiler/construction,
	(#Enter, #Field, #Leave, #Slot, #Supply, Result, give) = compiler/emit/code,
	(service) = compiler/emit/shapes,
	(#Frame, #Generator, Expression, add, reserve, whole) = compiler/emit/storage,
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
provide = (expression : Expression, f : #Frame, x : #Node, tail : Bool) <- (g : #Generator, _ : #Bindings, _ : #Typing, _ : #Modules, _ : #Fail[#Fault]) -> Result {
	given = part(x, 1)
	t = expand(inferred(given))
	@if(t.form != "keys", fail("4.14", given.token.at, "Expected a fixed set of services."), ())
	values = @if(positional(given), {
		arrays.map(given.parts, (item) {
			@if(item.id == 0 || g.selection.live.has(item.id), give(expression(f, item, #False())), "")
		})
	}, {
		set = whole(f, expression(f, given, #False()))
		arrays.map_indexed(t.parts, (i, _) { give(#Field(of = set, index = i)) })
	})
	@if(arrays.all(values, (v) { v == "" }), expression(f, part(x, 0), tail), {
		before = @if(tail, #None(), #Some(#Slot(index = reserve(f))))
		add(f, #Enter(before = before))
		arrays.each_indexed(values, (i, value) {
			@if(value == "", (), {
				v = expand(part(t, i))
				@if(v.binding == 0 || binding(v.binding).constructor == 0, fail("4.14", given.token.at, "Expected a constructed service."), ())
				add(f, #Supply(service = service(v.binding), value = value))
			})
		})
		result = expression(f, part(x, 0), tail)
		options.each(before, (slot) { add(f, #Leave(before = slot)) })
		result
	})
}
