// SPDX-License-Identifier: GPL-3.0-or-later

module I.Cli.Program

open System
open System.IO
open System.Reflection
open System.Threading
open Argu
open I.Compiler

type private SourceArguments =
    | [<MainCommand>] Files of file: string list
    | [<AltCommandLine("-r")>] Reference of assembly: string

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Files _ -> "A source file that is a whole program. Without it, the project in the current directory."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."

type private BuildArguments =
    | [<MainCommand>] Files of file: string list
    | [<AltCommandLine("-r")>] Reference of assembly: string
    | [<AltCommandLine("-o"); Unique>] Output of directory: string

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Files _ -> "A source file that is a whole program. Without it, the project in the current directory."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."
            | Output _ -> "The output directory. The default is 'out'."

type private Arguments =
    | [<CliPrefix(CliPrefix.None)>] Run of ParseResults<SourceArguments>
    | [<CliPrefix(CliPrefix.None)>] Build of ParseResults<BuildArguments>
    | [<CliPrefix(CliPrefix.None)>] Check of ParseResults<SourceArguments>
    | [<CliPrefix(CliPrefix.None)>] Types of ParseResults<SourceArguments>

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Run _ -> "Compile and run a program."
            | Build _ -> "Compile a program to an assembly."
            | Check _ -> "Check a program without generating output."
            | Types _ -> "Display the type of each top-level definition."

type private Command =
    | Running
    | Building of output: string
    | Checking
    | ShowingTypes

type private Invocation =
    { Command: Command
      Files: string list
      References: string list }

let private invocation (arguments: ParseResults<Arguments>) : Invocation =
    let sources command (a: ParseResults<SourceArguments>) =
        { Command = command
          Files = a.GetResult(<@ SourceArguments.Files @>, [])
          References = a.GetResults <@ SourceArguments.Reference @> }
    match arguments.GetSubCommand() with
    | Run a -> sources Running a
    | Check a -> sources Checking a
    | Types a -> sources ShowingTypes a
    | Build a ->
        { Command = Building(a.GetResult(<@ BuildArguments.Output @>, "out"))
          Files = a.GetResult(<@ BuildArguments.Files @>, [])
          References = a.GetResults <@ BuildArguments.Reference @> }

/// 0: success. 1: the program has errors. 2: the command line or a file is wrong.
let private execute (invocation: Invocation) : int =
    let mutable sources = []
    try
        let name, references =
            match invocation.Files with
            | [] ->
                let project = Project.load "."
                sources <- project.Sources
                project.Name, project.References @ invocation.References
            | files ->
                sources <- List.map Compiler.load files
                string (Path.GetFileNameWithoutExtension files.Head), invocation.References
        List.iter Interop.addReference references
        match invocation.Command with
        | Checking ->
            Compiler.check [] sources |> ignore
            0
        | ShowingTypes ->
            for n, t in Compiler.types sources do printfn "%s : %s" n t
            0
        | Building output ->
            let image = Compiler.compile name [] sources
            printfn "%s" (Compiler.write output name image references)
            0
        | Running ->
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
    let parser = ArgumentParser.Create<Arguments>(programName = "i")
    try
        // Without arguments, display the help.
        let argv = if argv.Length = 0 then [| "--help" |] else argv
        match invocation (parser.ParseCommandLine(argv, raiseOnUsage = true)) with
        | { Files = _ :: _ :: _ } ->
            eprintfn "error: Specify one file. A program of several files is a project with an 'i.toml' file."
            2
        | { Files = [] } when not (File.Exists Project.FileName) ->
            eprintfn "error: No source file was specified, and the current directory has no 'i.toml' file."
            2
        // Argu reads an option that it does not know as a file name.
        | { Files = files } when files |> List.exists (fun f -> f.StartsWith '-') ->
            eprintfn "error: Unknown option '%s'." (List.find (fun (f: string) -> f.StartsWith '-') files)
            2
        | invocation ->
            // The compiler is recursive, so give it a large stack.
            let mutable code = 0
            let thread = Thread((fun () -> code <- execute invocation), 256 * 1024 * 1024)
            thread.Start()
            thread.Join()
            code
    with :? ArguParseException as e ->
        if e.ErrorCode = ErrorCode.HelpText then
            printfn "%s" e.Message
            0
        else
            eprintfn "%s" e.Message
            2
