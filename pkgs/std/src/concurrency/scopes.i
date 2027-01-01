// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// How long things live: a resource that is released when it is no longer needed, whatever happens, and a task that does
// not outlive the function that needs it.
//
// 'ensure' cleans up after one function. A scope cleans up after everything that was acquired and started in it, the
// last first, so a function can open a resource and return it. That it leaves something to a scope is a part of its
// type:
//
//     open_log = () <- (_ : #Scope, _ : #Files) -> Log { scopes.acquire(() { open("log") }, close) }
//
// A cleanup runs when its function returns, raises, is cancelled, or panics, and nothing cuts it short.

(
	(catch) = std/failures,
	(#Ok) = std/results,
)

(
	#Scope(..),
	run,
	defer,
	acquire,
	ensure,
	uncancellable,
	cancellable,
)

open_scope : [A, N](((() -> ()) -> (), (() -> (), () -> ()) -> (Bool) -> ()) <- (..N) -> A) <- (..N) -> A =
	@extern("i_p_open_scope", pure = #True())

pass_on : [N]((() -> ()) -> (), () <- (..N) -> ()) <- (..N) -> () = @extern("i_p_pass_on", pure = #True())
protect : [A, N, M](() <- (..N) -> A, () <- (..M) -> ()) <- (..N, ..M) -> A = @extern("i_p_protect", pure = #True())
shield : [A, N](() <- (..N) -> A) <- (..N) -> A = @extern("i_p_shield", pure = #True())
unshield : [A, N](() <- (..N) -> A) <- (..N) -> A = @extern("i_p_unshield", pure = #True())

// A #Scope holds what outlives the function that made it, until the function that was given to 'run' ends. A function
// that needs '#Scope' leaves something there.
#Scope = (
	// Adds a cleanup that runs when the scope ends. 'defer' of this module is the usual way to use it.
	defer = (() -> ()) -> (),
	// Takes a task that is about to start, with how to cancel it and how to wait for its end. The result is called when
	// the task has ended, with whether it ended by a failure that nothing else hears of, which ends the scope.
	adopt = (cancel : () -> (), wait : () -> ()) -> (Bool) -> (),
)

// run runs 'body' with a scope of its own. When 'body' has ended, however it does, what was deferred runs and the tasks
// that still run are cancelled, the last first. The result is that of 'body'.
run = [A, N](body : () <- (..N, #Scope) -> A) -> A {
	open_scope((defer, adopt) -> A {
		body() <- (#Scope(defer = defer, adopt = (cancel, wait) { adopt(cancel, wait) }))
	})
}

// defer runs 'cleanup' when the scope ends. 'cleanup' answers its own failures, because nobody waits for them any more.
// If the scope has ended already, it stops the program.
defer = [N](cleanup : () <- (..N, #Fail[Never]) -> ()) <- (scope : #Scope) -> () {
	pass_on(scope.defer, () { catch(cleanup) |> (#Ok(_)) { () } })
}

// acquire returns the resource that 'open' makes, and calls 'close' with it when the scope ends. Cancellation cannot
// come between the two.
acquire = [A, N, M](open : () <- (..N) -> A, close : (A) <- (..M, #Fail[Never]) -> ()) <- (_ : #Scope) -> A {
	uncancellable(() {
		resource = open()
		defer(() { close(resource) })
		resource
	})
}

// ensure runs 'cleanup' after 'body', whether 'body' returns, raises, is cancelled, or panics. The result is that of
// 'body'. It is how a resource is released that one function uses:
//
//     connection = open()
//     scopes.ensure(() { use(connection) }, () { close(connection) })
//
// If both raise, the caller receives what 'body' raised. 'cleanup' does not run when 'body' is a coroutine that is
// never resumed.
ensure = [A, N, M](body : () <- (..N) -> A, cleanup : () <- (..M) -> ()) -> A { protect(body, cleanup) }

// uncancellable runs 'body' to its end also when its task is cancelled, which takes effect afterwards. It is for steps
// that belong together, such as to take a job and to do it.
uncancellable = [A, N](body : () <- (..N) -> A) -> A { shield(body) }

// cancellable runs, inside 'uncancellable', a part that can be cancelled after all, such as the wait for the next job:
//
//     scopes.uncancellable(() { work(scopes.cancellable(inbox.take)) })
//
// In a function that is itself called where nothing can be cancelled, such as in a cleanup, this stays so.
cancellable = [A, N](body : () <- (..N) -> A) -> A { unshield(body) }
