// SPDX-License-Identifier: GPL-3.0-or-later

module I.Cli.Program

open System
open System.IO
open System.Reflection
open Argu
open I.Compiler

type private SourceArguments =
    | [<MainCommand>] Files of file: string list
    | [<AltCommandLine("-r")>] Reference of assembly: string
    | [<AltCommandLine("-l")>] Language of assembly: string
    | [<Unique>] Release

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Files _ -> "A file that is a whole program, or a project directory. The default is the current one."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."
            | Language _ -> "An assembly that defines languages for foreign regions. Repeatable."
            | Release -> "Optimize the program. Runtime errors then name fewer places."

type private BuildArguments =
    | [<MainCommand>] Files of file: string list
    | [<AltCommandLine("-r")>] Reference of assembly: string
    | [<AltCommandLine("-o"); Unique>] Output of directory: string
    | [<Unique; Hidden>] Assembly of path: string
    | [<Unique; Hidden>] References of file: string
    | [<AltCommandLine("-l")>] Language of assembly: string
    | [<Unique>] Release

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Files _ -> "A file that is a whole program, or a project directory. The default is the current one."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."
            | Output _ -> "The output directory. The default is 'out' for a file and 'bin' for a project."
            | Assembly _ -> "Used by MSBuild: compile the project in the current directory to one assembly."
            | References _ -> "Used by MSBuild: a file that lists the assemblies of '--reference', one on each line."
            | Language _ -> "An assembly that defines languages for foreign regions. Repeatable."
            | Release -> "Optimize the program. Runtime errors then name fewer places."

type private PublishArguments =
    | [<MainCommand>] Files of file: string list
    | [<AltCommandLine("-r")>] Reference of assembly: string
    | [<AltCommandLine("-o"); Unique>] Output of directory: string
    | [<AltCommandLine("-l")>] Language of assembly: string

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Files _ -> "A file that is a whole program, or a project directory. The default is the current one."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."
            | Output _ -> "The output directory. The default is 'publish'."
            | Language _ -> "An assembly that defines languages for foreign regions. Repeatable."

type private FmtArguments =
    | [<MainCommand>] Paths of path: string list
    | [<Unique>] Check

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Paths _ -> "Files and directories to format; '-' formats standard input. The default is '.'."
            | Check -> "List the files that are not formatted, and change nothing."

type private Arguments =
    | [<CliPrefix(CliPrefix.None)>] Run of ParseResults<SourceArguments>
    | [<CliPrefix(CliPrefix.None)>] Build of ParseResults<BuildArguments>
    | [<CliPrefix(CliPrefix.None)>] Publish of ParseResults<PublishArguments>
    | [<CliPrefix(CliPrefix.None)>] Check of ParseResults<SourceArguments>
    | [<CliPrefix(CliPrefix.None)>] Types of ParseResults<SourceArguments>
    | [<CliPrefix(CliPrefix.None)>] Fmt of ParseResults<FmtArguments>
    | [<CliPrefix(CliPrefix.None)>] Lsp

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Run _ -> "Compile and run a program."
            | Build _ -> "Compile a program to an assembly."
            | Publish _ -> "Compile a program to a native executable, which needs no .NET to run."
            | Check _ -> "Check a program without generating output."
            | Types _ -> "Display the type of each top-level definition."
            | Fmt _ -> "Write source files in their one layout."
            | Lsp -> "Serve an editor with the Language Server Protocol."

type private Command =
    | Running
    | Building of output: string option
    | Compiling of assembly: string * output: string option
    | Publishing of output: string option
    | Checking
    | ShowingTypes

type private Invocation =
    { Command: Command
      Files: string list
      References: string list
      Languages: string list
      Configuration: Compiler.Configuration
      /// What follows '--' on the command line.
      Arguments: string[] }

let private invocation (arguments: ParseResults<Arguments>) : Invocation =
    let sources command (a: ParseResults<SourceArguments>) =
        { Command = command
          Files = a.GetResult(<@ SourceArguments.Files @>, [])
          References = a.GetResults <@ SourceArguments.Reference @>
          Languages = a.GetResults <@ SourceArguments.Language @>
          Configuration = if a.Contains <@ SourceArguments.Release @> then Compiler.Release else Compiler.Debug
          Arguments = [||] }
    match arguments.GetSubCommand() with
    | Lsp
    | Fmt _ -> failwith "The command has no program to compile."
    | Run a -> sources Running a
    | Check a -> sources Checking a
    | Types a -> sources ShowingTypes a
    | Publish a ->
        { Command = Publishing(a.TryGetResult <@ PublishArguments.Output @>)
          Files = a.GetResult(<@ PublishArguments.Files @>, [])
          References = a.GetResults <@ PublishArguments.Reference @>
          Languages = a.GetResults <@ PublishArguments.Language @>
          Configuration = Compiler.Release
          Arguments = [||] }
    | Build a ->
        { Command =
            match a.TryGetResult <@ BuildArguments.Assembly @> with
            | Some path -> Compiling(path, a.TryGetResult <@ BuildArguments.Output @>)
            | None -> Building(a.TryGetResult <@ BuildArguments.Output @>)
          Files = a.GetResult(<@ BuildArguments.Files @>, [])
          References =
            a.GetResults <@ BuildArguments.Reference @>
            @ (match a.TryGetResult <@ BuildArguments.References @> with
               | Some file -> List.ofArray (File.ReadAllLines file)
               | None -> [])
          Languages = a.GetResults <@ BuildArguments.Language @>
          Configuration = if a.Contains <@ BuildArguments.Release @> then Compiler.Release else Compiler.Debug
          Arguments = [||] }

/// The i files that a path names. Directories are searched without the output of builds and without hidden ones.
let rec private sourceFiles (path: string) : string seq =
    if not (Directory.Exists path) then Seq.singleton path
    else
        let skipped (directory: string) =
            let name = string (Path.GetFileName directory)
            name.StartsWith '.' || name = "bin" || name = "obj" || name = "node_modules"
        Seq.append
            (Directory.GetFiles(path, "*.i") |> Array.sort)
            (Directory.GetDirectories path |> Array.filter (skipped >> not) |> Array.sort |> Seq.collect sourceFiles)

/// 'i fmt': writes each file in its one layout and prints the names of the files that change. With '--check', only
/// prints them, and the status is 1 if there is one.
let private formatFiles (arguments: ParseResults<FmtArguments>) =
    let check = arguments.Contains <@ FmtArguments.Check @>
    let paths = arguments.GetResult(<@ FmtArguments.Paths @>, [ "." ])
    let mutable failed = false
    let mutable different = false
    let format (path: string) (source: string) =
        try
            Some(Formatter.format 0 path source)
        with CompileError(rule, message, pos) ->
            eprintfn "%s" (Compiler.render [ Project.script path source ] rule message pos)
            failed <- true
            None
    for path in paths do
        if path = "-" then
            let source = Console.In.ReadToEnd()
            match format "<stdin>" source with
            | Some result when check -> different <- different || result <> source
            | Some result -> Console.Out.Write result
            | None -> ()
        else
            for file in sourceFiles path do
                let source = File.ReadAllText file
                match format file source with
                | Some result when result <> source ->
                    different <- true
                    if not check then File.WriteAllText(file, result)
                    printfn "%s" file
                | _ -> ()
    if failed then 2 elif check && different then 1 else 0

/// The project that the command line names by its directory or its 'i.toml' file, or by nothing.
let private projectDirectory (files: string list) : string option =
    match files with
    | [] -> Some "."
    | [ path ] when Directory.Exists path -> Some path
    | [ path ] when Path.GetFileName path = Project.FileName ->
        match string (Path.GetDirectoryName path) with
        | "" -> Some "."
        | directory -> Some directory
    | _ -> None

/// Reports the result of 'i publish'.
let private published (sources: Project.Source list) (result: Result<string, int>) =
    match result with
    | Ok executable ->
        for warning in Publish.warnings sources do eprintfn "%s" warning
        printfn "%s" executable
        0
    | Error code -> code

/// 0: success. 1: the program has errors. 2: the command line or a file is wrong.
let private execute (invocation: Invocation) : int =
    let mutable sources = []
    try
        Languages.Register(I.Languages.CSharp())
        Languages.Register(I.Languages.FSharp())
        List.iter Languages.RegisterFrom invocation.Languages
        let compile name references =
            List.iter Interop.addReference references
            Compiler.compile invocation.Configuration name [] sources
        let inspect references =
            List.iter Interop.addReference references
            match invocation.Command with
            | ShowingTypes ->
                for n, t in fst (Compiler.types sources) do printfn "%s : %s" n t
            | _ -> Compiler.check [] sources |> ignore
            0
        match projectDirectory invocation.Files with
        | None ->
            let file = List.exactlyOne invocation.Files
            sources <- [ Project.file file ]
            let name = string (Path.GetFileNameWithoutExtension file)
            match invocation.Command with
            | Checking
            | ShowingTypes -> inspect invocation.References
            | Building output ->
                let image = compile name invocation.References
                printfn "%s" (Compiler.write (defaultArg output "out") name image invocation.References)
                0
            | Compiling _ ->
                eprintfn "error: '--assembly' applies to a project."
                2
            | Publishing output ->
                let image = compile name invocation.References
                let work = Directory.CreateTempSubdirectory "i-publish-"
                try
                    let assemblies = Path.Combine(work.FullName, "managed")
                    Compiler.write assemblies name image invocation.References |> ignore
                    let frameworks = Compiler.frameworks sources
                    Publish.publish name assemblies [] frameworks (Path.Combine(work.FullName, "native")) (defaultArg output "publish")
                    |> published sources
                finally work.Delete true
            | Running ->
                let image = compile name invocation.References
                let entry = nonNull (Assembly.Load image).EntryPoint
                I.Runtime.Runtime.Arguments <- invocation.Arguments
                unbox (entry.Invoke(null, [| box Array.empty<string> |]))
        | Some directory ->
            let project = Project.load directory
            sources <- project.Sources
            match invocation.Command with
            | Compiling(path, outputDirectory) ->
                // MSBuild passes every reference, including those of the project.
                let image = compile project.Name invocation.References
                File.WriteAllBytes(path, image)
                outputDirectory
                |> Option.iter (fun directory ->
                    Directory.CreateDirectory directory |> ignore
                    // Those of the previous build. The names of generated assemblies start with 'i.'.
                    Directory.GetFiles(directory, "i.*.dll") |> Array.iter File.Delete
                    // MSBuild knows the frameworks from the project file.
                    Compiler.writeGenerated directory image |> ignore)
                0
            | Checking
            | ShowingTypes ->
                let built = Build.referencesFile project
                if File.Exists built then inspect (List.ofArray (File.ReadAllLines built) @ invocation.References)
                elif project.Packages.IsEmpty then inspect (project.References @ invocation.References)
                else
                    eprintfn "error: Run 'i build' first, to restore the packages of the project."
                    2
            | Building output ->
                let project = { project with References = project.References @ List.map Path.GetFullPath invocation.References }
                match Build.build project invocation.Configuration (defaultArg output "bin") with
                | Ok assembly ->
                    printfn "%s" assembly
                    0
                | Error code -> code
            | Publishing output ->
                let project = { project with References = project.References @ List.map Path.GetFullPath invocation.References }
                let intermediate = Path.Combine(project.Directory, "obj", "publish")
                match Build.build project invocation.Configuration (Path.Combine(intermediate, "managed")) with
                | Ok assembly ->
                    let assemblies = string (Path.GetDirectoryName assembly)
                    let output = Path.GetFullPath(defaultArg output "publish", project.Directory)
                    Publish.publish project.Name assemblies project.Packages (Compiler.frameworks sources) (Path.Combine(intermediate, "native")) output
                    |> published sources
                | Error code -> code
            | Running ->
                let project = { project with References = project.References @ List.map Path.GetFullPath invocation.References }
                match Build.build project invocation.Configuration "bin" with
                | Ok assembly -> Build.run assembly invocation.Arguments
                | Error code -> code
    with
    | CompileError(rule, message, pos) ->
        let diagnostic = Compiler.render sources rule message pos
        eprintfn "%s" diagnostic
        match invocation.Command with
        | Compiling _ -> File.WriteAllText(Build.diagnosticsFile ".", diagnostic + "\n")
        | _ -> ()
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
        // What follows '--' belongs to the program that runs.
        let argv, given =
            match Array.tryFindIndex ((=) "--") argv with
            | Some at -> argv[.. at - 1], argv[at + 1 ..]
            | None -> argv, [||]
        let parsed = parser.ParseCommandLine(argv, raiseOnUsage = true)
        match parsed.TryGetResult <@ Fmt @> with
        | Some arguments ->
            try
                Compiler.onLargeStack (fun () -> formatFiles arguments)
            with
            | :? IOException
            | :? UnauthorizedAccessException as e ->
                eprintfn "error: %s" e.Message
                2
        | None ->
        if parsed.Contains <@ Lsp @> then
            Languages.Register(I.Languages.CSharp())
            Languages.Register(I.Languages.FSharp())
            LanguageServer.serve ()
        else
        match { invocation parsed with Arguments = given } with
        | { Command = command; Arguments = arguments } when command <> Running && arguments.Length > 0 ->
            eprintfn "error: Only 'i run' passes arguments after '--' to a program."
            2
        | { Files = _ :: _ :: _ } ->
            eprintfn "error: Specify one file or directory. A program of several files is a project with an 'i.toml' file."
            2
        | { Files = [] } when not (File.Exists Project.FileName) ->
            eprintfn "error: No source file was specified, and the current directory has no 'i.toml' file."
            2
        // Argu reads an option that it does not know as a file name.
        | { Files = files } when files |> List.exists (fun f -> f.StartsWith '-') ->
            eprintfn "error: Unknown option '%s'." (List.find (fun (f: string) -> f.StartsWith '-') files)
            2
        | invocation -> Compiler.onLargeStack (fun () -> execute invocation)
    with :? ArguParseException as e ->
        if e.ErrorCode = ErrorCode.HelpText then
            printfn "%s" e.Message
            0
        else
            eprintfn "%s" e.Message
            2
