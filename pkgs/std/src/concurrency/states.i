// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// State that changes while a function runs. It is a service, so the types show which functions can read or change
// it, and it lasts only as long as the 'run' that provides it:
//
//     (totals, last) = states.run(0, () <- (count : #State[Int]) {
//         arrays.map(arrays.of(1, 2, 3), (n) { count.update((total) { total + n }) })
//     })
//     // 'totals' is arrays.of(1, 3, 6), and 'last' is 6.
//
// Tasks that run at the same time can share a state. 'update' and 'modify' read and write it in one step, so no change
// is lost; 'get' followed by 'put' is two steps, between which another task can write.

(
	(csharp) = std/languages,
	(#None, #Some, Option) = std/options,
)

(
	#State(..),
	cell,
	run,
	modify,
)

--- csharp pure
using System;
using System.Threading;
using System.Threading.Tasks;
using I.Runtime;

// cell calls 'body' with functions that read a variable, set it, and change it. 'run' provides the same functions as a
// service: use 'run' unless you write a service of your own.
//
// Setting and changing exclude each other, so no change is lost when tasks share the variable. A value of i is a
// reference or a number of at most 64 bits, which .NET reads in one step, so reading takes no lock. A task that waits
// for the variable holds no thread, and a change function can change the variable that it changes.
public static ValueTask<R> Cell<S, R>(
    S initial, Func<Func<S>, Func<S, ValueTask>, Func<Func<S, ValueTask<S>>, ValueTask<S>>, ValueTask<R>> body)
{
    var variable = new Variable<S> { Value = initial };
    return body(() => variable.Value, variable.Put, variable.Update);
}

private sealed class Variable<S>
{
    private readonly Permits free = new(1);
    // The task that is inside a change of this variable. The tasks that it starts are not, though they see the value.
    private readonly AsyncLocal<object> holder = new();
    public S Value;

    private static object Current => (object)Fiber.Current ?? Outside;
    private static readonly object Outside = new();
    private bool IsHeld => holder.Value is { } task && task == Current;

    public async ValueTask Put(S next)
    {
        if (IsHeld)
        {
            Value = next;
            return;
        }
        await free.Take();
        Value = next;
        free.Give();
    }

    public async ValueTask<S> Update(Func<S, ValueTask<S>> change)
    {
        if (IsHeld) return Value = await change(Value);
        await free.Take();
        try
        {
            holder.Value = Current;
            return Value = await change(Value);
        }
        finally
        {
            holder.Value = null;
            free.Give();
        }
    }
}

--- i

// A #State is a value that functions read and change. 'run' provides one.
#State = [S](
	// Returns the value.
	get = () -> S,
	// Replaces the value.
	put = (S) -> (),
	// Stores what the function makes of the value, and returns it. Other tasks wait while the function runs, so it only
	// computes the next value.
	update = ((S) -> S) -> S,
)

// run runs 'body' with a state that starts as 'initial', and returns what 'body' returns and the final value.
run = [A, S, N](initial : S, body : () <- (..N, #State[S]) -> A) -> (A, S) {
	cell(initial, (read, write, change) -> (A, S) {
		result = body() <- (#State(get = read, put = write, update = change))
		(result, read())
	})
}

// modify changes the state and answers from what it was, in one step: 'change' gives the next value and the result. Use
// it where what to write depends on what is there, such as taking the next number or adding what is not yet present.
// Other tasks wait while 'change' runs, so it only computes.
modify = [A, S](change : (S) -> (S, A)) <- (state : #State[S]) -> A {
	none : Option[A] = #None()
	cell(none, (read, write, _) -> A {
		_ = state.update((before) -> S {
			(after, result) = change(before)
			write(#Some(result))
			after
		})
		read() |> (#Some(result)) { result } & (#None()) { panic("states.modify: 'update' did not call its function.") }
	})
}
