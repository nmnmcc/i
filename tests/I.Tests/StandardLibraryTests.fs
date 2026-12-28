// SPDX-License-Identifier: GPL-3.0-or-later

/// The compiler checks only the parts of the standard library that a program uses, so these tests check all of it.
module I.Tests.StandardLibraryTests

open System
open System.IO
open System.Reflection.Metadata
open System.Reflection.PortableExecutable
open System.Security.Cryptography
open System.Security.Cryptography.X509Certificates
open Xunit
open I.Compiler

/// The modules of the standard library with the names that they export.
let private modules =
    [ for source in (Project.load false (Support.pathOf "pkgs/std")).Sources ->
        let text, _ = Regions.split source.Path source.Text
        source.Module.Substring 4, (Parser.parseModule 0 text).Exports ]

/// A program that refers to every export of the standard library, so that the compiler checks and compiles all of
/// it.
let everyExport () =
    // The prelude only imports, and 'host' runs 'main', so the program reaches it that way.
    let imported (name: string) = "m_" + name.Replace('/', '_')
    let library = modules |> List.filter (fun (name, _) -> name <> "prelude" && name <> "host")
    let imports = [ for name, _ in library -> $"{imported name} = std/{name}" ] |> String.concat ",\n\t"
    let references =
        [ for name, exports in library do
              for export in exports do
                  if Char.IsAsciiLetterLower export.Name[0] then yield $"\t_ = {imported name}.{export.Name}" ]
    let body = String.concat "\n" references
    $"(\n\t{imports},\n)\n\nreferences = () {{\n{body}\n\t()\n}}\n\nmain = () {{ print(\"\") }}\n"

[<Fact>]
let ``Every export of the standard library type-checks`` () =
    Support.register ()
    Support.compileValid [] [ Project.script "library.i" (everyExport ()) ] |> ignore

/// The assemblies of foreign regions that an image references.
let private regions (image: byte[]) =
    use stream = new MemoryStream(image)
    use reader = new PEReader(stream)
    let metadata = reader.GetMetadataReader()
    [ for handle in metadata.AssemblyReferences do
          let name = metadata.GetString((metadata.GetAssemblyReference handle).Name)
          if name.StartsWith("i.csharp.", StringComparison.Ordinal) then yield name ]

[<Fact>]
let ``A program pays only for the parts of the standard library that it uses`` () =
    let image = Support.compileValid [] [ Project.script "hello.i" "main = () { print(\"Hello\") }" ]
    // One region runs 'main', one unwinds the stack when a failure is raised, and the others are those of the services
    // that 'main' can need, of which files are watched with a task and a queue. The regions of the collections and of
    // what stands in for the services are not compiled.
    Assert.Equal(17, (regions image).Length)

/// The report of the error goes to standard error, so the programs of 'tests/run', which print only their results,
/// cannot cover this.
[<Fact>]
let ``A request that the server cannot answer fails alone`` () =
    let program =
        """
handle = (request : #Request) -> #Response {
	http.path(request)
	|> ("/panic") { ensure(() { panic("boom") }, () { print("released") }) }
	 & ("/header") { #Response(status = 200, headers = arrays.of(("X-Name", "a\nSet-Cookie: stolen")), body = "") }
	 & ("/half") {
		http.stream((write) {
			write("half of it")
			panic("no more")
		})
	 }
	 & ("/socket") { http.websocket((_socket) { panic("no talk") }) }
	 & (_) { http.text("fine") }
}

main = () {
	server.serve(handle, (address : String) {
		http.online(() {
			print(show(http.get(address <> "/panic").status))
			print(show(http.get(address <> "/header").status))
			// What is on its way cannot become a 500, so the client learns that the response is not complete.
			print(show(catch(() { http.get(address <> "/half").status }) |> (#Ok(_)) { #True() } & (#Error(_)) { #False() }))
			http.connect(address <> "/socket", (socket) { print(show(socket.receive())) })
			print(http.body_text(http.get(address)))
		})
	})
}
"""
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "server.i" program ])
    Assert.Equal((0, "released\n500\n500\n#False()\n#None()\nfine\n"), (code, output))
    Assert.Contains("server: GET /panic failed.", errors)
    Assert.Contains("server: GET /header failed.", errors)
    Assert.Contains("Unhandled error: boom", errors)
    Assert.Contains("server: GET /half failed.", errors)
    Assert.Contains("server: GET /socket failed.", errors)

/// The programs of 'tests/run' do not write to the disk.
[<Fact>]
let ``A database in a file is kept, is written by tasks at once, and stops a statement that is cancelled`` () =
    let directory = Directory.CreateTempSubdirectory "i-database-"
    try
        let program =
            """
(
	std/sql,
)

// Reads and then writes, so that two that ran at once without a transaction would lose a change.
increment = () <- (db : #Sql) {
	db.transaction(() {
		count = sql.first(schema.int, "select n from counter") |> (#Some(n)) { n } & (#None()) { 0 }
		sql.execute("update counter set n = ?", count + 1).changed
	})
}

endless = "with recursive c(x) as (select 1 union all select x + 1 from c) select sum(x) from c"

main = () {
	outcome = catch(() {
		sqlite.open("PATH", () <- (db : #Sql) {
			db.script("create table counter (n integer not null); insert into counter values (0)")
			_ = tasks.map(arrays.range(0, 100), (_ : Int) -> Int { increment() }, 32)
			print(show(sql.first(schema.int, "select n from counter")))
			stopped = tasks.timeout(time.milliseconds(300), () { sql.rows(endless) })
			print(show(stopped))
		})
		sqlite.open("PATH", () { print(show(sql.first(schema.int, "select n from counter"))) })
	})
	print(show(outcome))
	print(catch(() { sqlite.open("PATH/inside/a/file", () { "opened" }) }) |> (#Ok(text)) { text } & (#Error(_)) { "refused" })
}
"""
        let path = Path.Combine(directory.FullName, "test.db").Replace('\\', '/')
        let source = Project.script "database.i" (program.Replace("PATH", path))
        let code, output, errors = Support.run (Support.compileValid [] [ source ])
        Assert.Equal((0, ""), (code, errors))
        Assert.Equal("#Some(100)\n#None()\n#Some(100)\n#Ok(())\nrefused\n", output)
    finally
        directory.Delete true

/// A failure of a task goes to whoever waits for it, and is written to standard error if nobody does when it happens.
[<Fact>]
let ``A failure that nothing waits for is reported`` () =
    let program =
        """
failing = (name : String) {
	() {
		time.sleep(time.milliseconds(10))
		raise(name)
	}
}

main = () {
	scopes.run(() {
		_ = tasks.start(failing("nobody waits"))
		awaited = tasks.start(failing("somebody waits"))
		print(show(awaited.await()))
		cancelled = tasks.start(failing("cancelled first"))
		cancelled.cancel()
		time.sleep(time.milliseconds(100))
	})
}
"""
    let source = Project.script "unawaited.i" program
    let code, output, errors = Support.run (Support.compileValid [] [ source ])
    Assert.Equal(0, code)
    Assert.Equal("#Error(\"somebody waits\")\n", output)
    Assert.Equal("A task failed, and nothing was waiting for it: \"nobody waits\"\n", errors)

/// Writers take turns, so that none of them starves while later ones go first, and readers do not wait for them.
[<Fact>]
let ``The writers of a database file write in the order in which they come`` () =
    let directory = Directory.CreateTempSubdirectory "i-writers-"
    try
        let program =
            """
(
	std/sql,
)

// Holds the turn to write for a second, and says when it has it.
hold = (held : queues.#Queue[()]) <- (db : #Sql) {
	db.transaction(() {
		held.offer(())
		time.sleep(time.milliseconds(1000))
	})
}

main = () {
	outcome = catch(() {
		sqlite.open("PATH", () <- (db : #Sql) {
			db.script("create table log (n integer)")
			held = queues.unbounded[()]()
			scopes.run(() {
				// The pool opens its connections now, because one that opens while the writers come can be overtaken.
				opened = queues.unbounded[()]()
				release = queues.unbounded[()]()
				readers = arrays.map(arrays.range(0, 8), (_) {
					tasks.start(() {
						sql.each(schema.int, (_) {
							opened.offer(())
							_ = release.take()
							()
						}, "select 1")
					})
				})
				arrays.each(arrays.range(0, 8), (_) {
					_ = opened.take()
					()
				})
				release.close()
				arrays.each(readers, (reader) {
					_ = reader.join()
					()
				})
				holder = tasks.start(() { hold(held) })
				_ = held.take()
				// The database is read while another one writes.
				print(show(tasks.timeout(time.milliseconds(200), () { sql.first(schema.int, "select count(*) from log") })))
				// Each writer starts the next one when it is about to come itself, and that one waits a while first. So
				// they come in order also on a busy computer, where a task can start late.
				write = (n : Int) -> () {
					next = tasks.start(() {
						@if(n < 19, {
							time.sleep(time.milliseconds(100))
							write(n + 1)
						}, ())
					})
					_ = sql.execute("insert into log (n) values (?)", n)
					next.join() |> (_) { () }
				}
				write(0)
				holder.join()
			})
			print(show(sql.all(schema.int, "select n from log order by rowid")))
		})
	})
	print(show(outcome))
}
"""
        let path = Path.Combine(directory.FullName, "test.db").Replace('\\', '/')
        let source = Project.script "writers.i" (program.Replace("PATH", path))
        let code, output, errors = Support.run (Support.compileValid [] [ source ])
        Assert.Equal((0, ""), (code, errors))
        let inOrder = String.Join(", ", [ 0 .. 19 ])
        Assert.Equal($"#Some(#Some(0))\narrays.of({inOrder})\n#Ok(())\n", output)
    finally
        directory.Delete true

/// Every module of it is checked as written, by the rules that any package follows, such as that of unused names.
[<Fact>]
let ``The standard library checks as a project of its own`` () =
    Support.register ()
    Compiler.check [] (Project.load true (Support.pathOf "pkgs/std")).Sources |> ignore

[<Fact>]
let ``A server bounds what it does at the same time`` () =
    let program =
        """
(
	(HttpError) = std/http,
	(#Queue) = std/concurrency/queues,
	(#State) = std/concurrency/states,
)

// The state holds how many requests are being answered, and the most that were at once.
counted = (_request : #Request) <- (answering : #State[(Int, Int)]) -> #Response {
	_ = answering.update((seen : (Int, Int)) -> (Int, Int) { (seen.0 + 1, math.max(seen.1, seen.0 + 1)) })
	time.sleep(time.milliseconds(100))
	_ = answering.update((seen : (Int, Int)) -> (Int, Int) { (seen.0 - 1, seen.1) })
	http.text("")
}

// '/feed' stays open until something is put in 'release'.
held = (release : #Queue[()]) {
	(request : #Request) -> #Response {
		http.path(request)
		|> ("/feed") {
			http.events((send) {
				send("open")
				_ = release.take()
				()
			})
		 }
		 & ("/socket") { http.websocket((socket) { socket.send("in") }) }
		 & (_) { http.text("plain") }
	}
}

// Whether something worked.
worked = [N](action : () <- (..N, #Fail[HttpError]) -> Int) -> String {
	catch(action) |> (#Ok(status)) { show(status) } & (#Error(_)) { "refused" }
}

// Calls 'meanwhile' while a feed is open, and then closes every feed, also that of a client that has left.
during = [N](address : String, release : #Queue[()], meanwhile : () <- (..N) -> ()) <- (client : #Http) {
	client.receive(http.request("GET", address <> "/feed"), (response) {
		http.each_event(response, (_event) {
			meanwhile()
			release.close()
		})
	})
}

main = () {
	(_, most) = states.run((0, 0), () {
		server.serve(
			counted,
			(address : String) {
				http.online(() {
					_ = tasks.map(arrays.range(0, 6), (_ : Int) -> Int { http.get(address).status }, 6)
					()
				})
			},
			concurrency = 2,
		)
	})
	print("at once: " <> show(most.1))
	release = queues.unbounded[()]()
	server.serve(
		held(release),
		(address : String) {
			http.online(() {
				during(address, release, () {
					print("plain: " <> worked(() { http.get(address).status }))
					print("second feed: " <> worked(() <- (client : #Http) {
						client.receive(http.request("GET", address <> "/feed"), (response) { response.status })
					}))
					print("socket: " <> worked(() {
						http.connect(address <> "/socket", (_socket) { 101 })
					}))
				})
			})
		},
		concurrency = 1,
	)
	last = queues.unbounded[()]()
	server.serve(
		held(last),
		(address : String) {
			http.online(() {
				during(address, last, () {
					print("second connection: " <> worked(() { http.get(address).status }))
				})
			})
		},
		connections = 1,
	)
}
"""
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "limits.i" program ])
    Assert.Equal((0, ""), (code, errors))
    Assert.Equal("at once: 2\nplain: 200\nsecond feed: 200\nsocket: 101\nsecond connection: refused\n", output)

/// A client that leaves cancels the task that answers it, which is not a failure of the handler. The clients are many
/// because the server can only confuse the two at the moment in which a client leaves. They are not more because each
/// takes a port of the computer for half a minute.
[<Fact>]
let ``A client that leaves is not a failure`` () =
    let program =
        """
feed = (_request : #Request) <- (clock : #Clock) -> #Response {
	http.events((send) {
		send("open")
		clock.sleep(60000)
	})
}

main = () {
	server.serve(feed, (address : String) {
		http.online(() <- (client : #Http) {
			_ = tasks.map(
				arrays.range(0, 1000),
				(_ : Int) -> Int {
					client.receive(http.request("GET", address <> "/feed"), (response) { response.status })
				},
				32,
			)
			()
		})
	})
}
"""
    Assert.Equal((0, "", ""), Support.run (Support.compileValid [] [ Project.script "leave.i" program ]))

/// The functions in tail position have places too, though a predefined function such as 'panic' is what ends them.
[<Fact>]
let ``A panic names the places that led to it`` () =
    let program =
        """
check = (n : Int) { @if(n == 2, (), panic("It is not two.")) }

main = () {
	check(1)
}
"""
    let code, _, errors = Support.run (Support.compileValid [] [ Project.script "assert.i" program ])
    Assert.NotEqual(0, code)
    Assert.Contains("assert.i(2,", errors)
    Assert.Contains("assert.i(5,", errors)

/// As with a channel of Go, the task that has waited longest gets the next value.
[<Fact>]
let ``Tasks that wait on a queue are served in the order in which they began`` () =
    let program =
        """
(
	std/concurrency/queues,
)

main = () {
	queue = queues.unbounded[Int]()
	// Each takes a value, one after the other, before the last one offers them.
	taken = tasks.map(arrays.range(0, 5), (k : Int) {
		time.sleep(time.milliseconds(100 * k))
		k == 4
		|> (#False()) { queue.take() |> (#Some(n)) { n } & (#None()) { 0 } }
		 & (#True()) {
			arrays.each(arrays.range(1, 5), queue.offer)
			0
		 }
	}, 5)
	print(show(taken))
}
"""
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "fifo.i" program ])
    Assert.Equal((0, ""), (code, errors))
    Assert.Equal("arrays.of(1, 2, 3, 4, 0)\n", output)

/// A task that waits holds no thread, so their number is bounded by memory.
[<Fact>]
let ``A hundred thousand tasks wait at the same time`` () =
    let program =
        """
(
	std/concurrency/queues,
)

main = () {
	queue = queues.unbounded[Int]()
	(taken, _) = tasks.both(
		() { tasks.replicate(100000, () { queue.take() |> (#Some(n)) { n } & (#None()) { 0 } }) },
		() { arrays.each(arrays.range(0, 100000), queue.offer) },
	)
	print(show(arrays.sum(taken)))
}
"""
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "many.i" program ])
    Assert.Equal((0, ""), (code, errors))
    Assert.Equal("4999950000\n", output)

[<Fact>]
let ``A server stops while a WebSocket is open`` () =
    let program =
        """
(
	std/concurrency/queues,
)

handle = (_request : #Request) -> #Response {
	http.websocket((socket) { ensure(() { http.each_message(socket, socket.send) }, () { print("released") }) })
}

main = () {
	started = queues.unbounded[String]()
	connected = queues.unbounded[Int]()
	_ = tasks.both(
		() {
			server.serve(handle, (address : String) {
				started.offer(address)
				// Stops once the socket of the client is open, however slow the computer is.
				_ = connected.take()
				()
			})
			print("stopped")
		},
		() {
			address = started.take() |> (#Some(found)) { found } & (#None()) { "" }
			http.online(() {
				// Says nothing more after the echo, and stays connected until the server has gone.
				http.connect(address, (socket) {
					socket.send("here")
					_ = socket.receive()
					connected.offer(1)
					print(show(socket.receive()))
					print(show(socket.is_open()))
				})
			})
		},
	)
	()
}
"""
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "stop.i" program ])
    Assert.Equal((0, ""), (code, errors))
    Assert.Equal<string list>([ "#False()"; "#None()"; "released"; "stopped" ], output.TrimEnd().Split '\n' |> Array.sort |> List.ofArray)

/// Nothing can end a cleanup, so the program does not wait for it.
[<Theory>]
[<InlineData("stuck()")>]
[<InlineData("_ = tasks.both(stuck, () { () }); ()")>]
let ``A cleanup that waits forever ends a program with a virtual clock`` (main: string) =
    let program =
        $"main = () {{ {main} }}\n" + """
stuck = () {
	clock.virtual(0, () {
		queue = queues.unbounded[Int]()
		_ = ensure(() { queue.take() }, () {
			print("cleaning up")
			_ = queue.take()
			()
		})
		print("not reached")
	})
}
"""
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "stuck.i" program ])
    Assert.Equal((134, "cleaning up\n"), (code, output))
    Assert.Equal("Unhandled error: Every task waits for another one, so none of them can go on.", errors.TrimEnd())

/// The programs of 'tests/run' do not write to the disk.
[<Fact>]
let ``A file is read and replaced in parts`` () =
    let directory = Directory.CreateTempSubdirectory "i-chunks-"
    try
        let program =
            """
main = () <- (files : #Files) {
	path = "DIRECTORY/copy.bin"
	large = bytes.of_array(arrays.init(200000, (n : Int) -> Int { n % 251 }))
	files.write_chunks(path, (write) {
		write(bytes.take(large, 70000))
		write(bytes.skip(large, 70000))
	})
	(_, count) = states.run(0, () <- (count : #State[Int]) {
		files.read_chunks(path, (part : Bytes) {
			_ = count.update((before : Int) -> Int { before + bytes.length(part) })
			()
		})
	})
	print(show((count, files.read_bytes(path) == large)))
	// A function that fails leaves the file as it was, and nothing beside it.
	print(show(catch(() {
		files.write_chunks(path, (write) {
			write(bytes.take(large, 10))
			raise("no more")
		})
	})))
	print(show((files.read_bytes(path) == large, files.list("DIRECTORY"))))
	print(show(catch(() { files.read_chunks("DIRECTORY/none", (_ : Bytes) { () }) })
		|> (#Error(files.#NotFound(_))) { "not found" } & (_) { "something else" }))
	print(show(catch(() { files.write_chunks("DIRECTORY/none/x", (_) { () }) })
		|> (#Error(files.#NotFound(_))) { "not found" } & (_) { "something else" }))
}
"""
                .Replace("DIRECTORY", directory.FullName.Replace('\\', '/'))
        let code, output, errors = Support.run (Support.compileValid [] [ Project.script "chunks.i" program ])
        let expected =
            "(200000, #True())\n#Error(\"no more\")\n(#True(), arrays.of(\"copy.bin\"))\n\"not found\"\n\"not found\"\n"
        Assert.Equal((0, expected, ""), (code, output, errors))
    finally
        directory.Delete true

/// ASP.NET takes the signals of a program that hosts it unless it is told not to.
/// Runs a program whose input, output, and errors 'talk' reads and writes.
let private talking (program: string) (talk: Diagnostics.Process -> unit) =
    let image = Support.compileValid [] [ Project.script "talking.i" program ]
    let directory = Directory.CreateTempSubdirectory "i-console-test-"
    try
        let path = Compiler.write directory.FullName Verifier.AssemblyName image []
        let start =
            Diagnostics.ProcessStartInfo(
                "dotnet", [ path ],
                RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true)
        use running = nonNull (Diagnostics.Process.Start start)
        // A program that waits for itself would otherwise keep the tests waiting forever.
        use _ = new Threading.Timer((fun _ -> running.Kill()), null, 60000, Threading.Timeout.Infinite)
        talk running
        running.WaitForExit()
        Assert.Equal(0, running.ExitCode)
    finally
        directory.Delete true

/// As in Go, the tasks that write take turns, and only the one whose turn it is holds a thread.
[<Fact>]
let ``Tasks that write hold no threads while nobody reads`` () =
    let program =
        """
(
	std/data/strings,
)

main = () {
	line = strings.join(arrays.repeat("x", 2000), "")
	_ = tasks.replicate(300, () { print(line) })
	()
}
"""
    talking program (fun running ->
        // The pipe is full again soon after the first line.
        let line = String('x', 2000)
        Assert.Equal(line, running.StandardOutput.ReadLine())
        Threading.Thread.Sleep 1500
        running.Refresh()
        let threads = running.Threads.Count
        Assert.True(threads < 150, $"{threads} threads")
        let lines = running.StandardOutput.ReadToEnd().Split '\n'
        Assert.Equal(300, lines.Length)
        Assert.All(Array.take 299 lines, fun other -> Assert.Equal(line, other)))

/// What arrives after a task has stopped waiting for it is for the next one that asks.
[<Fact>]
let ``A task that waits for input can be cancelled, and no input is lost`` () =
    let program =
        """
(
	(print_error) = std/system/console,
)

main = () <- (console : #Console) {
	print(show(tasks.timeout(time.milliseconds(50), console.read_line)))
	print(show(tasks.timeout(time.milliseconds(50), console.read_all)))
	print_error("asking")
	print(show(console.read_line()))
	print(show(console.read_line()))
	print(show(console.read_all()))
	print(show(console.read_line()))
	print(show(console.read_all()))
}
"""
    talking program (fun running ->
        Assert.Equal("asking", running.StandardError.ReadLine())
        running.StandardInput.Write("first\r\n\nthird\nfourth")
        running.StandardInput.Close()
        Assert.Equal(
            "#None()\n#None()\n#Some(\"first\")\n#Some(\"\")\n\"third\\nfourth\"\n#None()\n\"\"\n",
            running.StandardOutput.ReadToEnd()))

[<Fact>]
let ``A line longer than what is read at once is whole`` () =
    let program =
        """
(
	std/data/strings,
)

main = () <- (console : #Console) {
	print(show(console.read_line() |> (#Some(line)) { strings.length(line) } & (#None()) { -1 }))
	print(show(console.read_line()))
}
"""
    talking program (fun running ->
        running.StandardInput.Write(String('a', 200000) + "\nnext\n")
        running.StandardInput.Close()
        Assert.Equal("200000\n#Some(\"next\")\n", running.StandardOutput.ReadToEnd()))

/// Who asks twice does not want to wait for a cleanup that takes long.
[<Fact>]
let ``A second signal ends a program at once`` () =
    if not (OperatingSystem.IsWindows()) then
        let program =
            """
main = () <- (clock : #Clock) {
	ensure(() {
		console.print_error("running")
		clock.sleep(60000)
	}, () {
		console.print_error("cleaning up")
		clock.sleep(60000)
	})
}
"""
        let image = Support.compileValid [] [ Project.script "stopping.i" program ]
        let directory = Directory.CreateTempSubdirectory "i-signals-test-"
        try
            let path = Compiler.write directory.FullName Verifier.AssemblyName image []
            let start = Diagnostics.ProcessStartInfo("dotnet", [ path ], RedirectStandardError = true)
            use running = nonNull (Diagnostics.Process.Start start)
            for line in [ "running"; "cleaning up" ] do
                Assert.Equal(line, running.StandardError.ReadLine())
                running.Signal Runtime.InteropServices.PosixSignal.SIGINT |> ignore
            let ended = running.WaitForExit 20000
            if not ended then running.Kill()
            Assert.True(ended, "The program did not end.")
        finally
            directory.Delete true

[<Fact>]
let ``A signal ends a program while it serves`` () =
    if not (OperatingSystem.IsWindows()) then
        let program =
            """
main = () <- (clock : #Clock) {
	ensure(() {
		server.serve((_ : #Request) { http.empty() }, (_address : String) {
			console.print_error("serving")
			clock.sleep(60000)
			print("slept through the signal")
		})
	}, () { print("cleaned up") })
}
"""
        let image = Support.compileValid [] [ Project.script "serving.i" program ]
        let directory = Directory.CreateTempSubdirectory "i-signal-test-"
        try
            let path = Compiler.write directory.FullName Verifier.AssemblyName image []
            let start =
                Diagnostics.ProcessStartInfo("dotnet", [ path ], RedirectStandardOutput = true, RedirectStandardError = true)
            use serving = nonNull (Diagnostics.Process.Start start)
            Assert.Equal("serving", serving.StandardError.ReadLine())
            serving.Signal Runtime.InteropServices.PosixSignal.SIGTERM |> ignore
            let ended = serving.WaitForExit 20000
            if not ended then serving.Kill()
            Assert.True(ended, "The program did not end.")
            Assert.Equal((143, "cleaned up\n"), (serving.ExitCode, serving.StandardOutput.ReadToEnd()))
        finally
            directory.Delete true

/// The certificate is made for the test, and no system trusts it.
[<Fact>]
let ``A server speaks HTTPS, and a client trusts the authority that it is given`` () =
    use key = RSA.Create 2048
    let request =
        CertificateRequest("CN=127.0.0.1", key, HashAlgorithmName.SHA256, RSASignaturePadding.Pkcs1)
    let names = SubjectAlternativeNameBuilder()
    names.AddIpAddress Net.IPAddress.Loopback
    request.CertificateExtensions.Add(names.Build())
    let purposes = OidCollection()
    purposes.Add(Oid "1.3.6.1.5.5.7.3.1") |> ignore
    request.CertificateExtensions.Add(X509EnhancedKeyUsageExtension(purposes, false))
    use certificate = request.CreateSelfSigned(DateTimeOffset.UtcNow.AddDays -1.0, DateTimeOffset.UtcNow.AddDays 30.0)
    let literal (text: string) = "\"" + text.Replace("\r", "").Replace("\n", "\\n") + "\""
    let program =
        "certificate = " + literal (certificate.ExportCertificatePem()) + "\n"
        + "key = " + literal (key.ExportPkcs8PrivateKeyPem()) + "\n"
        + """
main = () {
	server.serve(
		(_ : #Request) { http.text("secret") },
		(address : String) {
			print(show(strings.starts_with(address, "https://")))
			http.online(() { print(http.body_text(http.get(address))) }, authority = certificate)
			catch(() { http.online(() { http.get(address) }) })
			|> (#Ok(_)) { print("trusted") }
			 & (#Error(_)) { print("refused") }
		},
		certificate = certificate,
		key = key,
	)
}
"""
    let code, output, errors = Support.run (Support.compileValid [] [ Project.script "secure.i" program ])
    Assert.Equal((0, "#True()\nsecret\nrefused\n", ""), (code, output, errors))
