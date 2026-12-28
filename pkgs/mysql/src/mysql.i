// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// The driver of MySQL and MariaDB, for 'std/sql' and 'std/sql/orm':
//
//     mysql.open("mysql://ada:secret@localhost/library", () { sql.all(schemas.string, "select title from book") })
//
// Its connections use the SQL of the standard, as the other databases do: "name" is a name, 'text' is a text in which a
// backslash is only a backslash, and '||' joins texts. Times are in UTC.
//
// A statement that changes a table, such as 'create table', ends the transaction in which it runs, and MySQL keeps what
// came before. A transaction that ended in this way fails, so that nobody relies on it.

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
using System.Linq;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;
using MySqlConnector;

// A refusal, before it becomes a failure of i, with the error number of MySQL. 0 is a connection that was lost or never
// made.
private sealed class Refused(int number, string message) : Exception(message)
{
    public int Number => number;

    public static Refused Of(Exception problem, bool isConnected) => problem switch
    {
        Refused known => known,
        MySqlException e when isConnected && e.Number != 0 => new Refused(e.Number, e.Message),
        _ => new Refused(0, problem.InnerException is { } inner ? $"{problem.Message} {inner.Message}" : problem.Message),
    };

    public static bool Covers(Exception problem) =>
        problem is Refused or MySqlException or IOException or SocketException or TimeoutException;
}

// A statement, and where its parameters are.
private sealed record Statement(string Text, int[] Places)
{
    // How often a connection has run it.
    public int Uses;

    public static Statement Of(string text) => Split(text) switch
    {
        [] => throw new Refused(1065, "There is no statement."),
        [var only] => only,
        _ => throw new Refused(1064, "There is more than one statement. 'script' runs several."),
    };

    // The statements of a text, without those that are empty, which MySQL refuses.
    public static List<Statement> Split(string text)
    {
        var found = new List<Statement>();
        var places = new List<int>();
        var (start, isEmpty) = (0, true);
        void End(int end)
        {
            if (!isEmpty) found.Add(new Statement(text.Substring(start, end - start), places.ToArray()));
            places.Clear();
            (start, isEmpty) = (end + 1, true);
        }
        for (var i = 0; i < text.Length;)
        {
            var next = i + 1 < text.Length ? text[i + 1] : '\0';
            switch (text[i])
            {
                case '#':
                case '-' when next == '-' && (i + 2 == text.Length || text[i + 2] <= ' '):
                    i = After(text, "\n", i);
                    break;
                case '/' when next == '*':
                    // A comment that starts with '!' has something for the server.
                    isEmpty &= i + 2 == text.Length || text[i + 2] is not ('!' or 'M');
                    i = After(text, "*/", i + 2);
                    break;
                case ';':
                    End(i++);
                    break;
                case var c when char.IsWhiteSpace(c):
                    i++;
                    break;
                case '\'' or '"' or '`':
                    // Two quotes for one inside the text look like the end of a text and the start of another.
                    isEmpty = false;
                    i = After(text, text[i].ToString(), i + 1);
                    break;
                case var c:
                    isEmpty = false;
                    if (c == '?') places.Add(i - start);
                    i++;
                    break;
            }
        }
        End(text.Length);
        return found;
    }

    // The place after the next occurrence of a text.
    private static int After(string text, string end, int from) =>
        text.IndexOf(end, from, StringComparison.Ordinal) is var found && found < 0 ? text.Length : found + end.Length;

    // The statement for values that MySqlConnector writes into it, where MySQL would take "0.1" for a decimal.
    public string With(ImmutableArray<object> values)
    {
        if (!values.Any(value => value is double)) return Text;
        var result = new StringBuilder(Text);
        for (var i = values.Length - 1; i >= 0; i--)
            if (values[i] is double) result.Remove(Places[i], 1).Insert(Places[i], "(? + 0e0)");
        return result.ToString();
    }
}

// 'undoes' tells whether the server undoes a transaction in which a statement has waited for a lock for too long.
private sealed class Connection(MySqlConnection link, bool prepares, bool undoes)
{
    // The savepoint with which the dialect starts each transaction. It is gone when the transaction has ended too soon.
    private const string Mark = "savepoint i_transaction";

    // The statements that this connection has seen, and how many of them the server has prepared.
    private readonly Dictionary<string, Statement> known = new();
    private int prepared;

    private bool isInside;
    // Why the server has undone the transaction, which the program has not finished yet.
    private Refused undone;

    public ValueTask Close() => link.DisposeAsync();

    // What the server has refused. When it has undone the transaction, the statements that follow would be kept at once.
    public Refused Problem(Exception problem)
    {
        var refused = Refused.Of(problem, link.State == ConnectionState.Open);
        if (isInside && (refused.Number is 1213 or 1020 || undoes && refused.Number == 1205)) undone = refused;
        return refused.Number == 1305 && refused.Message.Contains("i_transaction")
            ? new Refused(1305, "The transaction did not happen as a whole, because a statement such as 'create table' ended it.")
            : refused;
    }

    private void Expect()
    {
        if (link.State != ConnectionState.Open) throw new Refused(0, "The connection was lost.");
        if (undone != null) throw undone;
    }

    // A statement that comes for the second time is prepared, so that the server reads it only once. The server holds a
    // limited number of these for all of its clients.
    private async ValueTask<MySqlCommand> Command(string text, ImmutableArray<object> values, CancellationToken stop)
    {
        Expect();
        if (!known.TryGetValue(text, out var statement))
        {
            if (known.Count == 1000) known.Clear();
            known[text] = statement = Statement.Of(text);
        }
        if (statement.Places.Length != values.Length)
            throw new Refused(1210, $"The statement's parameter count is {statement.Places.Length}, but the value count is {values.Length}.");
        var isPrepared = prepares && ++statement.Uses > 1 && (statement.Uses > 2 || prepared < 100);
        var command = new MySqlCommand(isPrepared ? statement.Text : statement.With(values), link);
        foreach (var value in values) command.Parameters.Add(Parameter(value));
        if (isPrepared) await command.PrepareAsync(stop);
        if (isPrepared && statement.Uses == 2) prepared++;
        return command;
    }

    private static MySqlParameter Parameter(object value) => value switch
    {
        Bytes data => new MySqlParameter { Value = data.Memory, MySqlDbType = MySqlDbType.LongBlob },
        long or double or string or decimal => new MySqlParameter { Value = value },
        _ => new MySqlParameter { Value = DBNull.Value },
    };

    public async ValueTask<(string[], ImmutableArray<ImmutableArray<V>>, long, long)> Run<V>(
        string text, ImmutableArray<object> values, object nothing)
    {
        var stop = Fiber.Cancellation;
        await using var command = await Command(text, values, stop);
        await using var reader = await command.ExecuteReaderAsync(stop);
        var (columns, types) = Columns(reader);
        var found = new List<ImmutableArray<V>>();
        while (await reader.ReadAsync(stop)) found.Add(Row<V>(reader, types, nothing));
        while (await reader.NextResultAsync(stop)) { }
        return (columns, [.. found], Math.Max(0, reader.RecordsAffected), command.LastInsertedId);
    }

    public async ValueTask Stream<V>(
        string text, ImmutableArray<object> values, object nothing, Func<string[], ImmutableArray<ImmutableArray<V>>, ValueTask> action)
    {
        var stop = Fiber.Cancellation;
        await using var command = await Command(text, values, stop);
        await using var reader = await command.ExecuteReaderAsync(stop);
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
            // Closing the reader reads the rows that are left. The server need not send them to a task that is cancelled.
            if (stop.IsCancellationRequested) command.Cancel();
        }
    }

    public async ValueTask Script(string text)
    {
        if (text == "rollback") (isInside, undone) = (false, null);
        Expect();
        var statements = string.Join(";", Statement.Split(text).ConvertAll(each => each.Text));
        if (statements == "") return;
        await using var command = new MySqlCommand(statements, link);
        await command.ExecuteNonQueryAsync(Fiber.Cancellation);
        if (text.Contains(Mark)) isInside = !text.StartsWith("release ");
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
            return await link.PingAsync(limit.Token);
        }
        catch (Exception e) when (Refused.Covers(e) || e is OperationCanceledException)
        {
            Fiber.Cancellation.ThrowIfCancellationRequested();
            return false;
        }
    }

    private static (string[], string[]) Columns(MySqlDataReader reader)
    {
        var columns = new string[reader.FieldCount];
        var types = new string[columns.Length];
        for (var c = 0; c < columns.Length; c++) (columns[c], types[c]) = (reader.GetName(c), reader.GetDataTypeName(c));
        return (columns, types);
    }

    private static ImmutableArray<V> Row<V>(MySqlDataReader reader, string[] types, object nothing)
    {
        var row = new object[types.Length];
        for (var c = 0; c < row.Length; c++)
            row[c] = reader.IsDBNull(c) ? nothing
                : types[c] == "DECIMAL" ? reader.GetMySqlDecimal(c).ToString()
                : Value(reader.GetValue(c), types[c]);
        // One cast for the row costs less than one for each cell.
        return ImmutableCollectionsMarshal.AsImmutableArray((V[])(object)row);
    }

    private static object Value(object value, string type) => value switch
    {
        long or double or string => value,
        int number => (long)number,
        sbyte number => (long)number,
        short number => (long)number,
        byte number => (long)number,
        ushort number => (long)number,
        uint number => (long)number,
        // An integer of i has a sign.
        ulong number => number <= long.MaxValue ? (long)number : number.ToString(CultureInfo.InvariantCulture),
        // The shortest number that means the same, such as 0.1 and not 0.10000000149011612.
        float number => double.Parse(number.ToString("R", CultureInfo.InvariantCulture), CultureInfo.InvariantCulture),
        byte[] data => Bytes.Own(data),
        MySqlDateTime moment when type == "DATE" => $"{moment.Year:D4}-{moment.Month:D2}-{moment.Day:D2}",
        MySqlDateTime moment => Time(moment),
        TimeSpan span => Duration(span),
        _ => Convert.ToString(value, CultureInfo.InvariantCulture),
    };

    // A time in ISO 8601, without the zeros at its end.
    private static string Time(MySqlDateTime moment)
    {
        var text = $"{moment.Year:D4}-{moment.Month:D2}-{moment.Day:D2}T{moment.Hour:D2}:{moment.Minute:D2}:{moment.Second:D2}";
        return moment.Microsecond == 0 ? text + "Z" : $"{text}.{moment.Microsecond:D6}".TrimEnd('0') + "Z";
    }

    // A 'time' of MySQL can be negative and longer than a day.
    private static string Duration(TimeSpan span)
    {
        var (sign, size) = (span < TimeSpan.Zero ? "-" : "", span.Duration());
        var text = $"{sign}{(long)size.TotalHours:D2}:{size.Minutes:D2}:{size.Seconds:D2}";
        var rest = size.Ticks % TimeSpan.TicksPerSecond / TimeSpan.TicksPerMicrosecond;
        return rest == 0 ? text : $"{text}.{rest:D6}".TrimEnd('0');
    }
}

// The settings of a URL, as the programs of MySQL name them.
private static string Settings(string url)
{
    const string form = "The database is named by a URL such as mysql://user:password@host:3306/database.";
    if (!Uri.TryCreate(url, UriKind.Absolute, out var parts) || parts.Scheme is not ("mysql" or "mariadb"))
        throw new Refused(0, form);
    var user = parts.UserInfo.Split(':', 2);
    var settings = new MySqlConnectionStringBuilder
    {
        Server = parts.Host is "" ? "localhost" : Uri.UnescapeDataString(parts.Host.Trim('[', ']')),
        Port = parts.IsDefaultPort || parts.Port < 0 ? 3306 : (uint)parts.Port,
        // 'std/concurrency/pools' keeps the connections, and a task that has waited for long enough is cancelled.
        Pooling = false,
        DefaultCommandTimeout = 0,
        // A value is what the server says that it is.
        TreatTinyAsBoolean = false,
        GuidFormat = MySqlGuidFormat.None,
        AllowZeroDateTime = true,
        AllowUserVariables = true,
        NoBackslashEscapes = true,
    };
    if (user[0] != "") settings.UserID = Uri.UnescapeDataString(user[0]);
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
                case "socket": (settings.Server, settings.ConnectionProtocol) = (value, MySqlConnectionProtocol.UnixSocket); break;
                case "connect-timeout": settings.ConnectionTimeout = uint.Parse(value, CultureInfo.InvariantCulture); break;
                case "ssl-mode": settings.SslMode = Encryption(value); break;
                case "ssl-ca": settings.SslCa = value; break;
                case "ssl-cert": settings.SslCert = value; break;
                case "ssl-key": settings.SslKey = value; break;
                case "tls-version": settings.TlsVersion = value; break;
                case "get-server-public-key": settings.AllowPublicKeyRetrieval = bool.Parse(value); break;
                case "compression": settings.UseCompression = bool.Parse(value); break;
                default: throw new Refused(0, $"The URL has the parameter '{name}', which the driver does not know.");
            }
        }
        catch (Exception e) when (e is FormatException or ArgumentException or OverflowException)
        {
            throw new Refused(0, $"The URL has the parameter '{name}' with a value that it cannot have.");
        }
    }
    return settings.ConnectionString;
}

private static MySqlSslMode Encryption(string mode) => mode.ToUpperInvariant() switch
{
    "DISABLED" => MySqlSslMode.None,
    "PREFERRED" => MySqlSslMode.Preferred,
    "REQUIRED" => MySqlSslMode.Required,
    "VERIFY_CA" => MySqlSslMode.VerifyCA,
    "VERIFY_IDENTITY" => MySqlSslMode.VerifyFull,
    _ => throw new FormatException(),
};

// The connection, or why there is none.
public static async ValueTask<Result<object, string>> Connect(string url, bool prepares, [Need] Network network)
{
    MySqlConnection link = null;
    try
    {
        link = new MySqlConnection(Settings(url));
        await link.OpenAsync(Fiber.Cancellation);
        await using var command = new MySqlCommand(
            "set sql_mode = concat(@@sql_mode, ',ANSI_QUOTES,PIPES_AS_CONCAT,NO_BACKSLASH_ESCAPES,STRICT_ALL_TABLES'), "
                + "time_zone = '+00:00', collation_connection = utf8mb4_bin; select @@innodb_rollback_on_timeout",
            link);
        var undoes = Convert.ToInt64(await command.ExecuteScalarAsync(Fiber.Cancellation)) != 0;
        return new Ok<object>(new Connection(link, prepares, undoes));
    }
    catch (Exception e) when (Refused.Covers(e))
    {
        if (link != null) await link.DisposeAsync();
        return new Error<string>(Refused.Of(e, true).Message);
    }
}

public static ValueTask Disconnect(object connection) => ((Connection)connection).Close();

public static ValueTask<bool> Works(object connection, long idle) => ((Connection)connection).Works(idle);

// The columns, the rows, the number of rows that have changed, and the last identifier. 'V' is a value of i in a cell,
// so a row reaches i without a copy.
// A decimal of i as one of .NET, which holds 28 digits. A number with more stays a text, which keeps them.
public static object Numeric(string text) =>
    decimal.TryParse(text, NumberStyles.Float, CultureInfo.InvariantCulture, out var number)
    && number.ToString(CultureInfo.InvariantCulture) == text ? number : text;

public static ValueTask<Result<(string[], ImmutableArray<ImmutableArray<V>>, long, long), (long, string)>> RunOn<V>(
    object connection, string text, ImmutableArray<object> values, object nothing) =>
    Attempt(connection, link => link.Run<V>(text, values, nothing));

public static ValueTask<Result<ValueTuple, (long, string)>> StreamOn<V>(
    object connection,
    string text,
    ImmutableArray<object> values,
    object nothing,
    Func<string[], ImmutableArray<ImmutableArray<V>>, ValueTask> action) => Attempt<ValueTuple>(connection, async link =>
{
    await link.Stream(text, values, nothing, action);
    return default;
});

public static ValueTask<Result<ValueTuple, (long, string)>> ScriptOn(object connection, string text) => Attempt<ValueTuple>(connection, async link =>
{
    await link.Script(text);
    return default;
});

// What an operation makes, or the number and the message with which the server refuses it.
private static async ValueTask<Result<T, (long, string)>> Attempt<T>(object connection, Func<Connection, ValueTask<T>> operation)
{
    var link = (Connection)connection;
    try
    {
        return new Ok<T>(await operation(link));
    }
    catch (Exception e) when (Refused.Covers(e))
    {
        var refused = link.Problem(e);
        return new Error<(long, string)>((refused.Number, refused.Message));
    }
}

--- i
// Calls 'body' with the database of a URL, "mysql://user:password@host:port/database", which can end with the parameters
// that the programs of MySQL have for encryption and other settings, such as "?ssl-mode=VERIFY_IDENTITY". At most
// 'connections' statements run at once.
//
// Each connection prepares the statements that it runs often, which saves the server from reading them again, unless
// 'prepared' is '#False()'.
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
			(columns, rows, changed, id) = answer(run_on[sql.Value](handle, statement, sent(values), nothing))
			// MySQL says 0 where the statement has not numbered a row.
			sql.#Answer(columns = columns, rows = rows, changed = changed, id = @if(id == 0, #None(), #Some(id)))
		},
		stream = [N](statement : String, values : Array[sql.Value], action : (sql.#Answer) <- (..N) -> ()) {
			answer(stream_on(handle, statement, sent(values), nothing, (columns : Array[String], rows : Array[Array[sql.Value]]) {
				action(sql.#Answer(columns = columns, rows = rows, changed = 0, id = #None()))
			}))
		},
		script = (statements : String) { answer(script_on(handle, statements)) },
		works  = (idle : Int) { works(handle, idle) },
		close  = () { disconnect(handle) },
	)
}

// The values with each decimal as one of .NET, which the driver sends as a number.
sent = (values : Array[sql.Value]) -> Array[sql.Value | Any] {
	arrays.map(values, (value : sql.Value) -> sql.Value | Any {
		value
		|> (number : decimals.#Decimal) -> sql.Value | Any { numeric(decimals.to_text(number)) }
		 & (other) -> sql.Value | Any { other }
	})
}

// What an operation has made. It fails with what a refusal means.
answer = [A](result : Result[A, (Int, String)]) <- (_ : #Fail[SqlError]) -> A {
	result
	|> results.map_error(((number : Int, message : String)) -> SqlError { problem(number, message) })
	|> results.or_raise()
}

nothing : Any = json.#Null()

// See the references of the error messages of MySQL and MariaDB.
problem = (number : Int, message : String) -> SqlError {
	violation = (constraint : sql.Constraint) -> SqlError { sql.#Violation(message = message, constraint = constraint) }
	number
	|> (_ : 1062 | 1586) -> SqlError { violation("unique") }
	 & (_ : 1216 | 1217 | 1451 | 1452) -> SqlError { violation("foreign key") }
	 & (_ : 1048 | 1364) -> SqlError { violation("not null") }
	 & (_ : 3819 | 4025) -> SqlError { violation("check") }
	 & (_ : 1020 | 1205 | 1213 | 1317 | 1969 | 3024 | 3572) -> SqlError { sql.#Busy(message = message) }
	 & (_ : 0 | 1040 | 1053 | 1203 | 1927) -> SqlError { sql.#Unreachable(message = message) }
	 & (_) -> SqlError { sql.#Rejected(message = message) }
}

// An index holds at most 768 characters of a text, so there is nothing to gain from a longer 'varchar', and a row can
// hold only a few of them.
type_of = (kind : sql.Kind, longest : Int) -> String {
	kind
	|> ("integer") { "bigint" }
	 & ("boolean") { "boolean" }
	 & ("float") { "double" }
	 // The most digits that MySQL keeps, 35 of them before the point.
	 & ("decimal") { "decimal(65, 30)" }
	 & ("text") { @if(longest == 0 || longest > 768, "longtext", "varchar(" <> show(longest) <> ")") }
	 & ("bytes") { "longblob" }
	 // The type 'json' of MySQL changes what it holds, so that a value is not equal to itself any more.
	 & ("json") { "longtext" }
	 & ("time") { "datetime(6)" }
	 & ("date") { "date" }
	 & ("uuid") { "char(36)" }
}

// The types that hold the same values for a program. A type that is in none of them, such as an enumeration, is read and
// written as a text.
families = arrays.of(
	arrays.of("bigint", "int", "mediumint", "smallint", "tinyint", "year"),
	arrays.of("boolean", "bool"),
	arrays.of("double", "float"),
	arrays.of("decimal", "numeric"),
	arrays.of("longblob", "mediumblob", "blob", "tinyblob", "varbinary", "binary"),
	arrays.of("datetime", "timestamp"),
	arrays.of("date"),
)

family = (type : String) -> Int {
	// MySQL has no other boolean than this.
	name = @if(type == "tinyint(1)", "boolean", strings.trim(regex.replace(type, "\\([^)]*\\)| unsigned| zerofill", "")))
	arrays.find_index(families, (members : Array[String]) -> Bool { arrays.contains(members, name) })
	|> options.default_value(-1)
}

// MySQL cannot read its own copy of a default that has a quotation mark or a backslash, such as "('it''s')".
text_of = (text : String) -> String {
	@if(
		regex.is_match(text, "['\\\\]"),
		"convert(x'" <> encoding.to_hex(encoding.to_utf8(text)) <> "' using utf8mb4)",
		sql.quoted(text),
	)
}

dialect = sql.#Dialect(
	name = "mysql",
	begin = (isolation : sql.Isolation) -> String {
		level = isolation
			|> (_ : sql.#Usual) { "" }
			 & (_ : sql.#Snapshot) { "set transaction isolation level repeatable read; " }
			 & (_ : sql.#Serializable) { "set transaction isolation level serializable; " }
		level <> "start transaction; savepoint i_transaction"
	},
	// The savepoint is not there any more when a statement has ended the transaction.
	commit = "release savepoint i_transaction; commit",
	// A lock belongs to the server, so its name has that of the database. Changes to tables end the transaction.
	lock             = "do get_lock(sha1(concat('i_migrations ', database())), 1000000)",
	unlock           = "do release_lock(sha1(concat('i_migrations ', database()))); start transaction; savepoint i_transaction",
	locks_rows       = #True(),
	returning        = #False(),
	no_values        = "() values ()",
	kind             = type_of,
	key              = "bigint auto_increment primary key",
	declares_indexes = #True(),
	// Texts are equal only if they have the same characters, as in the other databases. The first comment is for MySQL,
	// and the second is for MariaDB, which has another name for it.
	options = " character set utf8mb4 /*!80017 collate utf8mb4_0900_bin */ /*M!100200 collate utf8mb4_nopad_bin */",
	fits    = (wanted : String, actual : String) -> Bool { family(wanted) == family(actual) },
	text    = text_of,
	bytes   = (digits : String) -> String { "x'" <> digits <> "'" },
	time    = "yyyy-MM-dd HH:mm:ss.fff",
	// The driver sends it as a number: with a text, MySQL compares some expressions of decimals as two 'Float' values.
	decimal = (number) -> sql.Value { number },
	columns = strings.join(
		arrays.of(
			"select column_name, column_type, is_nullable = 'NO', column_key = 'PRI' from information_schema.columns",
			"where table_schema = database() and table_name = ? order by ordinal_position",
		),
		" ",
	),
	indexes = strings.join(
		arrays.of(
			"select index_name, 1 - non_unique, column_name from information_schema.statistics",
			"where table_schema = database() and table_name = ? order by index_name, seq_in_index",
		),
		" ",
	),
	foreign_keys = strings.join(
		arrays.of(
			"select column_name, referenced_table_name, referenced_column_name from information_schema.key_column_usage",
			"where table_schema = database() and table_name = ? and referenced_table_name is not null",
		),
		" ",
	),
	alters_keys = #True(),
	// A row that is there already is a violation. MySQL can ignore it only together with other mistakes.
	instead = (_ : Array[String], changes : Array[String]) -> String {
		@if(arrays.is_empty(changes), "", " on duplicate key update " <> strings.join(changes, ", "))
	},
	proposed = (column : String) -> String { "values(" <> column <> ")" },
)
