// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// Queues: how tasks hand values to each other. Those who offer and those who take run at different speeds, and a
// bounded queue keeps the fast side from running ahead: 'offer' waits while the queue is full.
//
//     queue = queues.bounded[Int](16)
//     (_, total) = tasks.both(
//         () {
//             arrays.each(arrays.range(0, 1000), queue.offer)
//             queue.close()
//         },
//         () { arrays.sum(queues.drain(queue)) },
//     )
//
// 'select' waits for several queues at once.
//
// Waiting on a queue is where a cancelled task stops. A program that waits for a value that no task will offer does
// not end.

(
	std/arrays,
	(if) = std/core,
	(#Cons, #Nil, List, to_array) = std/lists,
	(#None, #Some, Option) = std/options,
	std/tasks,
)

(
	#Queue(..),
	bounded,
	unbounded,
	sliding,
	dropping,
	select,
	each,
	drain,
)

--- C# pure
using System;
using System.Collections.Generic;
using System.Runtime.ExceptionServices;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// Calls 'body' with the operations of a new queue. A capacity of 0 is no limit.
public static ValueTask<R> Open<T, O, R>(
    long capacity,
    long surplus,
    Func<Func<T, ValueTask>, Func<Func<T, ValueTask<O>>, Func<ValueTask<O>>, ValueTask<O>>, Action, ValueTask<R>> body)
{
    var line = new Line<T>(capacity > 0 ? capacity : long.MaxValue, (Surplus)surplus);
    async ValueTask Put(T value)
    {
        if ((await line.Pass(true, value)).Closed)
            throw new ProgramStoppedException("A value was offered to a queue that is closed.");
    }
    async ValueTask<O> Next(Func<T, ValueTask<O>> some, Func<ValueTask<O>> none)
    {
        var (closed, value) = await line.Pass(false, default);
        return closed ? await none() : await some(value);
    }
    return body(Put, Next, line.Close);
}

// What happens to a value that is offered to a full queue: its task waits, or the oldest value is forgotten for it, or it
// is forgotten itself. The module of i below names them by their numbers.
private enum Surplus { Waits, ReplacesOldest, IsDropped }

// The queue, which works as a channel of Go: either values are in it, or tasks wait for them, and tasks wait to add a
// value only while it is full. Whoever makes a step possible does it for the task that has waited longest.
private sealed class Line<T>(long capacity, Surplus surplus)
{
    private readonly Bubble home = Bubble.Current;
    private Guard guard;
    private readonly Queue<T> values = new();
    private readonly LinkedList<Waiter<T>> takers = new();
    private readonly LinkedList<Waiter<T>> givers = new();
    private bool closed;

    // Adds 'value' or takes one, and waits until that is possible. A task that waits holds no thread.
    public async ValueTask<(bool Closed, T Value)> Pass(bool adds, T value)
    {
        var option = Option.Open;
        var ended = false;
        if (option == null && Try(adds, ref value, ref ended, null)) return (ended, value);
        var waiter = new Waiter<T>(option?.Choice) { Value = value };
        if (!Try(adds, ref waiter.Value, ref waiter.Closed, waiter))
        {
            var cancellation = Fiber.Cancellation;
            using var cancelled = cancellation.UnsafeRegister(_ => waiter.Abandon(cancellation), null);
            try
            {
                await Bubble.Idle(home, waiter.Task);
            }
            catch (OperationCanceledException)
            {
                Leave(waiter);
                throw;
            }
        }
        option?.Choose();
        return (waiter.Closed, waiter.Value);
    }

    // Takes the step if it is possible now. If it is not, 'waiter' waits for it, unless it is null.
    private bool Try(bool adds, ref T value, ref bool ended, Waiter<T> waiter)
    {
        Waiter<T> served = null;
        guard.Enter();
        var possible = closed || (adds ? values.Count < capacity || surplus != Surplus.Waits : values.Count > 0);
        if (!possible)
        {
            if (waiter != null) waiter.Place = (adds ? givers : takers).AddLast(waiter);
        }
        else if (waiter != null && !waiter.Claim()) possible = false;
        else if (adds && !closed)
        {
            served = First(takers);
            if (served != null) served.Value = value;
            else if (values.Count < capacity) values.Enqueue(value);
            else if (surplus == Surplus.ReplacesOldest)
            {
                values.Dequeue();
                values.Enqueue(value);
            }
        }
        else if (!adds && values.Count > 0)
        {
            value = values.Dequeue();
            served = First(givers);
            if (served != null) values.Enqueue(served.Value);
        }
        else ended = true;
        guard.Exit();
        served?.SetResult();
        return possible;
    }

    private static Waiter<T> First(LinkedList<Waiter<T>> waiters)
    {
        while (waiters.First != null)
        {
            var waiter = waiters.First.Value;
            waiters.RemoveFirst();
            if (waiter.Claim()) return waiter;
        }
        return null;
    }

    private void Leave(Waiter<T> waiter)
    {
        guard.Enter();
        waiter.Place?.List?.Remove(waiter.Place);
        guard.Exit();
    }

    public void Close()
    {
        var left = new List<Waiter<T>>();
        guard.Enter();
        closed = true;
        foreach (var waiters in new[] { takers, givers })
            for (var waiter = First(waiters); waiter != null; waiter = First(waiters))
                left.Add(waiter);
        guard.Exit();
        foreach (var waiter in left)
        {
            waiter.Closed = true;
            waiter.SetResult();
        }
    }
}

// A task that waits for a step of a queue. Whoever claims it does the step for it, or cancels it.
private sealed class Waiter<T>(Choice choice) : TaskCompletionSource(
    // Code that is not part of a task would otherwise continue inside the step of another.
    Fiber.Current == null ? TaskCreationOptions.RunContinuationsAsynchronously : TaskCreationOptions.None)
{
    public LinkedListNode<Waiter<T>> Place;
    public T Value;
    public bool Closed;
    private int claimed;

    public bool Claim() => (choice == null || choice.Decide()) && Interlocked.Exchange(ref claimed, 1) == 0;

    public void Abandon(CancellationToken cancellation)
    {
        if (Interlocked.Exchange(ref claimed, 1) == 0) SetCanceled(cancellation);
    }
}

// A lock that is held for some nanoseconds. Who does not get it tries again after a while, and waits longer each time, so
// that the one that has it can go on. With a lock of .NET, ten tasks that share a queue take twice as long.
private struct Guard
{
    private const int Longest = 1024;
    private int held;

    public void Enter()
    {
        var pause = 1;
        while (Interlocked.Exchange(ref held, 1) != 0)
            do
            {
                Thread.SpinWait(pause);
                if (pause < Longest) pause *= 2;
                // The thread that has the lock may not be running.
                else Thread.Sleep(0);
            } while (Volatile.Read(ref held) != 0);
    }

    public void Exit() => Volatile.Write(ref held, 0);
}

// What the options of one 'select' share: only one of them is chosen. They start in any order, so that none of several
// queues that always have a value is forgotten.
private sealed class Choice
{
    private readonly int[] order;
    private int decided;

    public Choice(long count)
    {
        order = new int[count];
        for (var i = 0; i < order.Length; i++) order[i] = i;
        Random.Shared.Shuffle(order);
    }

    public long this[long place] => order[place];

    public bool Decide() => Interlocked.Exchange(ref decided, 1) == 0;
}

// What the task of an option keeps with it. Its first step of a queue, or else its end, is what counts.
private sealed class Option(Choice choice, Action others)
{
    public Choice Choice => choice;

    public bool Chosen { get; private set; }

    // The option that the current task runs, as long as its next step can be the one that counts. What cannot be
    // cancelled is not such a step: a cleanup also uses a queue when its option was not chosen.
    public static Option Open =>
        Fiber.Current is { Shielded: false, State: Option { Chosen: false } option } ? option : null;

    // Says that the option is the one, and cancels the others.
    public void Choose()
    {
        Chosen = true;
        others();
    }
}

public static object Choose(long count) => new Choice(count);

public static long Place(object choice, long place) => ((Choice)choice)[place];

// Runs an option in a task of its own. If another one is chosen, it does not return and is cancelled.
public static async ValueTask<R> Offered<R>(object choice, Action others, Func<ValueTask<R>> body)
{
    var option = new Option((Choice)choice, others);
    Fiber.Current.State = option;
    R result = default;
    ExceptionDispatchInfo failure = null;
    try
    {
        result = await body();
    }
    catch (Exception e) when (!Runtime.IsPanic(e))
    {
        failure = ExceptionDispatchInfo.Capture(e);
    }
    if (!option.Chosen)
    {
        // Another option may have a value already, and has only not said so yet.
        if (!option.Choice.Decide()) await Task.Delay(Timeout.Infinite, Fiber.Cancellation);
        option.Choose();
    }
    failure?.Throw();
    return result;
}

--- i
// 'offer' adds a value, and waits while the queue is full if it is 'bounded'. 'take' removes the value that has been in the queue for the
// longest, and waits while the queue is empty; it is '#None' when the queue is closed and empty. 'close' says that no
// more values will be offered: offering one after it stops the program. Tasks that wait, to offer or to take, are
// served in the order in which they began to wait.
#Queue = [A](
	offer = (A) -> (),
	take  = () -> Option[A],
	close = () -> (),
)

// A queue that holds at most 'capacity' values. While it is full, 'offer' waits.
bounded = [A](capacity : Int) -> #Queue[A] { limited[A]("bounded", capacity, 0) }

// A queue without a limit: 'offer' never waits.
unbounded = [A]() -> #Queue[A] { queue[A](0, 0) }

// A queue that keeps the last 'capacity' values: 'offer' never waits, and forgets the oldest value of a full queue.
sliding = [A](capacity : Int) -> #Queue[A] { limited[A]("sliding", capacity, 1) }

// A queue that keeps the first 'capacity' values: 'offer' never waits, and does nothing if the queue is full.
dropping = [A](capacity : Int) -> #Queue[A] { limited[A]("dropping", capacity, 2) }

limited = [A](name : String, capacity : Int, surplus : Int) -> #Queue[A] {
	@if(capacity > 0, queue[A](capacity, surplus), panic("queues." <> name <> ": 'capacity' must be greater than 0."))
}

// Runs the first of the options whose turn at a queue comes, and returns its result:
//
//     queues.select(arrays.of(
//         () { jobs.take() |> (#Some(job)) { work(job) } & (#None()) { () } },
//         () { results.offer(result) },
//         () { clock.sleep(1000) },
//     ))
//
// The options run at the same time until one of them has offered or taken a value, or has ended without. The others are
// cancelled then, and have offered and taken nothing. This holds for what an option does itself, and not for tasks that
// it starts. If the turn of several has come, any of them may be the one. There must be an option.
select = [A, N](options : Array[() <- (..N) -> A]) -> A {
	choice = choose(arrays.length(options))
	tasks.contest(arrays.length(options), (index : Int, others : () -> ()) -> A {
		offered(choice, others, arrays.at(options, place(choice, index)))
	})
}

// Takes every value and calls 'action' with it, until the queue is closed and empty.
each = [A, N](queue : #Queue[A], action : (A) <- (..N) -> ()) -> () {
	queue.take()
	|> (#Some(value)) {
		action(value)
		each(queue, action)
	}
	 & (#None()) { () }
}

// Takes every value until the queue is closed and empty. The values are in the order in which they were taken.
drain = [A](queue : #Queue[A]) -> Array[A] { taken(queue, #Nil()) |> to_array |> arrays.reverse }

taken = [A](queue : #Queue[A], before : List[A]) -> List[A] {
	queue.take()
	|> (#Some(value)) { taken(queue, #Cons(value, before)) }
	 & (#None()) { before }
}

queue = [A](capacity : Int, surplus : Int) -> #Queue[A] {
	open(capacity, surplus, (
		put    : (A) -> (),
		next   : ((A) -> Option[A], () -> Option[A]) -> Option[A],
		finish : () -> (),
	) -> #Queue[A] {
		#Queue(
			offer = put,
			take = () -> Option[A] {
				next((value : A) -> Option[A] { #Some(value) }, () -> Option[A] { #None() })
			},
			close = finish,
		)
	})
}
