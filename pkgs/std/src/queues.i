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
// Waiting on a queue is where a cancelled task stops. A program that waits for a value that no task will offer does
// not end.

(
	std/arrays,
	(if) = std/core,
	(#Cons, #Nil, List, to_array) = std/lists,
	(#None, #Some, Option) = std/options,
)

(
	#Queue(..),
	bounded,
	unbounded,
	each,
	drain,
)

--- C#
using System;
using System.Threading.Channels;
using System.Threading.Tasks;
using I.Runtime;

// Calls 'body' with the operations of a new queue. A capacity of 0 is no limit. A task that waits for the queue holds
// no thread.
public static ValueTask<R> Open<T, O, R>(
    long capacity,
    Func<Func<T, ValueTask>, Func<Func<T, ValueTask<O>>, Func<ValueTask<O>>, ValueTask<O>>, Action, ValueTask<R>> body)
{
    var queue = capacity > 0
        ? Channel.CreateBounded<T>(new BoundedChannelOptions((int)Math.Min(capacity, int.MaxValue))
            { AllowSynchronousContinuations = true })
        : Channel.CreateUnbounded<T>(new UnboundedChannelOptions { AllowSynchronousContinuations = true });
    // A task that waits continues on its own context, so the one that wakes it never runs its code.
    // 'WriteAsync' and 'ReadAsync' hand a value to the task that has waited longest, and wake only that one.
    async ValueTask Put(T value)
    {
        try
        {
            await queue.Writer.WriteAsync(value, Fiber.Cancellation);
        }
        catch (ChannelClosedException)
        {
            throw new ProgramStoppedException("A value was offered to a queue that is closed.");
        }
    }
    async ValueTask<O> Next(Func<T, ValueTask<O>> some, Func<ValueTask<O>> none)
    {
        T value = default!;
        var closed = false;
        try
        {
            value = await queue.Reader.ReadAsync(Fiber.Cancellation);
        }
        catch (ChannelClosedException)
        {
            closed = true;
        }
        return closed ? await none() : await some(value);
    }
    return body(Put, Next, () => queue.Writer.TryComplete());
}

--- i
// 'offer' adds a value, and waits while the queue is full. 'take' removes the value that has been in the queue for the
// longest, and waits while the queue is empty; it is '#None' when the queue is closed and empty. 'close' says that no
// more values will be offered: offering one after it stops the program. Tasks that wait, to offer or to take, are
// served in the order in which they began to wait.
#Queue = [A](
	offer = (A) -> (),
	take  = () -> Option[A],
	close = () -> (),
)

// A queue that holds at most 'capacity' values, which must be greater than 0.
bounded = [A](capacity : Int) -> #Queue[A] {
	@if(capacity > 0, queue[A](capacity), panic("queues.bounded: 'capacity' must be greater than 0."))
}

// A queue without a limit: 'offer' never waits.
unbounded = [A]() -> #Queue[A] { queue[A](0) }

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

queue = [A](capacity : Int) -> #Queue[A] {
	open(capacity, (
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
