// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Tables with typed columns, and queries over them, on the database of 'std/sql'. A table is defined once, with the
// schemas that also describe its rows as JSON:
//
//     books = @orm.table("book", (title = schema.string, year = schema.int, read = schema.bool), key = "id")
//
// 'books.all' is the table, whose rows are '(id = Int, title = String, year = Int, read = Bool)', and 'books.title' is
// its column of titles. 'key' names a column of integers that the database numbers itself, so a new row has no 'id':
//
//     sql.open("library.db", () {
//         orm.create(books.all)
//         _ = orm.insert(books.all, (title = "Emma", year = 1815, read = #True()))
//         old = orm.from(books.all) |> orm.where(orm.lt(books.year, 1900)) |> orm.order_by(orm.asc(books.title))
//         print(show(orm.all(old)))
//     })
//
// A column takes only values of its type, and values are always parameters of the statement, never a part of its text.
// 'aliased' is the same table under another name, which a query that joins a table with itself needs:
//
//     people = @orm.table("person", (name = schema.string, boss = schema.optional(schema.int)), key = "id")
//     bosses = people.aliased("boss")
//     orm.from(people.all) |> orm.join(bosses.all, orm.condition("person.boss = boss.id"))

(
	std/arrays,
	(Bytes) = std/bytes,
	(if, not, show) = std/core,
	std/encoding,
	(#Null, Json) = std/json,
	(#Map) = std/maps,
	std/math,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	data = std/schema,
	(#Sql, SqlError, Value) = std/sql,
	std/strings,
	std/syntax,
)

(
	table,
	#Table(..),
	#Column(..),
	#Selection(..),
	#Query(..),
	#Condition(..),
	#Order(..),
	#Change(..),
	#Constraint(..),
	define,
	column,
	eq,
	ne,
	lt,
	le,
	gt,
	ge,
	like,
	among,
	same,
	all_of,
	any_of,
	negate,
	condition,
	asc,
	desc,
	from,
	where,
	order_by,
	limit,
	offset,
	join,
	left_join,
	only,
	pair,
	optional,
	select,
	all,
	first,
	count,
	insert,
	insert_all,
	set,
	update,
	delete,
	unique,
	references,
	index,
	definition,
	create,
	check,
)

// ---- Tables ----

// '@orm.table(name, columns)' is a table of these columns, each with its schema: the table as 'all', a column with the
// same name as each, and 'aliased'. With 'key', it has one column more, of integers that the database numbers.
table = (name : #Syntax, columns : #Syntax, key : #Syntax = `"") -> #Syntax {
	members = syntax.fields(syntax.unbraced(columns))
	names = arrays.map(members, (member : (String, #Syntax)) -> String { member.0 })
	numbered = key.1
	@if(
		key.0 == "String"
			&& not(arrays.contains(names, numbered))
			&& not(arrays.exists(arrays.of("all", "aliased"), (taken : String) -> Bool { arrays.contains(names, taken) || numbered == taken })),
		expanded(name, members, numbered),
		panic("'@orm.table' takes a name, a set such as '(title = schema.string)', and 'key' as text. A column cannot be the key, or be named 'all' or 'aliased'."),
	)
}

expanded = (name : #Syntax, members : Array[(String, #Syntax)], key : String) -> #Syntax {
	keyed = @if(key == "", members, arrays.append(arrays.of((key, `{ data.int })), members))
	row = data.of(syntax.labeled(keyed))
	new = data.of(syntax.labeled(members))
	known_as = syntax.fresh("known_as")
	columns = arrays.map(keyed, (member : (String, #Syntax)) -> (String, #Syntax) {
		(member.0, syntax.call(`column, arrays.of(known_as, name, syntax.text(member.0), member.1)))
	})
	all = syntax.call(`define, arrays.of(known_as, name, syntax.text(key), row, new))
	body = syntax.labeled(arrays.append(arrays.of(("all", all)), columns))
	made = syntax.function(arrays.of((arrays.of(known_as), body)))
	`{
		under = (given : String) { given |> ~made }
		(..under(~name), aliased = under)
	}
}

// A table: 'R' is a row as it is read, and 'N' is a new one, without the key that the database numbers. 'name' is what a
// query calls it, and 'stored' what the database does.
#Table = [R, N](
	name    = String,
	stored  = String,
	key     = String,
	columns = Array[(String, data.Shape)],
	row     = data.#Schema[R],
	new     = data.#Schema[N],
)

// A column of a table, of values that its schema describes.
#Column = [A](table = String, stored = String, name = String, schema = data.#Schema[A])

define = [R, N](
	name   : String,
	stored : String,
	key    : String,
	row    : data.#Schema[R],
	new    : data.#Schema[N],
) -> #Table[R, N] {
	#Table(name = name, stored = stored, key = key, columns = members_of(row.shape), row = row, new = new)
}

column = [A](table : String, stored : String, name : String, schema : data.#Schema[A]) -> #Column[A] {
	#Column(table = table, stored = stored, name = name, schema = schema)
}

members_of = (shape : data.Shape) -> Array[(String, data.Shape)] {
	shape
	|> (data.#Object(members)) -> Array[(String, data.Shape)] { members }
	 & (data.#Named(_, _, inner)) -> Array[(String, data.Shape)] { members_of(inner) }
	 & (_) -> Array[(String, data.Shape)] { panic("orm: the rows of a table are records.") }
}

// ---- Conditions and orders ----

// A condition in SQL, with the values of its parameters.
#Condition = (text = String, values = Array[Value])

// The column is equal to the value. '#None' is equal to '#None', as in i.
eq = [A](column : #Column[A], value : A) -> #Condition { compared(column, "is", value) }

// The column is not equal to the value.
ne = [A](column : #Column[A], value : A) -> #Condition { compared(column, "is not", value) }

// The column is less than the value.
lt = [A](column : #Column[A], value : A) -> #Condition { compared(column, "<", value) }

// The column is less than the value, or equal to it.
le = [A](column : #Column[A], value : A) -> #Condition { compared(column, "<=", value) }

// The column is greater than the value.
gt = [A](column : #Column[A], value : A) -> #Condition { compared(column, ">", value) }

// The column is greater than the value, or equal to it.
ge = [A](column : #Column[A], value : A) -> #Condition { compared(column, ">=", value) }

// The text of the column matches a pattern, in which '%' is any text and '_' any character. Case is ignored for the
// letters of ASCII.
like = (column : #Column[String] | #Column[Option[String]], pattern : String) -> #Condition {
	#Condition(text = reference(column.table, column.name) <> " like ?", values = arrays.of(pattern))
}

// The column is one of the values. Nothing is one of none.
among = [A](column : #Column[A], values : Array[A]) -> #Condition {
	@if(
		arrays.is_empty(values),
		#Condition(text = "0", values = arrays.of()),
		#Condition(
			text   = reference(column.table, column.name) <> " in (" <> marks(arrays.length(values)) <> ")",
			values = arrays.map(values, (value : A) -> Value { encoded(column.schema, value) }),
		),
	)
}

// Two columns are equal, as in the condition of a join.
same = [A](left : #Column[A], right : #Column[A]) -> #Condition {
	#Condition(text = reference(left.table, left.name) <> " = " <> reference(right.table, right.name), values = arrays.of())
}

// Every condition holds.
all_of = (..conditions : #Condition) -> #Condition { combined(arrays.of(..conditions), " and ", "1") }

// At least one condition holds.
any_of = (..conditions : #Condition) -> #Condition { combined(arrays.of(..conditions), " or ", "0") }

// The condition does not hold.
negate = (given : #Condition) -> #Condition { #Condition(text = "not (" <> given.text <> ")", values = given.values) }

// A condition written in SQL, with its values, for what the others cannot say.
condition = (text : String, ..values : Value) -> #Condition { #Condition(text = text, values = arrays.of(..values)) }

combined = (conditions : Array[#Condition], joint : String, none : String) -> #Condition {
	@if(
		arrays.is_empty(conditions),
		#Condition(text = none, values = arrays.of()),
		#Condition(
			text   = arrays.map(conditions, (each : #Condition) -> String { "(" <> each.text <> ")" }) |> strings.join(joint),
			values = arrays.flat_map(conditions, (each : #Condition) -> Array[Value] { each.values }),
		),
	)
}

compared = [A](column : #Column[A], operator : String, value : A) -> #Condition {
	#Condition(
		text   = reference(column.table, column.name) <> " " <> operator <> " ?",
		values = arrays.of(encoded(column.schema, value)),
	)
}

// The order of the rows by a column.
#Order = (text = String)

// Lowest first.
asc = [A](column : #Column[A]) -> #Order { #Order(text = reference(column.table, column.name) <> " asc") }

// Highest first.
desc = [A](column : #Column[A]) -> #Order { #Order(text = reference(column.table, column.name) <> " desc") }

// ---- Queries ----

// What a query takes from each row, and how that is read from the values of its columns.
#Selection = [A](columns = Array[String], read = (Array[Value]) <- (#Fail[SqlError]) -> A)

// A query whose rows are values of 'A'. The functions below refine it, and 'all', 'first', 'count', 'update', and
// 'delete' run it.
#Query = [A](
	selection  = #Selection[A],
	source     = String,
	joins      = Array[String],
	bound_by   = Array[Value],
	conditions = Array[#Condition],
	orders     = Array[#Order],
	most       = Int,
	skipped    = Int,
)

// Every row of a table.
from = [R, N](table : #Table[R, N]) -> #Query[R] {
	#Query(
		selection  = whole(table),
		source     = sourced(table),
		joins      = arrays.of(),
		bound_by   = arrays.of(),
		conditions = arrays.of(),
		orders     = arrays.of(),
		most       = -1,
		skipped    = 0,
	)
}

// Only the rows for which the condition also holds.
where = [A](query : #Query[A], given : #Condition) -> #Query[A] {
	#Query(
		selection  = query.selection,
		source     = query.source,
		joins      = query.joins,
		bound_by   = query.bound_by,
		conditions = arrays.append(query.conditions, arrays.of(given)),
		orders     = query.orders,
		most       = query.most,
		skipped    = query.skipped,
	)
}

// Sorted by these orders, after those that the query has already.
order_by = [A](query : #Query[A], ..orders : #Order) -> #Query[A] {
	#Query(
		selection  = query.selection,
		source     = query.source,
		joins      = query.joins,
		bound_by   = query.bound_by,
		conditions = query.conditions,
		orders     = arrays.append(query.orders, arrays.of(..orders)),
		most       = query.most,
		skipped    = query.skipped,
	)
}

// At most this many rows.
limit = [A](query : #Query[A], count : Int) -> #Query[A] { window(query, math.max(0, count), query.skipped) }

// Without the first rows.
offset = [A](query : #Query[A], count : Int) -> #Query[A] { window(query, query.most, math.max(0, count)) }

window = [A](query : #Query[A], most : Int, skipped : Int) -> #Query[A] {
	#Query(
		selection  = query.selection,
		source     = query.source,
		joins      = query.joins,
		bound_by   = query.bound_by,
		conditions = query.conditions,
		orders     = query.orders,
		most       = most,
		skipped    = skipped,
	)
}

// Each row of the query with each row of the table for which the condition holds.
join = [A, R, N](query : #Query[A], table : #Table[R, N], on : #Condition) -> #Query[(A, R)] {
	joined(query, table, on, "join", pair(query.selection, whole(table)))
}

// As 'join', but a row of the query for which there is no row of the table is kept, with '#None'. A selection of single
// columns of the table takes them with 'optional', since they are NULL in such a row.
left_join = [A, R, N](query : #Query[A], table : #Table[R, N], on : #Condition) -> #Query[(A, Option[R])] {
	joined(query, table, on, "left join", pair(query.selection, optional(whole(table))))
}

joined = [A, B, R, N](
	query     : #Query[A],
	table     : #Table[R, N],
	on        : #Condition,
	kind      : String,
	selection : #Selection[B],
) -> #Query[B] {
	#Query(
		selection  = selection,
		source     = query.source,
		joins      = arrays.append(query.joins, arrays.of(kind <> " " <> sourced(table) <> " on " <> on.text)),
		bound_by   = arrays.append(query.bound_by, on.values),
		conditions = query.conditions,
		orders     = query.orders,
		most       = query.most,
		skipped    = query.skipped,
	)
}

// One column, to select.
only = [A](column : #Column[A]) -> #Selection[A] {
	#Selection(
		columns = arrays.of(reference(column.table, column.name)),
		read = (values : Array[Value]) <- (fail : #Fail[SqlError]) -> A {
			checked(column.schema, sql.to_json(arrays.at(values, 0), column.schema.shape))
		},
	)
}

// Two selections together. More are pairs of pairs.
pair = [A, B](first : #Selection[A], second : #Selection[B]) -> #Selection[(A, B)] {
	before = arrays.length(first.columns)
	#Selection(
		columns = arrays.append(first.columns, second.columns),
		read = (values : Array[Value]) <- (fail : #Fail[SqlError]) -> (A, B) {
			(first.read(arrays.take(values, before)), second.read(arrays.skip(values, before)))
		},
	)
}

// The same rows, but of each only what the selection takes.
select = [A, B](query : #Query[A], selection : #Selection[B]) -> #Query[B] {
	#Query(
		selection  = selection,
		source     = query.source,
		joins      = query.joins,
		bound_by   = query.bound_by,
		conditions = query.conditions,
		orders     = query.orders,
		most       = query.most,
		skipped    = query.skipped,
	)
}

// Every column of a table.
whole = [R, N](table : #Table[R, N]) -> #Selection[R] {
	#Selection(
		columns = arrays.map(table.columns, (member : (String, data.Shape)) -> String {
			reference(table.name, member.0)
		}),
		read = (values : Array[Value]) <- (fail : #Fail[SqlError]) -> R {
			members = arrays.map_indexed(table.columns, (index : Int, member : (String, data.Shape)) -> (String, Json) {
				(member.0, sql.to_json(arrays.at(values, index), member.1))
			})
			checked(table.row, maps.of_array(members))
		},
	)
}

// A selection that is '#None' where all its columns are NULL, as those of a row that a left join did not find are.
optional = [A](selection : #Selection[A]) -> #Selection[Option[A]] {
	#Selection(
		columns = selection.columns,
		read = (values : Array[Value]) <- (fail : #Fail[SqlError]) -> Option[A] {
			arrays.forall(values, (value : Value) -> Bool { value |> (_ : #Null) { #True() } & (_) { #False() } })
			|> (#True()) { #None() }
			 & (#False()) { #Some(selection.read(values)) }
		},
	)
}

// The rows of the query.
all = [A](query : #Query[A]) <- (db : #Sql, fail : #Fail[SqlError]) -> Array[A] {
	(text, values) = selected(query)
	arrays.map(db.run(text, values).rows, (found : Array[Value]) -> A { query.selection.read(found) })
}

// The first row of the query, if there is one.
first = [A](query : #Query[A]) <- (db : #Sql, fail : #Fail[SqlError]) -> Option[A] {
	arrays.get(all(window(query, @if(query.most == 0, 0, 1), query.skipped)), 0)
}

// The number of rows of the query.
count = [A](query : #Query[A]) <- (db : #Sql, fail : #Fail[SqlError]) -> Int {
	(text, values) = selected(query)
	db.run("select count(*) from (" <> text <> ")", values).rows
	|> (found : Array[Array[Value]]) -> Int {
		arrays.at(arrays.at(found, 0), 0) |> (number : Int) -> Int { number } & (_) -> Int { 0 }
	}
}

selected = [A](query : #Query[A]) -> (String, Array[Value]) {
	window = @if(
		query.most < 0 && query.skipped == 0,
		"",
		" limit " <> show(query.most) <> " offset " <> show(query.skipped),
	)
	orders = @if(
		arrays.is_empty(query.orders),
		"",
		" order by " <> strings.join(arrays.map(query.orders, (order : #Order) -> String { order.text }), ", "),
	)
	(filter, values) = filtered(query.conditions)
	joins = arrays.fold(query.joins, "", (text : String, next : String) -> String { text <> " " <> next })
	text = "select " <> strings.join(query.selection.columns, ", ") <> " from " <> query.source <> joins <> filter <> orders <> window
	(text, arrays.append(query.bound_by, values))
}

filtered = (conditions : Array[#Condition]) -> (String, Array[Value]) {
	@if(
		arrays.is_empty(conditions),
		("", arrays.of()),
		where_clause(combined(conditions, " and ", "1")),
	)
}

where_clause = (given : #Condition) -> (String, Array[Value]) { (" where " <> given.text, given.values) }

// ---- Changes ----

// Adds a row, and returns the number that the database gave its key.
insert = [R, N](table : #Table[R, N], value : N) <- (db : #Sql, fail : #Fail[SqlError]) -> Int {
	members = members_of(table.new.shape)
	document = table.new.write(value) |> (found : #Map[String, Json]) { found } & (_) { panic("orm: a new row is a record.") }
	values = arrays.map(members, (member : (String, data.Shape)) -> Value {
		sql.from_json(maps.get(document, member.0) |> (#Some(found)) { found } & (#None()) { #Null() }, member.1)
	})
	names = arrays.map(members, (member : (String, data.Shape)) -> String { quoted(member.0) }) |> strings.join(", ")
	text = @if(
		arrays.is_empty(members),
		"insert into " <> quoted(table.stored) <> " default values",
		"insert into " <> quoted(table.stored) <> " (" <> names <> ") values (" <> marks(arrays.length(members)) <> ")",
	)
	db.run(text, values).id
}

// Adds several rows, all of them or none.
insert_all = [R, N](table : #Table[R, N], values : Array[N]) <- (db : #Sql, fail : #Fail[SqlError]) {
	sql.transaction(() {
		arrays.each(values, (value : N) {
			_ = insert(table, value)
			()
		})
	})
}

// A new value for a column.
#Change = (column = String, value = Value)

// The change of a column to a value.
set = [A](column : #Column[A], value : A) -> #Change {
	#Change(column = column.name, value = encoded(column.schema, value))
}

// Changes the rows of the query, which takes a whole table and has no joins, and returns how many there were.
update = [A](query : #Query[A], ..changes : #Change) <- (db : #Sql, fail : #Fail[SqlError]) -> Int {
	list = arrays.of(..changes)
	plain(query, "update")
	(filter, values) = filtered(query.conditions)
	assignments = arrays.map(list, (change : #Change) -> String { quoted(change.column) <> " = ?" }) |> strings.join(", ")
	text = "update " <> query.source <> " set " <> assignments <> filter
	@if(
		arrays.is_empty(list),
		0,
		db.run(text, arrays.append(arrays.map(list, (change : #Change) -> Value { change.value }), values)).changed,
	)
}

// Removes the rows of the query, which takes a whole table and has no joins, and returns how many there were.
delete = [A](query : #Query[A]) <- (db : #Sql, fail : #Fail[SqlError]) -> Int {
	plain(query, "delete")
	(filter, values) = filtered(query.conditions)
	db.run("delete from " <> query.source <> filter, values).changed
}

plain = [A](query : #Query[A], operation : String) {
	@if(
		arrays.is_empty(query.joins) && query.most < 0 && query.skipped == 0,
		(),
		panic("orm." <> operation <> ": the query cannot have joins, a limit, or an offset."),
	)
}

// ---- The definition of tables ----

// What a table requires of a column beyond its type.
#Constraint = (table = String, column = String, clause = String, separately = Bool)

// No two rows have the same value.
unique = [A](column : #Column[A]) -> #Constraint {
	#Constraint(table = column.stored, column = column.name, clause = " unique", separately = #False())
}

// The value is one of another column, which is a key or unique. 'removed' says what happens to the row when the one it
// refers to is removed: "cascade" removes it too, and "set null" empties the column.
references = [A](column : #Column[A] | #Column[Option[A]], target : #Column[A], removed : String = "") -> #Constraint {
	rule = @if(removed == "", "", " on delete " <> removed)
	#Constraint(
		table      = column.stored,
		column     = column.name,
		clause     = " references " <> quoted(target.stored) <> " (" <> quoted(target.name) <> ")" <> rule,
		separately = #False(),
	)
}

// An index, which makes looking rows up by the column fast.
index = [A](column : #Column[A]) -> #Constraint {
	name = quoted(column.stored <> "_" <> column.name)
	#Constraint(
		table      = column.stored,
		column     = column.name,
		clause     = "create index if not exists " <> name <> " on " <> quoted(column.stored) <> " (" <> quoted(column.name) <> ")",
		separately = #True(),
	)
}

// The SQL that creates the table and its indexes, if they are not there: a step for 'sql.migrate'.
definition = [R, N](table : #Table[R, N], ..constraints : #Constraint) -> String {
	given = arrays.of(..constraints)
	arrays.each(given, (each : #Constraint) {
		@if(
			each.table == table.stored,
			(),
			panic("orm: the constraint on '" <> each.table <> "." <> each.column <> "' is not of the table '" <> table.stored <> "'."),
		)
	})
	columns = arrays.map(table.columns, (member : (String, data.Shape)) -> String {
		kind = @if(member.0 == table.key, "integer primary key", declared(member.1))
		clauses = arrays.filter(given, (each : #Constraint) -> Bool { each.column == member.0 && not(each.separately) })
			|> arrays.map((each : #Constraint) -> String { each.clause })
		quoted(member.0) <> " " <> kind <> strings.join(clauses, "")
	})
	indexes = arrays.filter(given, (each : #Constraint) -> Bool { each.separately })
		|> arrays.map((each : #Constraint) -> String { "; " <> each.clause })
	"create table if not exists " <> quoted(table.stored) <> " (" <> strings.join(columns, ", ") <> ")" <> strings.join(indexes, "")
}

// Creates the table and its indexes, if they are not there. A database that has data is changed by 'sql.migrate'.
create = [R, N](table : #Table[R, N], ..constraints : #Constraint) <- (db : #Sql, fail : #Fail[SqlError]) {
	db.script(definition(table, ..constraints))
}

// Fails unless the database has the table with these columns, of these types and as free to be NULL, and with this key,
// so that a program whose definition and database differ stops at its start. More columns in the database are not
// looked at.
check = [R, N](table : #Table[R, N]) <- (db : #Sql, fail : #Fail[SqlError]) {
	found = db.run("select name, type, \"notnull\", pk from pragma_table_info(?)", arrays.of(table.stored)).rows
	arrays.each(table.columns, (member : (String, data.Shape)) {
		arrays.find(found, (each : Array[Value]) -> Bool { arrays.at(each, 0) == member.0 })
		|> (#Some(each)) { difference(member, each, member.0 == table.key) }
		 & (#None()) { #Some("is not in the database") }
		|> (#Some(how)) {
			fail.raise(sql.#Rejected(message = "The column '" <> table.stored <> "." <> member.0 <> "' " <> how <> "."))
		}
		 & (#None()) { () }
	})
}

// How the column that the database describes, by its name, type, 'not null' and 'primary key', differs from the member.
difference = (member : (String, data.Shape), found : Array[Value], key : Bool) -> Option[String] {
	declaration = declared(member.1)
	wanted = @if(key, "integer", affinity(strings.split(declaration, " ") |> arrays.at(0)))
	actual = affinity(arrays.at(found, 1) |> (text : String) -> String { text } & (_) -> String { "" })
	required = strings.contains(declaration, "not null")
	// The key is never NULL, which SQLite does not say of it.
	filled = arrays.at(found, 2) == 1
	@if(
		actual != wanted && not(actual == "numeric" && { wanted == "integer" || wanted == "real" }),
		#Some("holds " <> actual <> " in the database, and " <> wanted <> " in the program"),
		@if(
			key,
			@if(arrays.at(found, 3) == 1, #None(), #Some("is not the primary key in the database")),
			@if(
				required == filled,
				#None(),
				#Some(@if(required, "can be NULL in the database, but not in the program", "cannot be NULL in the database, but can in the program")),
			),
		),
	)
}

// What SQLite makes of the name of a type: the first of these that the name contains decides.
affinities = arrays.of(
	("int", "integer"),
	("char", "text"),
	("clob", "text"),
	("text", "text"),
	("blob", "blob"),
	("real", "real"),
	("floa", "real"),
	("doub", "real"),
)

affinity = (declaration : String) -> String {
	name = strings.to_lower(declaration)
	arrays.find(affinities, (rule : (String, String)) -> Bool { strings.contains(name, rule.0) })
	|> (#Some(rule)) { rule.1 }
	 & (#None()) { @if(name == "", "blob", "numeric") }
}

// The declaration of a column: its type, whether it can be NULL, and its default.
declared = (shape : data.Shape) -> String {
	shape
	|> (data.#Nullable(inner)) -> String { stored_as(inner) }
	 & (data.#Noted(inner, data.#Default(value))) -> String { declared(inner) <> " default " <> literal(value, inner) }
	 & (data.#Noted(inner, note)) -> String { @if(sql.is_binary(note), "blob not null", declared(inner)) }
	 & (data.#Named(_, _, inner)) -> String { declared(inner) }
	 & (data.#Lazy(make)) -> String { declared(make()) }
	 & (_) -> String { stored_as(shape) <> " not null" }
}

// The type of SQLite that holds values of the shape.
stored_as = (shape : data.Shape) -> String {
	shape
	|> (_ : data.#Integer | data.#Boolean) -> String { "integer" }
	 & (_ : data.#Number) -> String { "real" }
	 & (data.#Noted(inner, note)) -> String { @if(sql.is_binary(note), "blob", stored_as(inner)) }
	 & (data.#Named(_, _, inner)) -> String { stored_as(inner) }
	 & (data.#Lazy(make)) -> String { stored_as(make()) }
	 & (data.#Nullable(inner)) -> String { stored_as(inner) }
	 & (data.#Choice(values)) -> String { choice_type(values) }
	 & (_) -> String { "text" }
}

choice_type = (values : Array[Json]) -> String {
	@if(
		arrays.forall(values, (value : Json) -> Bool { value |> (_ : Int) { #True() } & (_) { #False() } }),
		"integer",
		"text",
	)
}

literal = (value : Json, shape : data.Shape) -> String {
	sql.from_json(value, shape)
	|> (number : Int) -> String { show(number) }
	 & (number : Float) -> String { show(number) }
	 & (text : String) -> String { "'" <> strings.replace(text, "'", "''") <> "'" }
	 & (data : Bytes) -> String { "x'" <> encoding.to_hex(data) <> "'" }
	 & (_) -> String { "null" }
}

// ---- Helpers ----

encoded = [A](schema : data.#Schema[A], value : A) -> Value { sql.from_json(schema.write(value), schema.shape) }

checked = [A](schema : data.#Schema[A], document : Json) <- (fail : #Fail[SqlError]) -> A {
	data.validate(schema, document)
	|> (#Ok(made)) { made }
	 & (#Error(issues)) { fail.raise(sql.#Mismatch(issues = issues)) }
}

quoted = (name : String) -> String { "\"" <> strings.replace(name, "\"", "\"\"") <> "\"" }

reference = (table : String, name : String) -> String { quoted(table) <> "." <> quoted(name) }

// The table as a query names it.
sourced = [R, N](table : #Table[R, N]) -> String {
	@if(table.name == table.stored, quoted(table.stored), quoted(table.stored) <> " as " <> quoted(table.name))
}

marks = (count : Int) -> String {
	arrays.map(arrays.range(0, count), (_ : Int) -> String { "?" }) |> strings.join(", ")
}
