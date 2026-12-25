// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// SQLite, the database that comes with the system. A database is open for the time of a function, which queries it:
//
//     sql.open("library.db", () {
//         sql.migrate(arrays.of("create table book (id integer primary key, title text not null)"))
//         added = sql.execute("insert into book (title) values (?)", "Emma")
//         print(show(sql.query("select * from book where id = ?", added.id)))
//     })
//
// A statement takes its values as parameters, written '?', so that data is never read as SQL. 'all' and 'first' read
// rows with a schema, by the names of the columns. 'transaction' makes changes that happen together or not at all.
// 'memory' is a database that lives as long as its function, which is all that a test needs. A failure is 'SqlError':
// '#Busy' after five seconds of waiting for another writer, '#Violation' of a constraint, '#Mismatch' of a row with its
// schema, and '#Rejected' for every other refusal.

(
	std/arrays,
	(Bytes) = std/bytes,
	(bound, if, show) = std/core,
	std/encoding,
	(catch, raise) = std/failures,
	(#Files) = std/files,
	(#Null, Json) = std/json,
	(#Map) = std/maps,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
	data = std/schema,
	(cell) = std/states,
)

(
	Value,
	#Answer,
	#Sql(..),
	#Busy(..),
	#Violation(..),
	#Rejected(..),
	#Mismatch(..),
	SqlError,
	open,
	memory,
	rows,
	query,
	all,
	first,
	execute,
	script,
	transaction,
	or_panic,
	migrate,
	from_json,
	to_json,
	is_binary,
)

--- C#
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// The SQLite of the system: Windows has 'winsqlite3', and other systems a 'libsqlite3'.
private static class Native
{
    static Native() => NativeLibrary.SetDllImportResolver(typeof(Native).Assembly, Find);

    private static IntPtr Find(string name, Assembly assembly, DllImportSearchPath? path)
    {
        if (name != "sqlite3") return IntPtr.Zero;
        var files = OperatingSystem.IsWindows() ? new[] { "winsqlite3.dll", "sqlite3.dll" }
            : OperatingSystem.IsMacOS() ? new[] { "libsqlite3.dylib" }
            : new[] { "libsqlite3.so.0", "libsqlite3.so" };
        foreach (var file in files)
            if (NativeLibrary.TryLoad(file, out var handle)) return handle;
        return IntPtr.Zero;
    }

    [DllImport("sqlite3")]
    public static extern int sqlite3_open_v2(byte[] file, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("sqlite3")]
    public static extern int sqlite3_close_v2(IntPtr db);
    [DllImport("sqlite3")]
    public static extern void sqlite3_interrupt(IntPtr db);
    [DllImport("sqlite3")]
    public static extern IntPtr sqlite3_errmsg(IntPtr db);
    [DllImport("sqlite3")]
    public static extern int sqlite3_prepare_v2(IntPtr db, IntPtr text, int length, out IntPtr statement, out IntPtr tail);
    [DllImport("sqlite3")]
    public static extern int sqlite3_step(IntPtr statement);
    [DllImport("sqlite3")]
    public static extern int sqlite3_finalize(IntPtr statement);
    [DllImport("sqlite3")]
    public static extern int sqlite3_bind_parameter_count(IntPtr statement);
    [DllImport("sqlite3")]
    public static extern int sqlite3_bind_null(IntPtr statement, int index);
    [DllImport("sqlite3")]
    public static extern int sqlite3_bind_int64(IntPtr statement, int index, long value);
    [DllImport("sqlite3")]
    public static extern int sqlite3_bind_double(IntPtr statement, int index, double value);
    [DllImport("sqlite3")]
    public static extern int sqlite3_bind_text(IntPtr statement, int index, byte[] value, int length, IntPtr destructor);
    [DllImport("sqlite3")]
    public static extern int sqlite3_bind_blob(IntPtr statement, int index, byte[] value, int length, IntPtr destructor);
    [DllImport("sqlite3")]
    public static extern int sqlite3_bind_zeroblob(IntPtr statement, int index, int length);
    [DllImport("sqlite3")]
    public static extern int sqlite3_column_count(IntPtr statement);
    [DllImport("sqlite3")]
    public static extern IntPtr sqlite3_column_name(IntPtr statement, int column);
    [DllImport("sqlite3")]
    public static extern int sqlite3_column_type(IntPtr statement, int column);
    [DllImport("sqlite3")]
    public static extern long sqlite3_column_int64(IntPtr statement, int column);
    [DllImport("sqlite3")]
    public static extern double sqlite3_column_double(IntPtr statement, int column);
    [DllImport("sqlite3")]
    public static extern IntPtr sqlite3_column_text(IntPtr statement, int column);
    [DllImport("sqlite3")]
    public static extern IntPtr sqlite3_column_blob(IntPtr statement, int column);
    [DllImport("sqlite3")]
    public static extern int sqlite3_column_bytes(IntPtr statement, int column);
    [DllImport("sqlite3")]
    public static extern int sqlite3_changes(IntPtr db);
    [DllImport("sqlite3")]
    public static extern int sqlite3_total_changes(IntPtr db);
    [DllImport("sqlite3")]
    public static extern long sqlite3_last_insert_rowid(IntPtr db);
}

// A refusal of SQLite, before it becomes a failure of i. 'Kind' 1 is busy, 2 a violation, and 3 any other.
private sealed class Refused(int kind, string message) : Exception(message)
{
    public int Kind => kind;
}

// What statements go to: the scope of a transaction, or the pool that lends a connection for as long as it is used.
private interface ISource
{
    ValueTask<T> Use<T>(Func<Scope, ValueTask<T>> work);
}

private sealed class Pool(string file, int size) : ISource, IDisposable
{
    private readonly Permits free = new(size);
    private readonly ConcurrentStack<Connection> idle = new();

    public async ValueTask<T> Use<T>(Func<Scope, ValueTask<T>> work)
    {
        Scope.VerifyInnermost(this);
        // A task that waits for a connection holds no thread.
        if (!free.TryTake())
        {
            using var patience = CancellationTokenSource.CreateLinkedTokenSource(Fiber.Cancellation);
            patience.CancelAfter(Patience);
            try
            {
                await free.Take(patience.Token);
            }
            catch (OperationCanceledException) when (!Fiber.Cancellation.IsCancellationRequested)
            {
                throw new Refused(1, "Every connection is in use.");
            }
        }
        Connection connection = null;
        try
        {
            if (!idle.TryPop(out connection)) connection = await Connection.Open(file);
            return await new Scope(connection, 0, this).Use(work);
        }
        finally
        {
            if (connection != null) idle.Push(connection);
            free.Give();
        }
    }

    public void Dispose()
    {
        while (idle.TryPop(out var connection)) connection.Dispose();
    }
}

// A connection outside a transaction, or inside one. It does one thing at a time: a statement, or a transaction inside
// it, so that tasks that share it cannot undo or keep the changes of one another.
private sealed class Scope(Connection connection, int depth, ISource outer) : ISource
{
    // The transaction that the current task is in.
    private static readonly AsyncLocal<Scope> Current = new();
    private readonly Permits free = new(1);

    public Connection Connection => connection;

    // What a transaction is a part of is in use until the transaction ends, so one that used it would wait for itself.
    public static void VerifyInnermost(ISource source)
    {
        for (var inside = Current.Value; inside != null; inside = inside.Outer as Scope)
            if (inside.Outer == source)
                throw new ProgramStoppedException("sql: inside a transaction, only the database of that transaction can be used.");
    }

    public async ValueTask<T> Use<T>(Func<Scope, ValueTask<T>> work)
    {
        VerifyInnermost(this);
        await free.Take();
        try
        {
            return await work(this);
        }
        finally
        {
            free.Give();
        }
    }

    private ISource Outer => outer;

    // Runs 'body' in a transaction, or in a savepoint of the one that is open.
    public async ValueTask Transaction(Func<object, ValueTask> body)
    {
        // A writer takes its place at once, so that two cannot wait for each other.
        await connection.Script(depth == 0 ? "begin immediate" : $"savepoint i{depth}");
        var done = false;
        try
        {
            Current.Value = new Scope(connection, depth + 1, this);
            await body(Current.Value);
            await connection.Script(depth == 0 ? "commit" : $"release i{depth}");
            done = true;
        }
        finally
        {
            if (!done) await Undo(depth == 0 ? "rollback" : $"rollback to i{depth}; release i{depth}");
        }
    }

    // SQLite can have ended the transaction itself, so what undoing it says does not matter.
    private async ValueTask Undo(string text)
    {
        try
        {
            await connection.Script(text);
        }
        catch (Exception e) when (e is Refused or OperationCanceledException)
        {
        }
    }
}

// How long to wait for a connection, or for another writer to finish, in milliseconds.
private const int Patience = 5000;

private sealed class Connection : IDisposable
{
    private readonly IntPtr handle;

    private Connection(string file)
    {
        // Read and write, create the file, and let every thread use the connection.
        var status = Native.sqlite3_open_v2(Encoding.UTF8.GetBytes(file + "\0"), out handle, 0x2 | 0x4 | 0x10000, IntPtr.Zero);
        if (status != 0)
        {
            var reason = handle == IntPtr.Zero ? "Not enough memory." : Message();
            Native.sqlite3_close_v2(handle);
            throw new Refused(3, $"Cannot open '{file}': {reason}");
        }
    }

    public static async ValueTask<Connection> Open(string file)
    {
        var connection = new Connection(file);
        try
        {
            await connection.Script("pragma foreign_keys = on; pragma journal_mode = wal");
            return connection;
        }
        catch
        {
            connection.Dispose();
            throw;
        }
    }

    public void Dispose() => Native.sqlite3_close_v2(handle);

    private string Message() => Marshal.PtrToStringUTF8(Native.sqlite3_errmsg(handle)) ?? "";

    private Refused Refusal(int status)
    {
        // A task that is cancelled interrupts its statement, and fails as a cancelled task does.
        Fiber.Cancellation.ThrowIfCancellationRequested();
        var kind = (status & 0xff) switch { 5 or 6 => 1, 19 => 2, _ => 3 };
        return new Refused(kind, Message());
    }

    private IntPtr Prepare(IntPtr text, out IntPtr tail)
    {
        var status = Native.sqlite3_prepare_v2(handle, text, -1, out var statement, out tail);
        if (status != 0) throw Refusal(status);
        return statement;
    }

    // SQLite would wait for another writer on the thread. A task waits without one, and tries again. A statement that
    // was refused because the database is busy has changed nothing.
    private static async ValueTask<T> Retrying<T>(Func<T> work)
    {
        var waited = 0;
        var pause = 1;
        while (true)
        {
            try
            {
                return work();
            }
            catch (Refused e) when (e.Kind == 1 && waited < Patience)
            {
            }
            await Task.Delay(pause, Fiber.Cancellation);
            waited += pause;
            pause = Math.Min(pause * 2, 50);
        }
    }

    // Runs statements one after another, which take no values.
    public async ValueTask Script(string text)
    {
        var buffer = Marshal.StringToCoTaskMemUTF8(text);
        try
        {
            var next = buffer;
            while (true)
            {
                var statement = await Retrying(() =>
                {
                    var prepared = Prepare(next, out var rest);
                    if (prepared == IntPtr.Zero) return prepared;
                    var status = Native.sqlite3_step(prepared);
                    while (status == 100) status = Native.sqlite3_step(prepared);
                    if (status != 101)
                    {
                        var refusal = Refusal(status);
                        Native.sqlite3_finalize(prepared);
                        throw refusal;
                    }
                    next = rest;
                    return prepared;
                });
                if (statement == IntPtr.Zero) return;
                Native.sqlite3_finalize(statement);
            }
        }
        finally
        {
            Marshal.FreeCoTaskMem(buffer);
        }
    }

    // Runs one statement with its values.
    public ValueTask<(string[], object[][], long, long)> Run(string text, object[] values, object nothing) =>
        Retrying(() => Once(text, values, nothing));

    private (string[], object[][], long, long) Once(string text, object[] values, object nothing)
    {
        using var interrupt = Fiber.Cancellation.Register(() => Native.sqlite3_interrupt(handle));
        var buffer = Marshal.StringToCoTaskMemUTF8(text);
        var statement = IntPtr.Zero;
        try
        {
            statement = Prepare(buffer, out var tail);
            if (statement == IntPtr.Zero) throw new Refused(3, "There is no statement.");
            var second = Prepare(tail, out _);
            if (second != IntPtr.Zero)
            {
                Native.sqlite3_finalize(second);
                throw new Refused(3, "There is more than one statement. 'script' runs several.");
            }
            var wanted = Native.sqlite3_bind_parameter_count(statement);
            if (wanted != values.Length)
                throw new Refused(3, $"The statement's parameter count is {wanted}, but the value count is {values.Length}.");
            for (var i = 0; i < values.Length; i++)
            {
                var status = Bind(statement, i + 1, values[i]);
                if (status != 0) throw Refusal(status);
            }
            var columns = new string[Native.sqlite3_column_count(statement)];
            for (var c = 0; c < columns.Length; c++)
                columns[c] = Marshal.PtrToStringUTF8(Native.sqlite3_column_name(statement, c)) ?? "";
            var before = Native.sqlite3_total_changes(handle);
            var found = new List<object[]>();
            while (true)
            {
                var status = Native.sqlite3_step(statement);
                if (status == 101) break;
                if (status != 100) throw Refusal(status);
                var row = new object[columns.Length];
                for (var c = 0; c < row.Length; c++) row[c] = Column(statement, c, nothing);
                found.Add(row);
            }
            var changed = Native.sqlite3_total_changes(handle) == before ? 0 : Native.sqlite3_changes(handle);
            return (columns, found.ToArray(), changed, Native.sqlite3_last_insert_rowid(handle));
        }
        finally
        {
            Native.sqlite3_finalize(statement);
            Marshal.FreeCoTaskMem(buffer);
        }
    }

    private static int Bind(IntPtr statement, int index, object value)
    {
        // SQLite takes a copy. A null pointer would mean NULL, so an empty value is given in another way.
        var copy = new IntPtr(-1);
        switch (value)
        {
            case long number:
                return Native.sqlite3_bind_int64(statement, index, number);
            case double number:
                return Native.sqlite3_bind_double(statement, index, number);
            case string text:
                var encoded = Encoding.UTF8.GetBytes(text + "\0");
                return Native.sqlite3_bind_text(statement, index, encoded, encoded.Length - 1, copy);
            case Bytes data when data.Length == 0:
                return Native.sqlite3_bind_zeroblob(statement, index, 0);
            case Bytes data:
                return Native.sqlite3_bind_blob(statement, index, data.Memory.ToArray(), data.Length, copy);
            default:
                return Native.sqlite3_bind_null(statement, index);
        }
    }

    private static object Column(IntPtr statement, int column, object nothing)
    {
        switch (Native.sqlite3_column_type(statement, column))
        {
            case 1:
                return Native.sqlite3_column_int64(statement, column);
            case 2:
                return Native.sqlite3_column_double(statement, column);
            case 3:
                var text = Native.sqlite3_column_text(statement, column);
                return Marshal.PtrToStringUTF8(text, Native.sqlite3_column_bytes(statement, column));
            case 4:
                var data = Native.sqlite3_column_blob(statement, column);
                var copy = new byte[Native.sqlite3_column_bytes(statement, column)];
                if (copy.Length > 0) Marshal.Copy(data, copy, 0, copy.Length);
                return Bytes.Own(copy);
            default:
                return nothing;
        }
    }

}

public static async ValueTask Opened(
    string file, long connections, Func<object, ValueTask> body, Func<long, string, ValueTask> failed)
{
    if (connections < 1) throw new ProgramStoppedException("sql.open: 'connections' must be greater than 0.");
    using var pool = new Pool(file, (int)Math.Min(connections, 1000));
    Refused refused = null;
    try
    {
        // A file that cannot be opened is refused before the function runs.
        await pool.Use(_ => ValueTask.FromResult(0));
    }
    catch (Refused e)
    {
        refused = e;
    }
    if (refused != null) await failed(refused.Kind, refused.Message);
    await body(pool);
}

public static async ValueTask<R> RunOn<R>(
    object source,
    string text,
    object[] values,
    Func<ValueTask<object>> nothing,
    Func<string[], object[][], long, long, ValueTask<R>> done,
    Func<long, string, ValueTask<R>> failed)
{
    (string[] Columns, object[][] Rows, long Changed, long Id) answer;
    var none = await nothing();
    try
    {
        answer = await ((ISource)source).Use(scope => scope.Connection.Run(text, values, none));
    }
    catch (Refused e)
    {
        return await failed(e.Kind, e.Message);
    }
    return await done(answer.Columns, answer.Rows, answer.Changed, answer.Id);
}

public static async ValueTask ScriptOn(object source, string text, Func<long, string, ValueTask> failed)
{
    try
    {
        await ((ISource)source).Use(async scope =>
        {
            await scope.Connection.Script(text);
            return 0;
        });
    }
    catch (Refused e)
    {
        await failed(e.Kind, e.Message);
    }
}

public static async ValueTask Transact(object source, Func<object, ValueTask> body, Func<long, string, ValueTask> failed)
{
    try
    {
        await ((ISource)source).Use(async scope =>
        {
            await scope.Transaction(body);
            return 0;
        });
    }
    catch (Refused e)
    {
        await failed(e.Kind, e.Message);
    }
}

--- i
// A value of a column, or of a parameter.
Value = Int | Float | String | Bytes | #Null

// What a statement gives: the names of the columns and the rows, how many rows it changed, and the id of the row that
// was inserted last.
#Answer = (columns = Array[String], rows = Array[Array[Value]], changed = Int, id = Int)

// Waiting for another writer took too long.
#Busy = (message = String)

// A constraint, such as 'unique', 'not null', or a foreign key, does not allow the change.
#Violation = (message = String)

// The statement or the database is not acceptable: a syntax error, an unknown table, or a file that is not a database.
#Rejected = (message = String)

// A row does not fit the schema that it is read with.
#Mismatch = (issues = Array[data.#Issue])

SqlError = #Busy | #Violation | #Rejected | #Mismatch

// The database that statements go to, which 'open' and 'memory' provide. 'run' takes one statement and its values,
// 'script' several statements without values, and 'transaction' calls its function with the database of a transaction.
#Sql = (
	run         = (String, Array[Value]) <- (#Fail[SqlError]) -> #Answer,
	script      = (String) <- (#Fail[SqlError]) -> (),
	transaction = ((#Sql) -> ()) <- (#Fail[SqlError]) -> (),
)

// Opens the database in a file, which is created if it is not there, and calls 'body' with it. At most 'connections'
// statements run at once; while a transaction writes, others can still read.
open = [A, N](path : String, body : () <- (..N, #Sql) -> A, connections : Int = 8) <- (_ : #Files) -> A {
	during(path, connections, body)
}

// Calls 'body' with a new database in memory, which is gone when 'body' returns.
memory = [A, N](body : () <- (..N, #Sql) -> A) -> A { during(":memory:", 1, body) }

during = [A, N](path : String, connections : Int, body : () <- (..N, #Sql) -> A) <- (fail : #Fail[SqlError]) -> A {
	cell(#None(), (read : () -> Option[A], write : (Option[A]) -> (), _ : ((Option[A]) -> Option[A]) -> Option[A]) -> A {
		opened(
			path,
			connections,
			bound((source : Any) { write(#Some(body() <- (service(source)))) }),
			(kind : Int, message : String) { fail.raise(problem(kind, message)) },
		)
		read() |> (#Some(result)) { result } & (#None()) { panic("sql: the function did not return.") }
	})
}

// The rows of a query, each with its values in the order of the columns.
rows = (statement : String, ..values : Value) <- (db : #Sql) -> Array[Array[Value]] {
	db.run(statement, arrays.of(..values)).rows
}

// The rows of a query, each with its values by the names of the columns.
query = (statement : String, ..values : Value) <- (db : #Sql) -> Array[#Map[String, Value]] {
	answer = db.run(statement, arrays.of(..values))
	arrays.map(answer.rows, (found : Array[Value]) -> #Map[String, Value] {
		maps.of_array(arrays.zip(answer.columns, found))
	})
}

// The rows of a query, read with a schema: a record takes the columns by their names, a tuple by their positions, and
// any other schema reads the only column.
all = [A](row : data.#Schema[A], statement : String, ..values : Value) <- (db : #Sql) -> Array[A] {
	answer = db.run(statement, arrays.of(..values))
	arrays.map(answer.rows, (found : Array[Value]) -> A { read(row, answer.columns, found) })
}

// The first row of a query, read as by 'all', if there is one.
first = [A](row : data.#Schema[A], statement : String, ..values : Value) -> Option[A] {
	arrays.get(all(row, statement, ..values), 0)
}

// Runs a statement that changes data, such as 'insert', and tells how many rows it changed and the id of the new one.
execute = (statement : String, ..values : Value) <- (db : #Sql) -> (changed = Int, id = Int) {
	answer = db.run(statement, arrays.of(..values))
	(changed = answer.changed, id = answer.id)
}

// Runs several statements, separated by ';', which take no values.
script = (statements : String) <- (db : #Sql) { db.script(statements) }

// Runs 'body' in a transaction: its changes are kept when it returns, and undone when it fails. A transaction inside
// another one is a savepoint of it. 'body' has the database of the transaction, and cannot use the one outside.
transaction = [A, N](body : () <- (..N, #Sql) -> A) <- (db : #Sql) -> A {
	cell(#None(), (read : () -> Option[A], write : (Option[A]) -> (), _ : ((Option[A]) -> Option[A]) -> Option[A]) -> A {
		db.transaction(bound((within : #Sql) { write(#Some(body() <- (within))) }))
		read() |> (#Some(result)) { result } & (#None()) { panic("sql: the function did not return.") }
	})
}

// Runs 'body', stops with what the database raises, and passes every other failure on. It is for a place where the
// database is not expected to fail, such as a handler of a server, in which only that request fails:
//
//     sql.or_panic(() { lend(book, member) })    // raises what 'lend' raises, without 'SqlError'
or_panic = [A, E, N](body : () <- (..N, #Fail[E | SqlError]) -> A) -> A {
	catch(body)
	|> (#Ok(value)) { value }
	 & (#Error(failure)) {
		failure
		|> (broken : SqlError) { panic(show(broken)) }
		 & (other) { raise(other) }
	 }
}

// Brings the database up to date. Each step is a script that changes the tables, and those that have not run on this
// database yet run in order, in one transaction. The database keeps how many have run, so a step is never changed once
// it has: a change is a new step.
migrate = (steps : Array[String]) <- (fail : #Fail[SqlError]) {
	transaction(() {
		done = first(data.int, "pragma user_version") |> (#Some(count)) { count } & (#None()) { 0 }
		total = arrays.length(steps)
		@if(
			done > total,
			fail.raise(#Rejected(message = "The database has had " <> show(done) <> " steps, but the program has " <> show(total) <> ".")),
			arrays.each(arrays.range(done, total), (index : Int) { script(arrays.at(steps, index)) }),
		)
		@if(done < total, script("pragma user_version = " <> show(total)), ())
	})
}

// The value of a column that holds what a schema of this shape writes as this JSON: objects, arrays, and unions as
// JSON text, booleans as 0 and 1, and bytes as they are.
from_json = (value : Json, shape : data.Shape) -> Value {
	value |> (_ : #Null) -> Value { #Null() } & (given) -> Value { stored(given, bare(shape)) }
}

// The JSON that a schema of this shape reads from the value of a column.
to_json = (value : Value, shape : data.Shape) -> Json {
	value |> (_ : #Null) -> Json { #Null() } & (given) -> Json { loaded(given, bare(shape)) }
}

// The shape under what does not change how a value is stored.
bare = (shape : data.Shape) -> data.Shape {
	shape
	|> (data.#Named(_, _, inner)) -> data.Shape { bare(inner) }
	 & (data.#Lazy(make)) -> data.Shape { bare(make()) }
	 & (data.#Nullable(inner)) -> data.Shape { bare(inner) }
	 & (data.#Noted(inner, note)) -> data.Shape { @if(is_binary(note), shape, bare(inner)) }
	 & (_) -> data.Shape { shape }
}

// Whether the note marks a schema of bytes, which a column holds as they are.
is_binary = (note : data.Note) -> Bool { note |> (data.#Format(name)) { name == "byte" } & (_) { #False() } }

stored = (value : Json, shape : data.Shape) -> Value {
	shape
	|> (_ : data.#Anything | data.#Union) -> Value { json.stringify(value) }
	 & (_ : data.#Noted) -> Value { decoded(value) }
	 & (_) -> Value {
		value
		|> (flag : Bool) -> Value { @if(flag, 1, 0) }
		 & (number : Int) -> Value { number }
		 & (number : Float) -> Value { number }
		 & (text : String) -> Value { text }
		 & (_) -> Value { json.stringify(value) }
	 }
}

// The bytes of a text in Base64.
decoded = (value : Json) -> Value {
	value
	|> (text : String) -> Value { encoding.from_base64(text) |> (#Some(found)) { found } & (#None()) { text } }
	 & (_) -> Value { json.stringify(value) }
}

loaded = (value : Int | Float | String | Bytes, shape : data.Shape) -> Json {
	shape
	|> (_ : data.#Boolean) -> Json {
		value |> (number : Int) -> Json { number != 0 } & (other) -> Json { plain(other) }
	}
	 & (_ : data.#Object | data.#Sequence | data.#Dictionary | data.#Tuple | data.#Union | data.#Anything) -> Json {
		value |> (text : String) -> Json { parsed(text) } & (other) -> Json { plain(other) }
	 }
	 // The choice that is stored so, which can be a boolean.
	 & (data.#Choice(values)) -> Json {
		arrays.find(values, (choice : Json) -> Bool { stored(choice, shape) == value })
		|> (#Some(choice)) -> Json { choice }
		 & (#None()) -> Json { plain(value) }
	 }
	 & (_) -> Json { plain(value) }
}

plain = (value : Int | Float | String | Bytes) -> Json {
	value
	|> (data : Bytes) -> Json { encoding.to_base64(data) }
	 & (number : Int) -> Json { number }
	 & (number : Float) -> Json { number }
	 & (text : String) -> Json { text }
}

// Text that is not JSON stays text, and the schema says what is wrong with it.
parsed = (text : String) -> Json {
	catch(() { json.parse(text) }) |> (#Ok(found)) -> Json { found } & (#Error(_)) -> Json { text }
}

// A row as the data that a schema reads.
read = [A](row : data.#Schema[A], columns : Array[String], found : Array[Value]) <- (fail : #Fail[SqlError]) -> A {
	document = bare(row.shape)
		|> (data.#Object(members)) -> Json {
			maps.of_array(arrays.map_indexed(columns, (index : Int, name : String) -> (String, Json) {
				(name, to_json(arrays.at(found, index), member(members, name)))
			}))
		}
		 & (data.#Tuple(items)) -> Json {
			arrays.map_indexed(found, (index : Int, value : Value) -> Json {
				to_json(value, arrays.get(items, index) |> (#Some(item)) { item } & (#None()) { data.#Anything() })
			})
		 }
		 & (other) -> Json { to_json(arrays.at(found, 0), other) }
	data.validate(row, document) |> (#Ok(made)) { made } & (#Error(issues)) { fail.raise(#Mismatch(issues = issues)) }
}

member = (members : Array[(String, data.Shape)], name : String) -> data.Shape {
	arrays.find(members, (entry : (String, data.Shape)) -> Bool { entry.0 == name })
	|> (#Some(entry)) -> data.Shape { entry.1 }
	 & (#None()) -> data.Shape { data.#Anything() }
}

service = (source : Any) -> #Sql {
	#Sql(
		run = (statement : String, values : Array[Value]) <- (fail : #Fail[SqlError]) -> #Answer {
			run_on(
				source,
				statement,
				values,
				() -> Any { #Null() },
				(columns : Array[String], found : Array[Array[Any]], changed : Int, id : Int) -> #Answer {
					#Answer(columns = columns, rows = arrays.map(found, row_of), changed = changed, id = id)
				},
				(kind : Int, message : String) -> #Answer { fail.raise(problem(kind, message)) },
			)
		},
		script = (statements : String) <- (fail : #Fail[SqlError]) {
			script_on(source, statements, (kind : Int, message : String) { fail.raise(problem(kind, message)) })
		},
		transaction = (body : (#Sql) -> ()) <- (fail : #Fail[SqlError]) {
			transact(
				source,
				bound((within : Any) { body(service(within)) }),
				(kind : Int, message : String) { fail.raise(problem(kind, message)) },
			)
		},
	)
}

row_of = (found : Array[Any]) -> Array[Value] { arrays.map(found, value_of) }

value_of = (raw : Any) -> Value {
	raw
	|> (number : Int) -> Value { number }
	 & (number : Float) -> Value { number }
	 & (text : String) -> Value { text }
	 & (data : Bytes) -> Value { data }
	 & (_) -> Value { #Null() }
}

problem = (kind : Int, message : String) -> SqlError {
	kind
	|> (1) -> SqlError { #Busy(message = message) }
	 & (2) -> SqlError { #Violation(message = message) }
	 & (_) -> SqlError { #Rejected(message = message) }
}
