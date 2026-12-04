//// Typed requests, cancellation groups and replaceable waits.
////
//// Stability: experimental. Since: 1.0.0. Tracking: docs/design/std-v3.md#32-language-support-and-native-effects--lane-a.
(
	i/resource
)

(
	Await(..)
	Root(..)
	Owner(..)
	RequestState(..)
	open_root
	close_root
	open_owner
	close_owner
	count
	count_root
	settled_owner
	settled_root
	cancel_all
	cancel_all_root
	wait_none
	wait_none_root
	within
	ready
	ticket
	state
	take
	settled
	cancel
	wait
	await
	await_owned
	wait_any
	poll_requests
)

Await = (wait = (Ticket) -> ())

Root = (key = Key(()))

Owner = (key = Key(()), root = Root)

Waiting = ()
Ready(A) = (A)
Cancelled = ()
Taken = ()
RequestState(A) = Waiting | Ready(A) | Cancelled | Taken

@runtime("ilang:request", "open_root")
_new_root : (Key(())) -> Key(())

@runtime("ilang:request", "close_root")
_end_root : (Key(())) -> ()

@runtime("ilang:request", "open_owner")
new_owner : (Key(())) -> Key(())

@runtime("ilang:request", "close_owner")
end_owner : (Key(())) -> ()

@runtime("ilang:request", "count")
group_count : (Key(())) -> Int

@runtime("ilang:request", "count_root")
root_count : (Key(())) -> Int

@runtime("ilang:request", "cancel_all")
cancel_group : (Key(())) -> ()

@runtime("ilang:request", "cancel_all_root")
_cancel_root : (Key(())) -> ()

@runtime("ilang:request", "observe_owner")
observe_owner : (Key(())) -> Request(())

@runtime("ilang:request", "observe_root")
_observe_root : (Key(())) -> Request(())

open_root = () <- (parent : Root) -> Root { Root(key = _new_root(parent.key)) }

close_root = (root : Root) { _end_root(root.key) }

open_owner = () <- (root : Root) -> Owner {
	Owner(key = new_owner(root.key), root = root)
}

close_owner = (owner : Owner) { end_owner(owner.key) }

count = (owner : Owner) { group_count(owner.key) }

count_root = (root : Root) { root_count(root.key) }

settled_owner = (owner : Owner) { count(owner) == 0 }

settled_root = (root : Root) { count_root(root) == 0 }

cancel_all = (owner : Owner) { cancel_group(owner.key) }

cancel_all_root = (root : Root) { _cancel_root(root.key) }

retain = (value) { value }

within = (body) {
	owner = open_owner()
	resource.ensure(() { retain(body()) <- (owner) }, () { close_owner(owner) })
}

wait_none = (owner : Owner) { await_owned(observe_owner(owner.key)) }

wait_none_root = (root : Root) { await_owned(_observe_root(root.key)) }

/// A fresh completed fake, with no group or host id.
@runtime("ilang:request", "ready")
ready : <A>(A) -> Request(A)

@runtime("ilang:request", "ticket")
ticket : <A>(Request(A)) -> Ticket

@runtime("ilang:request", "state")
read_state : <A>(Request(A)) -> Result(A, Int)

@runtime("ilang:request", "take")
take : <A>(Request(A)) -> A

@runtime("ilang:request", "settled")
settled : (Ticket) -> Bool

@runtime("ilang:request", "cancel")
cancel : (Ticket) -> ()

state = <A>(r : Request(A)) -> RequestState(A) {
	read_state(r) |>
		(Ok(value)) { Ready(value) }
		& (Error(0)) { Waiting() }
		& (Error(1)) { Cancelled() }
		& (Error(2)) { Taken() }
		& (Error(_)) { panic("request: invalid state") }
}

/// Waits for the answer and leaves its state alone; `await` also takes it.
wait = (r) <- (waiter : Await) { waiter.wait(ticket(r)) }

/// Borrows the producer; cancelling this waiter does not cancel its work.
await = (r) <- (waiter : Await) {
	waiter.wait(ticket(r))
	state(r) |>
		(Waiting()) { panic("request: wait returned early") }
		& (_) { take(r) }
}

/// Owns a non-resource-producing operation through all exits.
await_owned = (r) { resource.ensure(() { await(r) }, () { cancel(ticket(r)) }) }

/// Waits through answers of unlisted requests; terminal tickets return now.
@runtime("ilang:request", "wait_any")
wait_any : (List(Ticket)) -> ()

/// Gives the host a progress turn even when no request is outstanding.
@runtime("ilang:request", "poll")
poll_requests : () -> ()

// Entry provision calls these ordinary i definitions. Initial registration is
// the narrow entry bootstrap; public open_root always requires a live Root.
@runtime("ilang:request", "entry_root")
entry_root : () -> Key(())

@runtime("ilang:request", "entry_end")
entry_end : () -> ()

_entry = (body) {
	root = Root(key = entry_root())
	owner = Owner(key = new_owner(root.key), root = root)
	resource.ensure(
		() {
			retain(body()) <- (root, owner, Await(wait = (r) { wait_any([r]) }))
		},
		() { entry_end() },
	)
}

// Plan factories keep replacement values ordinary, including adapter seeds.
_provider_root = (seeds : List(Root), key : Key(())) -> Root {
	seeds |>
		([root]) { root }
		& ([]) { Root(key = key) }
		& (_) { panic("provider: invalid root seed") }
}

_provider_owner = (seeds : List(Owner)) <- (root : Root) -> Owner {
	seeds |>
		([owner]) { owner }
		& ([]) { Owner(key = new_owner(root.key), root = root) }
		& (_) { panic("provider: invalid owner seed") }
}

_provider_await = (seeds : List(Await)) -> Await {
	seeds |>
		([waiter]) { waiter }
		& ([]) { Await(wait = (r) { wait_any([r]) }) }
		& (_) { panic("provider: invalid await seed") }
}
