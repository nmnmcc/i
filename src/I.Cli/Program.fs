// SPDX-License-Identifier: GPL-3.0-or-later

module I.Cli.Program

open System
open System.IO
open System.Reflection
open System.Threading
open I.Compiler

let private usage =
    """Usage: i <command> [options] <file>...

Commands:
  run      Compile and run a program.
  build    Compile a program to an assembly.
  check    Check a program without generating output.
  types    Display the type of each top-level definition.

Options:
  -o, --output <directory>     The output directory of 'build'. The default is 'out'.
  -r, --reference <assembly>   A .NET assembly that the program uses. Repeatable."""

type private Options =
    { Files: string list
      Output: string
      References: string list }

let rec private parse (options: Options) (args: string list) : Result<Options, string> =
    match args with
    | [] -> Ok { options with Files = List.rev options.Files }
    | ("-o" | "--output") :: value :: rest -> parse { options with Output = value } rest
    | ("-r" | "--reference") :: value :: rest -> parse { options with References = options.References @ [ value ] } rest
    | option :: _ when option.StartsWith '-' -> Error $"Unknown or incomplete option '{option}'."
    | file :: rest -> parse { options with Files = file :: options.Files } rest

/// 0: success. 1: the program has errors. 2: the command line or a file is wrong.
let private execute (command: string) (options: Options) : int =
    let mutable sources = []
    try
        List.iter Interop.addReference options.References
        sources <- List.map Compiler.load options.Files
        let name = string (Path.GetFileNameWithoutExtension(List.last options.Files))
        match command with
        | "check" ->
            Compiler.check [] sources |> ignore
            0
        | "types" ->
            for n, t in Compiler.types sources do printfn "%s : %s" n t
            0
        | "build" ->
            let image = Compiler.compile name [] sources
            printfn "%s" (Compiler.write options.Output name image options.References)
            0
        | _ ->
            let image = Compiler.compile name [] sources
            let entry = nonNull (Assembly.Load image).EntryPoint
            unbox (entry.Invoke(null, [| box Array.empty<string> |]))
    with
    | CompileError(rule, message, pos) ->
        eprintfn "%s" (Compiler.render sources rule message pos)
        1
    | :? IOException
    | :? UnauthorizedAccessException
    | :? BadImageFormatException as e ->
        eprintfn "error: %s" e.Message
        2

[<EntryPoint>]
let main argv =
    Console.OutputEncoding <- Text.Encoding.UTF8
    let fail (message: string) =
        eprintfn "%s" message
        2
    match List.ofArray argv with
    | [] | [ "-h" ] | [ "--help" ] ->
        printfn "%s" usage
        0
    | ("run" | "build" | "check" | "types" as command) :: rest ->
        match parse { Files = []; Output = "out"; References = [] } rest with
        | Error message -> fail message
        | Ok { Files = [] } -> fail "error: No source files were specified."
        | Ok options ->
            // The compiler is recursive, so give it a large stack.
            let mutable code = 0
            let thread = Thread((fun () -> code <- execute command options), 256 * 1024 * 1024)
            thread.Start()
            thread.Join()
            code
    | command :: _ -> fail $"error: Unknown command '{command}'.{Environment.NewLine}{usage}"
