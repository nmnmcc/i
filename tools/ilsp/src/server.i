// SPDX-License-Identifier: GPL-3.0-or-later

// A scope owns the process and both queues for one snapshot. Ending
// the scope on an edit discards all old replies and cancels the worker,
// including any compile-time programs it was waiting for.

(
	(#Toolchain) = compiler/driver/toolchain,
	ilsp/framing,
	(get, items) = ilsp/protocol,
	(#Session) = ilsp/session,
	(#Queue) = std/concurrency/queues,
	(#Command, #Running) = std/system/commands,
)

(
	run,
)

#Input = (String)
#Message = (Json)
#Stopped = ()
#End = ()
Event = #Input | #Message | #Stopped | #End
#Channel = (active = Bool, send = (Json) -> (), receive = () -> Event)

// The worker sends notifications followed by a ready message. After
// that each line is the answer to the one outstanding request.
work = (process : #Running, s : #Session, incoming : #Queue[Event], outgoing : #Queue[Json]) -> () {
	write = (message : Json) { process.write(json.stringify(message) <> "\n") }
	read = () -> Json {
		line = options.default_value(process.read_line(), "")
		json.parse(line)
	}
	start = () -> () {
		message = read()
		@if(get(message, "ready") == #True(), (), {
			incoming.offer(#Message(message))
			start()
		})
	}
	_ = catch(() {
		write(session.snapshot(s))
		start()
		queues.each(outgoing, (request) {
			write(request)
			incoming.offer(#Message(read()))
		})
	})
	incoming.offer(#Stopped())
}

connect = (tc : #Toolchain, s : #Session, input : #Queue[Event]) <- (_ : #Scope) -> #Channel {
	dir = scopes.acquire(() { toolchain.work() }, toolchain.remove)
	cmd = #Command(..commands.command(tc.binary, "--analyze"), variables = arrays.of(("TMPDIR", dir)))
	worker = commands.start(cmd)
	incoming = queues.bounded[Event](16)
	outgoing = queues.bounded[Json](1)
	_ = tasks.start(() { work(worker, s, incoming, outgoing) })
	#Channel(active = #True(), send = outgoing.offer, receive = () {
		queues.select(arrays.of(() { options.or_panic(input.take()) }, () { options.or_panic(incoming.take()) }))
	})
}

#Restart = (#Session, Bool)
Result = #Restart | Int

// A serial number distinguishes a cancelled request from the next use
// of the same JSON-RPC identifier.
listen = (s : #Session, channel : #Channel, busy : Int) -> Result {
	first = arrays.first(s.pending)
	sent = first
		|> (#Some(r) ? busy == 0) {
			channel.send(r.request)
			r.serial
		}
		 & (_) { busy }
	channel.receive()
	|> (#Input(body)) {
		session.handle(s, body)
		|> ((updated, "exit")) { @if(updated.shutdown, 0, 1) }
		 & ((updated, "restart")) { #Restart(updated, not(updated.shutdown) && { not(maps.is_empty(updated.documents)) || not(arrays.is_empty(updated.pending)) }) }
		 & ((updated, _) ? not(channel.active) && not(arrays.is_empty(updated.pending))) { #Restart(updated, #True()) }
		 & ((updated, _)) { listen(updated, channel, sent) }
	}
	 & (#Message(message) ? options.is_some(json.get(message, "watchers"))) {
		session.register(s, items(message, "watchers"))
		listen(s, channel, sent)
	 }
	 & (#Message(message) ? options.is_some(json.get(message, "method"))) {
		framing.write(message)
		listen(s, channel, sent)
	 }
	 & (#Message(response)) {
		first
		|> (#Some(r) ? r.serial == sent) {
			framing.write(response)
			listen(#Session(..s, pending = arrays.skip(s.pending, 1)), channel, 0)
		}
		 & (_) { listen(s, channel, 0) }
	 }
	 & (#Stopped()) { #Restart(session.stopped(s), #False()) }
	 & (#End()) { @if(s.shutdown, 0, 1) }
}

serve = (tc : #Toolchain, input : #Queue[Event], s : #Session, start : Bool) -> Int {
	result = @if(start, {
		catch(() {
			scopes.run(() { listen(s, connect(tc, s, input), 0) })
		}) |> (#Ok(done)) { done } & (#Error(_)) { #Restart(session.stopped(s), #False()) }
	}, {
		idle = #Channel(active = #False(), send = (_) { () }, receive = () { options.or_panic(input.take()) })
		listen(s, idle, 0)
	})
	result
	|> (#Restart(updated, active)) { serve(tc, input, updated, active) }
	 & (status) { status }
}

// run keeps reading editor input while analysis is in progress.
run = (tc : #Toolchain, version : String) -> Int {
	scopes.run(() {
		input = queues.bounded[Event](32)
		_ = tasks.start(() {
			framing.consume(() { framing.read() }, (data) { input.offer(#Input(data)) })
			input.offer(#End())
		})
		serve(tc, input, session.create(version), #False())
	})
}
