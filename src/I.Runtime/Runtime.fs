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

[<AutoOpen>]
module internal Boxing =
    /// Boxes a value. i values are never null.
    let inline boxed (value: 'T) : obj = nonNull (box value)

/// The constructor and keys of a data value. Shapes are interned, so equal shapes are the same object.
[<Sealed; AllowNullLiteral>]
type Shape private (constructorId: int, name: string, positions: int, labels: string[]) =
    static let shapes = ConcurrentDictionary<struct (int * int * string), Shape>()

    /// Zero for plain data.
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

/// A data value. Data is immutable.
[<Sealed>]
type Data(shape: Shape, fields: obj[]) =
    member _.Shape = shape
    member _.Fields = fields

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

    /// Adds each element of a data value as a service.
    static member Provide(services: Services, given: Data) : Services =
        let mutable result = services
        for field in given.Fields do
            result <- Services((field :?> Data).Shape.ConstructorId, field, result)
        result

module private Arguments =
    let private shapes = Array.init 4 (fun n -> Shape.Get(0, "", n, ""))

    let pack (values: obj[]) = Data(shapes[values.Length], values)

/// A function value. A call passes the services of the caller, and either the arguments as one data value, or, for
/// up to three positional arguments, the arguments themselves, which avoids the data value.
[<AbstractClass>]
type Function() =
    abstract Invoke: arguments: Data * services: Services -> obj

    abstract Apply0: services: Services -> obj
    default this.Apply0 services = this.Invoke(Arguments.pack [||], services)

    abstract Apply1: a: obj * services: Services -> obj
    default this.Apply1(a, services) = this.Invoke(Arguments.pack [| a |], services)

    abstract Apply2: a: obj * b: obj * services: Services -> obj
    default this.Apply2(a, b, services) = this.Invoke(Arguments.pack [| a; b |], services)

    abstract Apply3: a: obj * b: obj * c: obj * services: Services -> obj
    default this.Apply3(a, b, c, services) = this.Invoke(Arguments.pack [| a; b; c |], services)

type private Lambda(body: Func<Data, Services, obj>) =
    inherit Function()
    override _.Invoke(arguments, services) = body.Invoke(arguments, services)

type private Constructor(shape: Shape) =
    inherit Function()
    override _.Invoke(arguments, _) = boxed (Data(shape, arguments.Fields))

/// Builds a data value that contains spread values.
[<Sealed>]
type DataBuilder() =
    let positional = Collections.Generic.List<obj>()
    let labeled = Collections.Generic.SortedDictionary<string, obj>(StringComparer.Ordinal)

    member _.Add(value: obj) = positional.Add value
    member _.AddLabel(label: string, value: obj) = labeled[label] <- value

    member _.Spread(value: obj) =
        let data = value :?> Data
        let shape = data.Shape
        for i in 0 .. shape.Positions - 1 do positional.Add data.Fields[i]
        for i in 0 .. shape.Labels.Length - 1 do labeled[shape.Labels[i]] <- data.Fields[shape.Positions + i]

    member _.Build() : Data =
        let shape = Shape.Get(0, "", positional.Count, String.Join("\n", labeled.Keys))
        Data(shape, Array.append (positional.ToArray()) (Seq.toArray labeled.Values))

/// Operations that compiled code calls directly.
[<AbstractClass; Sealed>]
type Operations private () =
    static let smallIntegers = Array.init 1280 (fun i -> boxed (int64 (i - 256)))

    /// The constructor IDs of the predefined types. The compiler uses the same numbers.
    static let trueShape = Shape.Get(1, "#True", 0, "")
    static let falseShape = Shape.Get(2, "#False", 0, "")
    static let trueValue = boxed (Data(trueShape, [||]))
    static let falseValue = boxed (Data(falseShape, [||]))
    static let unitValue = boxed (Data(Shape.Get(0, "", 0, ""), [||]))

    static member True = trueValue
    static member False = falseValue
    static member Unit = unitValue

    static member Int(value: int64) : obj =
        if value >= -256L && value < 1024L then smallIntegers[int value + 256] else boxed value

    static member Bool(value: bool) : obj = if value then trueValue else falseValue
    static member IsTrue(value: obj) : bool = (value :?> Data).Shape.ConstructorId = 1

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
            | (:? Data as p), (:? Data as q) ->
                if p.Shape <> q.Shape then equal <- false
                else for i in p.Fields.Length - 1 .. -1 .. 0 do pending.Push(struct (p.Fields[i], q.Fields[i]))
            | (:? (obj[]) as p), (:? (obj[]) as q) ->
                if p.Length <> q.Length then equal <- false
                else for i in p.Length - 1 .. -1 .. 0 do pending.Push(struct (p[i], q[i]))
            // IEEE 754: NaN is not equal to itself.
            | (:? double as p), (:? double as q) -> equal <- p = q
            | _ -> equal <- Object.Equals(x, y)
        equal

    static member Equal(a: obj, b: obj) : obj = Operations.Bool(Operations.AreEqual(a, b))
    static member NotEqual(a: obj, b: obj) : obj = Operations.Bool(not (Operations.AreEqual(a, b)))
    static member Concat(a: obj, b: obj) : obj = boxed (String.Concat(a :?> string, b :?> string))

    static member Position(value: obj, index: int) : obj = (value :?> Data).Fields[index]

    static member Label(value: obj, label: string) : obj =
        let data = value :?> Data
        data.Fields[data.Shape.Positions + data.Shape.IndexOfLabel label]

    /// Matches a data pattern that ends with '..'.
    static member HasKeys(value: obj, constructorId: int, positions: int, labels: string) : bool =
        match value with
        | :? Data as d ->
            d.Shape.ConstructorId = constructorId
            && d.Shape.Positions >= positions
            && (labels = "" || labels.Split '\n' |> Array.forall (fun l -> d.Shape.IndexOfLabel l >= 0))
        | _ -> false

    static member Constructor(shape: Shape) : Function = Constructor shape

    static member NoMatch() : exn = ProgramStoppedException "No pattern matched. This is a compiler defect."

    static member Panic(message: string) : obj = raise (ProgramStoppedException message)

/// Marks a parameter of a method of a foreign region that receives a service of the caller [6.4].
[<AttributeUsage(AttributeTargets.Parameter)>]
type NeedAttribute() =
    inherit Attribute()

/// Converts arrays between i and .NET. Arrays are copied, because i values cannot change.
type Conversions =
    static member ToClr(value: obj, target: Type) : obj =
        match value with
        | :? int64 as n when target <> typeof<int64> -> Convert.ChangeType(n, target, Globalization.CultureInfo.InvariantCulture)
        | :? double as d when target = typeof<single> -> boxed (single d)
        | :? Data as d when target = typeof<bool> -> boxed (d.Shape.ConstructorId = 1)
        | :? (obj[]) as items when target.IsSZArray ->
            let inner = nonNull (target.GetElementType())
            let result = Array.CreateInstance(inner, items.Length)
            for i in 0 .. items.Length - 1 do result.SetValue(Conversions.ToClr(items[i], inner), i)
            boxed result
        | _ -> value

    static member FromClr(value: objnull) : obj =
        match value with
        | null -> raise (ProgramStoppedException "A .NET member returned null.")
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

    let rec value (v: obj) : string =
        match v with
        | :? int64 as n -> n.ToString CultureInfo.InvariantCulture
        | :? double as d ->
            let text = d.ToString("R", CultureInfo.InvariantCulture)
            if Double.IsFinite d && text.IndexOfAny([| '.'; 'E' |]) < 0 then text + ".0" else text
        | :? string as s -> escape s
        | :? (obj[]) as items -> "[" + String.Join(", ", Array.map value items) + "]"
        | :? Data as data ->
            let shape = data.Shape
            let elements =
                [ for i in 0 .. shape.Positions - 1 -> value data.Fields[i]
                  for i in 0 .. shape.Labels.Length - 1 -> $"{shape.Labels[i]} = {value data.Fields[shape.Positions + i]}" ]
            shape.Name + "(" + String.Join(", ", elements) + ")"
        | :? Function -> "<function>"
        | other -> other.ToString() |> Option.ofObj |> Option.defaultValue ""

// ---- control transfer [5.4] [5.5] ----

type private EscapeException(tag: obj, value: obj) =
    inherit Exception()
    member _.Tag = tag
    member _.Value = value

/// Unwinds the thread of a coroutine whose continuation can never be resumed.
type private AbandonedException() =
    inherit Exception()

type private Signal =
    | Returned of obj
    | Yielded of obj
    | Failed of ExceptionDispatchInfo

/// A coroutine runs on its own thread. Control moves between the thread and its resumer, never in parallel.
[<Sealed; AllowNullLiteral>]
type private Coroutine() =
    [<ThreadStatic; DefaultValue>]
    static val mutable private current: Coroutine

    let toCoroutine = new SemaphoreSlim(0)
    let toResumer = new SemaphoreSlim(0)
    let mutable signal = Returned Operations.Unit
    let mutable resumeValue: obj = Operations.Unit
    let mutable abandoned = false

    static member Current
        with get () = Coroutine.current
        and set v = Coroutine.current <- v

    /// The coroutine that last resumed this one.
    member val Parent: Coroutine = null with get, set

    member _.Send(s: Signal) =
        signal <- s
        toResumer.Release() |> ignore

    /// Blocks the resumer until the coroutine yields or ends.
    member _.Receive() =
        toResumer.Wait()
        signal

    member _.Resume(value: obj) =
        resumeValue <- value
        toCoroutine.Release() |> ignore

    member _.Abandon() =
        abandoned <- true
        toCoroutine.Release() |> ignore

    /// Blocks the coroutine until it is resumed.
    member _.Suspend() =
        toCoroutine.Wait()
        if abandoned then raise (AbandonedException())
        resumeValue

/// A one-shot continuation. When it is collected without being resumed, the coroutine thread ends.
type private Continuation(coroutine: Coroutine, drive: unit -> obj) =
    inherit Function()
    let mutable used = 0

    override this.Invoke(arguments, _) =
        if Interlocked.Exchange(&used, 1) <> 0 then
            raise (ProgramStoppedException "A continuation can be resumed only once.")
        GC.SuppressFinalize this
        coroutine.Parent <- Coroutine.Current
        coroutine.Resume arguments.Fields[0]
        drive ()

    override _.Finalize() =
        if used = 0 then coroutine.Abandon()

/// The functions that '@extern("i.name")' names.
module private Intrinsics =
    let private define (body: obj[] -> Services -> obj) : Function =
        Lambda(Func<Data, Services, obj>(fun arguments services -> body arguments.Fields services))

    let private call1 (f: obj) (services: Services) (a: obj) = (f :?> Function).Apply1(a, services)
    let private call2 (f: obj) (services: Services) (a: obj) (b: obj) = (f :?> Function).Apply2(a, b, services)

    let private items (v: obj) = v :?> obj[]
    let private integer (v: obj) = v :?> int64

    let private index (value: obj) (length: int) =
        let i = integer value
        if i < 0L || i >= int64 length then raise (ProgramStoppedException $"Index {i} is out of range.")
        int i

    /// escape(body, handle): runs body with an exit function. Calling it ends body, and handle receives the value.
    let private escape (a: obj[]) (services: Services) =
        let tag = obj ()
        let exit = define (fun a _ -> raise (EscapeException(tag, a[0])))
        try call1 a[0] services exit
        with :? EscapeException as e when obj.ReferenceEquals(e.Tag, tag) -> call1 a[1] services e.Value

    /// coroutine(body, done, wait): runs body until it pauses or returns.
    let private coroutine (a: obj[]) (services: Services) =
        let body, finished, waiting = a[0], a[1], a[2]
        let self = Coroutine()
        let pause =
            define (fun a _ ->
                let mutable c = Coroutine.Current
                while not (isNull c) && not (obj.ReferenceEquals(c, self)) do c <- c.Parent
                if isNull c then raise (ProgramStoppedException "'pause' was called outside its coroutine.")
                self.Send(Yielded a[0])
                self.Suspend())
        let rec drive () : obj =
            match self.Receive() with
            | Returned value -> call1 finished services value
            | Yielded value ->
                let resume = Continuation(self, drive)
                call2 waiting services value resume
            | Failed error ->
                error.Throw()
                Operations.Unit
        let run () =
            Coroutine.Current <- self
            try
                try self.Send(Returned(call1 body services pause))
                with
                | :? AbandonedException -> ()
                | e -> self.Send(Failed(ExceptionDispatchInfo.Capture e))
            finally Coroutine.Current <- null
        self.Parent <- Coroutine.Current
        let thread = Thread(run, 16 * 1024 * 1024)
        thread.IsBackground <- true
        thread.Start()
        drive ()

    let private table =
        dict [
            "i.escape", define escape
            "i.coroutine", define coroutine
            "i.map", define (fun a sv -> boxed (items a[0] |> Array.map (call1 a[1] sv)))
            "i.fold",
            define (fun a sv ->
                let mutable state = a[1]
                for x in items a[0] do state <- call2 a[2] sv state x
                state)
            "i.length", define (fun a _ -> Operations.Int(int64 (items a[0]).Length))
            "i.at", define (fun a _ -> let xs = items a[0] in xs[index a[1] xs.Length])
            "i.append", define (fun a _ -> boxed (Array.append (items a[0]) (items a[1])))
            "i.range",
            define (fun a _ ->
                let first, last = integer a[0], integer a[1]
                if last <= first then boxed (Array.empty<obj>)
                else
                    if Checked.(-) last first > int64 Array.MaxLength then
                        raise (ProgramStoppedException "The range is too long.")
                    boxed (Array.init (int (last - first)) (fun i -> Operations.Int(first + int64 i))))
            "i.slice",
            define (fun a _ ->
                let xs = items a[0]
                let start = Math.Clamp(integer a[1], 0L, int64 xs.Length)
                let count = Math.Clamp(integer a[2], 0L, int64 xs.Length - start)
                boxed (Array.sub xs (int start) (int count)))
            "i.show", define (fun a _ -> boxed (Show.value a[0]))
            "i.print",
            define (fun a _ ->
                Console.WriteLine(a[0] :?> string)
                Operations.Unit)
            "i.text",
            define (fun a _ -> boxed (String(items a[0] |> Array.map (fun c -> Checked.uint16 (integer c) |> char))))
            "i.code", define (fun a _ -> boxed ((a[0] :?> string) |> Seq.map (fun c -> Operations.Int(int64 c)) |> Seq.toArray))
            "i.to_int", define (fun a _ -> Operations.Int(Checked.int64 (a[0] :?> double)))
            "i.to_float", define (fun a _ -> boxed (double (integer a[0])))
        ]

    let get name = table[name]

[<AbstractClass; Sealed>]
type Runtime private () =
    static member Intrinsic(name: string) : Function = Intrinsics.get name

    static member Panic() : Function =
        Lambda(Func<Data, Services, obj>(fun a _ -> Operations.Panic(a.Fields[0] :?> string)))

    static member Show(value: obj) : string = Show.value value

    /// The places in i source files at which an exception passed, innermost first.
    static member private Places(error: exn) : string list =
        let places =
            [ for frame in StackTrace(error, true).GetFrames() do
                  match frame.GetFileName() with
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
