// SPDX-License-Identifier: GPL-3.0-or-later

// Choose a static layout for every known set of keys. The runtime uses
// the same order when it looks up a shape after a spread or a call from C.

(
	(#Bindings, binding, lookup) = compiler/bindings,
	(text) = compiler/emit/code,
	(label) = compiler/emit/literals,
	(#Fields, #Generator, #Shape, fields, fresh, global) = compiler/emit/storage,
	(#Fault) = compiler/faults,
	(#Modules) = compiler/modules,
	compiler/types,
)

(
	shape,
	plan,
	service,
	finish,
)

reference = (i : Int, empty : Bool) -> String {
	@if(empty, "((I)&empty" <> show(i) <> ")", "(&shape" <> show(i) <> ")")
}

// shape returns the address of a shape or of its unique empty value.
// Constructors are identified by definition number. Zero denotes a plain set.
shape = (constructor : Int, l : #Fields, empty : Bool = #False()) <- (g : #Generator, _ : #Bindings) -> String {
	id = @if(constructor == 0, 0, binding(constructor).constructor)
	count = l.positions + l.labels
	@if(count == 0 && id <= 2, {
		name = id |> (0) { "unit" } & (1) { "true" } & (_) { "false" }
		@if(empty, "i_" <> name, "(&i_" <> name <> "_shape)")
	}, {
		labels = arrays.init(l.labels, (i) { arrays.at(l.items, i + l.positions).label })
		key = (id, l.positions, labels)
		g.shapes.find(key)
		|> (#Some(s)) { reference(s.index, empty) }
		 & (#None()) {
			index = maps.size(g.shapes.read())
			name = @if(constructor == 0, "", binding(constructor).target.name)
			g.shapes.put(key, #Shape(id = id, index = index, positions = l.positions, labels = labels, name = name))
			n = show(index)
			g.declarations.add("static const Shape shape" <> n <> ";\n")
			@if(count == 0, g.declarations.add("static const Set empty" <> n <> "={{-1,I_SET,0,0},&shape" <> n <> "};\n"), ())
			reference(index, empty)
		 }
	})
}

// plan describes the key placement that still needs the caller's argument set.
plan = (constructor : Int, l : #Fields, names : Array[String] = arrays.of()) <- (g : #Generator, _ : #Bindings, _ : #Fail[#Fault]) -> String {
	id = fresh("plan")
	target = shape(constructor, l)
	positions = @if(l.positions == 0 || arrays.is_empty(names), "", {
		items = arrays.init(l.positions, (i) {
			name = options.default_value(arrays.get(names, i), "")
			@if(name == "", "0", label(name)) <> ","
		})
		",.names=(const I[]){" <> strings.concat(items) <> "}"
	})
	count = l.positions + l.labels
	defaults = @if(count == 0, "", {
		items = arrays.init(count, (i) { @if(options.is_none(arrays.at(l.items, i).fallback), "0,", "1,") })
		",.optional=(const bool[]){" <> strings.concat(items) <> "}"
	})
	g.declarations.add("static Plan " <> id <> "={.shape=" <> target <> ",.further=" <> show(l.rest) <> positions <> defaults <> "};\n")
	id
}

// service assigns a slot to the definition of a service on first use.
service = (id : Int) <- (g : #Generator) -> Int {
	g.services.find(id)
	|> (#Some(n)) { n }
	 & (#None()) {
		n = maps.size(g.services.read())
		g.services.put(id, n)
		n
	 }
}

initial = () <- (g : #Generator, defs : #Bindings, _ : #Modules) -> () {
	foundation = options.or_panic(modules.find("%"))
	permission = lookup(defs.units.get(foundation.id).scope, "#Foreign")
	slot = service(permission)
	value = shape(permission, fields(types.keys()), #True())
	items = arrays.init(maps.size(g.services.read()), (i) { @if(i == slot, value, "i_unit") <> "," })
	g.declarations.add("static const Services initial={{-1,I_ARRAY,0,0},I_SERVICES,I_SERVICES,{" <> strings.concat(items) <> "}};\n")
}

// A serializer can use its own shape. Define the table after declaring
// all function values so that references in either direction are valid.
define = (s : #Shape) <- (g : #Generator, _ : #Fail[#Fault]) -> () {
	index = show(s.index)
	count = s.positions + arrays.length(s.labels)
	empty = @if(count == 0, ",.empty=(I)&empty" <> index, "")
	source = g.selection.sources.find(s.id) |> (#Some(id)) { ",.source=" <> text(global(id)) } & (#None()) { "" }
	labels = @if(arrays.is_empty(s.labels), "", {
		items = arrays.map(s.labels, (name) {
			g.labels.put(name, ())
			label(name) <> ","
		})
		",.labels=(const I[]){" <> strings.concat(items) <> "}"
	})
	head = "static const Shape shape" <> index <> "={.constructor=" <> show(s.id) <> ",.positions=" <> show(s.positions)
	g.declarations.add(head <> ",.count=" <> show(count) <> ",.name=\"" <> s.name <> "\"" <> empty <> source <> labels <> "};\n")
}

// finish writes the initial service table, sorted lookup tables and tail-call locations.
finish = () <- (g : #Generator, _ : #Bindings, _ : #Modules, _ : #Fail[#Fault]) -> () {
	initial()
	items = maps.values(g.shapes.read())
	arrays.each(arrays.sort_by(items, (s) { s.index }), define)
	labels = maps.keys(g.labels.read())
	ordered = arrays.sort_by(items, (s) { (s.id, s.positions, arrays.length(s.labels), s.labels) })
	out = g.declarations.add
	out("const int i_label_count=" <> show(arrays.length(labels)) <> ";\nconst I i_labels[]={")
	arrays.each(labels, (name) { out(label(name) <> ",") })
	out("0};\nconst int i_shape_count=" <> show(arrays.length(ordered)) <> ";\nconst Shape *const i_shapes[]={")
	arrays.each(ordered, (s) { out("&shape" <> show(s.index) <> ",") })
	out("NULL};\nstatic const I tail_sites[]={0")
	arrays.each(lists.to_array(lists.reverse(g.sites.get())), (site) { out("," <> site) })
	out("};\nstatic void trace_tail(Sites sites){\nif(sites){i_trace(tail_sites[(uint32_t)sites]);i_trace(tail_sites[sites>>32]);}}\n")
}
