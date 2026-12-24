// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

/// The library that compiled programs reference. Section 5 of SPEC.md defines the behavior.
namespace I.Runtime

open System
open System.Collections.Concurrent
open System.Diagnostics
open System.IO
open System.Globalization
open System.Runtime.ExceptionServices
open System.Text
open System.Threading

/// The program cannot continue: panic, overflow, division by zero, or misuse of a continuation [5.3].
type ProgramStoppedException(message: string) =
    inherit Exception(message)

/// The signal that stops the current thread at its next wait. The tasks of 'std/tasks' have one; a region that waits
/// observes it, so that a task that is no longer wanted ends.
type Cancellation private () =
    [<ThreadStatic; DefaultValue>]
    static val mutable private current: CancellationToken

    static member Current
        with get () = Cancellation.current
        and set (value: CancellationToken) = Cancellation.current <- value

    /// Waits for a number of milliseconds, or until the current task is cancelled.
    static member Sleep(milliseconds: int64) =
        if milliseconds > 0L then
            let token = Cancellation.current
            if token.CanBeCanceled then
                if token.WaitHandle.WaitOne(TimeSpan.FromMilliseconds(double milliseconds)) then
                    token.ThrowIfCancellationRequested()
            else Thread.Sleep(TimeSpan.FromMilliseconds(double milliseconds))

/// An immutable sequence of bytes: what 'std/bytes' names 'Bytes', and what a 'byte[]' of .NET is in i. It takes one
/// byte of memory for each byte, and a slice shares the memory of what it is a part of.
[<Sealed>]
type Bytes private (memory: ReadOnlyMemory<byte>) =
    static let empty = Bytes(ReadOnlyMemory<byte>.Empty)

    static member Empty = empty
    member _.Memory = memory
    member _.Length = memory.Length

    /// The bytes of an array that nothing changes from now on. It is not copied.
    static member Own(array: byte[]) = if array.Length = 0 then empty else Bytes(ReadOnlyMemory array)

    /// A copy of bytes that their owner can change.
    static member Copy(source: ReadOnlyMemory<byte>) = Bytes.Own(source.ToArray())

    /// The bytes from 'start', which the caller keeps inside the sequence.
    member _.Slice(start: int, number: int) = if number = 0 then empty else Bytes(memory.Slice(start, number))

    override _.Equals(other: obj | null) =
        match other with
        | :? Bytes as bytes -> memory.Span.SequenceEqual(bytes.Memory.Span)
        | _ -> false

    override _.GetHashCode() =
        let mutable hash = HashCode()
        hash.AddBytes(memory.Span)
        hash.ToHashCode()

    /// The bytes as i source text, which is what 'show' writes.
    override _.ToString() =
        let text = Text.StringBuilder("bytes.of_array(arrays.of(")
        let span = memory.Span
        for i in 0 .. span.Length - 1 do
            if i > 0 then text.Append(", ") |> ignore
            text.Append(int span[i]) |> ignore
        text.Append("))").ToString()

[<AutoOpen>]
module internal Boxing =
    /// Boxes a value. i values are never null.
    let inline boxed (value: 'T) : obj = nonNull (box value)

/// The constructor and keys of a set. Shapes are interned, so equal shapes are the same object.
[<Sealed; AllowNullLiteral>]
type Shape private (constructorId: int, name: string, positions: int, labels: string[]) =
    static let shapes = ConcurrentDictionary<struct (int * int * string), Shape>()

    /// Zero for a plain set.
    member _.ConstructorId = constructorId
    member _.Name = name
    /// The number of positional elements.
    member _.Positions = positions
    /// The labels in ordinal order, or an empty array.
    member _.Labels = labels
    member _.Count = positions + labels.Length

    member _.IndexOfLabel(label: string) = Array.IndexOf(labels, label)

    /// The labels are separated by '\n' so that a shape can be named by constants in IL.
    static member Get(constructorId: int, name: string, positions: int, labels: string) : Shape =
        shapes.GetOrAdd(
            struct (constructorId, positions, labels),
            fun _ ->
                let labels = if labels = "" then [||] else labels.Split '\n'
                Shape(constructorId, name, positions, labels))

/// A set value. It is immutable.
[<Sealed>]
type SetValue(shape: Shape, fields: obj[]) =
    member _.Shape = shape
    member _.Fields = fields

/// How a set pattern takes a set whose keys are not its own: by the names of its positions, and without the keys that
/// have defaults [4.16].
[<Sealed>]
type Parameters(shape: Shape, names: string, optional: string, further: int) =
    /// The name of each position, or an empty string.
    let names = names.Split '\n'

    /// The shape of the set that has exactly the keys of the pattern.
    member _.Shape = shape

    /// Returns the set with the keys of the pattern, with null at each key that is left out, or null if the pattern
    /// does not take the value. 'further' is 1 if the pattern binds further positions, and 2 if it ignores what it
    /// does not take.
    member _.Arrange(value: obj) : obj | null =
        match value with
        | :? SetValue as d when d.Shape.ConstructorId = shape.ConstructorId ->
            if d.Shape = shape then value
            else
                let count = shape.Positions
                let fields: obj[] = Array.zeroCreate shape.Count
                let mutable taken = true
                for i in 0 .. d.Shape.Labels.Length - 1 do
                    let label = d.Shape.Labels[i]
                    let at =
                        match shape.IndexOfLabel label with
                        | -1 when count > 0 -> Array.IndexOf(names, label)
                        | -1 -> -1
                        | index -> count + index
                    if at >= 0 then fields[at] <- d.Fields[d.Shape.Positions + i]
                    elif further <> 2 then taken <- false
                let extra = Collections.Generic.List<obj>()
                let mutable next = 0
                for i in 0 .. d.Shape.Positions - 1 do
                    while next < count && not (isNull (box fields[next])) do next <- next + 1
                    if next < count then fields[next] <- d.Fields[i]
                    elif further = 1 then extra.Add d.Fields[i]
                    elif further = 0 then taken <- false
                for i in 0 .. fields.Length - 1 do
                    if isNull (box fields[i]) && optional[i] <> '1' then taken <- false
                if not taken then null
                elif extra.Count = 0 then box (SetValue(shape, fields))
                else
                    let labels = String.Join("\n", shape.Labels)
                    let longer = Shape.Get(shape.ConstructorId, shape.Name, count + extra.Count, labels)
                    let positions = Array.append (Array.sub fields 0 count) (extra.ToArray())
                    box (SetValue(longer, Array.append positions (Array.sub fields count shape.Labels.Length)))
        | _ -> null

    /// The argument of a function with the keys of its parameters.
    member x.Take(value: SetValue) : SetValue =
        if value.Shape = shape then value
        else
            match x.Arrange value with
            | null -> raise (ProgramStoppedException "No branch of a function takes its argument.")
            | arranged -> arranged :?> SetValue

/// The services that are in scope, innermost first [5.2].
[<Sealed; AllowNullLiteral>]
type Services(constructorId: int, value: obj, next: Services) =
    member private _.Id = constructorId
    member private _.Value = value
    member private _.Next = next

    static member Find(services: Services, constructorId: int) : obj =
        let mutable s = services
        while not (isNull s) && s.Id <> constructorId do s <- s.Next
        if isNull s then raise (ProgramStoppedException "A required service is missing.")
        s.Value

    /// Adds each element of a set as a service.
    static member Provide(services: Services, given: SetValue) : Services =
        let mutable result = services
        for field in given.Fields do
            result <- Services((field :?> SetValue).Shape.ConstructorId, field, result)
        result

module private Arguments =
    let private shapes = Array.init 4 (fun n -> Shape.Get(0, "", n, ""))

    let pack (values: obj[]) = SetValue(shapes[values.Length], values)

/// A function value. A call passes the services of the caller, and either the arguments as one set, or, for
/// up to three positional arguments, the arguments themselves, which avoids the set.
[<AbstractClass>]
type Function() =
    abstract Invoke: arguments: SetValue * services: Services -> obj

    abstract Apply0: services: Services -> obj
    default this.Apply0 services = this.Invoke(Arguments.pack [||], services)

    abstract Apply1: a: obj * services: Services -> obj
    default this.Apply1(a, services) = this.Invoke(Arguments.pack [| a |], services)

    abstract Apply2: a: obj * b: obj * services: Services -> obj
    default this.Apply2(a, b, services) = this.Invoke(Arguments.pack [| a; b |], services)

    abstract Apply3: a: obj * b: obj * c: obj * services: Services -> obj
    default this.Apply3(a, b, c, services) = this.Invoke(Arguments.pack [| a; b; c |], services)

type private Lambda(body: Func<SetValue, Services, obj>) =
    inherit Function()
    override _.Invoke(arguments, services) = body.Invoke(arguments, services)

type private Constructor(shape: Shape) =
    inherit Function()
    override _.Invoke(arguments, _) = boxed (SetValue(shape, arguments.Fields))

type private ArrayOfPositions() =
    inherit Function()
    override _.Invoke(arguments, _) = boxed (Array.sub arguments.Fields 0 arguments.Shape.Positions)

/// Builds a set that contains spread values.
[<Sealed>]
type SetBuilder() =
    let positional = Collections.Generic.List<obj>()
    let labeled = Collections.Generic.SortedDictionary<string, obj>(StringComparer.Ordinal)

    member _.Add(value: obj) = positional.Add value
    member _.AddLabel(label: string, value: obj) = labeled[label] <- value

    /// Adds the keys of a set, or the elements of an array at the next positions.
    member _.Spread(value: obj) =
        match value with
        | :? (obj[]) as items -> positional.AddRange items
        | _ ->
            let other = value :?> SetValue
            let shape = other.Shape
            for i in 0 .. shape.Positions - 1 do positional.Add other.Fields[i]
            for i in 0 .. shape.Labels.Length - 1 do labeled[shape.Labels[i]] <- other.Fields[shape.Positions + i]

    member _.Build() : SetValue =
        let shape = Shape.Get(0, "", positional.Count, String.Join("\n", labeled.Keys))
        SetValue(shape, Array.append (positional.ToArray()) (Seq.toArray labeled.Values))

/// Operations that compiled code calls directly.
[<AbstractClass; Sealed>]
type Operations private () =
    static let smallIntegers = Array.init 1280 (fun i -> boxed (int64 (i - 256)))

    /// The constructor IDs of the predefined types. The compiler uses the same numbers.
    static let trueShape = Shape.Get(1, "#True", 0, "")
    static let falseShape = Shape.Get(2, "#False", 0, "")
    static let trueValue = boxed (SetValue(trueShape, [||]))
    static let falseValue = boxed (SetValue(falseShape, [||]))
    static let unitValue = boxed (SetValue(Shape.Get(0, "", 0, ""), [||]))

    static member True = trueValue
    static member False = falseValue
    static member Unit = unitValue

    static member Int(value: int64) : obj =
        if value >= -256L && value < 1024L then smallIntegers[int value + 256] else boxed value

    static member Bool(value: bool) : obj = if value then trueValue else falseValue
    static member IsTrue(value: obj) : bool = (value :?> SetValue).Shape.ConstructorId = 1

    static member Add(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x -> Operations.Int(Checked.(+) x (b :?> int64))
        | _ -> boxed ((a :?> double) + (b :?> double))

    static member Subtract(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x -> Operations.Int(Checked.(-) x (b :?> int64))
        | _ -> boxed ((a :?> double) - (b :?> double))

    static member Multiply(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x -> Operations.Int(Checked.(*) x (b :?> int64))
        | _ -> boxed ((a :?> double) * (b :?> double))

    static member Divide(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x ->
            let y = b :?> int64
            if y = -1L then Operations.Int(Checked.(~-) x) else Operations.Int(x / y)
        | _ -> boxed ((a :?> double) / (b :?> double))

    static member Remainder(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x ->
            let y = b :?> int64
            // MinValue % -1 overflows in .NET, but the remainder is zero.
            if y = -1L then Operations.Int 0L else Operations.Int(x % y)
        | _ -> boxed ((a :?> double) % (b :?> double))

    static member Negate(a: obj) : obj =
        match a with
        | :? int64 as x -> Operations.Int(Checked.(~-) x)
        | _ -> boxed (-(a :?> double))

    static member Less(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x -> Operations.Bool(x < (b :?> int64))
        | _ -> Operations.Bool((a :?> double) < (b :?> double))

    static member LessOrEqual(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x -> Operations.Bool(x <= (b :?> int64))
        | _ -> Operations.Bool((a :?> double) <= (b :?> double))

    static member Greater(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x -> Operations.Bool(x > (b :?> int64))
        | _ -> Operations.Bool((a :?> double) > (b :?> double))

    static member GreaterOrEqual(a: obj, b: obj) : obj =
        match a with
        | :? int64 as x -> Operations.Bool(x >= (b :?> int64))
        | _ -> Operations.Bool((a :?> double) >= (b :?> double))

    // Literal patterns compare without the general equality. A value of another type does not match.
    static member IsInt(value: obj, literal: int64) : bool =
        match value with
        | :? int64 as x -> x = literal
        | _ -> false

    static member IsFloat(value: obj, literal: double) : bool =
        match value with
        | :? double as x -> x = literal
        | _ -> false

    static member IsString(value: obj, literal: string) : bool =
        match value with
        | :? string as x -> String.Equals(x, literal, StringComparison.Ordinal)
        | _ -> false

    /// Structural equality. Functions and .NET objects compare with Object.Equals [5.2].
    static member AreEqual(a: obj, b: obj) : bool =
        match a with
        | :? int64 as x -> Operations.IsInt(b, x)
        | :? string as x -> Operations.IsString(b, x)
        | _ -> Operations.AreStructurallyEqual(a, b)

    static member private AreStructurallyEqual(a: obj, b: obj) : bool =
        // Use an explicit stack, so that long lists do not exhaust the call stack.
        let pending = Collections.Generic.Stack<struct (obj * obj)>()
        pending.Push(struct (a, b))
        let mutable equal = true
        while equal && pending.Count > 0 do
            let struct (x, y) = pending.Pop()
            match x, y with
            | (:? SetValue as p), (:? SetValue as q) ->
                if p.Shape <> q.Shape then equal <- false
                else for i in p.Fields.Length - 1 .. -1 .. 0 do pending.Push(struct (p.Fields[i], q.Fields[i]))
            | (:? (obj[]) as p), (:? (obj[]) as q) ->
                if p.Length <> q.Length then equal <- false
                else for i in p.Length - 1 .. -1 .. 0 do pending.Push(struct (p[i], q[i]))
            // IEEE 754: NaN is not equal to itself.
            | (:? double as p), (:? double as q) -> equal <- p = q
            | _ -> equal <- Object.Equals(x, y)
        equal

    /// A number that equal values share. It is the same in every run.
    static member Hash(value: obj) : int64 =
        // SplitMix64, so that consecutive inputs give unrelated numbers.
        let mix (x: uint64) =
            let x = (x ^^^ (x >>> 30)) * 0xBF58476D1CE4E5B9UL
            let x = (x ^^^ (x >>> 27)) * 0x94D049BB133111EBUL
            x ^^^ (x >>> 31)
        let mutable result = 0x9E3779B97F4A7C15UL
        let add (x: uint64) = result <- mix (result + x)
        // FNV-1a, because .NET gives a string another hash code in every run.
        let text (s: string) =
            let mutable h = 0xCBF29CE484222325UL
            for c in s do h <- (h ^^^ uint64 c) * 0x100000001B3UL
            add h
        let pending = Collections.Generic.Stack<obj>()
        pending.Push value
        while pending.Count > 0 do
            match pending.Pop() with
            | :? int64 as n -> add (uint64 n)
            // Zero and negative zero are equal.
            | :? double as d -> add (if d = 0.0 then 0UL else uint64 (BitConverter.DoubleToInt64Bits d))
            | :? string as s -> text s
            | :? Bytes as b ->
                let span = b.Memory.Span
                let mutable h = 0xCBF29CE484222325UL
                for i in 0 .. span.Length - 1 do h <- (h ^^^ uint64 span[i]) * 0x100000001B3UL
                add h
                add (uint64 span.Length)
            | :? SetValue as d ->
                add (uint64 d.Shape.ConstructorId)
                add (uint64 d.Shape.Positions)
                for label in d.Shape.Labels do text label
                for field in d.Fields do pending.Push field
            | :? (obj[]) as items ->
                add (uint64 items.Length)
                for item in items do pending.Push item
            | other -> add (uint64 (other.GetHashCode()))
        int64 result

    static member Equal(a: obj, b: obj) : obj = Operations.Bool(Operations.AreEqual(a, b))
    static member NotEqual(a: obj, b: obj) : obj = Operations.Bool(not (Operations.AreEqual(a, b)))
    static member Concat(a: obj, b: obj) : obj = boxed (String.Concat(a :?> string, b :?> string))

    static member Position(value: obj, index: int) : obj = (value :?> SetValue).Fields[index]

    static member Label(value: obj, label: string) : obj =
        let data = value :?> SetValue
        data.Fields[data.Shape.Positions + data.Shape.IndexOfLabel label]

    /// Matches a set pattern that ends with '..'.
    static member HasKeys(value: obj, constructorId: int, positions: int, labels: string) : bool =
        match value with
        | :? SetValue as d ->
            d.Shape.ConstructorId = constructorId
            && d.Shape.Positions >= positions
            && (labels = "" || labels.Split '\n' |> Array.forall (fun l -> d.Shape.IndexOfLabel l >= 0))
        | _ -> false

    /// Whether a value is a plain set with these labels and, if 'exact', this number of positions, or else at least it.
    static member IsSet(value: obj, positions: int, labels: string, exact: bool) : bool =
        match value with
        | :? SetValue as d ->
            d.Shape.ConstructorId = 0
            && (if exact then d.Shape.Positions = positions else d.Shape.Positions >= positions)
            && String.Join("\n", d.Shape.Labels) = labels
        | _ -> false

    /// The positions of a set from 'first' on, as an array.
    static member ArrayFrom(value: obj, first: int) : obj =
        let data = value :?> SetValue
        boxed (Array.sub data.Fields first (data.Shape.Positions - first))

    /// The positions of a set from 'first' on, as a set.
    static member Rest(value: obj, first: int) : obj =
        let data = value :?> SetValue
        if first = 0 && data.Shape.Labels.Length = 0 then value
        else
            let items = Array.sub data.Fields first (data.Shape.Positions - first)
            boxed (SetValue(Shape.Get(0, "", items.Length, ""), items))

    /// Whether every value of a set with positions passes a test.
    static member All(value: obj, test: Func<obj, bool>) : bool = Array.forall test.Invoke (value :?> SetValue).Fields

    /// Whether every element of an array passes a test.
    static member AllElements(value: obj, test: Func<obj, bool>) : bool = Array.forall test.Invoke (value :?> obj[])

    static member Constructor(shape: Shape) : Function = Constructor shape

    /// The function that makes an array of the positions of its argument.
    static member ArrayOfPositions : Function = ArrayOfPositions()

    static member NoMatch() : exn = ProgramStoppedException "No pattern matched. This is a compiler defect."

    static member Panic(message: string) : obj = raise (ProgramStoppedException message)

/// Marks a parameter of a method of a foreign region that receives a service of the caller [6.4].
[<AttributeUsage(AttributeTargets.Parameter)>]
type NeedAttribute() =
    inherit Attribute()

/// Converts arrays between i and .NET. Arrays are copied, because i values cannot change.
type Conversions =
    static member ToClr(value: obj, target: Type) : obj =
        if target = typeof<obj> then value
        else
        match value with
        | :? int64 as n when target <> typeof<int64> -> Convert.ChangeType(n, target, Globalization.CultureInfo.InvariantCulture)
        | :? double as d when target = typeof<single> -> boxed (single d)
        | :? SetValue as d when target = typeof<bool> -> boxed (d.Shape.ConstructorId = 1)
        // .NET can change what it receives, so it receives a copy.
        | :? Bytes as b when target = typeof<byte[]> -> boxed (b.Memory.ToArray())
        // The arrays that are common need no reflection.
        | :? (obj[]) as items when target = typeof<int64[]> -> boxed (Array.map (fun (item: obj) -> item :?> int64) items)
        | :? (obj[]) as items when target = typeof<string[]> -> boxed (Array.map (fun (item: obj) -> item :?> string) items)
        | :? (obj[]) as items when target.IsSZArray ->
            let inner = nonNull (target.GetElementType())
            let result = Array.CreateInstance(inner, items.Length)
            for i in 0 .. items.Length - 1 do result.SetValue(Conversions.ToClr(items[i], inner), i)
            boxed result
        | _ -> value

    /// A value of a type parameter, which is an i value already.
    static member Opaque(value: objnull) : obj =
        match value with
        | null -> raise (ProgramStoppedException "A .NET member returned null.")
        | v -> v

    static member FromClr(value: objnull) : obj =
        match value with
        | null -> raise (ProgramStoppedException "A .NET member returned null.")
        | :? (byte[]) as items -> boxed (Bytes.Copy(ReadOnlyMemory items))
        // The arrays that are common need no reflection.
        | :? (int64[]) as items -> boxed (Array.map (fun n -> Operations.Int n) items)
        | :? (string[]) as items -> boxed (Array.map (fun (s: string) -> Conversions.Opaque s) items)
        | :? bool as b -> Operations.Bool b
        | :? int as n -> Operations.Int(int64 n)
        | :? int16 as n -> Operations.Int(int64 n)
        | :? sbyte as n -> Operations.Int(int64 n)
        | :? byte as n -> Operations.Int(int64 n)
        | :? uint16 as n -> Operations.Int(int64 n)
        | :? uint32 as n -> Operations.Int(int64 n)
        | :? uint64 as n -> Operations.Int(Checked.int64 n)
        | :? single as f -> boxed (double f)
        | :? string as s -> boxed s
        | :? int64 as n -> Operations.Int n
        | :? double as d -> boxed d
        | :? Array as items -> boxed [| for item in items -> Conversions.FromClr item |]
        | :? Delegate as d -> boxed (DelegateFunction d)
        | other -> other

/// A delegate that .NET code passes to i.
and private DelegateFunction(target: Delegate) =
    inherit Function()

    let result (value: objnull) : obj =
        match value with
        | :? (obj[]) as items -> boxed items
        | other -> Conversions.FromClr other

    override _.Apply0 services =
        match target with
        | :? Func<obj> as f -> result (f.Invoke())
        | _ -> base.Apply0 services

    override _.Apply1(a, services) =
        match target with
        | :? Func<obj, obj> as f -> result (f.Invoke a)
        | :? Action<obj> as f ->
            f.Invoke a
            Operations.Unit
        | _ -> base.Apply1(a, services)

    override _.Apply2(a, b, services) =
        match target with
        | :? Func<obj, obj, obj> as f -> result (f.Invoke(a, b))
        | _ -> base.Apply2(a, b, services)

    override _.Invoke(arguments, _) =
        let invoke = nonNull (target.GetType().GetMethod "Invoke")
        let values =
            invoke.GetParameters()
            |> Array.mapi (fun i p -> Conversions.ToClr(arguments.Fields[i], p.ParameterType))
        let result =
            try target.DynamicInvoke(Array.map box values)
            with :? Reflection.TargetInvocationException as e when not (isNull e.InnerException) ->
                // A failure or a pause in the delegate must reach the code that handles it.
                ExceptionDispatchInfo.Capture(nonNull e.InnerException).Throw()
                null
        if invoke.ReturnType = typeof<Void> then Operations.Unit else Conversions.FromClr result

module private Show =
    let private escape (s: string) =
        let result = StringBuilder "\""
        for c in s do
            match c with
            | '"' -> result.Append "\\\"" |> ignore
            | '\\' -> result.Append "\\\\" |> ignore
            | '\n' -> result.Append "\\n" |> ignore
            | '\t' -> result.Append "\\t" |> ignore
            | '\r' -> result.Append "\\r" |> ignore
            | _ -> result.Append c |> ignore
        result.Append('"').ToString()

    /// A part of the result: a value to write, or text to write as it is.
    [<Struct>]
    type private Part =
        | Value of item: obj
        | Text of text: string

    let value (root: obj) : string =
        let result = StringBuilder()
        let pending = Collections.Generic.Stack<Part>()
        pending.Push(Value root)
        /// Pushes the elements of a set or of an array, so that they are written in order.
        let enclose (opening: string) (closing: string) (count: int) (label: int -> string) (element: int -> obj) =
            pending.Push(Text closing)
            for i in count - 1 .. -1 .. 0 do
                pending.Push(Value(element i))
                pending.Push(Text(label i))
                if i > 0 then pending.Push(Text ", ")
            result.Append opening |> ignore
        while pending.Count > 0 do
            match pending.Pop() with
            | Text text -> result.Append text |> ignore
            | Value v ->
                match v with
                | :? int64 as n -> result.Append(n.ToString CultureInfo.InvariantCulture) |> ignore
                | :? double as d ->
                    let text = d.ToString("R", CultureInfo.InvariantCulture)
                    result.Append text |> ignore
                    if Double.IsFinite d && text.IndexOfAny([| '.'; 'E' |]) < 0 then result.Append ".0" |> ignore
                | :? string as s -> result.Append(escape s) |> ignore
                // Arrays have no literal, so they show as the call that makes them.
                | :? (obj[]) as items -> enclose "arrays.of(" ")" items.Length (fun _ -> "") (fun i -> items[i])
                | :? SetValue as data ->
                    let shape = data.Shape
                    let label i = if i < shape.Positions then "" else shape.Labels[i - shape.Positions] + " = "
                    enclose (shape.Name + "(") ")" shape.Count label (fun i -> data.Fields[i])
                | :? Function -> result.Append "<function>" |> ignore
                | other -> result.Append(other.ToString()) |> ignore
        result.ToString()

[<AbstractClass; Sealed>]
type Runtime private () =
    static member Panic() : Function =
        Lambda(Func<SetValue, Services, obj>(fun a _ -> Operations.Panic(a.Fields[0] :?> string)))

    static member Show(value: obj) : string = Show.value value

    /// The arguments of the program, after its name. A host that runs a program in its own process sets them.
    static member val Arguments: string[] = Array.skip 1 (Environment.GetCommandLineArgs()) with get, set

    /// Native AOT compiles a program ahead of time, and the source positions of its debug information stay behind.
    static member private HasSourcePositions = Runtime.CompilerServices.RuntimeFeature.IsDynamicCodeSupported

    /// The name of the i function of a frame that has no source position, as in a Native AOT program.
    static member private Function(frame: StackFrame) : string option =
        match DiagnosticMethodInfo.Create frame with
        | null -> None
        | info ->
            // The class of an i function is named after it, followed by '~' and a number. A '$' marks the library.
            let name = info.DeclaringTypeName
            if name.Contains '~' && name[0] <> '$' && info.Name <> "Invoke" && info.Name <> "lambda" then Some info.Name
            else None

    /// The places in i source files at which an exception passed, innermost first. A Native AOT program has no source
    /// positions at run time, so its places are the names of functions.
    static member private Places(error: exn) : string list =
        let places =
            [ for frame in StackTrace(error, true).GetFrames() do
                  match frame.GetFileName() with
                  | null when not Runtime.HasSourcePositions -> yield! Option.toList (Runtime.Function frame)
                  | null -> ()
                  | file when file.EndsWith(".i", StringComparison.Ordinal) ->
                      let relative = Path.GetRelativePath(Environment.CurrentDirectory, file)
                      let shown = if relative.StartsWith("..", StringComparison.Ordinal) then file else relative
                      yield $"{shown}({frame.GetFileLineNumber()},{frame.GetFileColumnNumber()})"
                  | _ -> () ]
        // A recursion repeats one place many times.
        places |> List.fold (fun kept place -> if List.tryHead kept = Some place then kept else place :: kept) [] |> List.rev

    static member Report(error: exn) =
        let message =
            match error with
            | :? InsufficientExecutionStackException -> "The recursion is too deep."
            | e -> e.Message
        eprintfn "Unhandled error: %s" message
        let places = Runtime.Places error
        for place in List.truncate 10 places do eprintfn "    at %s" place
        if places.Length > 10 then eprintfn "    ... and %d more places" (places.Length - 10)

    /// Runs the program on a thread with a large stack, because recursion is the only loop.
    static member Run(body: Func<obj>) : int =
        let mutable code = 0
        let run () =
            try
                match body.Invoke() with
                | :? int64 as n -> code <- int n
                | _ -> ()
            with e ->
                Runtime.Report e
                code <- 134
        Console.OutputEncoding <- Encoding.UTF8
        let thread = Thread(run, 256 * 1024 * 1024)
        thread.Start()
        thread.Join()
        code
