// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// How data becomes a message of Protocol Buffers and is read again. A format follows from the shape of the data and
// from the definition of the message, which is looked at once. Where the two do not fit, the program stops, because one
// of them is wrong.
//
// Names fit if they are the same but for the way in which their words are parted. Data that is not a record fits a
// message whose only field is 'value', as those of 'google.protobuf' for a number or a text that can be absent.
//
// Not for other packages: import 'std/data/protobuf'.

(
	std/collections/arrays,
	(#Map) = std/collections/maps,
	std/concurrency/states,
	(if, not, show, to_float, to_int) = std/core,
	(Bytes) = std/data/bytes,
	std/data/encoding,
	(#Null, Json) = std/data/json,
	std/data/math,
	(#Dictionary, #Enum, #Field, #Message, #Reference, #Registry) = std/data/protobuf/definitions,
	std/data/schemas,
	std/data/strings,
	(catch, raise) = std/failures,
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
	(#Error, #Ok, Result) = std/results,
)

(
	#InvalidEncoding(..),
	#Format(..),
	format_of,
)

// What there is in a message for a field that is looked for: the last number, the last content, and where the last one
// was, which is 0 if there is none. If there can be several, it has all of them.
#Occurrence = (number = Int, content = Bytes, numbers = Array[Int], contents = Array[Bytes], place = Int)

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

public static Bytes FourBytes(long value)
{
    var target = new byte[4];
    BinaryPrimitives.WriteUInt32LittleEndian(target, (uint)value);
    return Bytes.Own(target);
}

public static Bytes EightBytes(long value)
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

private struct Collected
{
    public long Number;
    public Bytes? Content;
    public List<long>? Numbers;
    public List<Bytes>? Contents;
    public long Place;
}

// Looks in a message for the fields with these numbers and kinds, and returns what there is for each: the last number,
// the last content, and the place of the last one, which is 0 if there is none. Where 'repeated' says so, it also
// returns all numbers and all contents, and numbers can then be packed in a content. It returns what is wrong with
// bytes that are no message.
public static Result<ImmutableArray<Occurrence>, string> Look(
    Bytes message,
    ImmutableArray<long> numbers,
    ImmutableArray<long> kinds,
    ImmutableArray<bool> repeated)
{
    var fields = new Collected[numbers.Length];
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
            var place = numbers.IndexOf(number);
            if (place < 0) continue;
            ref var field = ref fields[place];
            if (kind == kinds[place])
            {
                (field.Number, field.Content, field.Place) = (value, content, cursor.At);
                if (repeated[place] && kind == 2) (field.Contents ??= []).Add(content);
                else if (repeated[place]) (field.Numbers ??= []).Add(value);
            }
            else if (kind == 2 && repeated[place])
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
        return new Error<string>(e.Message);
    }
    var result = new Occurrence[fields.Length];
    for (var i = 0; i < fields.Length; i++)
    {
        ref var field = ref fields[i];
        result[i] = new Occurrence(
            field.Number,
            field.Content ?? Bytes.Empty,
            field.Numbers is null ? [] : [.. field.Numbers],
            field.Contents is null ? [] : [.. field.Contents],
            field.Place);
    }
    return new Ok<ImmutableArray<Occurrence>>(ImmutableCollectionsMarshal.AsImmutableArray(result));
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

// The text of a moment, or '#None' if it is none that a calendar has. The fraction has 3, 6, or 9 digits.
public static Option<string> TextOfMoment(long seconds, long nanos)
{
    if (seconds is < -62135596800 or > 253402300799 || nanos is < 0 or > 999999999) return new None();
    var whole = DateTimeOffset.FromUnixTimeSeconds(seconds).ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture);
    var digits = nanos.ToString("D9", CultureInfo.InvariantCulture);
    var length = nanos == 0 ? 0 : nanos % 1000000 == 0 ? 3 : nanos % 1000 == 0 ? 6 : 9;
    return new Some<string>(whole + (length == 0 ? "" : "." + digits[..length]) + "Z");
}

--- i
// An #InvalidEncoding says that bytes are no message, or not this one.
#InvalidEncoding = (message = String)

// A #Format is how data is written as a message, and how a message is read as data.
#Format = (
	write = (Json) <- (#Fail[schemas.#Invalid]) -> Bytes,
	read  = (Bytes) <- (#Fail[#InvalidEncoding]) -> Json,
)

// The kinds of what a field holds, as its tag has them: a number in groups of seven bits, one of 8 bytes, content with
// its length, and a number of 4 bytes.
Kind = 0 | 1 | 2 | 5

varint_kind = 0

eight_byte_kind = 1

length_kind = 2

four_byte_kind = 5

// One value of a type. 'write' makes the number or the content, and 'read' has whichever the kind says, and the level
// of messages within each other. 'absent' is the value of a field that is not there although it always has one.
#Unit = (
	kind   = Kind,
	write  = (Json) <- (#Fail[schemas.#Invalid]) -> Bytes,
	read   = (number : Int, content : Bytes, level : Int) <- (#Fail[#InvalidEncoding]) -> Json,
	absent = Option[Json],
)

// A field of a message. 'write' has the member of the data, if there is one, and makes the whole field.
#Slot = (
	member = String,
	query  = #Query,
	choice = Option[String],
	write  = (Option[Json]) <- (#Fail[schemas.#Invalid]) -> Bytes,
	read   = (#Occurrence, Int) <- (#Fail[#InvalidEncoding]) -> Option[Json],
)

// A field to look for in a message.
#Query = (number = Int, kind = Kind, is_repeated = Bool)

// What looks for these fields in a message.
finder = (queries : Array[#Query]) -> (Bytes) <- (#Fail[#InvalidEncoding]) -> Array[#Occurrence] {
	numbers = arrays.map(queries, (query : #Query) -> Int { query.number })
	kinds = arrays.map(queries, (query : #Query) -> Int { query.kind })
	repeated = arrays.map(queries, (query : #Query) -> Bool { query.is_repeated })
	(message : Bytes) -> Array[#Occurrence] {
		look(message, numbers, kinds, repeated)
		|> (#Ok(occurrences)) { occurrences }
		 & (#Error(reason)) { reject_bytes(reason) }
	}
}

// The query for one value of a unit. The parts of a message can be parted themselves, and then all of them are one.
query_for = (number : Int, unit : #Unit) -> #Query {
	#Query(number = number, kind = unit.kind, is_repeated = unit.kind == length_kind && unit.absent == #None())
}

content_of = (occurrence : #Occurrence) -> Bytes {
	@if(arrays.length(occurrence.contents) > 1, bytes.concat(occurrence.contents), occurrence.content)
}

value_of = (unit : #Unit, occurrence : #Occurrence, level : Int) -> Option[Json] {
	@if(
		occurrence.place == 0,
		#None(),
		#Some(unit.read(number = occurrence.number, content = content_of(occurrence), level = level)),
	)
}

// The units of messages by the name of the message and the origin of the data. One that is still being made is '#None'.
#UnitCache = (
	definitions = #Registry,
	units       = () -> #Map[String, Option[#Unit]],
	remember    = (String, Option[#Unit]) -> (),
)

// format_of returns the format of data of this shape in the message with this name. It stops the program where the
// definitions and the shape do not fit.
format_of = (registry : #Registry, shape : schemas.Shape, name : String) -> #Format {
	@if(maps.contains_key(registry.messages, name), (), panic("protobuf.message: there is no message '" <> name <> "'."))
	states.cell(maps.empty[String, Option[#Unit]](), (read, write, _) -> #Format {
		cache = #UnitCache(definitions = registry, units = read, remember = (key, unit) { write(maps.insert(read(), key, unit)) })
		unit = unit_of(cache, shape, #Reference(name), name)
		#Format(write = unit.write, read = (message : Bytes) -> Json { unit.read(number = 0, content = message, level = 1) })
	})
}

reject_bytes = (message : String) { raise(#InvalidEncoding(message = message)) }

// Refuses data that the definition does not take, although the schema does.
reject_data = (message : String) {
	raise(schemas.#Invalid(issues = arrays.of(schemas.#Issue(path = "$", message = message))))
}

// Stops the program, because the field does not take data of this shape.
refuse_type = (place : String, shape : schemas.Shape, type : definitions.Type, is_repeated : Bool = #False()) {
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
		 & (_ : schemas.#Nullable | schemas.#Lazy | schemas.#Named | schemas.#Noted) { "something else" }
	named = type |> (#Reference(name)) { name } & (_ : #Dictionary) { "map" } & (scalar : definitions.Scalar) { scalar }
	defined = @if(is_repeated, "repeated", "of the type '" <> named <> "'")
	panic("protobuf.message: '" <> place <> "' is " <> defined <> ", but the data is " <> described <> ".")
}

// ---- Units ----

unit_of = (cache : #UnitCache, shape : schemas.Shape, type : definitions.Type, place : String) -> #Unit {
	shape
	|> (schemas.#Named(name, identity = owner, shape = inner)) {
		type
		|> (#Reference(message)) {
			key = message <> "\n" <> owner <> "\n" <> name
			maps.get(cache.units(), key)
			|> (#Some(#Some(unit))) { unit }
			 & (#Some(#None())) { unit_made_later(cache, key) }
			 & (#None()) {
				cache.remember(key, #None())
				unit = unit_of(cache, inner, type, place)
				cache.remember(key, #Some(unit))
				unit
			 }
		}
		 & (_) { unit_of(cache, inner, type, place) }
	}
	 & (schemas.#Lazy(later)) { unit_of(cache, later(), type, place) }
	 & (schemas.#Noted(schemas.#Text(), schemas.#Format("byte")) ? type == "bytes") { bytes_unit }
	 & (schemas.#Noted(schemas.#Text(), schemas.#Format("date-time")) ? type == #Reference("google.protobuf.Timestamp")) {
		moment_unit
	 }
	 // The field of a message that holds one value needs to know all that is noted of it.
	 & (_ : schemas.#Noted ? is_wrapper(cache, shape, type)) {
		message_unit(cache, shape, type |> (#Reference(name)) { name } & (_) { "" })
	 }
	 & (schemas.#Noted(inner, _)) { unit_of(cache, inner, type, place) }
	 & (other) { plain_unit(cache, other, type, place) }
}

// The unit of data that contains itself, which is made by the time the unit is used.
unit_made_later = (cache : #UnitCache, key : String) -> #Unit {
	made = () -> #Unit { options.or_panic(options.or_panic(maps.get(cache.units(), key))) }
	#Unit(
		kind  = length_kind,
		write = (value : Json) -> Bytes { made().write(value) },
		read = (number : Int, content : Bytes, level : Int) -> Json {
			made().read(number = number, content = content, level = level)
		},
		absent = #None(),
	)
}

// Whether a message has the only field 'value' for data that is no record.
is_wrapper = (cache : #UnitCache, shape : schemas.Shape, type : definitions.Type) -> Bool {
	is_record = schemas.plain(shape)
		|> (_ : schemas.#Object | schemas.#Union | schemas.#Tuple) { #True() }
		 & (_) { #False() }
	type
	|> (#Reference(name) ? not(is_record)) {
		maps.get(cache.definitions.messages, name)
		|> (#Some(message)) { has_only_value(message) }
		 & (#None()) { #False() }
	}
	 & (_) { #False() }
}

has_only_value = (message : #Message) -> Bool { arrays.map(message.fields, (field) { field.name }) == arrays.of("value") }

plain_unit = (cache : #UnitCache, shape : schemas.Shape, type : definitions.Type, place : String) -> #Unit {
	(shape, type)
	|> ((schemas.#Boolean(), "bool")) { bool_unit }
	 & ((schemas.#Integer(), integer : IntegerType)) { integer_unit(integer, place) }
	 & ((schemas.#Number(), real : "double" | "float")) { real_unit(real) }
	 & ((_ : schemas.#Text | schemas.#Choice, "string")) { text_unit }
	 & ((schemas.#Anything(), "string")) { json_unit }
	 & ((schemas.#Choice(values), _ : definitions.Scalar)) {
		is_whole = arrays.all(values, (value) { value |> (_ : Int) { #True() } & (_) { #False() } })
		@if(is_whole, plain_unit(cache, schemas.#Integer(), type, place), refuse_type(place, shape, type))
	 }
	 // A record with the only member 'value' is that value where there is no message.
	 & ((schemas.#Object(members), _ : definitions.Scalar) ? arrays.map(members, ((name, _)) { name }) == arrays.of("value")) {
		held(unit_of(cache, arrays.at(members, 0).1, type, place))
	 }
	 & ((_, #Reference(name))) {
		maps.get(cache.definitions.enums, name)
		|> (#Some(enum)) { enum_unit(enum, shape, place) }
		 & (#None()) { message_unit(cache, shape, name) }
	 }
	 & (_) { refuse_type(place, shape, type) }
}

// The unit of a record with the only member 'value', which is written as that value.
held = (unit : #Unit) -> #Unit {
	hold = (value : Json) -> Json { json.object(value = value) }
	#Unit(
		kind  = unit.kind,
		write = (value : Json) -> Bytes { unit.write(json.get(value, "value") |> options.default_value(#Null())) },
		read = (number : Int, content : Bytes, level : Int) -> Json {
			hold(unit.read(number = number, content = content, level = level))
		},
		absent = options.map(unit.absent, hold),
	)
}

bool_unit = #Unit(
	kind   = varint_kind,
	write  = (value : Json) -> Bytes { varint(value |> (#True()) { 1 } & (_) { 0 }) },
	read   = (number : Int, _content : Bytes, _level : Int) -> Json { number != 0 },
	absent = #Some(#False()),
)

IntegerType =
	"int32" | "int64" | "uint32" | "uint64" | "sint32" | "sint64" | "fixed32" | "fixed64" | "sfixed32" | "sfixed64"

integer_unit = (type : IntegerType, place : String) -> #Unit {
	min_int32 = -2147483648
	max_int32 = 2147483647
	same = (number : Int) -> Int { number }
	// The kind of the field, the numbers that the type holds, and what turns a number into the one in the message and
	// back.
	codec = type
		|> ("int32") { (kind = varint_kind, low = min_int32, high = max_int32, to_wire = same, from_wire = signed) }
		 & ("sint32") {
			from_zigzag = (number : Int) -> Int { signed(unzigzag(number)) }
			(kind = varint_kind, low = min_int32, high = max_int32, to_wire = zigzag, from_wire = from_zigzag)
		 }
		 & ("uint32") { (kind = varint_kind, low = 0, high = 4294967295, to_wire = same, from_wire = unsigned) }
		 & ("fixed32") { (kind = four_byte_kind, low = 0, high = 4294967295, to_wire = same, from_wire = unsigned) }
		 & ("sfixed32") { (kind = four_byte_kind, low = min_int32, high = max_int32, to_wire = same, from_wire = signed) }
		 & ("int64") { (kind = varint_kind, low = math.min_int, high = math.max_int, to_wire = same, from_wire = same) }
		 & ("sint64") { (kind = varint_kind, low = math.min_int, high = math.max_int, to_wire = zigzag, from_wire = unzigzag) }
		 & ("uint64") { (kind = varint_kind, low = 0, high = math.max_int, to_wire = same, from_wire = same) }
		 & ("fixed64") { (kind = eight_byte_kind, low = 0, high = math.max_int, to_wire = same, from_wire = same) }
		 & ("sfixed64") { (kind = eight_byte_kind, low = math.min_int, high = math.max_int, to_wire = same, from_wire = same) }
	bytes_of = codec.kind |> (0) { varint } & (1) { eight_bytes } & (5) { four_bytes }
	#Unit(
		kind = codec.kind,
		write = (value : Json) -> Bytes {
			value
			|> (number : Int ? number >= codec.low && number <= codec.high) { bytes_of(codec.to_wire(number)) }
			 & (_) {
				range = "from " <> show(codec.low) <> " to " <> show(codec.high)
				reject_data("'" <> place <> "' holds a number " <> range <> ", but found '" <> json.stringify(value) <> "'.")
			 }
		},
		read = (number : Int, _content : Bytes, _level : Int) -> Json {
			result = codec.from_wire(number)
			// A number without a sign can be too large for an integer of i. The schema says so.
			@if(codec.low == 0 && result < 0, to_float(result) + 18446744073709551616.0, result)
		},
		absent = #Some(0),
	)
}

real_unit = (type : "double" | "float") -> #Unit {
	float_of = (value : Json) -> Float {
		value
		|> (number : Float) { number }
		 & (number : Int) { to_float(number) }
		 & (_) { 0.0 }
	}
	@if(
		type == "float",
		#Unit(
			kind   = four_byte_kind,
			write  = (value : Json) -> Bytes { four_bytes(small_bits_of(float_of(value))) },
			read   = (number : Int, _content : Bytes, _level : Int) -> Json { small_real_of(number) },
			absent = #Some(0.0),
		),
		#Unit(
			kind   = eight_byte_kind,
			write  = (value : Json) -> Bytes { eight_bytes(bits_of(float_of(value))) },
			read   = (number : Int, _content : Bytes, _level : Int) -> Json { real_of(number) },
			absent = #Some(0.0),
		),
	)
}

text_of = (content : Bytes) -> String {
	encoding.from_utf8(content) |> (#Some(text)) { text } & (#None()) { reject_bytes("A text is not UTF-8.") }
}

text_unit = #Unit(
	kind = length_kind,
	write = (value : Json) -> Bytes {
		value
		|> (text : String) { encoding.to_utf8(text) }
		 & (other) { encoding.to_utf8(json.stringify(other)) }
	},
	read   = (_number : Int, content : Bytes, _level : Int) -> Json { text_of(content) },
	absent = #Some(""),
)

json_unit = #Unit(
	kind  = length_kind,
	write = (value : Json) -> Bytes { encoding.to_utf8(json.stringify(value)) },
	read = (_number : Int, content : Bytes, _level : Int) -> Json {
		text = text_of(content)
		catch(() { json.parse(text) })
		|> (#Ok(value)) { value }
		 & (#Error(_ : json.#InvalidJson)) { reject_bytes("A text is no JSON.") }
	},
	absent = #Some(#Null()),
)

bytes_unit = #Unit(
	kind = length_kind,
	write = (value : Json) -> Bytes {
		value |> (text : String) { options.default_value(encoding.from_base64(text), bytes.empty()) } & (_) { bytes.empty() }
	},
	read   = (_number : Int, content : Bytes, _level : Int) -> Json { encoding.to_base64(content) },
	absent = #Some(""),
)

// A value of an enumeration is written by its name or, where the data is an integer, by its number.
enum_unit = (enum : #Enum, shape : schemas.Shape, place : String) -> #Unit {
	prefix = definitions.local_name(enum.name)
	number_of = (name : String) -> Option[Int] {
		arrays.find(enum.values, ((value_name, _)) { value_name == name || definitions.is_same(value_name, prefix <> name) })
		|> (#None()) { arrays.find(enum.values, ((value_name, _)) { definitions.is_same(value_name, name) }) }
		 & (entry) { entry }
		|> options.map(((_, number)) { number })
	}
	names : Array[String] = shape
		|> (schemas.#Union(cases)) { arrays.map(cases, ((name, _)) { name }) }
		 & (schemas.#Choice(values)) {
			arrays.choose(values, (value) { value |> (name : String) { #Some(name) } & (_) { #None() } })
		 }
		 & (_ : schemas.#Text) { arrays.map(enum.values, ((name, _)) { name }) }
		 & (_ : schemas.#Integer) { arrays.of() }
		 & (_) { refuse_type(place, shape, #Reference(enum.name)) }
	numbered = arrays.map(names, (name) {
		number_of(name)
		|> (#Some(number)) { (name, number) }
		 & (#None()) { panic("protobuf.message: the enumeration '" <> enum.name <> "' has no value '" <> name <> "'.") }
	})
	name_of = (number : Int) -> Json {
		arrays.find(numbered, ((_, other)) { other == number })
		|> (#Some((name, _))) { name }
		 & (#None()) { number }
	}
	#Unit(
		kind = varint_kind,
		write = (value : Json) -> Bytes {
			value
			|> (number : Int) { number }
			 & (_) {
				arrays.find(numbered, ((name, _)) { value == name })
				|> (#Some((_, number))) { number }
				 & (#None()) { reject_data("'" <> enum.name <> "' has no value '" <> schemas.to_text(value) <> "'.") }
			 }
			|> varint
		},
		read   = (number : Int, _content : Bytes, _level : Int) -> Json { name_of(signed(number)) },
		absent = (name_of(0), shape)
			|> ((_ : Int, _ : schemas.#Union | schemas.#Choice)) { #None() }
			 & ((value, _)) { #Some(value) },
	)
}

find_moment = finder(arrays.of(
	#Query(number = 1, kind = varint_kind, is_repeated = #False()),
	#Query(number = 2, kind = varint_kind, is_repeated = #False()),
))

moment_unit = #Unit(
	kind = length_kind,
	write = (value : Json) -> Bytes {
		text = value |> (text : String) { text } & (_) { "" }
		field = (number : Int, amount : Int) -> Bytes {
			@if(amount == 0, bytes.empty(), tagged(number, varint_kind, varint(amount)))
		}
		moment(text)
		|> (#Some((seconds, nanos))) { bytes.concat(arrays.of(field(1, seconds), field(2, nanos))) }
		 & (#None()) { reject_data("Expected a date and time, such as 2026-12-24T18:30:00Z, but found '" <> text <> "'.") }
	},
	read = (_number : Int, content : Bytes, _level : Int) -> Json {
		occurrences = find_moment(content)
		text_of_moment(arrays.at(occurrences, 0).number, signed(arrays.at(occurrences, 1).number))
		|> (#Some(text)) { text }
		 & (#None()) { reject_bytes("A moment is outside the calendar.") }
	},
	absent = #None(),
)

// ---- Messages ----

// The most messages within each other, as other implementations have it.
max_levels = 100

next_level = (level : Int) -> Int {
	@if(level > max_levels, reject_bytes("The message has too many levels."), level + 1)
}

// The unit of data that is a message, which is written with its length.
delimited_unit = (
	write : (Json) <- (#Fail[schemas.#Invalid]) -> Bytes,
	read  : (Bytes, Int) <- (#Fail[#InvalidEncoding]) -> Json,
) -> #Unit {
	#Unit(
		kind   = length_kind,
		write  = write,
		read   = (_number : Int, content : Bytes, level : Int) -> Json { read(content, next_level(level)) },
		absent = #None(),
	)
}

message_unit = (cache : #UnitCache, shape : schemas.Shape, name : String) -> #Unit {
	message = options.or_panic(maps.get(cache.definitions.messages, name))
	(shape, name)
	|> ((schemas.#Anything(), "google.protobuf.Value")) { delimited_unit(value_bytes, value_from) }
	 & ((schemas.#Anything(), "google.protobuf.Struct")) { delimited_unit(struct_bytes, struct_from) }
	 & ((schemas.#Anything(), "google.protobuf.ListValue")) { delimited_unit(list_bytes, list_from) }
	 & ((schemas.#Object(members), _)) {
		slots = arrays.map(members, (member) { slot_of(cache, message, member) })
		read = reader(slots)
		delimited_unit(
			(value : Json) -> Bytes {
				bytes.concat(arrays.map(slots, (slot) { slot.write(json.get(value, slot.member)) }))
			},
			(content : Bytes, level : Int) -> Json { maps.from_array(read(content, level)) },
		)
	 }
	 & ((schemas.#Tuple(items), _)) {
		fields = arrays.sort_by(message.fields, (field) { field.number })
		@if(
			arrays.length(fields) < arrays.length(items),
			panic("protobuf.message: the message '" <> name <> "' has fewer fields than the tuple."),
			(),
		)
		slots = arrays.map_indexed(items, (index, item) {
			slot_for(cache, name, show(index), item, arrays.at(fields, index))
		})
		read = reader(slots)
		delimited_unit(
			(value : Json) -> Bytes {
				values = value |> (values : Array[Json]) { values } & (_) { arrays.of() }
				bytes.concat(arrays.map_indexed(slots, (index, slot) { slot.write(arrays.get(values, index)) }))
			},
			(content : Bytes, level : Int) -> Json {
				by_member = maps.from_array(read(content, level))
				arrays.map(slots, (slot) { maps.get_or(by_member, slot.member, #Null()) })
			},
		)
	 }
	 & ((schemas.#Union(cases), _)) { union_unit(cache, message, cases) }
	 & (_) {
		@if(
			has_only_value(message),
			{
				slot = slot_for(cache, name, "value", shape, arrays.at(message.fields, 0))
				find = finder(arrays.of(slot.query))
				delimited_unit(
					(value : Json) -> Bytes { slot.write(#Some(value)) },
					(content : Bytes, level : Int) -> Json {
						slot.read(arrays.at(find(content), 0), level) |> options.default_value(#Null())
					},
				)
			},
			refuse_type(name, shape, #Reference(name)),
		)
	 }
}

union_unit = (cache : #UnitCache, message : #Message, cases : Array[(String, schemas.Shape)]) -> #Unit {
	Case = (name = String, number = Int, unit = #Unit, is_empty = Bool)
	all_cases = arrays.map(cases, ((case, shape)) -> Case {
		field = field_in(message, case)
		(
			name     = case,
			number   = field.number,
			unit     = unit_of(cache, shape, field.type, message.name <> "." <> field.name),
			is_empty = schemas.is_nothing(shape),
		)
	})
	find = finder(arrays.map(all_cases, (case) { query_for(case.number, case.unit) }))
	delimited_unit(
		(value : Json) -> Bytes {
			name = json.get(value, "$type") |> options.default_value(value)
			arrays.find(all_cases, (case) { name == case.name })
			|> (#Some(case)) { tagged(case.number, case.unit.kind, case.unit.write(value)) }
			 & (#None()) { reject_data("'" <> message.name <> "' has no case '" <> schemas.to_text(name) <> "'.") }
		},
		(content : Bytes, level : Int) -> Json {
			// Of several cases, the last one counts.
			arrays.max_by(arrays.zip(all_cases, find(content)), ((_, occurrence)) { occurrence.place })
			|> options.flat_map(((case, occurrence)) {
				options.map(value_of(case.unit, occurrence, level), (value : Json) -> Json {
					value
					|> (members : #Map[String, Json]) {
						@if(case.is_empty, case.name, maps.insert(members, "$type", case.name))
					}
					 & (_) { #Null() }
				})
			})
			|> options.default_value(#Null())
		},
	)
}

field_in = (message : #Message, member : String) -> #Field {
	arrays.find(message.fields, (field) { field.name == member })
	|> (#None()) { arrays.find(message.fields, (field) { definitions.is_same(field.name, member) }) }
	 & (exact) { exact }
	|> (#Some(field)) { field }
	 & (#None()) {
		panic("protobuf.message: the message '" <> message.name <> "' has no field for '" <> member <> "'.")
	 }
}

slot_of = (cache : #UnitCache, message : #Message, (member : String, shape : schemas.Shape)) -> #Slot {
	slot_for(cache, message.name, member, shape, field_in(message, member))
}

// What reads the members of the data that a message has.
reader = (slots : Array[#Slot]) -> (Bytes, Int) <- (#Fail[#InvalidEncoding]) -> Array[(String, Json)] {
	find = finder(arrays.map(slots, (slot) { slot.query }))
	has_choices = arrays.exists(slots, (slot) { options.is_some(slot.choice) })
	(content : Bytes, level : Int) -> Array[(String, Json)] {
		all = arrays.zip(slots, find(content))
		// Of several fields of a choice, the last one counts.
		loses = (slot : #Slot, occurrence : #Occurrence) -> Bool {
			has_choices && options.is_some(slot.choice)
				&& arrays.exists(all, ((other, later)) { other.choice == slot.choice && later.place > occurrence.place })
		}
		arrays.choose(all, ((slot, occurrence)) {
			@if(
				loses(slot, occurrence),
				#None(),
				options.map(slot.read(occurrence, level), (value) { (slot.member, value) }),
			)
		})
	}
}

slot_for = (cache : #UnitCache, message : String, member : String, shape : schemas.Shape, field : #Field) -> #Slot {
	place = message <> "." <> field.name
	can_be_absent = schemas.is_omissible(shape)
	inner = required(shape)
	slot = (
		query : #Query,
		write : (Json) <- (#Fail[schemas.#Invalid]) -> Bytes,
		read  : (#Occurrence, Int) <- (#Fail[#InvalidEncoding]) -> Option[Json],
	) -> #Slot {
		#Slot(
			member = member,
			query  = query,
			choice = field.choice,
			write = (value : Option[Json]) -> Bytes {
				value
				|> (#None()) { bytes.empty() }
				 & (#Some(#Null()) ? can_be_absent) { bytes.empty() }
				 & (#Some(present)) { write(present) }
			},
			read = read,
		)
	}
	(field.type, field.label, schemas.plain(inner))
	|> ((#Dictionary(key, value), _, schemas.#Dictionary(element))) {
		entries_slot(cache, element, key, value, field.number, place, can_be_absent, slot)
	}
	 & ((_, "repeated", schemas.#Sequence(element))) {
		unit = unit_of(cache, element, field.type, place)
		slot(
			#Query(number = field.number, kind = unit.kind, is_repeated = #True()),
			(value : Json) -> Bytes {
				items = arrays.map(value |> (items : Array[Json]) { items } & (_) { arrays.of() }, unit.write)
				@if(
					field.is_packed,
					@if(arrays.is_empty(items), bytes.empty(), tagged(field.number, length_kind, bytes.concat(items))),
					bytes.concat(arrays.map(items, (item) { tagged(field.number, unit.kind, item) })),
				)
			},
			(occurrence : #Occurrence, level : Int) -> Option[Json] {
				items : Array[Json] = @if(
					unit.kind == length_kind,
					arrays.map(occurrence.contents, (content) { unit.read(number = 0, content = content, level = level) }),
					arrays.map(occurrence.numbers, (number) {
						unit.read(number = number, content = bytes.empty(), level = level)
					}),
				)
				@if(can_be_absent && arrays.is_empty(items), #None(), #Some(items))
			},
		)
	 }
	 & ((_ : #Dictionary, _, _)) { refuse_type(place, inner, field.type) }
	 & ((_, "repeated", _)) { refuse_type(place, inner, field.type, is_repeated = #True()) }
	 & (_) {
		unit = unit_of(cache, inner, field.type, place)
		// A field that is always there is not written when it has the value that it has anyway.
		is_implied = field.label == "plain" && unit.absent != #None()
		slot(
			query_for(field.number, unit),
			(value : Json) -> Bytes {
				content = unit.write(value)
				is_usual = is_implied && @if(unit.kind == length_kind, bytes.is_empty(content), is_zero(content))
				@if(is_usual, bytes.empty(), tagged(field.number, unit.kind, content))
			},
			(occurrence : #Occurrence, level : Int) -> Option[Json] {
				value_of(unit, occurrence, level)
				|> (#None() ? is_implied && not(can_be_absent)) { unit.absent }
				 & (value) { value }
			},
		)
	 }
}

// The shape without what allows null.
required : (schemas.Shape) -> schemas.Shape =
	  (schemas.#Nullable(inner)) { required(inner) }
	& (schemas.#Noted(inner, schemas.#Default(_))) { required(inner) }
	& (schemas.#Noted(inner, note)) { schemas.#Noted(required(inner), note) }
	& (shape) { shape }

// A field with values by their keys. Each is a message of its own with the key and the value.
entries_slot = (
	cache         : #UnitCache,
	element       : schemas.Shape,
	key           : definitions.Scalar,
	value         : definitions.Scalar | #Reference,
	number        : Int,
	place         : String,
	can_be_absent : Bool,
	slot : (
		#Query,
		(Json) <- (#Fail[schemas.#Invalid]) -> Bytes,
		(#Occurrence, Int) <- (#Fail[#InvalidEncoding]) -> Option[Json],
	) -> #Slot,
) -> #Slot {
	unit = unit_of(cache, element, value, place)
	key_unit = key
		|> ("string") { text_unit }
		 & ("bool") { bool_unit }
		 & (integer : IntegerType) { integer_unit(integer, place) }
		 // Protocol Buffers has no other keys, and these are written as integers.
		 & (_ : "double" | "float" | "bytes") { integer_unit("int64", place) }
	key_of = (name : String) -> Json {
		key
		|> ("string") { name }
		 & ("bool") { name == "true" }
		 & (_) {
			strings.parse_int(name)
			|> (#Some(number)) { number }
			 & (#None()) { reject_data("'" <> place <> "' has integers as keys, but found '" <> name <> "'.") }
		 }
	}
	find = finder(arrays.of(query_for(1, key_unit), query_for(2, unit)))
	slot(
		#Query(number = number, kind = length_kind, is_repeated = #True()),
		(value : Json) -> Bytes {
			entries = value |> (entries : #Map[String, Json]) { maps.to_array(entries) } & (_) { arrays.of() }
			bytes.concat(arrays.map(entries, ((name : String, content : Json)) -> Bytes {
				key_field = tagged(1, key_unit.kind, key_unit.write(key_of(name)))
				value_field = tagged(2, unit.kind, unit.write(content))
				tagged(number, length_kind, bytes.concat(arrays.of(key_field, value_field)))
			}))
		},
		(occurrence : #Occurrence, level : Int) -> Option[Json] {
			entries = arrays.map(occurrence.contents, (content : Bytes) -> (String, Json) {
				parts = find(content)
				read = (part : #Unit, index : Int) -> Json {
					value_of(part, arrays.at(parts, index), level)
					|> (#Some(value)) { value }
					 & (#None()) {
						options.default_with(part.absent, () {
							part.read(number = 0, content = bytes.empty(), level = level)
						})
					 }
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
value_bytes : (Json) <- (#Fail[schemas.#Invalid]) -> Bytes =
	  (#Null()) { tagged(1, varint_kind, varint(0)) }
	& (value : Int) { tagged(2, eight_byte_kind, eight_bytes(bits_of(to_float(value)))) }
	& (value : Float) { tagged(2, eight_byte_kind, eight_bytes(bits_of(value))) }
	& (value : String) { tagged(3, length_kind, encoding.to_utf8(value)) }
	& (value : Bool) { tagged(4, varint_kind, varint(@if(value, 1, 0))) }
	& (value : #Map[String, Json]) { tagged(5, length_kind, struct_bytes(value)) }
	& (value : Array[Json]) { tagged(6, length_kind, list_bytes(value)) }

struct_bytes : (Json) <- (#Fail[schemas.#Invalid]) -> Bytes =
	  (value : #Map[String, Json]) {
		bytes.concat(arrays.map(maps.to_array(value), ((name : String, member : Json)) -> Bytes {
			name_field = tagged(1, length_kind, encoding.to_utf8(name))
			value_field = tagged(2, length_kind, value_bytes(member))
			tagged(1, length_kind, bytes.concat(arrays.of(name_field, value_field)))
		}))
	  }
	& (value) { reject_data("'google.protobuf.Struct' holds an object, but found " <> json.kind(value) <> ".") }

list_bytes : (Json) <- (#Fail[schemas.#Invalid]) -> Bytes =
	  (value : Array[Json]) {
		bytes.concat(arrays.map(value, (item : Json) -> Bytes { tagged(1, length_kind, value_bytes(item)) }))
	  }
	& (value) { reject_data("'google.protobuf.ListValue' holds an array, but found " <> json.kind(value) <> ".") }

// The fields of a value: null, a number, a text, a truth, an object, and an array.
find_value = finder(arrays.of(
	#Query(number = 1, kind = varint_kind, is_repeated = #False()),
	#Query(number = 2, kind = eight_byte_kind, is_repeated = #False()),
	#Query(number = 3, kind = length_kind, is_repeated = #False()),
	#Query(number = 4, kind = varint_kind, is_repeated = #False()),
	#Query(number = 5, kind = length_kind, is_repeated = #True()),
	#Query(number = 6, kind = length_kind, is_repeated = #True()),
))

value_from = (message : Bytes, level : Int) -> Json {
	arrays.max_by(arrays.indexed(find_value(message)), ((_, occurrence)) { occurrence.place })
	|> (#Some((index, occurrence)) ? occurrence.place > 0) {
		index
		|> (1) {
			real = real_of(occurrence.number)
			// Data that was an integer is one again.
			is_whole = real >= -9007199254740992.0 && real <= 9007199254740992.0 && to_float(to_int(real)) == real
			@if(is_whole, to_int(real), real)
		}
		 & (2) { text_of(occurrence.content) }
		 & (3) { occurrence.number != 0 }
		 & (4) { struct_from(content_of(occurrence), next_level(level)) }
		 & (5) { list_from(content_of(occurrence), next_level(level)) }
		 & (_) { #Null() }
	}
	 & (_) { #Null() }
}

// The entries of an object, and the items of an array.
find_items = finder(arrays.of(#Query(number = 1, kind = length_kind, is_repeated = #True())))

find_entry = finder(arrays.of(
	#Query(number = 1, kind = length_kind, is_repeated = #False()),
	#Query(number = 2, kind = length_kind, is_repeated = #True()),
))

struct_from = (message : Bytes, level : Int) -> Json {
	maps.from_array(arrays.map(arrays.at(find_items(message), 0).contents, (entry) {
		occurrences = find_entry(entry)
		name = text_of(arrays.at(occurrences, 0).content)
		(name, value_from(content_of(arrays.at(occurrences, 1)), next_level(level)))
	}))
}

list_from = (message : Bytes, level : Int) -> Json {
	arrays.map(arrays.at(find_items(message), 0).contents, (item) { value_from(item, next_level(level)) })
}
