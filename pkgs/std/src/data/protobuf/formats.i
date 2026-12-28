// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// How data becomes a message of Protocol Buffers and is read again. A format follows from the shape of the data and from
// the definition of the message, which is looked at once. Where the two do not fit, the program stops, because one of
// them is wrong.
//
// Names fit if they are the same but for the way in which their words are parted. Data that is not a record fits a
// message whose only field is 'value', as those of 'google.protobuf' for a number or a text that can be absent.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	(if, not, show, to_float, to_int) = std/core,
	binary = (Bytes) = std/data/bytes,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/math,
	(#Definitions, #Dictionary, #Enum, #Field, #Message, #Reference, Scalar, Type, is_same, local_name) = std/data/protobuf/definitions,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok) = std/results,
)

(
	#InvalidEncoding(..),
	#Format(..),
	format_of,
)

--- csharp pure
using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using I.Runtime;

// ---- Writing ----

private static int Put(Span<byte> target, ulong value)
{
    var count = 0;
    for (; value >= 0x80; value >>= 7) target[count++] = (byte)(value | 0x80);
    target[count++] = (byte)value;
    return count;
}

// A number in groups of seven bits, the lowest first.
public static Bytes Varint(long value)
{
    Span<byte> target = stackalloc byte[10];
    return Bytes.Own(target[..Put(target, (ulong)value)].ToArray());
}

public static Bytes Four(long value)
{
    var target = new byte[4];
    BinaryPrimitives.WriteUInt32LittleEndian(target, (uint)value);
    return Bytes.Own(target);
}

public static Bytes Eight(long value)
{
    var target = new byte[8];
    BinaryPrimitives.WriteInt64LittleEndian(target, value);
    return Bytes.Own(target);
}

// A field: its number, the kind of what follows, the length if the kind has one, and the content.
public static Bytes Tagged(long number, long kind, Bytes content)
{
    Span<byte> head = stackalloc byte[20];
    var count = Put(head, (ulong)(number << 3 | kind));
    if (kind == 2) count += Put(head[count..], (ulong)content.Length);
    var target = new byte[count + content.Length];
    head[..count].CopyTo(target);
    content.Memory.Span.CopyTo(target.AsSpan(count));
    return Bytes.Own(target);
}

public static bool IsZero(Bytes content) => !content.Memory.Span.ContainsAnyExcept((byte)0);

public static long Zigzag(long value) => value << 1 ^ value >> 63;

public static long Unzigzag(long value) => (long)((ulong)value >> 1) ^ -(value & 1);

public static long BitsOf(double value) => BitConverter.DoubleToInt64Bits(value);

public static double RealOf(long bits) => BitConverter.Int64BitsToDouble(bits);

public static long SmallBitsOf(double value) => BitConverter.SingleToUInt32Bits((float)value);

public static double SmallRealOf(long bits) => BitConverter.UInt32BitsToSingle((uint)bits);

public static long Signed(long value) => (int)value;

public static long Unsigned(long value) => (uint)value;

// ---- Reading ----

private ref struct Cursor(ReadOnlySpan<byte> data)
{
    private readonly ReadOnlySpan<byte> data = data;
    public int At;

    public readonly bool Ends => At == data.Length;

    public ulong Varint()
    {
        ulong result = 0;
        for (var shift = 0; shift < 70; shift += 7)
        {
            if (At == data.Length) throw new InvalidDataException("The message ends too early.");
            var part = data[At++];
            result |= (ulong)(part & 0x7f) << shift;
            if (part < 0x80) return result;
        }
        throw new InvalidDataException("A number is too long.");
    }

    public ReadOnlySpan<byte> Take(ulong length)
    {
        if (length > (ulong)(data.Length - At)) throw new InvalidDataException("The message ends too early.");
        At += (int)length;
        return data.Slice(At - (int)length, (int)length);
    }

    public long Number(int kind) => kind switch
    {
        0 => (long)Varint(),
        1 => BinaryPrimitives.ReadInt64LittleEndian(Take(8)),
        5 => BinaryPrimitives.ReadUInt32LittleEndian(Take(4)),
        _ => throw new InvalidDataException("A field has a kind that is not one."),
    };

    // The number of the next field and its kind.
    public (long Number, int Kind) Tag()
    {
        var tag = Varint();
        if (tag is < 8 or > uint.MaxValue) throw new InvalidDataException("A field has a number that is not one.");
        return ((long)(tag >> 3), (int)(tag & 7));
    }

    // A group is an old form of a message within a message, which ends with a tag.
    public void SkipGroup(long number, int level)
    {
        if (level > 100) throw new InvalidDataException("The message has too many levels.");
        while (true)
        {
            var (inner, kind) = Tag();
            if (kind == 4)
            {
                if (inner != number) throw new InvalidDataException("A group ends that has not begun.");
                return;
            }
            if (kind == 3) SkipGroup(inner, level + 1);
            else if (kind == 2) Take(Varint());
            else Number(kind);
        }
    }
}

private struct Found
{
    public long Number;
    public Bytes? Content;
    public List<long>? Numbers;
    public List<Bytes>? Contents;
    public long Place;
}

// Looks in a message for the fields with these numbers and kinds. 'one' makes a result of what there is for each: the
// last number, the last content, and the place of the last one, which is 0 if there is none. Where 'several' says so, it
// also gets all numbers and all contents. Numbers can then be packed in a content.
public static ImmutableArray<R> Look<R>(
    Bytes message,
    long[] numbers,
    long[] kinds,
    bool[] several,
    Func<long, Bytes, long[], Bytes[], long, R> one,
    Func<string, ImmutableArray<R>> malformed)
{
    var fields = new Found[numbers.Length];
    try
    {
        var cursor = new Cursor(message.Memory.Span);
        while (!cursor.Ends)
        {
            var (number, kind) = cursor.Tag();
            if (kind == 3)
            {
                cursor.SkipGroup(number, 1);
                continue;
            }
            var value = kind == 2 ? 0 : cursor.Number(kind);
            var content = Bytes.Empty;
            if (kind == 2)
            {
                var length = cursor.Take(cursor.Varint()).Length;
                content = message.Slice(cursor.At - length, length);
            }
            var place = Array.IndexOf(numbers, number);
            if (place < 0) continue;
            ref var field = ref fields[place];
            if (kind == kinds[place])
            {
                (field.Number, field.Content, field.Place) = (value, content, cursor.At);
                if (several[place] && kind == 2) (field.Contents ??= []).Add(content);
                else if (several[place]) (field.Numbers ??= []).Add(value);
            }
            else if (kind == 2 && several[place])
            {
                field.Place = cursor.At;
                field.Numbers ??= [];
                var inner = new Cursor(content.Memory.Span);
                while (!inner.Ends) field.Numbers.Add(inner.Number((int)kinds[place]));
            }
        }
    }
    catch (InvalidDataException e)
    {
        return malformed(e.Message);
    }
    var result = new R[fields.Length];
    for (var i = 0; i < fields.Length; i++)
    {
        ref var field = ref fields[i];
        result[i] = one(
            field.Number, field.Content ?? Bytes.Empty, field.Numbers?.ToArray() ?? [], field.Contents?.ToArray() ?? [], field.Place);
    }
    return ImmutableCollectionsMarshal.AsImmutableArray(result);
}

// ---- Moments ----

// The seconds since 1970 and the nanoseconds of a text of RFC 3339.
public static Option<(long, long)> Moment(string text)
{
    var zone = text.EndsWith('Z') || text.EndsWith('z') ? text.Length - 1 : text.LastIndexOfAny(['+', '-']);
    var point = text.IndexOf('.');
    var end = point < 0 ? zone : point;
    if (zone < 19 || end != 19) return new None();
    var digits = point < 0 ? "" : text[(point + 1)..zone];
    if (point >= 0 && (digits.Length is 0 or > 9 || digits.Any(digit => !char.IsAsciiDigit(digit)))) return new None();
    return DateTimeOffset.TryParseExact(
        text[..19].ToUpperInvariant() + text[zone..].ToUpperInvariant(), "yyyy-MM-dd'T'HH:mm:ssK",
        CultureInfo.InvariantCulture, DateTimeStyles.None, out var moment)
        ? new Some<(long, long)>((moment.ToUnixTimeSeconds(), long.Parse(digits.PadRight(9, '0'), CultureInfo.InvariantCulture)))
        : new None();
}

// The text of a moment, or an empty one if it is none that a calendar has. The fraction has 3, 6, or 9 digits.
public static string TextOfMoment(long seconds, long nanos)
{
    if (seconds is < -62135596800 or > 253402300799 || nanos is < 0 or > 999999999) return "";
    var whole = DateTimeOffset.FromUnixTimeSeconds(seconds).ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture);
    var digits = nanos.ToString("D9", CultureInfo.InvariantCulture);
    var length = nanos == 0 ? 0 : nanos % 1000000 == 0 ? 3 : nanos % 1000 == 0 ? 6 : 9;
    return whole + (length == 0 ? "" : "." + digits[..length]) + "Z";
}

--- i
// Bytes that are no message, or not this one.
#InvalidEncoding = (message = String)

// How data is written as a message, and how a message is read as data.
#Format = (
	write = (Json) <- (#Fail[schemas.#Invalid]) -> Bytes,
	read  = (Bytes) <- (#Fail[#InvalidEncoding]) -> Json,
)

// The kinds of what a field holds: a number in groups of seven bits, one of 8 bytes, content with its length, and a
// number of 4 bytes.
Kind = 0 | 1 | 2 | 5

// One value of a type. 'write' makes the number or the content, and 'read' has whichever the kind says, and the level of
// messages within each other. 'absent' is the value of a field that is not there although it always has one.
#Unit = (
	kind   = Kind,
	write  = (Json) <- (#Fail[schemas.#Invalid]) -> Bytes,
	read   = (Int, Bytes, Int) <- (#Fail[#InvalidEncoding]) -> Json,
	absent = Option[Json],
)

// A field of a message. 'write' has the member of the data, if there is one, and makes the whole field.
#Slot = (
	member = String,
	wanted = #Wanted,
	choice = String,
	write  = (Option[Json]) <- (#Fail[schemas.#Invalid]) -> Bytes,
	read   = (#Found, Int) <- (#Fail[#InvalidEncoding]) -> Option[Json],
)

// A field to look for in a message, and what there is for it: the last number, the last content, and where the last one
// was, which is 0 if there is none. If there can be several, it has all of them.
#Wanted = (number = Int, kind = Kind, several = Bool)
#Found = (number = Int, content = Bytes, numbers = Array[Int], contents = Array[Bytes], place = Int)

// What looks for these fields in a message.
finder = (wanted : Array[#Wanted]) -> (Bytes) <- (#Fail[#InvalidEncoding]) -> Array[#Found] {
	numbers = arrays.map(wanted, (one : #Wanted) -> Int { one.number })
	kinds = arrays.map(wanted, (one : #Wanted) -> Int { one.kind })
	several = arrays.map(wanted, (one : #Wanted) -> Bool { one.several })
	(message : Bytes) -> Array[#Found] {
		look(
			message,
			numbers,
			kinds,
			several,
			(number : Int, content : Bytes, numbers : Array[Int], contents : Array[Bytes], place : Int) -> #Found {
				#Found(number = number, content = content, numbers = numbers, contents = contents, place = place)
			},
			(reason : String) -> Array[#Found] { malformed(reason) },
		)
	}
}

// The field for one value of a unit. The parts of a message can be parted themselves, and then all of them are one.
wanted_for = (number : Int, unit : #Unit) -> #Wanted {
	#Wanted(number = number, kind = unit.kind, several = unit.kind == 2 && unit.absent == #None())
}

whole_of = (found : #Found) -> Bytes { @if(arrays.length(found.contents) > 1, binary.concat(found.contents), found.content) }

value_of = (unit : #Unit, found : #Found, level : Int) -> Option[Json] {
	@if(found.place == 0, #None(), #Some(unit.read(found.number, whole_of(found), level)))
}

// The units of messages by the name of the message and the origin of the data. One that is still being made is '#None'.
#Making = (
	definitions = #Definitions,
	known       = () -> #Map[String, Option[#Unit]],
	remember    = (String, Option[#Unit]) -> (),
)

// The format of data of this shape in the message with this name.
format_of = (definitions : #Definitions, shape : schemas.Shape, name : String) -> #Format {
	@if(maps.contains_key(definitions.messages, name), (), panic("protobuf: there is no message '" <> name <> "'."))
	states.cell(maps.empty(), (read : () -> #Map[String, Option[#Unit]], write : (#Map[String, Option[#Unit]]) -> (), _ : ((#Map[String, Option[#Unit]]) -> #Map[String, Option[#Unit]]) -> #Map[String, Option[#Unit]]) -> #Format {
		making = #Making(
			definitions = definitions,
			known       = read,
			remember    = (key : String, unit : Option[#Unit]) { write(maps.insert(read(), key, unit)) },
		)
		unit = unit_of(making, shape, #Reference(name), name)
		#Format(write = unit.write, read = (message : Bytes) -> Json { unit.read(0, message, 1) })
	})
}

malformed = (message : String) { raise(#InvalidEncoding(message = message)) }

// Data that the definition does not take, although the schema does.
unfit = (message : String) { raise(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$", message = message)))) }

mismatch = (place : String, shape : schemas.Shape, type : Type, is_repeated : Bool = #False()) {
	described = schemas.plain(shape)
		|> (schemas.#Anything()) { "anything" }
		 & (schemas.#Boolean()) { "a boolean" }
		 & (schemas.#Integer()) { "an integer" }
		 & (schemas.#Number()) { "a number" }
		 & (schemas.#Text()) { "a text" }
		 & (_ : schemas.#Sequence) { "an array" }
		 & (_ : schemas.#Dictionary) { "a dictionary" }
		 & (_ : schemas.#Object) { "a record" }
		 & (_ : schemas.#Tuple) { "a tuple" }
		 & (_ : schemas.#Choice) { "one of several values" }
		 & (_ : schemas.#Union) { "one of several cases" }
		 & (_) { "something else" }
	named = type |> (#Reference(name)) { name } & (_ : #Dictionary) { "map" } & (scalar : Scalar) { scalar }
	defined = @if(is_repeated, "repeated", "of the type '" <> named <> "'")
	panic("protobuf: '" <> place <> "' is " <> defined <> ", but the data is " <> described <> ".")
}

// ---- Units ----

unit_of = (making : #Making, shape : schemas.Shape, type : Type, place : String) -> #Unit {
	shape
	|> (schemas.#Named(name, owner, inner)) {
		type
		|> (#Reference(message)) {
			key = message <> "\n" <> owner <> "\n" <> name
			maps.get(making.known(), key)
			|> (#Some(#Some(unit))) { unit }
			 & (#Some(#None())) {
				// The data contains itself. When this is used, the unit is made.
				made = () -> #Unit { options.or_panic(options.or_panic(maps.get(making.known(), key))) }
				#Unit(
					kind   = 2,
					write  = (value : Json) -> Bytes { made().write(value) },
					read   = (number : Int, content : Bytes, level : Int) -> Json { made().read(number, content, level) },
					absent = #None(),
				)
			 }
			 & (#None()) {
				making.remember(key, #None())
				unit = unit_of(making, inner, type, place)
				making.remember(key, #Some(unit))
				unit
			 }
		}
		 & (_) { unit_of(making, inner, type, place) }
	}
	 & (schemas.#Lazy(later)) { unit_of(making, later(), type, place) }
	 & (schemas.#Noted(schemas.#Text(), schemas.#Format("byte")) ? type == "bytes") { bytes_unit }
	 & (schemas.#Noted(schemas.#Text(), schemas.#Format("date-time")) ? type == #Reference("google.protobuf.Timestamp")) { moment_unit }
	 // The field of a message that holds one value needs to know all that is noted of it.
	 & (_ : schemas.#Noted ? is_wrapper(making, shape, type)) { message_unit(making, shape, type |> (#Reference(name)) { name } & (_) { "" }) }
	 & (schemas.#Noted(inner, _)) { unit_of(making, inner, type, place) }
	 & (other) { plain_unit(making, other, type, place) }
}

// Whether a message has the only field 'value' for data that is no record.
is_wrapper = (making : #Making, shape : schemas.Shape, type : Type) -> Bool {
	is_record = schemas.plain(shape) |> (_ : schemas.#Object | schemas.#Union | schemas.#Tuple) { #True() } & (_) { #False() }
	type
	|> (#Reference(name) ? not(is_record)) {
		maps.get(making.definitions.messages, name)
		|> (#Some(message)) { arrays.map(message.fields, (field : #Field) -> String { field.name }) == arrays.of("value") }
		 & (#None()) { #False() }
	}
	 & (_) { #False() }
}

plain_unit = (making : #Making, shape : schemas.Shape, type : Type, place : String) -> #Unit {
	(shape, type)
	|> ((schemas.#Boolean(), "bool")) { bool_unit }
	 & ((schemas.#Integer(), _ : "int32" | "int64" | "uint32" | "uint64" | "sint32" | "sint64" | "fixed32" | "fixed64" | "sfixed32" | "sfixed64")) { integer_unit(type, place) }
	 & ((schemas.#Number(), _ : "double" | "float")) { real_unit(type) }
	 & ((_ : schemas.#Text | schemas.#Choice, "string")) { text_unit }
	 & ((schemas.#Anything(), "string")) { json_unit }
	 & ((schemas.#Choice(values), _ : Scalar)) {
		@if(arrays.all(values, (value : Json) -> Bool { value |> (_ : Int) { #True() } & (_) { #False() } }), plain_unit(making, schemas.#Integer(), type, place), mismatch(place, shape, type))
	 }
	 // A record with the only member 'value' is that value where there is no message.
	 & ((schemas.#Object(members), _ : Scalar) ? arrays.map(members, (member : (String, schemas.Shape)) -> String { member.0 }) == arrays.of("value")) {
		held(unit_of(making, arrays.at(members, 0).1, type, place))
	 }
	 & ((_, #Reference(name))) {
		maps.get(making.definitions.enums, name)
		|> (#Some(enum)) { enum_unit(enum, shape, place) }
		 & (#None()) { message_unit(making, shape, name) }
	 }
	 & (_) { mismatch(place, shape, type) }
}

held = (unit : #Unit) -> #Unit {
	hold = (value : Json) -> Json { json.object(value = value) }
	#Unit(
		kind   = unit.kind,
		write  = (value : Json) -> Bytes { unit.write(json.get(value, "value") |> options.default_value(#Null())) },
		read   = (number : Int, content : Bytes, level : Int) -> Json { hold(unit.read(number, content, level)) },
		absent = options.map(unit.absent, hold),
	)
}

bool_unit = #Unit(
	kind   = 0,
	write  = (value : Json) -> Bytes { varint(@if(value == #True(), 1, 0)) },
	read   = (number : Int, _ : Bytes, _ : Int) -> Json { number != 0 },
	absent = #Some(#False()),
)

integer_unit = (type : Type, place : String) -> #Unit {
	least = -2147483648
	most = 2147483647
	same = (number : Int) -> Int { number }
	(kind, low, high, to, from) = type
		|> ("int32") { (0, least, most, same, signed) }
		 & ("sint32") { (0, least, most, zigzag, (number : Int) -> Int { signed(unzigzag(number)) }) }
		 & ("uint32") { (0, 0, 4294967295, same, unsigned) }
		 & ("fixed32") { (5, 0, 4294967295, same, unsigned) }
		 & ("sfixed32") { (5, least, most, same, signed) }
		 & ("sint64") { (0, math.min_int, math.max_int, zigzag, unzigzag) }
		 & ("uint64") { (0, 0, math.max_int, same, same) }
		 & ("fixed64") { (1, 0, math.max_int, same, same) }
		 & ("sfixed64") { (1, math.min_int, math.max_int, same, same) }
		 & (_) { (0, math.min_int, math.max_int, same, same) }
	bytes_of = kind |> (0) { varint } & (1) { eight } & (_) { four }
	#Unit(
		kind = kind,
		write = (value : Json) -> Bytes {
			value
			|> (number : Int ? number >= low && number <= high) { bytes_of(to(number)) }
			 & (_) { unfit("'" <> place <> "' holds a number from " <> show(low) <> " to " <> show(high) <> ", but found " <> json.stringify(value) <> ".") }
		},
		read = (number : Int, _ : Bytes, _ : Int) -> Json {
			found = from(number)
			// A number without a sign can be too large for an integer of i. The schema says so.
			@if(low == 0 && found < 0, to_float(found) + 18446744073709551616.0, found)
		},
		absent = #Some(0),
	)
}

real_unit = (type : Type) -> #Unit {
	number_of = (value : Json) -> Float { value |> (number : Float) { number } & (number : Int) { to_float(number) } & (_) { 0.0 } }
	@if(
		type == "float",
		#Unit(
			kind   = 5,
			write  = (value : Json) -> Bytes { four(small_bits_of(number_of(value))) },
			read   = (number : Int, _ : Bytes, _ : Int) -> Json { small_real_of(number) },
			absent = #Some(0.0),
		),
		#Unit(
			kind   = 1,
			write  = (value : Json) -> Bytes { eight(bits_of(number_of(value))) },
			read   = (number : Int, _ : Bytes, _ : Int) -> Json { real_of(number) },
			absent = #Some(0.0),
		),
	)
}

text_of = (content : Bytes) -> String {
	encoding.from_utf8(content) |> (#Some(text)) { text } & (#None()) { malformed("A text is not UTF-8.") }
}

text_unit = #Unit(
	kind   = 2,
	write  = (value : Json) -> Bytes { value |> (text : String) { encoding.to_utf8(text) } & (other) { encoding.to_utf8(json.stringify(other)) } },
	read   = (_ : Int, content : Bytes, _ : Int) -> Json { text_of(content) },
	absent = #Some(""),
)

json_unit = #Unit(
	kind  = 2,
	write = (value : Json) -> Bytes { encoding.to_utf8(json.stringify(value)) },
	read = (_ : Int, content : Bytes, _ : Int) -> Json {
		text = text_of(content)
		catch(() { json.parse(text) }) |> (#Ok(value)) { value } & (#Error(_)) { malformed("A text is no JSON.") }
	},
	absent = #Some(#Null()),
)

bytes_unit = #Unit(
	kind = 2,
	write = (value : Json) -> Bytes {
		value |> (text : String) { options.default_value(encoding.from_base64(text), binary.empty()) } & (_) { binary.empty() }
	},
	read   = (_ : Int, content : Bytes, _ : Int) -> Json { encoding.to_base64(content) },
	absent = #Some(""),
)

// A value of an enumeration is written by its name or, where the data is an integer, by its number.
enum_unit = (enum : #Enum, shape : schemas.Shape, place : String) -> #Unit {
	prefix = local_name(enum.name)
	number_of = (name : String) -> Option[Int] {
		arrays.find(enum.values, (value : (String, Int)) -> Bool { value.0 == name || is_same(value.0, prefix <> name) })
		|> (#None()) { arrays.find(enum.values, (value : (String, Int)) -> Bool { is_same(value.0, name) }) }
		 & (found) { found }
		|> options.map((value : (String, Int)) -> Int { value.1 })
	}
	names : Array[String] = shape
		|> (schemas.#Union(cases)) { arrays.map(cases, (case : (String, schemas.Shape)) -> String { case.0 }) }
		 & (schemas.#Choice(values)) { arrays.choose(values, (value : Json) -> Option[String] { value |> (name : String) { #Some(name) } & (_) { #None() } }) }
		 & (_ : schemas.#Text) { arrays.map(enum.values, (value : (String, Int)) -> String { value.0 }) }
		 & (_ : schemas.#Integer) { arrays.of() }
		 & (_) { mismatch(place, shape, #Reference(enum.name)) }
	known = arrays.map(names, (name : String) -> (String, Int) {
		number_of(name) |> (#Some(number)) { (name, number) } & (#None()) { panic("protobuf: the enumeration '" <> enum.name <> "' has no value '" <> name <> "'.") }
	})
	read = (number : Int) -> Json {
		arrays.find(known, (entry : (String, Int)) -> Bool { entry.1 == number })
		|> (#Some(entry)) { entry.0 }
		 & (#None()) { number }
	}
	#Unit(
		kind = 0,
		write = (value : Json) -> Bytes {
			value
			|> (number : Int) { number }
			 & (_) {
				arrays.find(known, (entry : (String, Int)) -> Bool { value == entry.0 })
				|> (#Some(entry)) { entry.1 }
				 & (#None()) { unfit("'" <> enum.name <> "' has no value " <> json.stringify(value) <> ".") }
			 }
			|> varint
		},
		read   = (number : Int, _ : Bytes, _ : Int) -> Json { read(signed(number)) },
		absent = (read(0), shape)
			|> ((_ : Int, _ : schemas.#Union | schemas.#Choice)) { #None() }
			 & ((found, _)) { #Some(found) },
	)
}

find_moment = finder(arrays.of(#Wanted(number = 1, kind = 0, several = #False()), #Wanted(number = 2, kind = 0, several = #False())))

moment_unit = #Unit(
	kind = 2,
	write = (value : Json) -> Bytes {
		text = value |> (text : String) { text } & (_) { "" }
		field = (number : Int, value : Int) -> Bytes { @if(value == 0, binary.empty(), tagged(number, 0, varint(value))) }
		moment(text)
		|> (#Some((seconds, nanos))) { binary.concat(arrays.of(field(1, seconds), field(2, nanos))) }
		 & (#None()) { unfit("Expected a date and time, such as 2026-12-24T18:30:00Z, but found '" <> text <> "'.") }
	},
	read = (_ : Int, content : Bytes, _ : Int) -> Json {
		found = find_moment(content)
		text = text_of_moment(arrays.at(found, 0).number, signed(arrays.at(found, 1).number))
		@if(text == "", malformed("A moment is outside the calendar."), text)
	},
	absent = #None(),
)

// ---- Messages ----

// The most messages within each other, as other implementations have it.
most_levels = 100

deeper = (level : Int) -> Int { @if(level > most_levels, malformed("The message has too many levels."), level + 1) }

message_unit = (making : #Making, shape : schemas.Shape, name : String) -> #Unit {
	message = options.or_panic(maps.get(making.definitions.messages, name))
	made = (write : (Json) <- (#Fail[schemas.#Invalid]) -> Bytes, read : (Bytes, Int) <- (#Fail[#InvalidEncoding]) -> Json) -> #Unit {
		#Unit(
			kind   = 2,
			write  = write,
			read   = (_ : Int, content : Bytes, level : Int) -> Json { read(content, deeper(level)) },
			absent = #None(),
		)
	}
	(shape, name)
	|> ((schemas.#Anything(), "google.protobuf.Value")) { made(value_bytes, value_from) }
	 & ((schemas.#Anything(), "google.protobuf.Struct")) { made(struct_bytes, struct_from) }
	 & ((schemas.#Anything(), "google.protobuf.ListValue")) { made(list_bytes, list_from) }
	 & ((schemas.#Object(members), _)) {
		slots = arrays.map(members, (member : (String, schemas.Shape)) -> #Slot { slot_of(making, message, member) })
		read = reader(slots)
		made(
			(value : Json) -> Bytes {
				binary.concat(arrays.map(slots, (slot : #Slot) -> Bytes { slot.write(json.get(value, slot.member)) }))
			},
			(content : Bytes, level : Int) -> Json { maps.from_array(read(content, level)) },
		)
	 }
	 & ((schemas.#Tuple(items), _)) {
		fields = arrays.sort_by(message.fields, (field : #Field) -> Int { field.number })
		@if(arrays.length(fields) < arrays.length(items), panic("protobuf: the message '" <> name <> "' has fewer fields than the tuple."), ())
		slots = arrays.map_indexed(items, (index : Int, item : schemas.Shape) -> #Slot { slot_for(making, name, show(index), item, arrays.at(fields, index)) })
		read = reader(slots)
		made(
			(value : Json) -> Bytes {
				values = value |> (values : Array[Json]) { values } & (_) { arrays.of() }
				binary.concat(arrays.map_indexed(slots, (index : Int, slot : #Slot) -> Bytes { slot.write(arrays.get(values, index)) }))
			},
			(content : Bytes, level : Int) -> Json {
				found = maps.from_array(read(content, level))
				arrays.map(slots, (slot : #Slot) -> Json { maps.get_or(found, slot.member, #Null()) })
			},
		)
	 }
	 & ((schemas.#Union(cases), _)) { union_unit(making, message, cases, made) }
	 & (_) {
		@if(
			arrays.map(message.fields, (field : #Field) -> String { field.name }) == arrays.of("value"),
			{
				slot = slot_for(making, name, "value", shape, arrays.at(message.fields, 0))
				find = finder(arrays.of(slot.wanted))
				made(
					(value : Json) -> Bytes { slot.write(#Some(value)) },
					(content : Bytes, level : Int) -> Json {
						slot.read(arrays.at(find(content), 0), level) |> options.default_value(#Null())
					},
				)
			},
			mismatch(name, shape, #Reference(name)),
		)
	 }
}

union_unit = (
	making  : #Making,
	message : #Message,
	cases   : Array[(String, schemas.Shape)],
	made    : ((Json) <- (#Fail[schemas.#Invalid]) -> Bytes, (Bytes, Int) <- (#Fail[#InvalidEncoding]) -> Json) -> #Unit,
) -> #Unit {
	Case = (name = String, number = Int, unit = #Unit, is_empty = Bool)
	known = arrays.map(cases, ((case : String, shape : schemas.Shape)) -> Case {
		field = field_in(message, case)
		(
			name     = case,
			number   = field.number,
			unit     = unit_of(making, shape, field.type, message.name <> "." <> field.name),
			is_empty = schemas.is_nothing(shape),
		)
	})
	find = finder(arrays.map(known, (case : Case) -> #Wanted { wanted_for(case.number, case.unit) }))
	made(
		(value : Json) -> Bytes {
			name = json.get(value, "$type") |> options.default_value(value)
			arrays.find(known, (case : Case) -> Bool { name == case.name })
			|> (#Some(case)) { tagged(case.number, case.unit.kind, case.unit.write(value)) }
			 & (#None()) { unfit("'" <> message.name <> "' has no case " <> json.stringify(name) <> ".") }
		},
		(content : Bytes, level : Int) -> Json {
			// Of several cases, the last one counts.
			arrays.max_by(arrays.zip(known, find(content)), (entry : (Case, #Found)) -> Int { entry.1.place })
			|> options.flat_map((entry : (Case, #Found)) -> Option[Json] {
				(case, found) = entry
				options.map(value_of(case.unit, found, level), (value : Json) -> Json {
					value
					|> (members : #Map[String, Json]) { @if(case.is_empty, case.name, maps.insert(members, "$type", case.name)) }
					 & (_) { #Null() }
				})
			})
			|> options.default_value(#Null())
		},
	)
}

field_in = (message : #Message, member : String) -> #Field {
	arrays.find(message.fields, (field : #Field) -> Bool { field.name == member })
	|> (#None()) { arrays.find(message.fields, (field : #Field) -> Bool { is_same(field.name, member) }) }
	 & (found) { found }
	|> (#Some(field)) { field }
	 & (#None()) { panic("protobuf: the message '" <> message.name <> "' has no field for '" <> member <> "'.") }
}

slot_of = (making : #Making, message : #Message, (member : String, shape : schemas.Shape)) -> #Slot {
	slot_for(making, message.name, member, shape, field_in(message, member))
}

// What reads the members of the data that a message has.
reader = (slots : Array[#Slot]) -> (Bytes, Int) <- (#Fail[#InvalidEncoding]) -> Array[(String, Json)] {
	find = finder(arrays.map(slots, (slot : #Slot) -> #Wanted { slot.wanted }))
	has_choices = arrays.exists(slots, (slot : #Slot) -> Bool { slot.choice != "" })
	(content : Bytes, level : Int) -> Array[(String, Json)] {
		all = arrays.zip(slots, find(content))
		// Of several fields of a choice, the last one counts.
		loses = (slot : #Slot, found : #Found) -> Bool {
			has_choices && slot.choice != "" && arrays.exists(all, (other : (#Slot, #Found)) -> Bool { other.0.choice == slot.choice && other.1.place > found.place })
		}
		arrays.choose(all, ((slot : #Slot, found : #Found)) -> Option[(String, Json)] {
			@if(loses(slot, found), #None(), options.map(slot.read(found, level), (value : Json) -> (String, Json) { (slot.member, value) }))
		})
	}
}

slot_for = (making : #Making, message : String, member : String, shape : schemas.Shape, field : #Field) -> #Slot {
	place = message <> "." <> field.name
	can_be_absent = schemas.omissible(shape)
	inner = needed(shape)
	made = (
		wanted : #Wanted,
		write  : (Json) <- (#Fail[schemas.#Invalid]) -> Bytes,
		read   : (#Found, Int) <- (#Fail[#InvalidEncoding]) -> Option[Json],
	) -> #Slot {
		#Slot(
			member = member,
			wanted = wanted,
			choice = field.choice,
			write = (value : Option[Json]) -> Bytes {
				value
				|> (#None()) { binary.empty() }
				 & (#Some(#Null()) ? can_be_absent) { binary.empty() }
				 & (#Some(value)) { write(value) }
			},
			read = read,
		)
	}
	(field.type, field.label, schemas.plain(inner))
	|> ((#Dictionary(key, value), _, schemas.#Dictionary(element))) { entries_slot(making, element, key, value, field.number, place, can_be_absent, made) }
	 & ((_, "repeated", schemas.#Sequence(element))) {
		unit = unit_of(making, element, field.type, place)
		made(
			#Wanted(number = field.number, kind = unit.kind, several = #True()),
			(value : Json) -> Bytes {
				items = arrays.map(value |> (items : Array[Json]) { items } & (_) { arrays.of() }, unit.write)
				@if(
					field.is_packed,
					@if(arrays.is_empty(items), binary.empty(), tagged(field.number, 2, binary.concat(items))),
					binary.concat(arrays.map(items, (item : Bytes) -> Bytes { tagged(field.number, unit.kind, item) })),
				)
			},
			(found : #Found, level : Int) -> Option[Json] {
				items : Array[Json] = @if(
					unit.kind == 2,
					arrays.map(found.contents, (content : Bytes) -> Json { unit.read(0, content, level) }),
					arrays.map(found.numbers, (number : Int) -> Json { unit.read(number, binary.empty(), level) }),
				)
				@if(can_be_absent && arrays.is_empty(items), #None(), #Some(items))
			},
		)
	 }
	 & ((_ : #Dictionary, _, _)) { mismatch(place, inner, field.type) }
	 & ((_, "repeated", _)) { mismatch(place, inner, field.type, #True()) }
	 & (_) {
		unit = unit_of(making, inner, field.type, place)
		// A field that is always there is not written when it has the value that it has anyway.
		is_implied = field.label == "plain" && unit.absent != #None()
		made(
			wanted_for(field.number, unit),
			(value : Json) -> Bytes {
				content = unit.write(value)
				is_usual = is_implied && @if(unit.kind == 2, binary.is_empty(content), is_zero(content))
				@if(is_usual, binary.empty(), tagged(field.number, unit.kind, content))
			},
			(found : #Found, level : Int) -> Option[Json] {
				value_of(unit, found, level)
				|> (#None() ? is_implied && not(can_be_absent)) { unit.absent }
				 & (read) { read }
			},
		)
	 }
}

// The shape without what allows null.
needed = (shape : schemas.Shape) -> schemas.Shape {
	shape
	|> (schemas.#Nullable(inner)) { needed(inner) }
	 & (schemas.#Noted(inner, schemas.#Default(_))) { needed(inner) }
	 & (schemas.#Noted(inner, note)) { schemas.#Noted(needed(inner), note) }
	 & (other) { other }
}

// A field with values by their keys. Each is a message of its own with the key and the value.
entries_slot = (
	making        : #Making,
	element       : schemas.Shape,
	key           : Scalar,
	value         : Scalar | #Reference,
	number        : Int,
	place         : String,
	can_be_absent : Bool,
	made          : (#Wanted, (Json) <- (#Fail[schemas.#Invalid]) -> Bytes, (#Found, Int) <- (#Fail[#InvalidEncoding]) -> Option[Json]) -> #Slot,
) -> #Slot {
	unit = unit_of(making, element, value, place)
	key_unit = key |> ("string") { text_unit } & ("bool") { bool_unit } & (_) { integer_unit(key, place) }
	key_of = (name : String) -> Json {
		key
		|> ("string") { name }
		 & ("bool") { name == "true" }
		 & (_) { strings.parse_int(name) |> (#Some(number)) { number } & (#None()) { unfit("'" <> place <> "' has integers as keys, but found '" <> name <> "'.") } }
	}
	find = finder(arrays.of(wanted_for(1, key_unit), wanted_for(2, unit)))
	made(
		#Wanted(number = number, kind = 2, several = #True()),
		(value : Json) -> Bytes {
			entries = value |> (entries : #Map[String, Json]) { maps.to_array(entries) } & (_) { arrays.of() }
			binary.concat(arrays.map(entries, ((name : String, value : Json)) -> Bytes {
				tagged(number, 2, binary.concat(arrays.of(tagged(1, key_unit.kind, key_unit.write(key_of(name))), tagged(2, unit.kind, unit.write(value)))))
			}))
		},
		(found : #Found, level : Int) -> Option[Json] {
			entries = arrays.map(found.contents, (content : Bytes) -> (String, Json) {
				parts = find(content)
				read = (unit : #Unit, place : Int) -> Json {
					value_of(unit, arrays.at(parts, place), level)
					|> (#Some(value)) { value }
					 & (#None()) { unit.absent |> (#Some(value)) { value } & (#None()) { unit.read(0, binary.empty(), level) } }
				}
				name = read(key_unit, 0) |> (text : String) { text } & (other) { json.stringify(other) }
				(name, read(unit, 1))
			})
			@if(can_be_absent && arrays.is_empty(entries), #None(), #Some(maps.from_array(entries)))
		},
	)
}

// ---- Data without a schema ----

// 'google.protobuf.Value' is any JSON, but has only numbers with a fraction, so that a large integer is not exact.
value_bytes = (value : Json) -> Bytes {
	value
	|> (#Null()) { tagged(1, 0, varint(0)) }
	 & (number : Int) { tagged(2, 1, eight(bits_of(to_float(number)))) }
	 & (number : Float) { tagged(2, 1, eight(bits_of(number))) }
	 & (text : String) { tagged(3, 2, encoding.to_utf8(text)) }
	 & (flag : Bool) { tagged(4, 0, varint(@if(flag, 1, 0))) }
	 & (_ : #Map[String, Json]) { tagged(5, 2, struct_bytes(value)) }
	 & (_ : Array[Json]) { tagged(6, 2, list_bytes(value)) }
}

struct_bytes = (value : Json) -> Bytes {
	value
	|> (members : #Map[String, Json]) {
		binary.concat(arrays.map(maps.to_array(members), ((name : String, value : Json)) -> Bytes {
			tagged(1, 2, binary.concat(arrays.of(tagged(1, 2, encoding.to_utf8(name)), tagged(2, 2, value_bytes(value)))))
		}))
	}
	 & (_) { unfit("'google.protobuf.Struct' holds an object, but found " <> json.kind(value) <> ".") }
}

list_bytes = (value : Json) -> Bytes {
	value
	|> (items : Array[Json]) { binary.concat(arrays.map(items, (item : Json) -> Bytes { tagged(1, 2, value_bytes(item)) })) }
	 & (_) { unfit("'google.protobuf.ListValue' holds an array, but found " <> json.kind(value) <> ".") }
}

// The fields of a value: null, a number, a text, a truth, an object, and an array.
find_value = finder(arrays.map(arrays.of((1, 0), (2, 1), (3, 2), (4, 0), (5, 2), (6, 2)), ((number : Int, kind : Kind)) -> #Wanted {
	#Wanted(number = number, kind = kind, several = number >= 5)
}))

value_from = (message : Bytes, level : Int) -> Json {
	arrays.max_by(arrays.indexed(find_value(message)), (entry : (Int, #Found)) -> Int { entry.1.place })
	|> (#Some((index, found)) ? found.place > 0) {
		index
		|> (1) {
			real = real_of(found.number)
			// Data that was an integer is one again.
			@if(real >= -9007199254740992.0 && real <= 9007199254740992.0 && to_float(to_int(real)) == real, to_int(real), real)
		}
		 & (2) { text_of(found.content) }
		 & (3) { found.number != 0 }
		 & (4) { struct_from(whole_of(found), deeper(level)) }
		 & (5) { list_from(whole_of(found), deeper(level)) }
		 & (_) { #Null() }
	}
	 & (_) { #Null() }
}

// The entries of an object, and the items of an array.
find_items = finder(arrays.of(#Wanted(number = 1, kind = 2, several = #True())))
find_entry = finder(arrays.of(#Wanted(number = 1, kind = 2, several = #False()), #Wanted(number = 2, kind = 2, several = #True())))

struct_from = (message : Bytes, level : Int) -> Json {
	maps.from_array(arrays.map(arrays.at(find_items(message), 0).contents, (entry : Bytes) -> (String, Json) {
		found = find_entry(entry)
		(text_of(arrays.at(found, 0).content), value_from(whole_of(arrays.at(found, 1)), deeper(level)))
	}))
}

list_from = (message : Bytes, level : Int) -> Json {
	arrays.map(arrays.at(find_items(message), 0).contents, (item : Bytes) -> Json { value_from(item, deeper(level)) })
}
