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
open System.Threading.Tasks
open Microsoft.FSharp.NativeInterop

// 'stackalloc' shows where the stack of the current thread is.
#nowarn "9"

/// The program cannot continue: panic, overflow, division by zero, or misuse of a continuation [5.3].
type ProgramStoppedException(message: string) =
    inherit Exception(message)

/// The signal that stops the current task at its next wait. The tasks of 'std/tasks' have one; a region that waits
/// observes it, so that a task that is no longer wanted ends. It follows the task across its waits.
type Cancellation private () =
    static let current = AsyncLocal<CancellationToken>()

    static member Current
        with get () = current.Value
        and set (value: CancellationToken) = current.Value <- value

    /// Waits for a number of milliseconds, or until the current task is cancelled. No thread is held while it waits.
    static member Sleep(milliseconds: int64) : Task =
        // 'Task.Delay' takes at most about 49 days at a time.
        let longest = 1_000_000_000L
        let token = current.Value
        if milliseconds <= 0L then Task.CompletedTask
        elif milliseconds <= longest then Task.Delay(TimeSpan.FromMilliseconds(double milliseconds), token)
        else
            task {
                let mutable remaining = milliseconds
                while remaining > 0L do
                    let part = min remaining longest
                    do! Task.Delay(TimeSpan.FromMilliseconds(double part), token)
                    remaining <- remaining - part
            }
            :> Task

/// The coroutine that the current task runs in, or null [5.4]. 'std/coroutines' keeps it, and a task that starts is in
/// none. It follows the task across its waits.
type Coroutine private () =
    static let current = AsyncLocal<obj | null>()

    static member Current
        with get () = current.Value
        and set (value: obj | null) = current.Value <- value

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

/// A thread of the scheduler.
[<Sealed>]
type private Worker() =
    /// The address of the stack where the thread looks for work.
    [<DefaultValue>]
    val mutable StackBase: nativeint

    /// How many pieces of work the thread has taken, and the number that the monitor saw last.
    [<DefaultValue>]
    val mutable Taken: int

    [<DefaultValue>]
    val mutable Seen: int

    /// Whether the thread runs a piece of work.
    [<DefaultValue>]
    val mutable Busy: bool

    /// 1 if the monitor has asked the task that runs on the thread to yield.
    [<DefaultValue>]
    val mutable Asked: int

    /// 1 if the task did not yield, so that another thread takes its share of the processors.
    [<DefaultValue>]
    val mutable Stuck: int

    /// The number of synchronous .NET calls that the task is inside, during which it cannot yield.
    [<DefaultValue>]
    val mutable Pinned: int

    /// Whether the task waits for another on the thread, which another thread already stands in for.
    [<DefaultValue>]
    val mutable Blocked: bool

    /// Whether the task has given its processor to others, and the thread waits at its gate for a turn.
    [<DefaultValue>]
    val mutable Parked: bool

    /// How many times the thread has looked for what waits.
    [<DefaultValue>]
    val mutable Picks: int

    /// Where the thread waits while another has its processor.
    member val Gate = new ManualResetEventSlim(false)

/// Runs i code on threads with large stacks, because recursion is the only loop. A function that waits gives its thread
/// back, and continues later on one of these threads, so the number of functions that wait is bounded by memory only.
///
/// As many threads run as there are processors. A task that computes for more than a time slice while others wait is
/// preempted, as in Go: a monitor asks it to yield, and it does so where it next enters a function. A function that
/// can wait returns to the scheduler and continues later on any thread. One that cannot, or one deep in a recursion,
/// which would be costly to set aside, keeps its thread and the stack on it: the thread hands its processor to what
/// waits and sleeps until its turn comes again, so no more threads run than before. Only a task in a loop of a region
/// cannot be asked, and then the monitor starts another thread.
[<Sealed>]
type Scheduler private () =
    inherit TaskScheduler()

    /// The size of the stack of each thread. Only the part that a recursion reaches takes memory.
    static let stack = 256 * 1024 * 1024
    /// How long a task runs before others have their turn, in milliseconds.
    static let slice = 10
    /// The stack that a task can have in use and still yield: setting it aside takes time in proportion.
    static let shallow = 64n * 1024n
    /// The most threads that are started for tasks that do not yield, and the most preempted tasks that keep one.
    static let spare = 1000

    /// The number of threads that have been asked to yield, so that the check of each function is one read.
    [<VolatileField>]
    static let mutable requests = 0

    static let instance = Scheduler()

    [<ThreadStatic; DefaultValue>]
    static val mutable private current: Worker | null

    /// The task that the thread queues next is new or preempted, and waits for its turn.
    [<ThreadStatic; DefaultValue>]
    static val mutable private queuesTurn: bool

    /// What waits for a processor. 'woken' holds the tasks that what they waited for has woken. 'turns' holds the new
    /// and the preempted ones, which are tasks and the gates of threads, in the order in which they arrived. The woken
    /// go first, so that a task that mostly waits is not held up by those that compute.
    let woken = ConcurrentQueue<obj>()
    let turns = ConcurrentQueue<obj>()
    let work = new SemaphoreSlim(0)
    let processors = Environment.ProcessorCount
    let workers = ConcurrentDictionary<Worker, unit>(HashIdentity.Reference)
    let saturated = new AutoResetEvent false
    let mutable count = 0
    let mutable idle = 0
    /// The threads that wait for a task, as a synchronous .NET signature can require. Others take their places.
    let mutable blocked = 0
    let mutable stuck = 0
    /// The threads that sleep at their gates.
    let mutable parked = 0
    let mutable monitored = 0

    /// How many threads there can be.
    member private _.Target =
        processors + Volatile.Read(&blocked) + Volatile.Read(&parked) + min spare (Volatile.Read(&stuck))

    /// The address of the stack of the current thread.
    static member private StackAddress() : nativeint =
        NativePtr.toNativeInt (NativePtr.stackalloc<byte> 1)

    member private x.Loop(worker: Worker) =
        Scheduler.current <- worker
        worker.StackBase <- Scheduler.StackAddress()
        let mutable surplus = false
        while not surplus do
            Interlocked.Increment(&idle) |> ignore
            let signaled = work.Wait 1000
            Interlocked.Decrement(&idle) |> ignore
            if signaled then
                match x.Take worker with
                | ValueSome item ->
                    // More work waits than the threads that were idle have taken.
                    if x.Waiting then x.Grow()
                    match item with
                    | :? ManualResetEventSlim as gate ->
                        // This thread's processor goes to the one that waits at the gate.
                        Interlocked.Decrement(&parked) |> ignore
                        gate.Set()
                        surplus <- x.Retire()
                    | task ->
                        worker.Taken <- worker.Taken + 1
                        worker.Busy <- true
                        x.TryExecuteTask(task :?> Task) |> ignore
                        worker.Busy <- false
                        x.Forgive worker
                | ValueNone -> ()
            else
                // A thread that was started in place of another ends when it has nothing to do.
                surplus <- x.Retire()
        x.Forgive worker
        workers.TryRemove worker |> ignore

    /// Whether something waits for a processor.
    member private _.Waiting = not (woken.IsEmpty && turns.IsEmpty)

    /// What runs next. Every 61st time the woken go last, as in Go, so that they cannot keep the others out.
    member private _.Take(worker: Worker) : obj voption =
        worker.Picks <- worker.Picks + 1
        let first, second = if worker.Picks % 61 = 0 then turns, woken else woken, turns
        match first.TryDequeue() with
        | true, item -> ValueSome item
        | _ ->
            match second.TryDequeue() with
            | true, item -> ValueSome item
            | _ -> ValueNone

    /// Whether the thread is one too many, and ends.
    member private x.Retire() : bool =
        let present = Volatile.Read(&count)
        present > x.Target && Interlocked.CompareExchange(&count, present - 1, present) = present

    /// Gives the processor of a thread to what waits, and returns when the thread has a turn again. The stack of the
    /// task stays on the thread, so this works at any depth and in any method.
    member private x.Park(worker: Worker) =
        x.Forgive worker
        if x.Waiting && Volatile.Read(&parked) < spare then
            let gate = worker.Gate
            gate.Reset()
            worker.Parked <- true
            // Where another preempted thread is next, the processor goes straight to it, and no thread has to start.
            let taken =
                match turns.TryPeek() with
                | true, (:? ManualResetEventSlim) when woken.IsEmpty ->
                    match turns.TryDequeue() with
                    | true, item -> ValueSome item
                    | _ -> ValueNone
                | _ -> ValueNone
            match taken with
            | ValueSome(:? ManualResetEventSlim as next) ->
                turns.Enqueue gate
                next.Set()
            | _ ->
                // What was taken instead, because another thread changed the queue meanwhile, goes back.
                taken |> ValueOption.iter turns.Enqueue
                Interlocked.Increment(&parked) |> ignore
                turns.Enqueue gate
                work.Release() |> ignore
                x.Grow()
            gate.Wait()
            worker.Parked <- false
            // A new slice begins.
            worker.Taken <- worker.Taken + 1

    /// Withdraws what the monitor asked of a thread, which has done it or has finished what it ran.
    member private _.Forgive(worker: Worker) =
        if Interlocked.Exchange(&worker.Asked, 0) = 1 then Interlocked.Decrement(&requests) |> ignore
        if Interlocked.Exchange(&worker.Stuck, 0) = 1 then Interlocked.Decrement(&stuck) |> ignore

    member private x.Grow() =
        if Volatile.Read(&idle) = 0 then
            if Interlocked.Increment(&count) <= x.Target then
                let worker = Worker()
                workers.TryAdd(worker, ()) |> ignore
                let thread = Thread((fun () -> x.Loop worker), stack)
                thread.IsBackground <- true
                thread.Start()
            else
                Interlocked.Decrement(&count) |> ignore
                // Every thread is busy while work waits.
                if Interlocked.Exchange(&monitored, 1) = 0 then
                    let monitor = Thread((fun () -> x.Monitor()), 0)
                    monitor.IsBackground <- true
                    monitor.Start()
                saturated.Set() |> ignore

    /// Preempts the tasks that keep others from running. It sleeps while no work waits.
    member private x.Monitor() =
        while true do
            if not x.Waiting then saturated.WaitOne() |> ignore
            Thread.Sleep slice
            if x.Waiting then
                for pair in workers do
                    let worker = pair.Key
                    if worker.Busy && not worker.Blocked && not worker.Parked && worker.Taken = worker.Seen then
                        // The same work for a whole slice.
                        if Interlocked.Exchange(&worker.Asked, 1) = 0 then Interlocked.Increment(&requests) |> ignore
                        elif Interlocked.Exchange(&worker.Stuck, 1) = 0 then Interlocked.Increment(&stuck) |> ignore
                    worker.Seen <- worker.Taken
                x.Grow()

    override x.QueueTask(task) =
        if Scheduler.queuesTurn then
            Scheduler.queuesTurn <- false
            turns.Enqueue task
        else
            woken.Enqueue task
        x.Grow()
        work.Release() |> ignore

    override x.TryExecuteTaskInline(task, wasQueued) =
        match Scheduler.current with
        | null -> false
        | _ -> not wasQueued && x.TryExecuteTask task

    override _.GetScheduledTasks() =
        seq {
            for item in Seq.append woken turns do
                match item with
                | :? Task as task -> yield task
                | _ -> ()
        }

    member private x.Block(worker: Worker, task: Task) =
        let outer = worker.Blocked
        worker.Blocked <- true
        Interlocked.Increment(&blocked) |> ignore
        try
            if x.Waiting then x.Grow()
            task.Wait()
        finally
            Interlocked.Decrement(&blocked) |> ignore
            worker.Blocked <- outer

    /// Whether a task has been asked to yield. Each function asks when it starts.
    static member Preempting = requests <> 0

    /// Lets others run, if the current task has been asked to: it then continues after those that wait. It is for a
    /// function that can wait.
    static member Preempt() : Task =
        match Scheduler.current with
        | null -> Task.CompletedTask
        | worker when worker.Asked = 0 -> Task.CompletedTask
        // The task cannot give up the thread here, or setting a deep stack aside would take long.
        | worker when worker.Pinned > 0 || worker.StackBase - Scheduler.StackAddress() > shallow ->
            instance.Park worker
            Task.CompletedTask
        | worker ->
            instance.Forgive worker
            Scheduler.queuesTurn <- true
            Task.Factory.StartNew((fun () -> ()), CancellationToken.None, TaskCreationOptions.DenyChildAttach, instance)

    /// The same, for a function that cannot wait.
    static member Relinquish() =
        match Scheduler.current with
        | null -> ()
        | worker -> if worker.Asked = 1 then instance.Park worker

    /// Surrounds a call that a synchronous .NET signature makes, which cannot yield.
    static member Pin() =
        match Scheduler.current with
        | null -> ()
        | worker -> worker.Pinned <- worker.Pinned + 1

    static member Unpin() =
        match Scheduler.current with
        | null -> ()
        | worker -> worker.Pinned <- worker.Pinned - 1

    /// Starts a function as a task of its own.
    static member Start(body: Func<Task<obj>>) : Task<obj> =
        Scheduler.queuesTurn <- true
        Task.Factory
            .StartNew<Task<obj>>(body, CancellationToken.None, TaskCreationOptions.DenyChildAttach, instance)
            .Unwrap()

    /// Starts work of a region as a task of its own.
    static member Start(body: Func<Task>) : Task =
        Scheduler.queuesTurn <- true
        Task.Factory
            .StartNew<Task>(body, CancellationToken.None, TaskCreationOptions.DenyChildAttach, instance)
            .Unwrap()

    /// Calls a function from .NET code that is not part of a program, such as the compiler when it expands a macro:
    /// on the scheduler, with the calls that the function leaves to its caller.
    static member Complete(call: Func<Task<obj>>) : obj =
        let whole () : Task<obj> =
            task {
                let! first = call.Invoke()
                let mutable value = first
                while (value :? Pending) do
                    let! next = (value :?> Pending).Run()
                    value <- next
                return value
            }
        Scheduler.Start(Func<Task<obj>> whole).GetAwaiter().GetResult()

    /// The result of a call for code that cannot wait, such as a callback of a synchronous .NET signature. If the
    /// function waits, the thread waits with it, and another thread takes its place.
    static member Wait(task: Task<obj>) : obj =
        match Scheduler.current with
        | null -> ()
        | worker -> if not task.IsCompleted then instance.Block(worker, task)
        task.GetAwaiter().GetResult()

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

    let result (value: objnull) : Task<obj> =
        match value with
        | :? (obj[]) as items -> Task.FromResult(boxed items)
        | other -> Task.FromResult(Conversions.FromClr other)

    override _.Apply0 services =
        match target with
        | :? Func<obj> as f -> result (f.Invoke())
        | _ -> base.Apply0 services

    override _.Apply1(a, services) =
        match target with
        | :? Func<obj, obj> as f -> result (f.Invoke a)
        | :? Action<obj> as f ->
            f.Invoke a
            Task.FromResult Operations.Unit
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
        Task.FromResult(if invoke.ReturnType = typeof<Void> then Operations.Unit else Conversions.FromClr result)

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

    /// Runs the program on the scheduler, and returns its exit status.
    static member Run(body: Func<Task<obj>>) : int =
        Console.OutputEncoding <- Encoding.UTF8
        try
            match Scheduler.Start(body).GetAwaiter().GetResult() with
            | :? int64 as n -> int n
            | _ -> 0
        with e ->
            Runtime.Report e
            134
