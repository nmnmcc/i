// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

/// The library that compiled programs reference. Section 5 of SPEC.md defines the behavior.
namespace I.Runtime

open System
open System.Collections.Concurrent
open System.Collections.Generic
open System.Collections.Immutable
open System.Diagnostics
open System.IO
open System.Globalization
open System.Runtime.ExceptionServices
open System.Runtime.InteropServices
open System.Text
open System.Threading
open System.Threading.Tasks
open Microsoft.FSharp.NativeInterop

// 'stackalloc' shows where the stack of the current thread is.
#nowarn "9"

/// The program cannot continue: panic, overflow, division by zero, or misuse of a continuation [5.3].
type ProgramStoppedException(message: string) =
    inherit Exception(message)

/// A failure on its way to the 'catch' that handles it [5.5]. A module that ends functions in this way derives from it,
/// because every other exception stops the program, apart from the one that ends a cancelled task.
[<AbstractClass>]
type FailureException(message: string) =
    inherit Exception(message)

    /// What was raised, where the failure is one that 'raise' has made.
    abstract Raised: objnull
    default _.Raised = null

/// A value that a function can replace for the task that runs it, and for the tasks that it starts, until it returns,
/// such as the transaction of a database or the span of a trace that they are in.
[<Sealed>]
type Ambient(usual: obj) =
    let replaced = AsyncLocal<obj | null>()

    member _.Value: obj =
        match replaced.Value with
        | null -> usual
        | value -> value

    /// Runs 'body' with 'value' in place of the value. An asynchronous method keeps what it changes to itself.
    member _.During<'T>(value: obj, body: Func<ValueTask<'T>>) : ValueTask<'T> =
        ValueTask<'T>(
            task {
                replaced.Value <- value
                return! body.Invoke()
            }
        )

/// The failures of started tasks that nothing waits for [5.6], which a test collects, so that it fails with them instead
/// of their being written to standard error [5.7]. It flows into the tasks that the test starts, as the values of an
/// 'AsyncLocal' do.
[<Sealed>]
type Unheard private () =
    static let current = AsyncLocal<Unheard | null>()
    let failures = Collections.Generic.Dictionary<obj, string>(HashIdentity.Reference)

    /// What collects for the test that the running code belongs to, if it belongs to one.
    static member Current: Unheard | null = current.Value

    /// Collects from here on the failures of the tasks that the running code starts.
    static member Listen() : Unheard =
        let listener = Unheard()
        current.Value <- listener
        listener

    member _.Add(task: obj, message: string) = lock failures (fun () -> failures[task] <- message)
    member _.Remove(task: obj) = lock failures (fun () -> failures.Remove task |> ignore)
    member _.Messages: string[] = lock failures (fun () -> Array.ofSeq failures.Values)

/// An immutable sequence of bytes: what 'std/data/bytes' names 'Bytes', and what a 'byte[]' of .NET is in i. It takes one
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
        let text = Text.StringBuilder("bytes.from_array(arrays.of(")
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

    /// What 'show' writes for a value, if the module of the constructor says it with 'to_source'.
    member val Source: Func<obj, string> | null = null with get, set

    member _.IndexOfLabel(label: string) = Array.IndexOf(labels, label)

    /// The labels are separated by '\n' so that a shape can be named by constants in IL.
    static member Get(constructorId: int, name: string, positions: int, labels: string) : Shape =
        shapes.GetOrAdd(
            struct (constructorId, positions, labels),
            fun _ ->
                // Interned, so that the label that a member access names is found by its reference.
                let labels = if labels = "" then [||] else labels.Split '\n' |> Array.map String.Intern
                Shape(constructorId, name, positions, labels))

/// A set value. It is immutable.
[<Sealed>]
type SetValue(shape: Shape, fields: obj[]) =
    member _.Shape = shape
    member _.Fields = fields

/// Where a pattern finds its values in the sets of one shape: the index of each, or -1 for one that the set does not
/// have. There are none if the pattern does not take these sets. 'Further' are the positions that it does not name, and
/// 'Labels' the indexes of the labels that it does not, which are those of the shape 'Others'.
[<Sealed; AllowNullLiteral>]
type internal Arrangement(given: Shape, places: int[] | null, further: int[], labels: int[], next: Arrangement) =
    let others =
        lazy Shape.Get(0, "", 0, String.Join("\n", labels |> Array.map (fun i -> given.Labels[i - given.Positions])))
    member _.Given = given
    member _.Places = places
    member _.Further = further
    member _.Labels = labels
    member _.Others = others.Value
    /// That of another shape.
    member _.Next = next
    /// How many there are, up to this one.
    member val Count: int = (match next with null -> 1 | next -> next.Count + 1)

/// How a set pattern takes a set whose keys are not its own: by the names of its positions, and without the keys that
/// have defaults [4.16]. 'further' says what happens with other keys: the pattern binds the positions if it has the bit 1,
/// binds the labels if it has the bit 2, and ignores what it does not take if it has the bit 4.
[<Sealed>]
type Parameters(shape: Shape, names: string, optional: string, further: int) =
    /// The name of each position, or an empty string.
    let names = names.Split '\n'

    /// Those that have been used. Most patterns see few shapes, for which a list is the fastest. Two threads that add one at
    /// the same time can lose one of them, which is found again.
    let mutable known: Arrangement = null
    /// Those that the list has no place for, such as when a pattern binds the labels of very different sets.
    let more = lazy ConcurrentDictionary<obj, Arrangement>(HashIdentity.Reference)

    let arrange (given: Shape) =
        let count = shape.Positions
        let binds bit = further &&& bit <> 0
        let places = Array.create shape.Count -1
        let labels = Collections.Generic.List<int>()
        let mutable taken = given.ConstructorId = shape.ConstructorId
        for i in 0 .. given.Labels.Length - 1 do
            let label = given.Labels[i]
            let at =
                match shape.IndexOfLabel label with
                | -1 when count > 0 -> Array.IndexOf(names, label)
                | -1 -> -1
                | index -> count + index
            if at >= 0 then places[at] <- given.Positions + i
            elif binds 2 then labels.Add(given.Positions + i)
            elif not (binds 4) then taken <- false
        let extra = Collections.Generic.List<int>()
        let mutable next = 0
        for i in 0 .. given.Positions - 1 do
            while next < count && places[next] >= 0 do next <- next + 1
            if next < count then places[next] <- i
            elif binds 1 then extra.Add i
            elif not (binds 4) then taken <- false
        for i in 0 .. places.Length - 1 do
            if places[i] < 0 && optional[i] <> '1' then taken <- false
        let places: int[] | null = if taken then places else null
        Arrangement(given, places, extra.ToArray(), labels.ToArray(), known)

    let find (given: Shape) =
        let mutable found = known
        while not (isNull found) && not (obj.ReferenceEquals(found.Given, given)) do found <- found.Next
        if not (isNull found) then found
        elif isNull known || known.Count < 8 then
            found <- arrange given
            known <- found
            found
        else
            match more.Value.TryGetValue(boxed given) with
            | true, found -> found
            | _ -> more.Value.GetOrAdd(boxed given, arrange given)

    /// The shape of the set that has exactly the keys of the pattern.
    member _.Shape = shape

    /// Where the values of the pattern are in the fields of a set, or null if the pattern does not take the value.
    member _.Places(value: obj) : int[] | null =
        match value with
        | :? SetValue as d -> (find d.Shape).Places
        | _ -> null

    /// The positions of a set that the pattern takes and does not name, as a set.
    member _.Rest(value: obj) : obj =
        let d = value :?> SetValue
        let further = (find d.Shape).Further
        if further.Length = d.Fields.Length then value
        else boxed (SetValue(Shape.Get(0, "", further.Length, ""), Array.map (fun i -> d.Fields[i]) further))

    /// The labels of a set that the pattern takes and does not name, as a set.
    member _.Labels(value: obj) : obj =
        let d = value :?> SetValue
        let arrangement = find d.Shape
        if arrangement.Labels.Length = d.Fields.Length then value
        else boxed (SetValue(arrangement.Others, Array.map (fun i -> d.Fields[i]) arrangement.Labels))

    /// Returns the set with the keys of the pattern, with null at each key that is left out, or null if the pattern
    /// does not take the value. A pattern that binds the labels takes a set in place, by its keys.
    member _.Arrange(value: obj) : obj | null =
        match value with
        | :? SetValue as d when obj.ReferenceEquals(d.Shape, shape) -> value
        | :? SetValue as d ->
            let arrangement = find d.Shape
            match arrangement.Places with
            | null -> null
            | places ->
                let field i = d.Fields[i]
                let fields: obj[] = Array.zeroCreate places.Length
                for i in 0 .. places.Length - 1 do
                    if places[i] >= 0 then fields[i] <- field places[i]
                if arrangement.Further.Length = 0 then box (SetValue(shape, fields))
                else
                    let count = shape.Positions
                    let labels = String.Join("\n", shape.Labels)
                    let longer = Shape.Get(shape.ConstructorId, shape.Name, count + arrangement.Further.Length, labels)
                    let positions = Array.append (Array.sub fields 0 count) (Array.map field arrangement.Further)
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
    /// The '#Fail' of a failure of type 'Never' [4.6], which can be taken by name where nothing provides one. Its 'raise'
    /// is never called, because there is no value to raise. The compiler gives '#Fail' the number 6.
    static let noFailure = lazy (boxed (SetValue(Shape.Get(6, "#Fail", 0, "raise"), [| Unchecked.defaultof<obj> |])))
    member private _.Id = constructorId
    member private _.Value = value
    member private _.Next = next

    static member Find(services: Services, constructorId: int) : obj =
        let mutable s = services
        while not (isNull s) && s.Id <> constructorId do s <- s.Next
        if not (isNull s) then s.Value
        elif constructorId = 6 then noFailure.Value
        else raise (ProgramStoppedException "A required service is missing.")

    /// Adds a service.
    static member Add(services: Services, service: obj) : Services =
        Services((service :?> SetValue).Shape.ConstructorId, service, services)

    /// Adds each element of a set as a service.
    static member Provide(services: Services, given: SetValue) : Services =
        let mutable result = services
        for field in given.Fields do result <- Services.Add(result, field)
        result

module private Arguments =
    let private shapes = Array.init 4 (fun n -> Shape.Get(0, "", n, ""))

    let pack (values: obj[]) = SetValue(shapes[values.Length], values)

/// A function value. A call passes the services of the caller, and either the arguments as one set, or, for
/// up to three positional arguments, the arguments themselves, which avoids the set.
///
/// A function can wait, so a call gives a task. The methods of compiled functions are runtime-async methods of .NET: a
/// call that does not wait runs like any other and allocates nothing, and one that waits holds no thread. The result of
/// the task can be a 'Pending' call, which the caller makes.
[<AbstractClass>]
type Function() =
    abstract Invoke: arguments: SetValue * services: Services -> Task<obj>

    abstract Apply0: services: Services -> Task<obj>
    default this.Apply0 services = this.Invoke(Arguments.pack [||], services)

    abstract Apply1: a: obj * services: Services -> Task<obj>
    default this.Apply1(a, services) = this.Invoke(Arguments.pack [| a |], services)

    abstract Apply2: a: obj * b: obj * services: Services -> Task<obj>
    default this.Apply2(a, b, services) = this.Invoke(Arguments.pack [| a; b |], services)

    abstract Apply3: a: obj * b: obj * c: obj * services: Services -> Task<obj>
    default this.Apply3(a, b, c, services) = this.Invoke(Arguments.pack [| a; b; c |], services)

/// A call in tail position that a function leaves to its caller, so that a chain of such calls runs in bounded stack
/// space, whatever the functions are [5.2]. The caller makes the call, with the method that 'Count' names: 0 to 3
/// arguments in 'A', 'B', and 'C', or, if it is -1, one set in 'A'.
[<Sealed>]
type Pending private (target: Function, count: int, a: objnull, b: objnull, c: objnull, services: Services) =
    member _.Target = target
    member _.Count = count
    member _.A = a
    member _.B = b
    member _.C = c
    member _.Services = services

    /// Makes the call.
    member _.Run() : Task<obj> =
        match count with
        | 0 -> target.Apply0 services
        | 1 -> target.Apply1(nonNull a, services)
        | 2 -> target.Apply2(nonNull a, nonNull b, services)
        | 3 -> target.Apply3(nonNull a, nonNull b, nonNull c, services)
        | _ -> target.Invoke(nonNull a :?> SetValue, services)

    // The parameters are annotated, so that no method is generic: compiled code names them.
    static member Of0(target: Function, services: Services) = Pending(target, 0, null, null, null, services)

    static member Of1(target: Function, a: obj, services: Services) = Pending(target, 1, a, null, null, services)

    static member Of2(target: Function, a: obj, b: obj, services: Services) =
        Pending(target, 2, a, b, null, services)

    static member Of3(target: Function, a: obj, b: obj, c: obj, services: Services) =
        Pending(target, 3, a, b, c, services)

    static member OfSet(target: Function, arguments: SetValue, services: Services) =
        Pending(target, -1, box arguments, null, null, services)

type private Lambda(body: Func<SetValue, Services, obj>) =
    inherit Function()
    override _.Invoke(arguments, services) = Task.FromResult(body.Invoke(arguments, services))

type private Constructor(shape: Shape) =
    inherit Function()
    override _.Invoke(arguments, _) = Task.FromResult(boxed (SetValue(shape, arguments.Fields)))

type private ArrayOfPositions() =
    inherit Function()
    override _.Invoke(arguments, _) =
        Task.FromResult(boxed (Array.sub arguments.Fields 0 arguments.Shape.Positions))

/// The right to run i code, of which there are as many as the computer has processors, and the work that waits for it.
/// Any thread can add work and take it, so a processor can change hands at any moment.
[<Sealed>]
type internal Processor() =
    /// The task that was woken or started last. It runs next, in the same time slice, so that two tasks that hand values
    /// to each other stay on one processor.
    [<DefaultValue>]
    val mutable Next: obj | null

    /// The thread that has the processor, or null while it is idle.
    [<DefaultValue>]
    val mutable Owner: Worker | null

    /// How many time slices have begun, and the number that the monitor saw last.
    [<DefaultValue>]
    val mutable Slices: int

    [<DefaultValue>]
    val mutable Seen: int

    /// The other tasks that were woken or started here, in order.
    member val Queue = ConcurrentQueue<obj>()

    member x.HasWork = not (isNull (Volatile.Read(&x.Next)) && x.Queue.IsEmpty)

    /// Adds a task that runs next, before the one that was to.
    member x.Add(task: obj) =
        match Interlocked.Exchange(&x.Next, task) with
        | null -> ()
        | before -> x.Queue.Enqueue before

    member x.TakeNext() : obj | null =
        if isNull (Volatile.Read(&x.Next)) then null else Interlocked.Exchange(&x.Next, null)

    /// Gives half of the queue to another processor: the first task as the result, and the others to its queue.
    member x.Share(other: Processor, evenNext: bool) : obj | null =
        match x.Queue.TryDequeue() with
        | true, first ->
            let mutable more = min 127 (x.Queue.Count / 2)
            while more > 0 do
                match x.Queue.TryDequeue() with
                | true, item ->
                    other.Queue.Enqueue item
                    more <- more - 1
                | _ -> more <- 0
            first
        | _ ->
            match Volatile.Read(&x.Next) with
            | null -> null
            | next when evenNext ->
                // The task that woke it is most likely about to wait, and its own processor is the best place for it. As
                // in Go, it has 3 microseconds for that.
                Thread.SpinWait 90
                if obj.ReferenceEquals(Interlocked.CompareExchange(&x.Next, null, next), next) then next else null
            | _ -> null

/// A thread of the scheduler.
and [<Sealed>] internal Worker() =
    /// The processor of the thread. Whoever replaces it by null, the thread or the monitor, decides who has it next.
    [<DefaultValue>]
    val mutable Held: Processor | null

    /// The address of the stack where the thread looks for work.
    [<DefaultValue>]
    val mutable StackBase: nativeint

    /// Whether the thread runs a task, and does not look for one. Only the thread itself says so: its processor can
    /// change while the task runs.
    [<DefaultValue>]
    val mutable Busy: bool

    /// 1 if the monitor has asked the task that runs on the thread to yield.
    [<DefaultValue>]
    val mutable Asked: int

    /// The number of synchronous .NET calls that the task is inside, during which it cannot yield.
    [<DefaultValue>]
    val mutable Pinned: int

    /// Whether the thread has no work and looks for that of others.
    [<DefaultValue>]
    val mutable Searching: bool

    /// Where the thread waits for a processor.
    /// It does not spin: the thread has already looked for work several times when it waits.
    member val Gate = new ManualResetEventSlim(false, 0)

    member x.Processor = Volatile.Read(&x.Held)

/// Something to call as part of a task.
and [<Sealed>] internal Work(fiber: Fiber, callback: SendOrPostCallback, state: objnull) =
    do fiber.Expect()

    member _.Fiber = fiber
    member _.Run() = callback.Invoke state

/// A task of an i program: code that runs at the same time as other code, and that can be cancelled. It is named after
/// its counterpart in ZIO and Effect, because 'Task' is a type of .NET.
///
/// It is the synchronization context of its code. So whatever .NET operation the code waits for, .NET hands the rest of
/// the code to 'Post', and it continues as part of the same task on a thread of the scheduler.
and Fiber(body: Func<Task>) =
    inherit SynchronizationContext()

    static let run = SendOrPostCallback(fun fiber -> (nonNull fiber :?> Fiber).Run())
    static let start = ContextCallback(fun fiber -> (nonNull fiber :?> Fiber).Begin())

    /// The bubble that the task is in, which is that of the task that made it.
    let mutable bubble : Bubble | null = Bubble.Current

    /// The 'AsyncLocal' values of the code that made the task, which the task starts with, as a 'Task' of .NET does.
    let context : ExecutionContext | null = ExecutionContext.Capture()

    /// The thread that runs the task, or null while it waits or is about to run.
    [<DefaultValue>]
    val mutable private worker: Worker | null

    [<DefaultValue>]
    val mutable private cancelled: int

    [<DefaultValue>]
    val mutable private shielded: bool

    /// What tells .NET operations that the task is cancelled, made when the first one asks.
    [<DefaultValue>]
    val mutable private source: CancellationTokenSource | null

    /// Whether cancellation waited outside of the code that made it wait.
    [<DefaultValue>]
    val mutable private wasShielded: bool

    /// The task of the body, once that has ended.
    [<DefaultValue>]
    val mutable private outcome: Task | null

    /// What tells others that the body has ended, made when the first one asks.
    [<DefaultValue>]
    val mutable private ending: TaskCompletionSource | null

    /// What the task waits for, if only another task of its bubble can complete it.
    [<DefaultValue>]
    val mutable private idles: Task | null

    /// In a bubble, the pieces of the task that run or are about to.
    [<DefaultValue>]
    val mutable private pieces: int

    /// The task that the caller is part of, or null for code that the scheduler does not run.
    static member Current : Fiber | null =
        match SynchronizationContext.Current with
        | :? Fiber as fiber -> fiber
        | _ -> null

    /// The token that is cancelled when the current task is. A region passes it to what it waits for.
    static member Cancellation : CancellationToken =
        match Fiber.Current with
        | null -> CancellationToken.None
        | fiber -> fiber.Token

    /// Starts a task.
    static member Start(body: Func<Task>) : Fiber =
        let fiber = Fiber body
        fiber.Start()
        fiber

    member x.Start() = Scheduler.Add(Work(x, run, x))

    member internal _.Bubble with get () = bubble and set value = bubble <- value

    /// Whether the bubble counts the task as one that can go on, which only the bubble changes.
    [<DefaultValue>]
    val mutable internal Counted: bool

    /// Whether the task can go on without another one of its bubble. It can if it waits for anything unknown.
    member internal x.CanGoOn =
        x.pieces > 0
        || isNull (Volatile.Read(&x.outcome))
           && match x.idles with
              | null -> true
              | awaited -> awaited.IsCompleted

    member internal x.Pieces with get () = x.pieces and set (value: int) = x.pieces <- value

    member internal x.Idles with set (value: Task | null) = x.idles <- value

    /// A piece of the task is about to run.
    member internal x.Expect() =
        match bubble with
        | null -> ()
        | bubble -> bubble.Change(x, 1)

    /// What the code that made the task keeps with it.
    member val State: objnull = null with get, set

    member private x.Run() =
        match context with
        // The code that made the task has suppressed the flow of its context.
        | null -> x.Begin()
        | context -> ExecutionContext.Run(context, start, x)

    member private x.Begin() =
        let task =
            try body.Invoke() with error -> Task.FromException error
        if task.IsCompleted then x.End task
        else task.GetAwaiter().UnsafeOnCompleted(fun () -> x.End task)

    member private x.End(task: Task) =
        if isNull (Interlocked.CompareExchange(&x.outcome, task, null)) then
            match bubble with
            | null -> ()
            | bubble -> bubble.Change(x, 0)
            match Volatile.Read(&x.ending) with
            | null -> ()
            | ending -> ending.TrySetFromTask task |> ignore

    /// Ends the task for who waits for 'Ended', although its code waits for something that will never happen. The result
    /// is false if nobody does.
    member x.Abandon(error: exn) : bool =
        let awaited = not (isNull (Volatile.Read(&x.ending)))
        if awaited then x.End(Task.FromException error)
        awaited

    /// Completes when the body has, with its failure if it has one.
    member x.Ended : Task =
        match Volatile.Read(&x.outcome) with
        | null ->
            let made = TaskCompletionSource()
            let ending =
                match Interlocked.CompareExchange(&x.ending, made, null) with
                | null -> made
                | before -> before
            match Volatile.Read(&x.outcome) with
            | null -> ()
            | outcome -> ending.TrySetFromTask outcome |> ignore
            ending.Task
        | outcome -> outcome

    /// Whether 'Cancel' was called.
    member x.IsCancelled = Volatile.Read(&x.cancelled) = 1

    /// While it is true, cancellation waits. Only the code of the task itself sets it.
    member x.Shielded
        with get () = x.shielded
        and set (value: bool) =
            x.shielded <- value
            // What was asked of the thread in the meantime, it has not done.
            if not value && x.IsCancelled then x.Interrupt()

    /// What 'Shielded' was where the code that set it was called, for a part of that code that can be cancelled again.
    member x.WasShielded
        with get () = x.wasShielded
        and set (value: bool) = x.wasShielded <- value

    /// Cancels the task: what it waits for ends with an 'OperationCanceledException', and if it computes, the next
    /// function that it enters does. It returns at once; 'Ended' says when the task has ended.
    member x.Cancel() =
        if Interlocked.Exchange(&x.cancelled, 1) = 0 then
            match Volatile.Read(&x.source) with
            | null -> ()
            | source -> source.Cancel()
            x.Interrupt()

    /// Asks the thread that runs the task, if one does, to look whether the task is cancelled.
    member private x.Interrupt() =
        match Volatile.Read(&x.worker) with
        | null -> ()
        | worker -> Scheduler.Ask worker |> ignore

    /// The token for what the task waits for now, which is never cancelled while the task is shielded.
    member x.Token : CancellationToken =
        if x.shielded then CancellationToken.None
        else
            match x.source with
            | null ->
                let source = new CancellationTokenSource()
                Volatile.Write(&x.source, source)
                Interlocked.MemoryBarrier()
                if x.IsCancelled then source.Cancel()
                source.Token
            | source -> source.Token

    /// Ends the task here if it has been cancelled.
    member x.ThrowIfCancelled() =
        if x.IsCancelled && not x.shielded then raise (OperationCanceledException("The task was cancelled.", x.Token))

    /// The task runs on a thread from here on.
    member internal x.Enter(worker: Worker) =
        Volatile.Write(&x.worker, worker)
        Interlocked.MemoryBarrier()
        if x.cancelled = 1 && not x.shielded then Scheduler.Ask worker |> ignore

    /// The thread no longer runs the task. Another one can already run the next piece of it.
    member internal x.Leave(worker: Worker) =
        Interlocked.CompareExchange(&x.worker, null, worker) |> ignore
        match bubble with
        | null -> ()
        | bubble -> bubble.Change(x, -1)

    override x.Post(callback, state) = Scheduler.Add(Work(x, callback, state))
    override x.CreateCopy() : SynchronizationContext = x

/// Tasks of which it is known when none of them can go on before another one does. It is the bubble of 'synctest' of Go,
/// and what a clock of tests needs: when all tasks wait, the time of the next one that sleeps has come, and if none
/// sleeps, they wait for each other forever.
///
/// A task that waits for something else, such as input, can go on at any time. So 'Idle' has to say what is not such a
/// wait. A new task is in the bubble of the task that makes it.
and [<Sealed>] Bubble(idle: Action) =
    let mutable active = 0

    /// The bubble that the current task is in, or null.
    static member Current : Bubble | null =
        match Fiber.Current with
        | null -> null
        | fiber -> fiber.Bubble

    /// Says that only a task of the bubble 'home' can complete 'task', which the current task is about to wait for. What
    /// tasks share remembers the bubble in which it was made: what was made outside can also be completed from there.
    static member Idle(home: Bubble | null, task: Task) : Task =
        match Fiber.Current with
        | null -> ()
        | fiber ->
            match fiber.Bubble with
            | null -> ()
            | bubble when Object.ReferenceEquals(home, bubble) -> fiber.Idles <- task
            | _ -> fiber.Idles <- null
        task

    /// Whether no task can go on.
    member _.IsIdle = Volatile.Read(&active) = 0

    /// Calls 'body' as a part of the current task, which is in this bubble until 'body' has returned.
    member x.Run(body: Func<Task>) : Task =
        match Fiber.Current with
        | null -> invalidOp "Only a task can be in a bubble."
        | fiber ->
            let before = fiber.Bubble
            task {
                active <- 1
                Bubble.Move(fiber, x)
                try do! body.Invoke()
                finally
                    x.Close()
                    Bubble.Move(fiber, before)
            }

    /// Calls 'body' as a part of the current task, which is in no bubble until 'body' has returned: what it waits for
    /// can come from outside, whatever it is.
    static member Leave(body: Func<Task>) : Task =
        match Fiber.Current with
        | null -> body.Invoke()
        | fiber ->
            let before = fiber.Bubble
            task {
                Bubble.Move(fiber, null)
                try do! body.Invoke()
                finally Bubble.Move(fiber, before)
            }

    /// The piece of the task that runs now is in the bubble from here on. For the bubble that it was in, it runs until
    /// it comes back.
    static member private Move(fiber: Fiber, bubble: Bubble | null) =
        fiber.Bubble <- bubble
        fiber.Idles <- null
        fiber.Pieces <- 1
        fiber.Counted <- true

    member private x.Close() = lock x (fun () -> active <- Int32.MinValue / 2)

    /// Counts the pieces of a task that run or are about to, and calls 'idle' when no task can go on.
    member internal x.Change(fiber: Fiber, pieces: int) =
        let ended =
            lock x (fun () ->
                fiber.Pieces <- fiber.Pieces + pieces
                let can = fiber.CanGoOn
                if can = fiber.Counted then false
                else
                    fiber.Counted <- can
                    active <- if can then active + 1 else active - 1
                    active = 0)
        if ended then
            // What 'idle' wakes would otherwise run here, if it belongs to the task whose piece has just ended.
            let context = SynchronizationContext.Current
            SynchronizationContext.SetSynchronizationContext null
            idle.Invoke()
            SynchronizationContext.SetSynchronizationContext context

/// Runs i code on threads with large stacks, because recursion is the only loop. A function that waits gives its thread
/// back, and continues later on one of these threads, so the number of functions that wait is bounded by memory only.
///
/// The design is that of Go. A thread needs a processor to run i code, and there is one for each processor of the
/// computer. Each has a queue of its own, which its tasks fill without disturbing the others, and a thread that finds
/// nothing in its own queue takes half of another's. A thread that cannot go on, because it waits or is not to compute
/// any longer, hands its processor to another thread, and continues when it is given one again.
///
/// A task that computes for longer than a time slice is preempted. A monitor asks it to yield, and it does so where it
/// next enters a function. A function that can wait returns to the scheduler and continues later on any thread. One that
/// cannot, or one deep in a recursion, which would be costly to set aside, stays on its thread, which hands over its
/// processor. A task in a loop of a region cannot be asked, and then the monitor takes the processor away.
and [<Sealed>] Scheduler private () =

    /// The size of the stack of each thread. Only the part that a recursion reaches takes memory.
    static let stack = 256 * 1024 * 1024
    /// How long a task runs before others have their turn, in milliseconds.
    static let slice = 10
    /// How many times a thread looks at the other processors before it gives up.
    static let rounds = 4
    /// The stack that a task can have in use and still yield: setting it aside takes time in proportion.
    static let shallow = 64n * 1024n
    /// How many threads there can be before a task that does not yield, or that cannot leave its thread, keeps its
    /// processor.
    static let limit = Environment.ProcessorCount + 1000
    /// How long a thread without a processor stays, in milliseconds.
    static let patience = 2000

    /// The number of threads that have been asked to yield, so that the check of each function is one read.
    [<VolatileField>]
    static let mutable requests = 0

    static let instance = Scheduler()

    [<ThreadStatic; DefaultValue>]
    static val mutable private current: Worker | null

    static let resume = SendOrPostCallback(fun rest -> (nonNull rest :?> Action).Invoke())

    let processors = Array.init Environment.ProcessorCount (fun _ -> Processor())
    /// What was woken outside the threads of the scheduler, by a timer or by input. It goes first, so that a task that
    /// mostly waits is not held up by those that compute.
    let woken = ConcurrentQueue<obj>()
    /// The tasks that have yielded, and the threads that wait for a processor, in the order of their arrival.
    let turns = ConcurrentQueue<obj>()

    /// Guards the processors and the threads that have nothing to do.
    let door = obj ()
    let idle = Stack<Processor>(processors)
    let spare = List<Worker>()
    let mutable threads = 0
    /// The number of idle processors, to be read without the lock.
    [<VolatileField>]
    let mutable idleCount = processors.Length
    /// The number of threads that look for work. While one does, no other needs to be woken.
    let mutable searching = 0

    /// 0 before the monitor has started, 1 while it runs, and 2 while it sleeps.
    let mutable monitor = 0
    let monitorSleeps = new AutoResetEvent false

    /// The address of the stack of the current thread.
    static member private StackAddress() : nativeint =
        NativePtr.toNativeInt (NativePtr.stackalloc<byte> 1)

    static member private TakeFrom(queue: ConcurrentQueue<obj>) : obj | null =
        match queue.TryDequeue() with
        | true, item -> item
        | _ -> null

    /// Whether anything waits for any processor.
    member private _.Waiting =
        let mutable found = not (woken.IsEmpty && turns.IsEmpty)
        let mutable i = 0
        while not found && i < processors.Length do
            found <- processors[i].HasWork
            i <- i + 1
        found

    // How processors change hands

    /// Gives a processor to a thread that waits at its gate, or is about to.
    member private _.Give(processor: Processor, worker: Worker) =
        processor.Slices <- processor.Slices + 1
        processor.Owner <- worker
        Volatile.Write(&worker.Held, processor)
        worker.Gate.Set()

    /// Takes the processor of a thread away from it. The result is null if the monitor did so first.
    member private _.Detach(worker: Worker) : Processor | null =
        let processor = Interlocked.Exchange(&worker.Held, null)
        match processor with
        | null -> ()
        | processor -> processor.Owner <- null
        processor

    /// Finds a thread for a processor.
    member private x.Employ(processor: Processor, search: bool) =
        let take () : Worker | null =
            match spare.Count with
            | 0 ->
                threads <- threads + 1
                null
            | count ->
                let worker = spare[count - 1]
                spare.RemoveAt(count - 1)
                worker
        match lock door take with
        | null ->
            let worker = Worker(Searching = search)
            x.Give(processor, worker)
            let thread = Thread((fun () -> x.Loop worker), stack)
            thread.IsBackground <- true
            // 'Start' would give the thread the 'AsyncLocal' values of the task that happens to need it, and so give them
            // to every task that the thread runs from then on.
            thread.UnsafeStart()
        | worker ->
            worker.Searching <- search
            x.Give(processor, worker)

    /// Puts an idle processor to use, unless a thread already looks for work and will find it. It is called whenever
    /// there is new work, after that work can be seen.
    member private x.Wake() =
        Interlocked.MemoryBarrier()
        if idleCount > 0 then
            if Volatile.Read(&searching) = 0 && Interlocked.CompareExchange(&searching, 1, 0) = 0 then
                match x.TakeIdle() with
                | null ->
                    Interlocked.Decrement(&searching) |> ignore
                    // Others can have relied on this search.
                    x.WakeMonitor()
                | processor -> x.Employ(processor, true)
        elif Volatile.Read(&monitor) <> 1 then x.WakeMonitor()

    member private _.TakeIdle() : Processor | null =
        let take () : Processor | null =
            match idle.TryPop() with
            | true, processor ->
                idleCount <- idle.Count
                processor
            | _ -> null
        lock door take

    /// Leaves a processor idle, and the thread that had it, if that has nothing else to do. Work can have arrived
    /// since the thread last looked, and those who added it can have relied on the thread.
    member private x.Retire(processor: Processor, worker: Worker | null) =
        lock door (fun () ->
            idle.Push processor
            idleCount <- idle.Count
            match worker with
            | null -> ()
            | worker -> spare.Add worker)
        Interlocked.MemoryBarrier()
        if x.Waiting then x.Wake()

    /// Waits until the thread is given a processor. It can be in the middle of a task, and goes on with it then.
    member private _.Await(worker: Worker) =
        worker.Gate.Wait()
        worker.Gate.Reset()

    /// The same, for a thread that has nothing else to do. The result is false if it has waited for long, and ends.
    member private x.Linger(worker: Worker) : bool =
        let ends () =
            lock door (fun () ->
                let left = threads > processors.Length && spare.Remove worker
                if left then threads <- threads - 1
                left)
        if not (worker.Gate.Wait patience) && ends () then false
        else
            x.Await worker
            true

    // What a thread does

    member private x.Loop(worker: Worker) =
        Scheduler.current <- worker
        worker.StackBase <- Scheduler.StackAddress()
        x.Await worker
        let mutable stays = true
        while stays do
            match worker.Processor with
            | null ->
                // Another thread has the processor now.
                x.Forgive worker
                x.EndSearch worker
                lock door (fun () -> spare.Add worker)
                stays <- x.Linger worker
            | processor ->
                match x.Find(worker, processor) with
                | null ->
                    x.EndSearch worker
                    match x.Detach worker with
                    | null -> ()
                    | processor ->
                        x.Retire(processor, worker)
                        stays <- x.Linger worker
                | :? Worker as other ->
                    match x.Detach worker with
                    | null -> turns.Enqueue other
                    | processor -> x.Give(processor, other)
                    x.EndSearch worker
                    x.Wake()
                | item ->
                    if worker.Searching then
                        x.EndSearch worker
                        // There may be more where this came from.
                        x.Wake()
                    worker.Busy <- true
                    let work = item :?> Work
                    SynchronizationContext.SetSynchronizationContext work.Fiber
                    work.Fiber.Enter worker
                    work.Run()
                    work.Fiber.Leave worker
                    worker.Busy <- false

    member private _.EndSearch(worker: Worker) =
        if worker.Searching then
            worker.Searching <- false
            Interlocked.Decrement(&searching) |> ignore

    /// What runs next on a processor: a task, or a thread that waits for its turn.
    member private x.Find(worker: Worker, processor: Processor) : obj | null =
        let next = processor.TakeNext()
        if not (isNull next) && worker.Asked = 0 then next
        else
            // The tasks that woke each other have used up their slice.
            match next with
            | null -> ()
            | next -> processor.Queue.Enqueue next
            x.Forgive worker
            processor.Slices <- processor.Slices + 1
            // Every 61st time the others go first, as in Go, so that nothing can keep them out.
            let first, last = if processor.Slices % 61 = 0 then turns, woken else woken, turns
            match Scheduler.TakeFrom first with
            | null ->
                match Scheduler.TakeFrom processor.Queue with
                | null ->
                    match Scheduler.TakeFrom last with
                    | null -> x.Steal(worker, processor)
                    | item -> item
                | item -> item
            | item -> item

    /// Looks for the work of other processors.
    member private x.Steal(worker: Worker, processor: Processor) : obj | null =
        // No more than half of the busy threads look, or they would only get in each other's way.
        if not worker.Searching && 2 * Volatile.Read(&searching) < processors.Length - idleCount then
            worker.Searching <- true
            Interlocked.Increment(&searching) |> ignore
        let mutable found: obj | null = null
        let mutable round = if worker.Searching then 0 else rounds
        while isNull found && round < rounds do
            let start = Random.Shared.Next processors.Length
            let mutable i = 0
            while isNull found && i < processors.Length do
                let victim = processors[(start + i) % processors.Length]
                if not (obj.ReferenceEquals(victim, processor)) then
                    found <- victim.Share(processor, (round = rounds - 1))
                i <- i + 1
            if isNull found then found <- Scheduler.TakeFrom woken
            if isNull found then found <- Scheduler.TakeFrom turns
            round <- round + 1
        found

    /// Adds work that has been started or woken.
    static member internal Add(work: Work) = instance.Enqueue work

    member private x.Enqueue(work: Work) =
        match Scheduler.current with
        | null -> woken.Enqueue work
        | worker ->
            match worker.Processor with
            | null -> woken.Enqueue work
            | processor -> processor.Add work
        x.Wake()

    // Preemption

    /// Asks what runs on a thread to yield, or to end if it is cancelled. The result is false if it was asked before.
    /// Whoever does what was asked withdraws it first and looks afterwards, or it would withdraw what it did not see.
    static member internal Ask(worker: Worker) : bool =
        Interlocked.Exchange(&worker.Asked, 1) = 0 && Interlocked.Increment(&requests) > 0

    /// Withdraws what was asked of a thread, which has done it or has finished what it ran.
    member private _.Forgive(worker: Worker) =
        if worker.Asked = 1 && Interlocked.Exchange(&worker.Asked, 0) = 1 then
            Interlocked.Decrement(&requests) |> ignore

    /// Gives the processor of a thread to what waits, and returns when the thread has a turn again. The stack of the
    /// task stays on the thread, so this works at any depth and in any method.
    member private x.Park(worker: Worker) =
        /// Waits behind the others for a processor, and hands over the one that the thread has, unless the monitor has
        /// taken it.
        let leave (pass: (Processor | null) -> unit) =
            let processor = x.Detach worker
            turns.Enqueue worker
            pass processor
            x.Await worker
        match worker.Processor with
        | null -> leave (fun _ -> x.Wake())
        | processor ->
            let next = if processor.HasWork || not woken.IsEmpty then null else Scheduler.TakeFrom turns
            match next with
            // Where another thread is next, the processor goes straight to it, and no thread has to start.
            | :? Worker as other ->
                leave (function
                    | null ->
                        turns.Enqueue other
                        x.Wake()
                    | processor -> x.Give(processor, other))
            | next ->
                match next with
                | null -> ()
                | next -> processor.Queue.Enqueue next
                if (processor.HasWork || not woken.IsEmpty) && Volatile.Read(&threads) < limit then
                    leave (function
                        | null -> x.Wake()
                        | processor -> x.Employ(processor, false))
                else processor.Slices <- processor.Slices + 1

    /// Preempts the tasks that keep others from running. It sleeps while no work waits.
    member private x.Watch() =
        while true do
            if not x.Waiting then
                Volatile.Write(&monitor, 2)
                Interlocked.MemoryBarrier()
                if x.Waiting then Volatile.Write(&monitor, 1) else monitorSleeps.WaitOne() |> ignore
            Thread.Sleep slice
            for processor in processors do
                match processor.Owner with
                | null -> ()
                | worker when worker.Busy && processor.Slices = processor.Seen && x.Waiting ->
                    // The same work for a whole slice.
                    if Scheduler.Ask worker then ()
                    elif Volatile.Read(&threads) < limit
                         && obj.ReferenceEquals(Interlocked.CompareExchange(&worker.Held, null, processor), processor) then
                        // It has not yielded since the last look.
                        processor.Owner <- null
                        x.Employ(processor, false)
                | _ -> ()
                processor.Seen <- processor.Slices

    member private x.WakeMonitor() =
        if Interlocked.CompareExchange(&monitor, 1, 0) = 0 then
            let thread = Thread((fun () -> x.Watch()), 0)
            thread.IsBackground <- true
            thread.UnsafeStart()
        elif Interlocked.CompareExchange(&monitor, 1, 2) = 2 then monitorSleeps.Set() |> ignore

    /// Waits for a task on the thread, whose processor others have meanwhile.
    member private x.Block(worker: Worker, task: Task) =
        match x.Detach worker with
        | null -> ()
        | processor -> x.Retire(processor, null)
        let fiber = Fiber.Current
        match fiber with
        | null -> ()
        | fiber -> fiber.Leave worker
        try task.Wait()
        finally
            match x.TakeIdle() with
            | null ->
                woken.Enqueue worker
                x.Wake()
            | processor -> x.Give(processor, worker)
            x.Await worker
            match fiber with
            | null -> ()
            | fiber ->
                fiber.Expect()
                fiber.Enter worker

    /// Whether a task has been asked to yield or to end. Each function asks when it starts.
    static member Preempting = requests <> 0

    /// Ends the current task if it is cancelled. The result is whether it is to let others run, if it has been asked to:
    /// it then waits for a 'Turn'. It is for a function that can wait.
    static member Preempt() : bool =
        match Scheduler.current with
        | null -> false
        | worker when worker.Asked = 0 -> false
        | worker ->
            match Fiber.Current with
            // The task cannot give up the thread here, or setting a deep stack aside would take long.
            | null ->
                Scheduler.Relinquish()
                false
            | _ when worker.Pinned > 0 || worker.StackBase - Scheduler.StackAddress() > shallow ->
                Scheduler.Relinquish()
                false
            | fiber ->
                instance.Forgive worker
                fiber.ThrowIfCancelled()
                instance.Waiting

    /// The same, for a function that cannot wait.
    static member Relinquish() =
        match Scheduler.current with
        | null -> ()
        | worker when worker.Asked = 0 -> ()
        | worker ->
            instance.Forgive worker
            match Fiber.Current with
            | null -> ()
            | fiber -> fiber.ThrowIfCancelled()
            instance.Park worker

    /// Adds the rest of a task behind all other work.
    static member internal Defer(fiber: Fiber, rest: Action) = instance.Defer(Work(fiber, resume, rest))

    member private x.Defer(work: Work) =
        turns.Enqueue work
        x.Wake()

    /// Surrounds a call that a synchronous .NET signature makes, which cannot yield.
    static member Pin() =
        match Scheduler.current with
        | null -> ()
        | worker -> worker.Pinned <- worker.Pinned + 1

    static member Unpin() =
        match Scheduler.current with
        | null -> ()
        | worker -> worker.Pinned <- worker.Pinned - 1

    /// Calls a function from .NET code that is not part of a program, such as the compiler when it expands a macro:
    /// on the scheduler, with the calls that the function leaves to its caller.
    static member Complete(call: Func<Task<obj>>) : obj = Scheduler.Complete(call, Action<Task>(Scheduler.WaitFor))

    /// Waits for a task on this thread without raising what it failed with, which the caller takes from it afterwards.
    static member internal WaitFor(ended: Task) = Task.WaitAny [| ended |] |> ignore

    /// As 'Complete', but 'wait' decides how long: it waits for the task that it gets, and what it raises cancels the
    /// task and goes on. A cancelled task stops where it waits or calls a function that can call itself; what goes on in
    /// .NET stays behind on its thread.
    static member Complete(call: Func<Task<obj>>, wait: Action<Task>) : obj =
        let whole () : Task<obj> =
            task {
                let! first = call.Invoke()
                let mutable value = first
                while (value :? Pending) do
                    let! next = (value :?> Pending).Run()
                    value <- next
                return value
            }
        Scheduler.Result(whole, wait)

    /// Runs a function as a task, and waits for its result on a thread that is not one of the scheduler.
    static member internal Result(body: unit -> Task<obj>, wait: Action<Task>) : obj =
        let mutable result = Unchecked.defaultof<Task<obj>>
        let fiber = Fiber.Start(fun () ->
            result <- body ()
            result)
        try
            wait.Invoke fiber.Ended
        finally
            if not fiber.Ended.IsCompleted then fiber.Cancel()
        fiber.Ended.GetAwaiter().GetResult()
        result.Result

    /// The result of a call for code that cannot wait, such as a callback of a synchronous .NET signature. If the
    /// function waits, the thread waits with it, and another thread takes its place.
    static member Wait(task: Task<obj>) : obj =
        match Scheduler.current with
        | null -> ()
        | worker -> if not task.IsCompleted then instance.Block(worker, task)
        task.GetAwaiter().GetResult()

/// What a task waits for to let others run: it continues after those that wait. A 'Task' would not do, because another
/// thread could complete it before this one has left the function that waits.
[<Sealed; AllowNullLiteral>]
type Turn private () =
    static member val Next = Turn()

    /// With these, C# code can await a turn, as a loop of a region does: 'if (Scheduler.Preempting &&
    /// Scheduler.Preempt()) await Turn.Next;'.
    member turn.GetAwaiter() = turn
    member _.IsCompleted = false
    member _.GetResult() = ()

    interface Runtime.CompilerServices.ICriticalNotifyCompletion with
        member _.OnCompleted rest = Scheduler.Defer(nonNull Fiber.Current, rest)
        member _.UnsafeOnCompleted rest = Scheduler.Defer(nonNull Fiber.Current, rest)

/// Permits to do what only so many tasks can do at a time, such as to change a variable that they share. A task that waits
/// for a permit holds no thread, and the one that has waited longest gets the next. It continues on the processor of
/// the task that gives the permit back, whereas a semaphore of .NET would send it through the thread pool.
[<Sealed>]
type Permits(count: int) =
    /// The bubble whose tasks alone have asked for permits, so that only they give them back.
    let mutable home = Bubble.Current

    /// Those that wait, in order, which is also the lock.
    let waiting = LinkedList<TaskCompletionSource>()
    let mutable free = count

    let ask () =
        if not (isNull home) && not (Object.ReferenceEquals(home, Bubble.Current)) then home <- null

    /// Whether there was a permit, which the caller now has.
    member _.TryTake() : bool =
        lock waiting (fun () ->
            ask ()
            let found = free > 0
            if found then free <- free - 1
            found)

    /// Waits for a permit until the current task is cancelled.
    member x.Take() : ValueTask = x.Take Fiber.Cancellation

    member _.Take(cancellation: CancellationToken) : ValueTask =
        let queue () : LinkedListNode<TaskCompletionSource> | null =
            ask ()
            if free > 0 then
                free <- free - 1
                null
            else
                // Code that is not part of a task would otherwise continue inside 'Give'.
                let options =
                    if isNull Fiber.Current then TaskCreationOptions.RunContinuationsAsynchronously
                    else TaskCreationOptions.None
                waiting.AddLast(TaskCompletionSource options)
        match lock waiting queue with
        | null -> ValueTask.CompletedTask
        | place ->
            let leave () =
                let waited = lock waiting (fun () -> not (isNull place.List) && (waiting.Remove place; true))
                if waited then place.Value.SetCanceled cancellation
            ValueTask(
                task {
                    use _ = cancellation.UnsafeRegister((fun _ -> leave ()), null)
                    do! Bubble.Idle(home, place.Value.Task)
                })

    /// Gives a permit back, to the task that has waited longest if there is one.
    member _.Give() =
        let next () : LinkedListNode<TaskCompletionSource> | null =
            match waiting.First with
            | null ->
                free <- free + 1
                null
            | first ->
                waiting.RemoveFirst()
                first
        match lock waiting next with
        | null -> ()
        | first -> first.Value.SetResult()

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

/// The parts of a hash. SplitMix64 mixes each, so that consecutive inputs give unrelated numbers.
module private Hashing =
    let seed = 0x9E3779B97F4A7C15UL

    let add (hash: uint64) (x: uint64) =
        let x = hash + x
        let x = (x ^^^ (x >>> 30)) * 0xBF58476D1CE4E5B9UL
        let x = (x ^^^ (x >>> 27)) * 0x94D049BB133111EBUL
        x ^^^ (x >>> 31)

    // FNV-1a, because .NET gives a string another hash code in every run.
    let text (s: string) =
        let mutable h = 0xCBF29CE484222325UL
        for c in s do h <- (h ^^^ uint64 c) * 0x100000001B3UL
        h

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
    static member IsBool(value: obj) : bool =
        match value with
        | :? SetValue as set -> set.Shape.ConstructorId = trueShape.ConstructorId || set.Shape.ConstructorId = falseShape.ConstructorId
        | _ -> false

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

    /// Whether a value has no function and no .NET object in it. Bytes are data.
    static member IsData(value: obj) : bool =
        match value with
        | :? int64
        | :? double
        | :? string
        | :? Bytes -> true
        | _ -> Operations.PartsAreData value

    static member private PartsAreData(value: obj) : bool =
        let mutable answer = true
        let pending = Collections.Generic.Stack<obj>()
        pending.Push value
        while answer && pending.Count > 0 do
            match pending.Pop() with
            | :? int64
            | :? double
            | :? string
            | :? Bytes -> ()
            | :? SetValue as d -> for field in d.Fields do pending.Push field
            | :? (obj[]) as items -> for item in items do pending.Push item
            | _ -> answer <- false
        answer

    /// The order of two values that are data, which 'compare' of std/core gives: -1, 0, or 1. Equal values are 0.
    static member Order(a: obj, b: obj) : int =
        match a, b with
        | (:? int64 as x), (:? int64 as y) -> Math.Sign(x.CompareTo y)
        | (:? double as x), (:? double as y) -> Math.Sign(x.CompareTo y)
        | (:? string as x), (:? string as y) -> Math.Sign(String.CompareOrdinal(x, y))
        | _ -> Operations.OrderParts(a, b)

    static member private OrderParts(a: obj, b: obj) : int =
        // The order of values of different kinds.
        let kind (value: obj) =
            match value with
            | :? int64
            | :? double -> 0
            | :? string -> 1
            | :? Bytes -> 2
            | :? SetValue -> 3
            | _ -> 4
        // '#False' orders before '#True', although '#True' is defined first.
        let rank (value: SetValue) =
            match value.Shape.ConstructorId with
            | 1 -> 2
            | 2 -> 1
            | id -> id
        // An explicit stack, so that long lists do not exhaust the call stack.
        let pending = Collections.Generic.Stack<struct (obj * obj)>()
        pending.Push(struct (a, b))
        let mutable result = 0
        while result = 0 && pending.Count > 0 do
            let struct (x, y) = pending.Pop()
            match x, y with
            | (:? int64 as p), (:? int64 as q) -> result <- p.CompareTo q
            | (:? double as p), (:? double as q) -> result <- p.CompareTo q
            // An Int is not equal to a Float, so it is before one of the same value.
            | (:? int64 as p), (:? double as q) ->
                let above = (double p).CompareTo q
                result <- if above <> 0 then above else -1
            | (:? double as p), (:? int64 as q) ->
                let beyond = p.CompareTo(double q)
                result <- if beyond <> 0 then beyond else 1
            | (:? string as p), (:? string as q) -> result <- String.CompareOrdinal(p, q)
            // Byte by byte, and then by length, as arrays order.
            | (:? Bytes as p), (:? Bytes as q) -> result <- p.Memory.Span.SequenceCompareTo(q.Memory.Span)
            | (:? SetValue as p), (:? SetValue as q) ->
                if p.Shape <> q.Shape then
                    result <- (rank p).CompareTo(rank q)
                    if result = 0 then result <- p.Shape.Positions.CompareTo q.Shape.Positions
                    if result = 0 then
                        result <- String.CompareOrdinal(String.Join(",", p.Shape.Labels), String.Join(",", q.Shape.Labels))
                if result = 0 then
                    for i in p.Fields.Length - 1 .. -1 .. 0 do pending.Push(struct (p.Fields[i], q.Fields[i]))
            | (:? (obj[]) as p), (:? (obj[]) as q) ->
                // Element by element, and then by length.
                if p.Length <> q.Length then pending.Push(struct (boxed (int64 p.Length), boxed (int64 q.Length)))
                for i in min p.Length q.Length - 1 .. -1 .. 0 do pending.Push(struct (p[i], q[i]))
            | _ -> result <- (kind x).CompareTo(kind y)
        Math.Sign result

    /// A number that equal values share. It is the same in every run.
    static member Hash(value: obj) : int64 =
        match value with
        // Most keys of maps are numbers and strings, which have no parts to keep on a stack.
        | :? int64 as n -> int64 (Hashing.add Hashing.seed (uint64 n))
        | :? string as s -> int64 (Hashing.add Hashing.seed (Hashing.text s))
        | _ -> Operations.HashParts value

    static member private HashParts(value: obj) : int64 =
        let mutable result = Hashing.seed
        let add (x: uint64) = result <- Hashing.add result x
        let pending = Collections.Generic.Stack<obj>()
        pending.Push value
        while pending.Count > 0 do
            match pending.Pop() with
            | :? int64 as n -> add (uint64 n)
            // Zero and negative zero are equal.
            | :? double as d -> add (if d = 0.0 then 0UL else uint64 (BitConverter.DoubleToInt64Bits d))
            | :? string as s -> add (Hashing.text s)
            | :? Bytes as b ->
                let span = b.Memory.Span
                let mutable h = 0xCBF29CE484222325UL
                for i in 0 .. span.Length - 1 do h <- (h ^^^ uint64 span[i]) * 0x100000001B3UL
                add h
                add (uint64 span.Length)
            | :? SetValue as d ->
                add (uint64 d.Shape.ConstructorId)
                add (uint64 d.Shape.Positions)
                for label in d.Shape.Labels do add (Hashing.text label)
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

    /// The value that a pattern has found at this place, or null if the set does not have it.
    static member Taken(value: obj, places: int[], index: int) : objnull =
        let place = places[index]
        if place < 0 then null else (value :?> SetValue).Fields[place]

    static member Label(value: obj, label: string) : obj =
        let data = value :?> SetValue
        data.Fields[data.Shape.Positions + data.Shape.IndexOfLabel label]

    /// Whether a value is a plain set with this number of positions and these labels, or with more where that is allowed.
    static member IsSet(value: obj, positions: int, labels: string, morePositions: bool, moreLabels: bool) : bool =
        match value with
        | :? SetValue as d when d.Shape.ConstructorId = 0 ->
            let own = if labels = "" then [||] else labels.Split '\n'
            (d.Shape.Positions = positions || morePositions && d.Shape.Positions > positions)
            && (d.Shape.Labels.Length = own.Length || moreLabels && d.Shape.Labels.Length > own.Length)
            && own |> Array.forall (fun label -> d.Shape.IndexOfLabel label >= 0)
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

    /// The labels of a set other than these, as a set.
    static member Labels(value: obj, own: string) : obj =
        let data = value :?> SetValue
        let own = own.Split '\n'
        let others = [| for i in 0 .. data.Shape.Labels.Length - 1 do if Array.IndexOf(own, data.Shape.Labels[i]) < 0 then i |]
        let shape = Shape.Get(0, "", 0, String.Join("\n", others |> Array.map (fun i -> data.Shape.Labels[i])))
        boxed (SetValue(shape, others |> Array.map (fun i -> data.Fields[data.Shape.Positions + i])))

    /// Whether every value of a set passes a test.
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

/// Converts values between i and .NET. The compiler writes the conversions of the types that it knows; these are the parts
/// that they share, and the conversions of what only the run time knows. An array of i is always an 'object[]' itself. .NET
/// takes a 'string[]' for one too, but it does not hold every value.
type Conversions =
    /// The bytes that a text has one character for each of. The compiler writes bytes as a constant in this way [7.1].
    static member BytesOfText(text: string) : byte[] = Array.init text.Length (fun i -> byte text[i])

    /// A value for a type parameter of a function of i, to which the code of a region gives a type of its own.
    static member ToClr(value: obj, target: Type) : obj =
        if target = typeof<obj> then value
        else
        match value with
        | :? int64 as n when target <> typeof<int64> -> Convert.ChangeType(n, target, Globalization.CultureInfo.InvariantCulture)
        | :? double as d when target = typeof<single> -> boxed (single d)
        | :? SetValue as d when target = typeof<bool> -> boxed (d.Shape.ConstructorId = 1)
        | :? Bytes when target = typeof<byte[]> -> boxed (Conversions.CopyBytes value)
        | :? (obj[]) as items when Conversions.IsArray target ->
            let inner = if target.IsArray then nonNull (target.GetElementType()) else target.GetGenericArguments()[0]
            let result = Array.CreateInstance(inner, items.Length)
            for i in 0 .. items.Length - 1 do result.SetValue(Conversions.ToClr(items[i], inner), i)
            if target.IsArray then boxed result
            else
                // An 'ImmutableArray' is documented to be one reference to its array. 'AsImmutableArray' would need
                // reflection for a type that only the run time knows, which a native executable cannot use.
                let mutable reference = boxed result
                let place = &Runtime.CompilerServices.Unsafe.As<obj, byte>(&reference)
                nonNull (Runtime.CompilerServices.RuntimeHelpers.Box(&place, target.TypeHandle))
        | _ -> value

    static member private IsArray(t: Type) =
        t.IsArray || t.IsGenericType && t.GetGenericTypeDefinition() = typedefof<ImmutableArray<_>>

    /// The bytes of a 'Bytes', which .NET can change.
    static member CopyBytes(value: obj) : byte[] = (value :?> Bytes).Memory.ToArray()

    /// The elements of an array of i as values of the type that .NET knows them by.
    static member Unboxed<'T>(items: obj[]) : 'T[] =
        let made = Array.zeroCreate<'T> items.Length
        for i in 0 .. made.Length - 1 do made[i] <- unbox<'T> items[i]
        made

    /// Integers of .NET as values of i, which share an object for each small one.
    static member Integers(items: int64[]) : obj[] =
        let made = Array.zeroCreate<obj> items.Length
        for i in 0 .. made.Length - 1 do made[i] <- Operations.Int items[i]
        made

    /// Other elements of an array of .NET as values of i, which are objects of the same types.
    static member Boxed<'T>(items: 'T[]) : obj[] =
        let made = Array.zeroCreate<obj> items.Length
        for i in 0 .. made.Length - 1 do made[i] <- Conversions.Opaque(box items[i])
        made

    /// A copy of an array whose elements cross unchanged, for the side that did not have it.
    static member Copy(items: obj[]) : obj[] =
        let copy = Array.zeroCreate<obj> items.Length
        Array.Copy(items, copy, items.Length)
        copy

    /// An array of i for a type parameter to which the code of a region gives a type of its own.
    static member Shared<'T>(items: ImmutableArray<obj>) : ImmutableArray<'T> =
        match boxed items with
        | :? ImmutableArray<'T> as same -> same
        | _ -> ImmutableArray.CreateRange(items, fun item -> unbox<'T> (Conversions.ToClr(item, typeof<'T>)))

    /// The same array the other way.
    static member Objects<'T>(items: ImmutableArray<'T>) : ImmutableArray<obj> =
        match boxed items with
        | :? ImmutableArray<obj> as same -> same
        | _ -> ImmutableArray.CreateRange(items, fun item -> Conversions.FromClr(box item))

    /// A value of a type parameter, which is an i value already.
    static member Opaque(value: objnull) : obj =
        match value with
        | null -> raise (ProgramStoppedException "A .NET member returned null.")
        | v -> v

    /// The bytes of an array, which .NET can change after this.
    static member BytesOf(items: byte[] | null) : obj = boxed (Bytes.Copy(ReadOnlyMemory(Conversions.Opaque items :?> byte[])))

    /// A value whose type .NET does not say.
    static member FromClr(value: objnull) : obj =
        match value with
        | null -> Conversions.Opaque value
        | :? (byte[]) as items -> Conversions.BytesOf items
        | :? bool as b -> Operations.Bool b
        | :? int as n -> Operations.Int(int64 n)
        | :? int16 as n -> Operations.Int(int64 n)
        | :? sbyte as n -> Operations.Int(int64 n)
        | :? byte as n -> Operations.Int(int64 n)
        | :? uint16 as n -> Operations.Int(int64 n)
        | :? uint32 as n -> Operations.Int(int64 n)
        | :? uint64 as n -> Operations.Int(Checked.int64 n)
        | :? single as f -> boxed (double f)
        | :? Collections.IList as items when Conversions.IsArray(items.GetType()) ->
            boxed [| for item in items -> Conversions.FromClr item |]
        | other -> other

module private Show =
    let private escape (s: string) =
        let result = StringBuilder "\""
        /// Whether a code unit is half of a surrogate pair without the other half.
        let isAlone i =
            Char.IsSurrogate s[i]
            && not (i + 1 < s.Length && Char.IsSurrogatePair(s[i], s[i + 1]) || i > 0 && Char.IsSurrogatePair(s[i - 1], s[i]))
        for i in 0 .. s.Length - 1 do
            match s[i] with
            | '"' -> result.Append "\\\"" |> ignore
            | '\\' -> result.Append "\\\\" |> ignore
            | '\n' -> result.Append "\\n" |> ignore
            | '\t' -> result.Append "\\t" |> ignore
            | '\r' -> result.Append "\\r" |> ignore
            | c when Char.IsControl c || isAlone i -> result.Append $"\\u{{{int c:x}}}" |> ignore
            | c -> result.Append c |> ignore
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
                | :? double as d when Double.IsNaN d -> result.Append "math.nan" |> ignore
                | :? double as d when Double.IsInfinity d ->
                    result.Append(if d > 0.0 then "math.infinity" else "-math.infinity") |> ignore
                | :? double as d ->
                    // .NET writes 1.0e30 as '1E+30'.
                    let text = d.ToString("R", CultureInfo.InvariantCulture).Split 'E'
                    result.Append text[0] |> ignore
                    if not (text[0].Contains '.') then result.Append ".0" |> ignore
                    if text.Length > 1 then
                        result.Append('e').Append(Int32.Parse(text[1], CultureInfo.InvariantCulture)) |> ignore
                | :? string as s -> result.Append(escape s) |> ignore
                // Arrays have no literal, so they show as the call that makes them.
                | :? (obj[]) as items -> enclose "arrays.of(" ")" items.Length (fun _ -> "") (fun i -> items[i])
                | :? SetValue as data ->
                    let shape = data.Shape
                    match shape.Source with
                    | null ->
                        let label i = if i < shape.Positions then "" else shape.Labels[i - shape.Positions] + " = "
                        enclose (shape.Name + "(") ")" shape.Count label (fun i -> data.Fields[i])
                    | source -> result.Append(source.Invoke data) |> ignore
                | :? Function -> result.Append "<function>" |> ignore
                // What a region passes to a generic function has the form of .NET.
                | :? bool as bit -> result.Append(if bit then "#True()" else "#False()") |> ignore
                | :? Runtime.CompilerServices.ITuple as set -> enclose "(" ")" set.Length (fun _ -> "") (fun i -> nonNull set[i])
                // Only a union that nothing has set holds nothing.
                | :? Runtime.CompilerServices.IUnion as union ->
                    match union.Value with
                    | null -> result.Append "null" |> ignore
                    | case -> pending.Push(Value case)
                | other -> result.Append(other.ToString()) |> ignore
        result.ToString()

/// Which statements of a program have run. A debug build of the tests of a package notes it for the package [5.7].
[<AbstractClass; Sealed>]
type Coverage private () =
    static let mutable places: string[] = [||]
    static let mutable reached: bool[] = [||]

    /// Compiled code calls this once, and then sets the element of each statement that it comes to. A place is a path, a
    /// tab, and a line. They are one text, because a constant of an assembly cannot be an array. 'before' has '1' for each
    /// statement that a macro has run, while the program was compiled.
    static member Start(statements: string, before: string) : bool[] =
        places <- if statements = "" then [||] else statements.Split '\n'
        reached <- [| for c in before -> c = '1' |]
        reached

    /// The files that have statements.
    static member Files() : string[] = places |> Array.map (fun place -> place.Substring(0, place.IndexOf '\t')) |> Array.distinct

    /// The line of each statement of a file that has run, or that has not.
    static member Lines(file: string, hasRun: bool) : int64[] =
        [| for i in 0 .. places.Length - 1 do
               let place = places[i]
               if reached[i] = hasRun && place.StartsWith(file + "\t", StringComparison.Ordinal) then
                   Int64.Parse(place.AsSpan(file.Length + 1), Globalization.CultureInfo.InvariantCulture) |]

[<AbstractClass; Sealed>]
type Runtime private () =
    static member Panic() : Function =
        Lambda(Func<SetValue, Services, obj>(fun a _ -> Operations.Panic(a.Fields[0] :?> string)))

    static member Show(value: obj) : string = Show.value value

    /// The source of the struct of a nominal type, from the name of its constructor and its fields.
    static member ShowStruct(name: string, labels: (string | null)[], values: obj[]) : string =
        let parts =
            values
            |> Array.mapi (fun i value ->
                match labels[i] with
                | null -> Show.value value
                | label -> label + " = " + Show.value value)
        name + "(" + String.Join(", ", parts) + ")"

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
    static member Places(error: exn) : string[] =
        let here = Environment.CurrentDirectory
        let place (frame: StackFrame) =
            match frame.GetFileName() with
            | null when not Runtime.HasSourcePositions -> Runtime.Function frame
            | null -> None
            | file when file.EndsWith(".i", StringComparison.Ordinal) ->
                let relative = Path.GetRelativePath(here, file)
                let shown = if relative.StartsWith("..", StringComparison.Ordinal) then file else relative
                Some $"{shown}({frame.GetFileLineNumber()},{frame.GetFileColumnNumber()})"
            | _ -> None
        // A recursion repeats one place, which can be millions of times.
        let repeats (frame: StackFrame, previous: StackFrame) =
            frame.GetILOffset() = previous.GetILOffset() && frame.GetNativeOffset() = previous.GetNativeOffset()
        let frames = StackTrace(error, true).GetFrames()
        [| for i in 0 .. frames.Length - 1 do
               if i = 0 || not (repeats (frames[i], frames[i - 1])) then yield! Option.toArray (place frames[i]) |]
        |> Array.fold (fun kept place -> if List.tryHead kept = Some place then kept else place :: kept) []
        |> List.rev
        |> Array.ofList

    /// What an error that stops a program says.
    static member Message(error: exn) : string =
        match error with
        | :? InsufficientExecutionStackException -> "The recursion is too deep."
        | e -> e.Message

    static member Report(error: exn) =
        eprintfn "Unhandled error: %s" (Runtime.Message error)
        let places = Runtime.Places error
        for place in Array.truncate 10 places do eprintfn "    at %s" place
        if places.Length > 10 then eprintfn "    ... and %d more places" (places.Length - 10)

    /// Whether an exception stops the program: it is neither a failure nor the end of a cancelled task.
    static member IsPanic(error: exn) : bool =
        match error with
        | :? FailureException | :? OperationCanceledException -> false
        | _ -> true

    /// Which of two exceptions goes on when both leave the same call: a panic before a failure, a failure before a
    /// cancellation, and otherwise the first. A second panic is reported here, so that none is lost.
    static member Worse(first: exn, second: exn) : exn =
        let rank (error: exn) =
            match error with
            | :? OperationCanceledException -> 0
            | :? FailureException -> 1
            | _ -> 2
        if rank second > rank first then second
        else
            if Runtime.IsPanic second && not (obj.ReferenceEquals(first, second)) then Runtime.Report second
            first

    /// The setting of .NET for how long a thread of the thread pool spins before it sleeps.
    static member private Spinning = "System.Threading.ThreadPool.UnfairSemaphoreSpinLimit"

    /// Runs the program on the scheduler, and returns its exit status.
    static member Run(body: Func<Task<obj>>) : int =
        Console.OutputEncoding <- Encoding.UTF8
        // The thread pool only passes on what has arrived, and the scheduler runs it, so the threads of the pool do not
        // spin before they sleep. A program that waits for one answer after another takes a third of the processor time.
        if isNull (AppContext.GetData Runtime.Spinning) then AppContext.SetData(Runtime.Spinning, "0")
        try
            match Scheduler.Result((fun () -> body.Invoke()), Action<Task>(Scheduler.WaitFor)) with
            | :? int64 as n -> int n
            | _ -> 0
        with e ->
            Runtime.Report e
            134
