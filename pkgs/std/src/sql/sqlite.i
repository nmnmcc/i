// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// SQLite, the database that comes with the system. A database is a file, or lives in memory for the time of a function,
// which is all that a test needs:
//
//     sqlite.open("library.db", () { sql.all(schemas.string, "select title from book") })
//     sqlite.memory(() { sql.rows("select 1") })
//
// See 'std/sql' for what a function can do with it. SQLite has no decimal numbers: a column of them is
// 'decimaltext collate decimal', which holds the text of each and orders it as the number. Its arithmetic is that of
// 'Float', so compute in the program what must be exact.
//
// A database has one writer at a time: the writers of a program take turns in the order in which they come, so that
// none waits while later ones go first, and readers do not wait. A writer waits for up to five seconds for its turn, or
// for another program, and then fails with '#Busy'. Foreign keys are checked. A transaction is always '#Serializable'.

(
	std/collections/arrays,
	(if) = std/core,
	std/data/decimals,
	(#Null) = std/data/json,
	std/data/strings,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(Result) = std/results,
	(#Sql, SqlError) = std/sql,
)

(
	open,
	memory,
)

--- csharp pure
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.IO;
using System.Linq;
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

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    public delegate int Collation(IntPtr state, int firstLength, IntPtr first, int secondLength, IntPtr second);
    [DllImport("sqlite3")]
    public static extern int sqlite3_create_collation_v2(IntPtr db, byte[] name, int encoding, IntPtr state, Collation compare, IntPtr destroy);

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
    public static extern int sqlite3_stmt_readonly(IntPtr statement);
    [DllImport("sqlite3")]
    public static extern int sqlite3_get_autocommit(IntPtr db);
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

// The collation 'decimal', which orders the texts of decimals as the numbers, and other texts after them.
private static readonly Native.Collation Decimals = (_, firstLength, first, secondLength, second) =>
    Ordered(Marshal.PtrToStringUTF8(first, firstLength), Marshal.PtrToStringUTF8(second, secondLength));

private static int Ordered(string first, string second)
{
    var isFirst = IsNumber(first, out var a);
    var isSecond = IsNumber(second, out var b);
    if (!isFirst || !isSecond) return isFirst ? -1 : isSecond ? 1 : string.CompareOrdinal(first, second);
    if (a.Negative != b.Negative) return a.Negative ? -1 : 1;
    var order = a.Whole.Length != b.Whole.Length ? a.Whole.Length.CompareTo(b.Whole.Length)
        : string.CompareOrdinal(a.Whole, b.Whole) is var whole and not 0 ? whole
        : string.CompareOrdinal(a.Fraction, b.Fraction);
    return a.Negative ? -order : order;
}

// The parts of the text of a decimal: '-', digits, and '.' with digits, without the zeros that change nothing.
private static bool IsNumber(string text, out (bool Negative, string Whole, string Fraction) number)
{
    number = default;
    var start = text.StartsWith('-') ? 1 : 0;
    var point = text.IndexOf('.');
    var whole = text[start..(point < 0 ? text.Length : point)];
    var fraction = point < 0 ? "" : text[(point + 1)..];
    if (whole.Length == 0 || !whole.All(char.IsAsciiDigit)) return false;
    if (point >= 0 && (fraction.Length == 0 || !fraction.All(char.IsAsciiDigit))) return false;
    whole = whole.TrimStart('0');
    fraction = fraction.TrimEnd('0');
    number = (start == 1 && whole.Length + fraction.Length > 0, whole, fraction);
    return true;
}

// How long to wait for another writer to finish, in milliseconds.
private const int Patience = 5000;

private sealed class Connection
{
    // How many statements a connection keeps compiled, those that were used last.
    private const int Kept = 100;

    // The writers of each database file of this program, which take turns in the order in which they come. SQLite has
    // them try again and again, and those that have just come then win over those that have waited longest.
    private static readonly ConcurrentDictionary<string, Permits> Turns = new(StringComparer.Ordinal);

    // Null for a database in memory, which has one connection.
    private readonly Permits turn;

    // Whether this connection has the turn, which it keeps while it can have a change to write.
    private bool writing;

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
        // SQLITE_UTF8. It fails only if memory runs out, which opening would have noticed.
        Native.sqlite3_create_collation_v2(handle, "decimal\0"u8.ToArray(), 1, IntPtr.Zero, Decimals, IntPtr.Zero);
        turn = file == ":memory:" ? null : Turns.GetOrAdd(Path.GetFullPath(file), _ => new Permits(1));
    }

    public void Close()
    {
        foreach (var (_, statement) in recent) Native.sqlite3_finalize(statement);
        known.Clear();
        recent.Clear();
        Native.sqlite3_close_v2(handle);
        // Closing undoes a transaction that was open.
        if (writing) turn.Give();
        writing = false;
    }

    // Waits for the turn to write, before a statement that can write.
    private async ValueTask Take()
    {
        if (turn == null || writing) return;
        using var patience = CancellationTokenSource.CreateLinkedTokenSource(Fiber.Cancellation);
        patience.CancelAfter(Patience);
        try
        {
            await turn.Take(patience.Token);
        }
        catch (OperationCanceledException) when (!Fiber.Cancellation.IsCancellationRequested)
        {
            // Another transaction of this program keeps it, or is waited for by the one that asks.
            throw new Refused(5, "database is locked");
        }
        writing = true;
    }

    // Gives the turn back once no transaction is open, and so nothing is left to write.
    private void Give()
    {
        if (!writing || Native.sqlite3_get_autocommit(handle) == 0) return;
        writing = false;
        turn.Give();
    }

    // Whether a statement can change the database, which 'begin immediate' announces.
    private async ValueTask<bool> Writes(string text)
    {
        var statement = await Retrying(() => Prepare(text));
        try
        {
            return Native.sqlite3_stmt_readonly(statement) == 0;
        }
        finally
        {
            Keep(text, statement);
        }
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
        // What a statement does can depend on those before it, so a script takes the turn to write as a whole.
        await Take();
        try
        {
            await Statements(text);
        }
        finally
        {
            Give();
        }
    }

    // Sets up a connection that was just opened. It takes no turn, so that a reader can get a connection while another
    // one writes.
    public ValueTask SetUp() => Statements("pragma foreign_keys = on; pragma journal_mode = wal");

    private async ValueTask Statements(string text)
    {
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
    public async ValueTask<(string[], ImmutableArray<ImmutableArray<V>>, long, long)> Run<V>(
        string text, ImmutableArray<object> values, object nothing)
    {
        if (!writing && await Writes(text)) await Take();
        try
        {
            return await Retrying(() =>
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
        }
        finally
        {
            Give();
        }
    }

    // Runs one statement with its values, and passes its rows on, some at a time.
    public async ValueTask Stream<V>(
        string text, ImmutableArray<object> values, object nothing, Func<string[], ImmutableArray<ImmutableArray<V>>, ValueTask> action)
    {
        if (!writing && await Writes(text)) await Take();
        try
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
                    await action(columns, [.. part]);
                }
            }
            finally
            {
                Keep(text, statement);
            }
        }
        finally
        {
            Give();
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

public static ValueTask<Result<object, (long, string)>> Connect(string file, [Need] Foreign foreign) => Opened(file);

// A database that is not in a file.
public static ValueTask<Result<object, (long, string)>> ConnectMemory() => Opened(":memory:");

private static ValueTask<Result<object, (long, string)>> Opened(string file) => Attempt<object>(async () =>
{
    var connection = new Connection(file);
    try
    {
        await connection.SetUp();
        return connection;
    }
    catch (Refused)
    {
        connection.Close();
        throw;
    }
});

public static void Disconnect(object connection) => ((Connection)connection).Close();

// The columns, the rows, the number of rows that have changed, and the last identifier. 'A' is a value of i in a cell,
// so a row reaches i without a copy.
public static ValueTask<Result<(string[], ImmutableArray<ImmutableArray<A>>, long, long), (long, string)>> RunOn<A>(
    object connection, string text, ImmutableArray<object> values, object nothing) =>
    Attempt(() => ((Connection)connection).Run<A>(text, values, nothing));

public static ValueTask<Result<ValueTuple, (long, string)>> StreamOn<A>(
    object connection,
    string text,
    ImmutableArray<object> values,
    object nothing,
    Func<string[], ImmutableArray<ImmutableArray<A>>, ValueTask> action) => Attempt<ValueTuple>(async () =>
{
    await ((Connection)connection).Stream(text, values, nothing, action);
    return default;
});

public static ValueTask<Result<ValueTuple, (long, string)>> ScriptOn(object connection, string text) => Attempt<ValueTuple>(async () =>
{
    await ((Connection)connection).Script(text);
    return default;
});

// What an operation makes, or the code and the message with which SQLite refuses it.
private static async ValueTask<Result<T, (long, string)>> Attempt<T>(Func<ValueTask<T>> operation)
{
    try
    {
        return new Ok<T>(await operation());
    }
    catch (Refused e)
    {
        return new Error<(long, string)>((e.Code, e.Message));
    }
}

--- i
// open opens the database in the file at 'path', which is created if it is not there, and calls 'body' with it. At most
// 'connections' statements run at once, and while a transaction writes, others can still read.
open = [A, N](path : String, body : () <- (..N, #Sql) -> A, connections : Int = 8) <- (foreign : #Foreign) -> A {
	open_with(() { connect(path) <- (foreign) }, body, connections)
}

// memory calls 'body' with a new database in memory, which is gone when 'body' returns.
memory = [A, N](body : () <- (..N, #Sql) -> A) -> A { open_with(connect_memory, body, connections = 1) }

// The extended code of SQLite and the message with which it refuses an operation.
Refusal = (Int, String)

// Calls 'body' with a database whose connections 'link' makes.
open_with = [A, N](link : () -> Result[Any, Refusal], body : () <- (..N, #Sql) -> A, connections : Int) -> A {
	driver = sql.#Driver(connect = () { connection(or_raise(link())) }, dialect = dialect)
	sql.open(driver, body, connections = connections)
}

// The connection of 'std/sql' for a handle of the region.
connection = (handle : Any) -> sql.#Connection {
	sql.#Connection(
		run = (statement, values) {
			(columns, rows, changed, id) = or_raise(run_on[sql.Value](handle, statement, values, null_cell))
			// SQLite says 0 where nothing has been inserted.
			sql.#Answer(columns = columns, rows = rows, changed = changed, id = @if(id == 0, #None(), #Some(id)))
		},
		stream = [N](statement : String, values : Array[sql.Value], action : (sql.#Answer) <- (..N) -> ()) {
			or_raise(stream_on(handle, statement, values, null_cell, (columns : Array[String], rows : Array[Array[sql.Value]]) {
				action(sql.#Answer(columns = columns, rows = rows, changed = 0, id = #None()))
			}))
		},
		script = (statements) { or_raise(script_on(handle, statements)) },
		works  = (_) { #True() },
		close  = () { disconnect(handle) },
	)
}

// What an operation has made. It fails with what a refusal means.
or_raise = [A](result : Result[A, Refusal]) <- (_ : #Fail[SqlError]) -> A {
	result |> results.map_error(((code, message)) { failure_of(code, message) }) |> results.or_raise
}

// What a cell holds for NULL.
null_cell : Any = #Null()

// The failure that a refusal of SQLite means.
failure_of = (code : Int, message : String) -> SqlError {
	code % 256
	|> (_ : 5 | 6) { sql.#Busy(message = message) }
	 & (19) { sql.#Violation(message = message, constraint = constraint_of(code)) }
	 & (_) { sql.#Rejected(message = message) }
}

// The type of a column of the kind. SQLite limits the length of no text.
type_name = (kind : sql.Kind, _length : Option[Int]) -> String {
	kind
	|> (_ : "integer" | "boolean") { "integer" }
	 & ("float") { "real" }
	 & ("decimal") { decimal_type }
	 & ("bytes") { "blob" }
	 & (_ : "text" | "json" | "time" | "date" | "uuid") { "text" }
}

// A column of decimals, whose values are texts. 'pragma_table_info' does not say the collation of a column, so the name
// of its type does.
decimal_type = "decimaltext collate decimal"

// Affinity is how SQLite keeps and compares the values of a column.
Affinity = "integer" | "text" | "blob" | "real" | "numeric"

// What SQLite makes of the name of a type: the first of these that the name contains decides.
affinities : Array[(String, Affinity)] = arrays.of(
	("int", "integer"),
	("char", "text"),
	("clob", "text"),
	("text", "text"),
	("blob", "blob"),
	("real", "real"),
	("floa", "real"),
	("doub", "real"),
)

affinity = (declaration : String) -> Affinity {
	name = strings.to_lower(declaration)
	arrays.find(affinities, ((part, _)) { strings.contains(name, part) })
	|> (#Some((_, known))) { known }
	 & (#None()) { @if(name == "", "blob", "numeric") }
}

// The constraint that an extended code of SQLite names.
constraint_of : (Int) -> sql.Constraint =
	  (_ : 1555 | 2067) { "unique" }
	& (787) { "foreign key" }
	& (1299) { "not null" }
	& (275) { "check" }
	& (_) { "other" }

// Defined last, because it uses the functions above. Keys are "autoincrement", without which SQLite gives the number of
// the last removed row again, unlike other databases.
dialect = sql.#Dialect(
	name = "sqlite",
	// A writer takes its place at once, so that two cannot wait for each other.
	begin            = (_) { "begin immediate" },
	commit           = "commit",
	lock             = #None(),
	unlock           = #None(),
	locks_rows       = #False(),
	returning        = #True(),
	no_values        = "default values",
	kind             = type_name,
	key              = "integer primary key autoincrement",
	declares_indexes = #False(),
	options          = "",
	fits = (wanted, actual) {
		(wanted_affinity, actual_affinity) = (affinity(wanted), affinity(actual))
		// Without its collation, a column of decimals would compare them as texts.
		@if(
			wanted == decimal_type,
			strings.to_lower(actual) == "decimaltext",
			wanted_affinity == actual_affinity
				|| actual_affinity == "numeric" && { wanted_affinity == "integer" || wanted_affinity == "real" },
		)
	},
	// Times are compared as texts, so all of them have as many digits.
	time    = "yyyy-MM-ddTHH:mm:ss.fffZ",
	decimal = decimals.to_text,
	text    = sql.quoted,
	bytes   = (digits) { "x'" <> digits <> "'" },
	// SQLite does not say of the key that it is never NULL.
	columns      = "select name, type, \"notnull\" or pk > 0, pk > 0 from pragma_table_info(?)",
	indexes      = "select i.name, i.\"unique\", c.name from pragma_index_list(?) i, pragma_index_info(i.name) c where not i.partial order by i.name, c.seqno",
	foreign_keys = "select \"from\", \"table\", \"to\" from pragma_foreign_key_list(?)",
	alters_keys  = #False(),
	instead      = sql.on_conflict,
	proposed     = (column) { "excluded." <> column },
)
