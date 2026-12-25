// SPDX-License-Identifier: GPL-3.0-or-later

/// An editor sends programs to the compiler that are in the middle of a change. Whatever they contain, the compiler finds
/// errors, and does not fail.
module I.Tests.MistakeTests

open System
open System.Text.RegularExpressions
open System.Threading.Tasks
open Xunit
open I.Compiler

let private tokens (text: string) : string[] =
    [| for m in Regex.Matches(text, @"\w+|\s|[^\w\s]+?(?=$|\w|\s|[()\[\]{}])|[^\w\s]") -> m.Value |]

/// Makes one to three mistakes in a text: it leaves out, repeats, exchanges, or replaces tokens, or ends too early.
let private mistaken (random: Random) (text: string) : string =
    let mutable found = tokens text
    for _ in 1 .. random.Next(1, 4) do
        if found.Length > 1 then
            let at = random.Next found.Length
            let other = random.Next found.Length
            found <-
                match random.Next 6 with
                | 0 -> Array.removeAt at found
                | 1 -> Array.insertAt at found[at] found
                | 2 -> Array.insertAt at found[other] found
                | 3 -> Array.updateAt at found[other] (Array.updateAt other found[at] found)
                | 4 -> Array.updateAt at found[other] found
                | _ -> if random.Next 4 = 0 then Array.truncate at found else Array.removeAt at found
    String.Concat found

/// The number of programs with mistakes that a run tries. Set I_MISTAKES to try more, and I_SEED to try others.
let private setting (name: string) (usual: int) =
    match Int32.TryParse(Environment.GetEnvironmentVariable name) with
    | true, n -> n
    | _ -> usual

[<Fact>]
let ``The compiler does not fail on programs with mistakes`` () =
    Support.register ()
    let programs = Array.ofList (ExampleTests.programs ())
    let failures = Collections.Concurrent.ConcurrentQueue<string>()
    let first = setting "I_SEED" 0
    Parallel.For(first, first + setting "I_MISTAKES" 300, (fun seed ->
        let random = Random seed
        let program = programs[random.Next programs.Length]
        let changed = random.Next program.Length
        let sources = [ for i, s in List.indexed program -> if i = changed then { s with Text = mistaken random s.Text } else s ]
        try Compiler.onLargeStack (fun () -> (Compiler.Session([], [], false).Analyze sources).Errors |> ignore)
        with e -> failures.Enqueue $"Seed {seed}: {e.GetType().Name}: {e.Message}\n{e.StackTrace}\n{sources[changed].Text}")) |> ignore
    Assert.True(failures.IsEmpty, String.Join("\n\n", Seq.truncate 5 failures))
