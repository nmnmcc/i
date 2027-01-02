// SPDX-License-Identifier: GPL-3.0-or-later

(
	compiler/emit/code,
	(#Arm, #Arms, #Borrowed, #Choose, #Do, #Field, #Lend, #Lent, #Look, #Return, #Set, #Slot, #Test, Code, Step, Value, give, hand, lend, read) = compiler/emit/code,
	(settle) = compiler/emit/ownership,
	compiler/tables,
	std/testing,
)

(
	the_last_use_takes_the_reference,
	two_uses_in_one_step_keep_the_value,
	each_way_takes_the_reference,
	a_way_without_a_use_leaves_the_value,
	an_arm_leaves_what_the_next_one_needs,
	an_arm_releases_its_slots,
	an_arm_keeps_its_result,
	a_part_keeps_its_record,
	an_unused_part_is_not_read,
	the_last_part_takes_its_record,
	a_lent_value_stays_where_it_is,
	a_lent_value_is_kept_if_its_array_changes,
)

written = (arguments : Int, steps : Array[Step]) -> String {
	lines = tables.cell[List[String]](#Nil())
	_ = code.write(settle(steps, 8), arrays.range(0, arguments), 8, #False(), "value", code.#Results(kind = (_) { "value" }), (s) { lines.put(#Cons(s, lines.get())) })
	strings.concat(lists.to_array(lists.reverse(lines.get())))
}

call = (i : Int, arguments : Code) -> Step {
	#Set(target = #Slot(index = i), code = arrays.concat(arrays.of[Code](arrays.of("f("), arguments, arrays.of(")"))), report = "", from = "")
}

a = #Slot(index = 0)

the_last_use_takes_the_reference = () {
	text = written(1, arrays.of(call(1, arrays.of(give(a))), call(2, arrays.of(give(a))), #Return(value = give(#Slot(index = 2)), kind = "value")))
	testing.equal(text, "v[1]=f(i_keep(v[0]));\nif(!v[1])goto failed;\nv[2]=f(i_move(&v[0]));\nif(!v[2])goto failed;\n{I result=i_move(&v[2]);\ni_release(&v[1]);\ni_drop_services(s);return result;}\n")
}

two_uses_in_one_step_keep_the_value = () {
	text = written(1, arrays.of(#Do(code = arrays.of("f(", give(a), ",", give(a), ");\n")), #Return(value = "i_unit", kind = "value")))
	testing.equal(text, "f(i_keep(v[0]),i_keep(v[0]));\n{I result=i_unit;\ni_release(&v[0]);\ni_drop_services(s);return result;}\n")
}

each_way_takes_the_reference = () {
	way = arrays.of[Step](#Return(value = give(a), kind = "value"))
	text = written(1, arrays.of(#Choose(test = arrays.of(read(a), "==i_true"), yes = way, no = #Some(way))))
	testing.equal(text, "if(v[0]==i_true){\n{I result=i_move(&v[0]);\ni_drop_services(s);return result;}\n}else{\n{I result=i_move(&v[0]);\ni_drop_services(s);return result;}\n}\n")
}

a_way_without_a_use_leaves_the_value = () {
	way = arrays.of[Step](#Do(code = arrays.of("f(", give(a), ");\n")))
	text = written(1, arrays.of(#Choose(test = arrays.of("t"), yes = way, no = #None()), #Return(value = give(a), kind = "value")))
	testing.equal(text, "if(t){\nf(i_keep(v[0]));\n}\n{I result=i_move(&v[0]);\ni_drop_services(s);return result;}\n")
}

an_arm_leaves_what_the_next_one_needs = () {
	first = #Arm(steps = arrays.of(call(1, arrays.of(give(a))), #Test(code = arrays.of("t"), miss = "next"), #Return(value = "i_unit", kind = "value")), miss = "next")
	second = #Arm(steps = arrays.of(#Return(value = give(a), kind = "value")), miss = "invalid")
	text = written(1, arrays.of(#Arms(arms = arrays.of(first, second), result = #None(), done = "done")))
	testing.equal(text, "{\nv[1]=f(i_keep(v[0]));\nif(!v[1])goto failed;\nif(t)goto next;\n{I result=i_unit;\ni_release(&v[1]);\ni_release(&v[0]);\ni_drop_services(s);return result;}\n}\nnext:;\ni_release(&v[1]);\n{\n{I result=i_move(&v[0]);\ni_drop_services(s);return result;}\n}\n")
}

an_arm_releases_its_slots = () {
	arm = #Arm(steps = arrays.of(call(2, arrays.of("x")), #Do(code = arrays.of(read(#Slot(index = 2)), ";\n"))), miss = "invalid")
	text = written(0, arrays.of(#Arms(arms = arrays.of(arm), result = #None(), done = "done"), #Return(value = "i_unit", kind = "value")))
	testing.equal(text, "{\nv[2]=f(x);\nif(!v[2])goto failed;\nv[2];\ni_release(&v[2]);\n}\ndone:;\n{I result=i_unit;\ni_drop_services(s);return result;}\n")
}

an_arm_keeps_its_result = () {
	arm = #Arm(steps = arrays.of(call(2, arrays.of("x")), call(1, arrays.of("y"))), miss = "invalid")
	text = written(0, arrays.of(#Arms(arms = arrays.of(arm), result = #Some(1), done = "done"), #Return(value = give(#Slot(index = 1)), kind = "value")))
	testing.equal(text, "{\nv[2]=f(x);\nif(!v[2])goto failed;\nv[1]=f(y);\nif(!v[1])goto failed;\ni_release(&v[2]);\n}\ndone:;\n{I result=i_move(&v[1]);\ni_drop_services(s);return result;}\n")
}

a_part_keeps_its_record = () {
	part = #Borrowed(index = 1, of = #Field(of = a, index = 2))
	text = written(1, arrays.of(#Look(target = part), #Do(code = arrays.of("f(", hand(part), ",", give(a), ");\n")), #Return(value = "i_unit", kind = "value")))
	testing.equal(text, "I_UNUSED I b1=I_FIELD(v[0],2);\nf(i_keep(b1),i_keep(v[0]));\n{I result=i_unit;\ni_release(&v[0]);\ni_drop_services(s);return result;}\n")
}

an_unused_part_is_not_read = () {
	part = #Borrowed(index = 1, of = #Field(of = a, index = 2))
	text = written(1, arrays.of(#Look(target = part), #Return(value = give(a), kind = "value")))
	testing.equal(text, "{I result=i_move(&v[0]);\ni_drop_services(s);return result;}\n")
}

the_last_part_takes_its_record = () {
	part = #Borrowed(index = 1, of = #Field(of = a, index = 2))
	text = written(1, arrays.of(#Look(target = part), #Do(code = arrays.of("f(", give(a), ");\n")), #Return(value = hand(part), kind = "value")))
	testing.equal(text, "f(i_keep(v[0]));\n{I result=i_field(i_move(&v[0]),2);\ni_drop_services(s);return result;}\n")
}

lent = #Lent(index = 3, of = a)

lends = #Lend(target = lent, code = arrays.of("at(", lend(a), ")"), report = "")

looks = (of : Value) -> Step { #Do(code = arrays.of("look(", read(of), ");\n")) }

a_lent_value_stays_where_it_is = () {
	text = written(1, arrays.of(lends, looks(lent), #Return(value = "i_unit", kind = "value")))
	testing.equal(text, "I_UNUSED I b3=at(i_keep(v[0]));\nif(!b3)goto failed;\nlook(b3);\n{I result=i_unit;\ni_release(&v[0]);\ni_drop_services(s);return result;}\n")
}

// Otherwise the array would be shared when it changes, and would have to be copied.
a_lent_value_is_kept_if_its_array_changes = () {
	text = written(1, arrays.of(lends, call(1, arrays.of(hand(a))), looks(lent), #Return(value = "i_unit", kind = "value")))
	testing.equal(text, "I_UNUSED I b3=at(i_keep(v[0]));\nif(!b3)goto failed;\nv[3]=i_keep(b3);\nv[1]=f(i_move(&v[0]));\nif(!v[1])goto failed;\nlook(v[3]);\n{I result=i_unit;\ni_release(&v[3]);\ni_release(&v[1]);\ni_drop_services(s);return result;}\n")
}
