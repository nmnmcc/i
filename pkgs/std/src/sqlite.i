// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// SQLite, the database that comes with the system. A database is a file, or lives in memory for the time of a function,
// which is all that a test needs:
//
//     sqlite.open("library.db", () { sql.all(schema.string, "select title from book") })
//     sqlite.memory(() { sql.rows("select 1") })
//
// See 'std/sql' for what a function can do with it. A writer waits for up to five seconds until another one has finished,
// and then fails with '#Busy'. Foreign keys are checked. A transaction is always '#Serializable'.

(
	std/arrays,
	(#Null) = std/json,
	(#None, #Some) = std/options,
	(#Answer, #Connection, #Dialect, #Sql, SqlError, Value) = std/sql,
	std/strings,
)

(
	open,
	memory,
)

--- C# pure
using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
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

    // The calls that only look at a value of a row are too short to tell the garbage collector about.
    [DllImport("sqlite3")]
    public static extern int sqlite3_open_v2(byte[] file, out IntPtr db, int flags, IntPtr vfs);
    [DllImport("sqlite3")]
    public static extern int sqlite3_close_v2(IntPtr db);
    [DllImport("sqlite3")]
    public static extern void sqlite3_interrupt(IntPtr db);
    [DllImport("sqlite3")]
    public static extern IntPtr sqlite3_errmsg(IntPtr db);
    [DllImport("sqlite3")]
    public static extern int sqlite3_extended_errcode(IntPtr db);
    [DllImport("sqlite3")]
    public static extern int sqlite3_prepare_v2(IntPtr db, IntPtr text, int length, out IntPtr statement, out IntPtr tail);
    [DllImport("sqlite3")]
    public static extern int sqlite3_step(IntPtr statement);
    [DllImport("sqlite3")]
    public static extern int sqlite3_reset(IntPtr statement);
    [DllImport("sqlite3")]
    public static extern int sqlite3_clear_bindings(IntPtr statement);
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
    [DllImport("sqlite3"), SuppressGCTransition]
    public static extern int sqlite3_column_type(IntPtr statement, int column);
    [DllImport("sqlite3"), SuppressGCTransition]
    public static extern long sqlite3_column_int64(IntPtr statement, int column);
    [DllImport("sqlite3"), SuppressGCTransition]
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

// A refusal of SQLite, before it becomes a failure of i, with its extended code. 1 is a general error.
private sealed class Refused(int code, string message) : Exception(message)
{
    public int Code => code;
    public bool IsBusy => (code & 0xff) is 5 or 6;
}

// How long to wait for another writer to finish, in milliseconds.
private const int Patience = 5000;

private sealed class Connection
{
    // How many statements a connection keeps compiled, those that were used last.
    private const int Kept = 100;

    private readonly IntPtr handle;
    private readonly Dictionary<string, LinkedListNode<(string Text, IntPtr Statement)>> known = new();
    private readonly LinkedList<(string Text, IntPtr Statement)> recent = new();

    public Connection(string file)
    {
        // Read and write, create the file, and take no locks, because one task uses the connection at a time.
        var status = Native.sqlite3_open_v2(Encoding.UTF8.GetBytes(file + "\0"), out handle, 0x2 | 0x4 | 0x8000, IntPtr.Zero);
        if (status != 0)
        {
            var reason = handle == IntPtr.Zero ? "Not enough memory." : Message();
            Native.sqlite3_close_v2(handle);
            throw new Refused(1, $"Cannot open '{file}': {reason}");
        }
    }

    public void Close()
    {
        foreach (var (_, statement) in recent) Native.sqlite3_finalize(statement);
        known.Clear();
        recent.Clear();
        Native.sqlite3_close_v2(handle);
    }

    private string Message() => Marshal.PtrToStringUTF8(Native.sqlite3_errmsg(handle)) ?? "";

    private Refused Refusal()
    {
        // A task that is cancelled interrupts its statement, and fails as a cancelled task does.
        Fiber.Cancellation.ThrowIfCancellationRequested();
        return new Refused(Native.sqlite3_extended_errcode(handle), Message());
    }

    private IntPtr Compile(IntPtr text, out IntPtr tail)
    {
        var status = Native.sqlite3_prepare_v2(handle, text, -1, out var statement, out tail);
        if (status != 0) throw Refusal();
        return statement;
    }

    // The compiled statement of a text, which is that of the last time if it is known.
    private IntPtr Prepare(string text)
    {
        if (known.Remove(text, out var node))
        {
            recent.Remove(node);
            return node.Value.Statement;
        }
        var buffer = Marshal.StringToCoTaskMemUTF8(text);
        try
        {
            var statement = Compile(buffer, out var tail);
            if (statement == IntPtr.Zero) throw new Refused(1, "There is no statement.");
            var second = IntPtr.Zero;
            try
            {
                second = Compile(tail, out _);
                if (second != IntPtr.Zero) throw new Refused(1, "There is more than one statement. 'script' runs several.");
                return statement;
            }
            catch
            {
                Native.sqlite3_finalize(second);
                Native.sqlite3_finalize(statement);
                throw;
            }
        }
        finally
        {
            Marshal.FreeCoTaskMem(buffer);
        }
    }

    // Keeps a statement for the next time. One that was not run to its end lets go of the database here.
    private void Keep(string text, IntPtr statement)
    {
        Native.sqlite3_reset(statement);
        Native.sqlite3_clear_bindings(statement);
        known[text] = recent.AddFirst((text, statement));
        if (recent.Count <= Kept) return;
        var last = recent.Last;
        recent.RemoveLast();
        known.Remove(last.Value.Text);
        Native.sqlite3_finalize(last.Value.Statement);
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
            catch (Refused e) when (e.IsBusy && waited < Patience)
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
        // A statement that is known is the only one of its script.
        if (known.ContainsKey(text))
        {
            await Run<object>(text, [], null);
            return;
        }
        var buffer = Marshal.StringToCoTaskMemUTF8(text);
        try
        {
            var next = buffer;
            while (true)
            {
                var statement = await Retrying(() =>
                {
                    var prepared = Compile(next, out var rest);
                    if (prepared == IntPtr.Zero) return prepared;
                    var status = Native.sqlite3_step(prepared);
                    while (status == 100) status = Native.sqlite3_step(prepared);
                    if (status != 101)
                    {
                        var refusal = Refusal();
                        Native.sqlite3_finalize(prepared);
                        throw refusal;
                    }
                    var isAlone = next == buffer && string.IsNullOrWhiteSpace(Marshal.PtrToStringUTF8(rest));
                    next = rest;
                    if (isAlone) Keep(text, prepared);
                    else Native.sqlite3_finalize(prepared);
                    return prepared;
                });
                if (statement == IntPtr.Zero) return;
            }
        }
        finally
        {
            Marshal.FreeCoTaskMem(buffer);
        }
    }

    // Runs one statement with its values.
    public ValueTask<(string[], ImmutableArray<ImmutableArray<V>>, long, long)> Run<V>(
        string text, ImmutableArray<object> values, object nothing) => Retrying(() =>
    {
        using var interrupt = Fiber.Cancellation.UnsafeRegister(_ => Native.sqlite3_interrupt(handle), null);
        var statement = Prepare(text);
        try
        {
            Bind(statement, values);
            var before = Native.sqlite3_total_changes(handle);
            var found = new List<ImmutableArray<V>>();
            var more = Step(statement);
            var columns = Columns(statement);
            for (; more; more = Step(statement)) found.Add(Row<V>(statement, columns.Length, nothing));
            var changed = Native.sqlite3_total_changes(handle) == before ? 0 : Native.sqlite3_changes(handle);
            return (columns, found.ToImmutableArray(), (long)changed, Native.sqlite3_last_insert_rowid(handle));
        }
        finally
        {
            Keep(text, statement);
        }
    });

    // Runs one statement with its values, and passes its rows on, some at a time.
    public async ValueTask Stream<V>(
        string text, ImmutableArray<object> values, object nothing, Func<string[], ImmutableArray<ImmutableArray<V>>, ValueTask> take)
    {
        using var interrupt = Fiber.Cancellation.UnsafeRegister(_ => Native.sqlite3_interrupt(handle), null);
        var statement = Prepare(text);
        try
        {
            Bind(statement, values);
            var more = await Retrying(() => Step(statement));
            var columns = Columns(statement);
            while (more)
            {
                var part = new List<ImmutableArray<V>>();
                for (; more && part.Count < 256; more = Step(statement)) part.Add(Row<V>(statement, columns.Length, nothing));
                await take(columns, [.. part]);
            }
        }
        finally
        {
            Keep(text, statement);
        }
    }

    // Whether there is another row.
    private bool Step(IntPtr statement) => Native.sqlite3_step(statement) switch
    {
        100 => true,
        101 => false,
        var status => throw Refusal(),
    };

    // The columns are known once the statement runs, because a table can have changed since it was compiled.
    private static string[] Columns(IntPtr statement)
    {
        var columns = new string[Native.sqlite3_column_count(statement)];
        for (var c = 0; c < columns.Length; c++)
            columns[c] = Marshal.PtrToStringUTF8(Native.sqlite3_column_name(statement, c)) ?? "";
        return columns;
    }

    private static ImmutableArray<V> Row<V>(IntPtr statement, int width, object nothing)
    {
        var row = new object[width];
        for (var c = 0; c < row.Length; c++) row[c] = Column(statement, c, nothing);
        // One cast for the row costs less than one for each cell.
        return ImmutableCollectionsMarshal.AsImmutableArray((V[])(object)row);
    }

    private void Bind(IntPtr statement, ImmutableArray<object> values)
    {
        var wanted = Native.sqlite3_bind_parameter_count(statement);
        if (wanted != values.Length)
            throw new Refused(1, $"The statement's parameter count is {wanted}, but the value count is {values.Length}.");
        for (var i = 0; i < values.Length; i++)
        {
            var status = Bind(statement, i + 1, values[i]);
            if (status != 0) throw Refusal();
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

public static ValueTask<R> Connect<R>(
    string file, Func<object, ValueTask<R>> done, Func<long, string, ValueTask<R>> failed, [Need] Foreign foreign) =>
    Opened(file, done, failed);

// A database that is not in a file.
public static ValueTask<R> ConnectMemory<R>(
    Func<object, ValueTask<R>> done, Func<long, string, ValueTask<R>> failed) =>
    Opened(":memory:", done, failed);

private static async ValueTask<R> Opened<R>(
    string file, Func<object, ValueTask<R>> done, Func<long, string, ValueTask<R>> failed)
{
    Connection connection = null;
    Refused refused = null;
    try
    {
        connection = new Connection(file);
        await connection.Script("pragma foreign_keys = on; pragma journal_mode = wal");
    }
    catch (Refused e)
    {
        connection?.Close();
        refused = e;
    }
    return refused == null ? await done(connection) : await failed(refused.Code, refused.Message);
}

public static void Disconnect(object connection) => ((Connection)connection).Close();

// 'V' is a value of i in a cell, so a row reaches i without a copy.
public static async ValueTask<R> RunOn<V, R>(
    object connection,
    string text,
    ImmutableArray<object> values,
    object nothing,
    Func<string[], ImmutableArray<ImmutableArray<V>>, long, long, ValueTask<R>> done,
    Func<long, string, ValueTask<R>> failed)
{
    (string[] Columns, ImmutableArray<ImmutableArray<V>> Rows, long Changed, long Id) answer;
    try
    {
        answer = await ((Connection)connection).Run<V>(text, values, nothing);
    }
    catch (Refused e)
    {
        return await failed(e.Code, e.Message);
    }
    return await done(answer.Columns, answer.Rows, answer.Changed, answer.Id);
}

public static async ValueTask StreamOn<V>(
    object connection,
    string text,
    ImmutableArray<object> values,
    object nothing,
    Func<string[], ImmutableArray<ImmutableArray<V>>, ValueTask> take,
    Func<long, string, ValueTask> failed)
{
    try
    {
        await ((Connection)connection).Stream(text, values, nothing, take);
    }
    catch (Refused e)
    {
        await failed(e.Code, e.Message);
    }
}

public static async ValueTask ScriptOn(object connection, string text, Func<long, string, ValueTask> failed)
{
    try
    {
        await ((Connection)connection).Script(text);
    }
    catch (Refused e)
    {
        await failed(e.Code, e.Message);
    }
}

--- i
// Opens the database in a file, which is created if it is not there, and calls 'body' with it. At most 'connections'
// statements run at once; while a transaction writes, others can still read.
open = [A, N](path : String, body : () <- (..N, #Sql) -> A, connections : Int = 8) <- (foreign : #Foreign) -> A {
	during((done : Connected, failed : Refused) { connect(path, done, failed) <- (foreign) }, connections, body)
}

// Calls 'body' with a new database in memory, which is gone when 'body' returns.
memory = [A, N](body : () <- (..N, #Sql) -> A) -> A { during(connect_memory, 1, body) }

Connected = (Any) -> #Connection
Refused = (Int, String) -> #Connection

during = [A, N](link : (Connected, Refused) -> #Connection, connections : Int, body : () <- (..N, #Sql) -> A) -> A {
	driver = sql.#Driver(
		connect = () <- (fail : #Fail[SqlError]) -> #Connection {
			link(connected, (code : Int, message : String) -> #Connection { fail.raise(problem(code, message)) })
		},
		dialect = dialect,
	)
	sql.open(driver, body, connections)
}

connected = (handle : Any) -> #Connection {
	#Connection(
		run = (statement : String, values : Array[Value]) <- (fail : #Fail[SqlError]) -> #Answer {
			run_on(
				handle,
				statement,
				values,
				nothing,
				(columns : Array[String], found : Array[Array[Value]], changed : Int, id : Int) -> #Answer {
					#Answer(columns = columns, rows = found, changed = changed, id = id)
				},
				(code : Int, message : String) -> #Answer { fail.raise(problem(code, message)) },
			)
		},
		stream = [N](
			statement : String,
			values    : Array[Value],
			take      : (#Answer) <- (..N) -> (),
		) <- (fail : #Fail[SqlError]) {
			stream_on(
				handle,
				statement,
				values,
				nothing,
				(columns : Array[String], found : Array[Array[Value]]) {
					take(#Answer(columns = columns, rows = found, changed = 0, id = 0))
				},
				(code : Int, message : String) { fail.raise(problem(code, message)) },
			)
		},
		script = (statements : String) <- (fail : #Fail[SqlError]) {
			script_on(handle, statements, (code : Int, message : String) { fail.raise(problem(code, message)) })
		},
		works = (_ : Int) { #True() },
		close = () { disconnect(handle) },
	)
}

nothing : Any = #Null()

problem = (code : Int, message : String) -> SqlError {
	code % 256
	|> (_ : 5 | 6) -> SqlError { sql.#Busy(message = message) }
	 & (19) -> SqlError { sql.#Violation(message = message, constraint = constraint_of(code)) }
	 & (_) -> SqlError { sql.#Rejected(message = message) }
}

kind_of = (kind : sql.Kind, _ : Int) -> String {
	kind
	|> (_ : "integer" | "boolean") { "integer" }
	 & ("float") { "real" }
	 & ("bytes") { "blob" }
	 & (_) { "text" }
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
	 & (#None()) { name |> ("") { "blob" } & (_) { "numeric" } }
}

// The extended codes of SQLite.
constraint_of = (code : Int) -> sql.Constraint {
	code |> (_ : 1555 | 2067) { "unique" } & (787) { "foreign key" } & (1299) { "not null" } & (275) { "check" } & (_) { "other" }
}

// Defined last, because it uses the functions above.
dialect = #Dialect(
	name = "sqlite",
	// A writer takes its place at once, so that two cannot wait for each other.
	begin            = (_ : sql.Isolation) { "begin immediate" },
	commit           = "commit",
	lock             = "",
	unlock           = "",
	locks_rows       = #False(),
	returning        = #True(),
	no_values        = "default values",
	kind             = kind_of,
	key              = "integer primary key",
	declares_indexes = #False(),
	options          = "",
	fits = (wanted : String, actual : String) -> Bool {
		(left, right) = (affinity(wanted), affinity(actual))
		left == right || right == "numeric" && { left == "integer" || left == "real" }
	},
	// Times are compared as texts, so all of them have as many digits.
	time  = "yyyy-MM-ddTHH:mm:ss.fffZ",
	text  = sql.quoted,
	bytes = (digits : String) -> String { "x'" <> digits <> "'" },
	// SQLite does not say of the key that it is never NULL.
	columns  = "select name, type, \"notnull\" or pk > 0, pk = 1 from pragma_table_info(?)",
	instead  = sql.on_conflict,
	proposed = (column : String) -> String { "excluded." <> column },
)
