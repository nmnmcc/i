// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The driver of PostgreSQL, for 'std/sql' and 'std/sql/orm':
//
//     postgresql.open("postgresql://ada:secret@localhost/library", () { sql.all(schemas.string, "select title from book") })
//
// A statement has its parameters as '?', and an operator that contains a question mark is written with two, as in
// "tags ?? 'new'". PostgreSQL decides from the statement what type a parameter has, as it does for a literal in quotes.
//
// When a statement fails in a transaction, PostgreSQL refuses the ones that follow, and a function that returns
// nevertheless fails instead of losing its changes unnoticed. To go on after a failure, such as that of a name that is
// taken, make what can fail a transaction of its own, which is a savepoint of the outer one.

(
	std/data/decimals,
	std/sql,
)

(
	open,
)

--- csharp pure
using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Data;
using System.Globalization;
using System.IO;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;
using Npgsql;
using NpgsqlTypes;

// A refusal, before it becomes a failure of i, with the SQLSTATE of PostgreSQL. "08000" is a lost connection.
private sealed class Refused(string state, string message) : Exception(message)
{
    public string State => state;

    public static Refused Of(Exception problem) => problem switch
    {
        Refused known => known,
        PostgresException e => new Refused(e.SqlState, string.IsNullOrEmpty(e.Hint) ? e.MessageText : $"{e.MessageText} ({e.Hint})"),
        _ => new Refused("08000", problem.InnerException is { } inner ? $"{problem.Message} {inner.Message}" : problem.Message),
    };

    public static bool Covers(Exception problem) =>
        problem is Refused or NpgsqlException or IOException or SocketException or TimeoutException;
}

// A statement as PostgreSQL has it, with '$1' for the first '?', and how many of these it has.
private sealed record Statement(string Text, int Count)
{
    public static Statement Of(string text)
    {
        var result = new StringBuilder(text.Length + 8);
        var count = 0;
        var (isEmpty, hasEnded) = (true, false);
        for (var i = 0; i < text.Length;)
        {
            var start = i;
            var isBlank = true;
            switch (text[i])
            {
                case '-' when Next(text, i) == '-':
                    i = After(text, "\n", i);
                    break;
                case '/' when Next(text, i) == '*':
                    i = AfterComment(text, i);
                    break;
                case ';':
                    hasEnded = true;
                    i++;
                    break;
                case var c when char.IsWhiteSpace(c):
                    i++;
                    break;
                case '\'':
                    // In a text that starts with E, a backslash makes the next character a part of it.
                    isBlank = false;
                    var escapes = i > 0 && text[i - 1] is 'e' or 'E' && (i == 1 || !IsOfName(text[i - 2]));
                    i = AfterQuoted(text, i, escapes);
                    break;
                case '"':
                    isBlank = false;
                    i = AfterQuoted(text, i, false);
                    break;
                case '$' when i == 0 || !IsOfName(text[i - 1]):
                    isBlank = false;
                    i = AfterDollars(text, i);
                    break;
                case '?' when Next(text, i) == '?':
                    isBlank = false;
                    start++;
                    i += 2;
                    break;
                case '?':
                    isBlank = false;
                    result.Append('$').Append(++count);
                    start = ++i;
                    break;
                default:
                    isBlank = false;
                    i++;
                    break;
            }
            if (hasEnded && !isBlank)
                throw new Refused("42601", "There is more than one statement. 'script' runs several.");
            isEmpty &= isBlank;
            result.Append(text, start, i - start);
        }
        if (isEmpty) throw new Refused("42601", "There is no statement.");
        return new Statement(result.ToString(), count);
    }

    private static char Next(string text, int i) => i + 1 < text.Length ? text[i + 1] : '\0';

    private static bool IsOfName(char c) => char.IsLetterOrDigit(c) || c is '_' or '$';

    // The place after the next occurrence of a text.
    private static int After(string text, string end, int from) =>
        text.IndexOf(end, from, StringComparison.Ordinal) is var found && found < 0 ? text.Length : found + end.Length;

    private static int AfterQuoted(string text, int i, bool escapes)
    {
        var quote = text[i++];
        for (; i < text.Length; i++)
        {
            if (escapes && text[i] == '\\') i++;
            else if (text[i] == quote)
            {
                if (Next(text, i) != quote) return i + 1;
                i++;
            }
        }
        return text.Length;
    }

    // Comments of PostgreSQL can contain others.
    private static int AfterComment(string text, int i)
    {
        var depth = 0;
        for (; i < text.Length; i++)
        {
            if (text[i] == '/' && Next(text, i) == '*') (depth, i) = (depth + 1, i + 1);
            else if (text[i] == '*' && Next(text, i) == '/')
            {
                (depth, i) = (depth - 1, i + 1);
                if (depth == 0) return i + 1;
            }
        }
        return text.Length;
    }

    // '$$' or '$name$' starts a text that the same mark ends.
    private static int AfterDollars(string text, int i)
    {
        var end = i + 1;
        while (end < text.Length && text[end] != '$' && IsOfName(text[end])) end++;
        if (end >= text.Length || text[end] != '$' || char.IsDigit(text[i + 1])) return i + 1;
        var mark = text.Substring(i, end - i + 1);
        return After(text, mark, end + 1);
    }
}

private sealed class Connection(NpgsqlConnection link)
{
    // The statements that this connection has seen.
    private readonly Dictionary<string, Statement> known = new();

    public ValueTask Close() => link.DisposeAsync();

    private NpgsqlCommand Command(string text, ImmutableArray<object> values)
    {
        if (link.State != ConnectionState.Open) throw new Refused("08003", "The connection was lost.");
        if (!known.TryGetValue(text, out var statement))
        {
            if (known.Count == 1000) known.Clear();
            known[text] = statement = Statement.Of(text);
        }
        if (statement.Count != values.Length)
            throw new Refused("42601", $"The statement's parameter count is {statement.Count}, but the value count is {values.Length}.");
        // PostgreSQL writes every result as a text, because the driver would not know the types of an extension.
        var command = new NpgsqlCommand(statement.Text, link) { AllResultTypesAreUnknown = true };
        foreach (var value in values) command.Parameters.Add(Parameter(value));
        return command;
    }

    private static NpgsqlParameter Parameter(object value) => value switch
    {
        long number => Text(number.ToString(CultureInfo.InvariantCulture)),
        double number => Text(number.ToString("R", CultureInfo.InvariantCulture)),
        string text => Text(text),
        Bytes data => new NpgsqlParameter<ReadOnlyMemory<byte>> { TypedValue = data.Memory, NpgsqlDbType = NpgsqlDbType.Bytea },
        _ => new NpgsqlParameter { Value = DBNull.Value, NpgsqlDbType = NpgsqlDbType.Unknown },
    };

    private static NpgsqlParameter Text(string value) =>
        new NpgsqlParameter<string> { TypedValue = value, NpgsqlDbType = NpgsqlDbType.Unknown };

    // Runs a statement. One that is prepared fails when a column that it reads has got another type since, or when the
    // server has forgotten it, and then succeeds as a new command, unless it has ended a transaction.
    private async ValueTask<(NpgsqlCommand Command, NpgsqlDataReader Reader)> Start(
        string text, ImmutableArray<object> values, CancellationToken stop)
    {
        var command = Command(text, values);
        try
        {
            return (command, await command.ExecuteReaderAsync(stop));
        }
        catch (PostgresException e) when (e.SqlState == "26000" || e.SqlState == "0A000" && e.Routine == "RevalidateCachedQuery")
        {
            link.UnprepareAll();
            command = Command(text, values);
            try
            {
                return (command, await command.ExecuteReaderAsync(stop));
            }
            catch (PostgresException again) when (again.SqlState == "25P02")
            {
                throw e;
            }
        }
    }

    public async ValueTask<(string[], ImmutableArray<ImmutableArray<V>>, long)> Run<V>(
        string text, ImmutableArray<object> values, object nothing)
    {
        var stop = Fiber.Cancellation;
        await using var reader = (await Start(text, values, stop)).Reader;
        var (columns, types) = Columns(reader);
        var found = new List<ImmutableArray<V>>();
        while (await reader.ReadAsync(stop)) found.Add(Row<V>(reader, types, nothing));
        // What a statement refuses at its end is known only then.
        while (await reader.NextResultAsync(stop)) { }
        return (columns, [.. found], Math.Max(0, reader.RecordsAffected));
    }

    public async ValueTask Stream<V>(
        string text, ImmutableArray<object> values, object nothing, Func<string[], ImmutableArray<ImmutableArray<V>>, ValueTask> action)
    {
        var stop = Fiber.Cancellation;
        var (command, started) = await Start(text, values, stop);
        await using var reader = started;
        var (columns, types) = Columns(reader);
        var part = new List<ImmutableArray<V>>();
        try
        {
            while (await reader.ReadAsync(stop))
            {
                part.Add(Row<V>(reader, types, nothing));
                if (part.Count < 256) continue;
                await action(columns, [.. part]);
                part.Clear();
            }
            if (part.Count > 0) await action(columns, [.. part]);
            while (await reader.NextResultAsync(stop)) { }
        }
        finally
        {
            // Closing the reader reads the rows that are left. The server need not send them to a task that is
            // cancelled. Another task may go on with its transaction, which this would end.
            if (stop.IsCancellationRequested) command.Cancel();
        }
    }

    public async ValueTask Script(string text)
    {
        if (link.State != ConnectionState.Open) throw new Refused("08003", "The connection was lost.");
        if (string.IsNullOrWhiteSpace(text)) return;
        await using var command = new NpgsqlCommand(text, link);
        await command.ExecuteNonQueryAsync(Fiber.Cancellation);
    }

    // Whether the server still answers. A connection that was used a moment ago is not asked.
    public async ValueTask<bool> Works(long idle)
    {
        if (link.State != ConnectionState.Open) return false;
        if (idle < 30_000) return true;
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(Fiber.Cancellation);
        limit.CancelAfter(TimeSpan.FromSeconds(5));
        try
        {
            await using var command = new NpgsqlCommand("select 1", link);
            await command.ExecuteNonQueryAsync(limit.Token);
            return true;
        }
        catch (Exception e) when (Refused.Covers(e) || e is OperationCanceledException)
        {
            Fiber.Cancellation.ThrowIfCancellationRequested();
            return false;
        }
    }

    private static (string[], uint[]) Columns(NpgsqlDataReader reader)
    {
        var columns = new string[reader.FieldCount];
        var types = new uint[columns.Length];
        for (var c = 0; c < columns.Length; c++) (columns[c], types[c]) = (reader.GetName(c), reader.GetDataTypeOID(c));
        return (columns, types);
    }

    private static ImmutableArray<V> Row<V>(NpgsqlDataReader reader, uint[] types, object nothing)
    {
        var row = new object[types.Length];
        for (var c = 0; c < row.Length; c++) row[c] = reader.IsDBNull(c) ? nothing : Value(reader.GetString(c), types[c]);
        // One cast for the row costs less than one for each cell.
        return ImmutableCollectionsMarshal.AsImmutableArray((V[])(object)row);
    }

    // The numbers are those of the types in 'pg_type', which never change.
    private static object Value(string text, uint type) => type switch
    {
        16 => text == "t" ? 1L : 0L,
        20 or 21 or 23 or 26 => long.Parse(text, CultureInfo.InvariantCulture),
        700 or 701 => double.Parse(text, CultureInfo.InvariantCulture),
        17 => Bytes.Own(text.StartsWith("\\x", StringComparison.Ordinal) ? Convert.FromHexString(text.AsSpan(2)) : Unescaped(text)),
        1114 => Time(text, text.Length),
        1184 when text.EndsWith("+00", StringComparison.Ordinal) => Time(text, text.Length - 3),
        _ => text,
    };

    // Bytes in the format 'escape', which a server can be set to: a backslash is '\\', and another byte can be '\ooo'.
    private static byte[] Unescaped(string text)
    {
        var result = new List<byte>(text.Length);
        for (var i = 0; i < text.Length; i++)
        {
            if (text[i] != '\\') result.Add((byte)text[i]);
            else if (text[i + 1] == '\\') result.Add((byte)text[++i]);
            else
            {
                result.Add(Convert.ToByte(text.Substring(i + 1, 3), 8));
                i += 3;
            }
        }
        return result.ToArray();
    }

    // "2026-12-24 18:30:00.5" as ISO 8601. "infinity" and the years before Christ stay as they are.
    private static string Time(string text, int length) =>
        text.IndexOf(' ') is var space && space < 0 || text.EndsWith("BC", StringComparison.Ordinal)
            ? text
            : string.Concat(text.AsSpan(0, space), "T", text.AsSpan(space + 1, length - space - 1), "Z");
}

// The settings of a URL, as 'libpq' names them.
private static string Settings(string url, bool prepares)
{
    const string form = "The database is named by a URL such as postgresql://user:password@host:5432/database.";
    if (!Uri.TryCreate(url, UriKind.Absolute, out var parts) || parts.Scheme is not ("postgresql" or "postgres"))
        throw new Refused("08001", form);
    var user = parts.UserInfo.Split(':', 2);
    var settings = new NpgsqlConnectionStringBuilder
    {
        Host = parts.Host is "" ? "localhost" : Uri.UnescapeDataString(parts.Host.Trim('[', ']')),
        Port = parts.IsDefaultPort || parts.Port < 0 ? 5432 : parts.Port,
        // 'std/concurrency/pools' keeps the connections, and a task that has waited for long enough is cancelled.
        Pooling = false,
        CommandTimeout = 0,
        Timezone = "UTC",
        Options = "-c datestyle=ISO -c intervalstyle=iso_8601",
        ServerCompatibilityMode = ServerCompatibilityMode.NoTypeLoading,
        MaxAutoPrepare = prepares ? 100 : 0,
        AutoPrepareMinUsages = 2,
    };
    if (user[0] != "") settings.Username = Uri.UnescapeDataString(user[0]);
    if (user.Length > 1) settings.Password = Uri.UnescapeDataString(user[1]);
    if (parts.AbsolutePath.Length > 1) settings.Database = Uri.UnescapeDataString(parts.AbsolutePath.Substring(1));
    foreach (var item in parts.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
    {
        var pair = item.Split('=', 2);
        var (name, value) = (Uri.UnescapeDataString(pair[0]), pair.Length > 1 ? Uri.UnescapeDataString(pair[1]) : "");
        try
        {
            switch (name)
            {
                case "host": settings.Host = value; break;
                case "port": settings.Port = int.Parse(value, CultureInfo.InvariantCulture); break;
                case "user": settings.Username = value; break;
                case "password": settings.Password = value; break;
                case "dbname": settings.Database = value; break;
                case "application_name": settings.ApplicationName = value; break;
                case "connect_timeout": settings.Timeout = int.Parse(value, CultureInfo.InvariantCulture); break;
                case "options": settings.Options += " " + value; break;
                case "sslmode": settings.SslMode = Enum.Parse<SslMode>(value.Replace("-", ""), ignoreCase: true); break;
                case "sslnegotiation": settings.SslNegotiation = Enum.Parse<SslNegotiation>(value, ignoreCase: true); break;
                case "sslrootcert": settings.RootCertificate = value; break;
                case "sslcert": settings.SslCertificate = value; break;
                case "sslkey": settings.SslKey = value; break;
                case "sslpassword": settings.SslPassword = value; break;
                case "channel_binding": settings.ChannelBinding = Enum.Parse<ChannelBinding>(value, ignoreCase: true); break;
                default: throw new Refused("08001", $"The URL has the parameter '{name}', which the driver does not know.");
            }
        }
        catch (Exception e) when (e is FormatException or ArgumentException or OverflowException)
        {
            throw new Refused("08001", $"The URL has the parameter '{name}' with a value that it cannot have.");
        }
    }
    return settings.ConnectionString;
}

// The connection, or why there is none.
public static async ValueTask<Result<object, string>> Connect(string url, bool prepares, [Need] Network network)
{
    NpgsqlConnection link = null;
    try
    {
        // The source is that of one connection, so nothing is left of it when the connection is closed.
        var source = new NpgsqlSlimDataSourceBuilder(Settings(url, prepares)).EnableTransportSecurity().Build();
        link = source.CreateConnection();
        await link.OpenAsync(Fiber.Cancellation);
        return new Ok<object>(new Connection(link));
    }
    catch (Exception e) when (Refused.Covers(e))
    {
        if (link != null) await link.DisposeAsync();
        return new Error<string>(Refused.Of(e).Message);
    }
}

public static ValueTask Disconnect(object connection) => ((Connection)connection).Close();

public static ValueTask<bool> Works(object connection, long idle) => ((Connection)connection).Works(idle);

// The columns, the rows, and the number of rows that have changed. 'V' is a value of i in a cell,
// so a row reaches i without a copy.
public static ValueTask<Result<(string[], ImmutableArray<ImmutableArray<V>>, long), (string, string)>> RunOn<V>(
    object connection, string text, ImmutableArray<object> values, object nothing) =>
    Attempt(connection, link => link.Run<V>(text, values, nothing));

public static ValueTask<Result<ValueTuple, (string, string)>> StreamOn<V>(
    object connection,
    string text,
    ImmutableArray<object> values,
    object nothing,
    Func<string[], ImmutableArray<ImmutableArray<V>>, ValueTask> action) => Attempt<ValueTuple>(connection, async link =>
{
    await link.Stream(text, values, nothing, action);
    return default;
});

public static ValueTask<Result<ValueTuple, (string, string)>> ScriptOn(object connection, string text) => Attempt<ValueTuple>(connection, async link =>
{
    await link.Script(text);
    return default;
});

// What an operation makes, or the state and the message with which PostgreSQL refuses it.
private static async ValueTask<Result<T, (string, string)>> Attempt<T>(object connection, Func<Connection, ValueTask<T>> operation)
{
    var link = (Connection)connection;
    try
    {
        return new Ok<T>(await operation(link));
    }
    catch (Exception e) when (Refused.Covers(e))
    {
        var refused = Refused.Of(e);
        return new Error<(string, string)>((refused.State, refused.Message));
    }
}

--- i
// Calls 'body' with the database of a URL, "postgresql://user:password@host:port/database", which can end with the
// parameters of 'libpq' for encryption and other settings, such as "?sslmode=verify-full". At most 'connections'
// statements run at once.
//
// Each connection prepares the statements that it runs often, which saves the server from reading them again. A program
// that reaches PostgreSQL through something that gives each transaction another connection sets 'prepared' to '#False()'.
open = [A, N](
	url         : String,
	body        : () <- (..N, #Sql) -> A,
	connections : Int = 8,
	prepared    : Bool = #True(),
) <- (network : #Network) -> A {
	driver = sql.#Driver(
		connect = () -> sql.#Connection {
			link = connect(url, prepared) <- (network)
			link
			|> results.map_error((message : String) -> SqlError { sql.#Unreachable(message = message) })
			|> results.or_raise()
			|> connected()
		},
		dialect = dialect,
	)
	sql.open(driver, body, connections)
}

connected = (handle : Any) -> sql.#Connection {
	sql.#Connection(
		run = (statement : String, values : Array[sql.Value]) -> sql.#Answer {
			(columns, rows, changed) = answer(run_on[sql.Value](handle, statement, values, nothing))
			sql.#Answer(columns = columns, rows = rows, changed = changed, id = #None())
		},
		stream = [N](statement : String, values : Array[sql.Value], action : (sql.#Answer) <- (..N) -> ()) {
			answer(stream_on(handle, statement, values, nothing, (columns : Array[String], rows : Array[Array[sql.Value]]) {
				action(sql.#Answer(columns = columns, rows = rows, changed = 0, id = #None()))
			}))
		},
		script = (statements : String) { answer(script_on(handle, statements)) },
		works  = (idle : Int) { works(handle, idle) },
		close  = () { disconnect(handle) },
	)
}

// What an operation has made. It fails with what a refusal means.
answer = [A](result : Result[A, (String, String)]) <- (_ : #Fail[SqlError]) -> A {
	result
	|> results.map_error(((state : String, message : String)) -> SqlError { problem(state, message) })
	|> results.or_raise()
}

nothing : Any = json.#Null()

// See appendix A of the documentation of PostgreSQL. The first two characters of a SQLSTATE are its class.
problem = (state : String, message : String) -> SqlError {
	violation = (constraint : sql.Constraint) -> SqlError { sql.#Violation(message = message, constraint = constraint) }
	state
	|> ("23505") -> SqlError { violation("unique") }
	 & (_ : "23503" | "23001") -> SqlError { violation("foreign key") }
	 & ("23502") -> SqlError { violation("not null") }
	 & ("23514") -> SqlError { violation("check") }
	 & (_ : "40001" | "40P01" | "55P03" | "57014") -> SqlError { sql.#Busy(message = message) }
	 & (_) -> SqlError {
		strings.slice(state, 0, 2)
		|> ("23") -> SqlError { violation("other") }
		 & (_ : "08" | "53" | "57") -> SqlError { sql.#Unreachable(message = message) }
		 & (_) -> SqlError { sql.#Rejected(message = message) }
	 }
}

type_of = (kind : sql.Kind, longest : Int) -> String {
	kind
	|> ("integer") { "bigint" }
	 & ("boolean") { "boolean" }
	 & ("float") { "double precision" }
	 & ("decimal") { "numeric" }
	 & ("text") { @if(longest == 0, "text", "varchar(" <> show(longest) <> ")") }
	 & ("bytes") { "bytea" }
	 & ("json") { "jsonb" }
	 & ("time") { "timestamp with time zone" }
	 & ("date") { "date" }
	 & ("uuid") { "uuid" }
}

// The types that hold the same values for a program. A type that is in none of them, such as an enumeration, is read and
// written as a text.
families = arrays.of(
	arrays.of("bigint", "integer", "smallint"),
	arrays.of("boolean"),
	arrays.of("double precision", "real"),
	arrays.of("numeric", "decimal"),
	arrays.of("bytea"),
	arrays.of("jsonb", "json"),
	arrays.of("timestamp with time zone", "timestamp without time zone"),
	arrays.of("date"),
	arrays.of("uuid"),
)

family = (type : String) -> Int {
	name = strings.trim(regex.replace(type, "\\([^)]*\\)", ""))
	arrays.find_index(families, (members : Array[String]) -> Bool { arrays.contains(members, name) })
	|> options.default_value(-1)
}

dialect = sql.#Dialect(
	name = "postgresql",
	begin = (isolation : sql.Isolation) -> String {
		isolation
		|> (_ : sql.#Usual) { "begin" }
		 & (_ : sql.#Snapshot) { "begin isolation level repeatable read" }
		 & (_ : sql.#Serializable) { "begin isolation level serializable" }
	},
	// After a statement that failed, 'commit' alone would undo the transaction and succeed.
	commit = "select 1; commit",
	// The number stands for the migrations of i.
	lock             = "select pg_advisory_xact_lock(7596549421863)",
	unlock           = "",
	locks_rows       = #True(),
	returning        = #True(),
	no_values        = "default values",
	kind             = type_of,
	key              = "bigint generated by default as identity primary key",
	declares_indexes = #False(),
	options          = "",
	fits             = (wanted : String, actual : String) -> Bool { family(wanted) == family(actual) },
	text             = sql.quoted,
	bytes            = (digits : String) -> String { "'\\x" <> digits <> "'::bytea" },
	time             = "yyyy-MM-ddTHH:mm:ss.fffZ",
	decimal          = (number) { decimals.to_text(number) },
	columns = strings.join(
		arrays.of(
			"select a.attname::text, format_type(a.atttypid, a.atttypmod), a.attnotnull, exists (",
			"select from pg_index i where i.indrelid = a.attrelid and i.indisprimary and i.indkey::text = a.attnum::text)",
			"from pg_attribute a",
			"where a.attrelid = to_regclass(quote_ident(?)) and a.attnum > 0 and not a.attisdropped order by a.attnum",
		),
		" ",
	),
	// Indexes on expressions and partial indexes do not show what is asked for.
	indexes = strings.join(
		arrays.of(
			"select c.relname::text, i.indisunique::int, a.attname::text from pg_index i",
			"join pg_class c on c.oid = i.indexrelid",
			"join unnest(i.indkey::int2[]) with ordinality k(number, position) on true",
			"join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.number",
			"where i.indrelid = to_regclass(quote_ident(?)) and i.indpred is null and i.indexprs is null",
			"order by 1, k.position",
		),
		" ",
	),
	foreign_keys = strings.join(
		arrays.of(
			"select a.attname::text, t.relname::text, b.attname::text from pg_constraint c",
			"join pg_class t on t.oid = c.confrelid",
			"join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]",
			"join pg_attribute b on b.attrelid = c.confrelid and b.attnum = c.confkey[1]",
			"where c.conrelid = to_regclass(quote_ident(?)) and c.contype = 'f' and array_length(c.conkey, 1) = 1",
		),
		" ",
	),
	alters_keys = #True(),
	instead     = sql.on_conflict,
	proposed    = (column : String) -> String { "excluded." <> column },
)
