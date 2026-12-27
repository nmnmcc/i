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
    | [<Unique>] Release

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Files _ -> "A file that is a whole program, or a project directory. The default is the current one."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."
            | Release -> "Optimize the program. Runtime errors then name fewer places."

type private BuildArguments =
    | [<MainCommand>] Files of file: string list
    | [<AltCommandLine("-r")>] Reference of assembly: string
    | [<AltCommandLine("-o"); Unique>] Output of directory: string
    | [<Unique; Hidden>] Assembly of path: string
    | [<Unique; Hidden>] References of file: string
    | [<Unique; Hidden>] Tests
    | [<Unique>] Release

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Files _ -> "A file that is a whole program, or a project directory. The default is the current one."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."
            | Output _ -> "The output directory. The default is 'out' for a file and 'bin' for a project."
            | Assembly _ -> "Used by MSBuild: compile the project in the current directory to one assembly."
            | References _ -> "Used by MSBuild: a file that lists the assemblies of '--reference', one on each line."
            | Tests -> "Used by MSBuild: compile the tests of the project as well."
            | Release -> "Optimize the program. Runtime errors then name fewer places."

type private PublishArguments =
    | [<MainCommand>] Files of file: string list
    | [<AltCommandLine("-r")>] Reference of assembly: string
    | [<AltCommandLine("-o"); Unique>] Output of directory: string

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Files _ -> "A file that is a whole program, or a project directory. The default is the current one."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."
            | Output _ -> "The output directory. The default is 'publish'."

type private TestArguments =
    | [<MainCommand; Unique>] Project of directory: string
    | [<AltCommandLine("-f"); Unique>] Filter of text: string
    | [<AltCommandLine("-v"); Unique>] Verbose
    | [<Unique>] Json
    | [<Unique>] Timeout of seconds: int
    | [<Unique>] Seed of number: int64
    | [<AltCommandLine("-u"); Unique>] Update
    | [<AltCommandLine("-b"); Unique>] Bench
    | [<AltCommandLine("-c"); Unique>] Coverage
    | [<AltCommandLine("-w"); Unique>] Watch
    | [<Unique>] Fresh
    | [<AltCommandLine("-r")>] Reference of assembly: string
    | [<Unique>] Release
    | [<Unique>] Native

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Project _ -> "A project directory. The default is the current one."
            | Filter _ -> "Run only the tests whose name contains the text. A name is as in 'shop/prices_test/discounts'."
            | Verbose -> "Also report the tests that pass, and those that are skipped."
            | Json -> "Report each test as a line of JSON, for a program that reads the report."
            | Timeout _ -> "How long a test can run. The default is 60 seconds."
            | Bench -> "Measure the benchmarks, one test at a time, as a release build."
            | Coverage -> "Report the statements of the package that no test has reached."
            | Watch -> "Run the tests again after each change of a source, until Ctrl+C is pressed."
            | Fresh -> "Run every test, also those that have passed and depend on nothing that has changed."
            | Update -> "Write the snapshots with which the tests compare, in the directory 'snapshots' of the project."
            | Seed _ -> "Give the tests other random numbers than usual, so that a property is tried with other values."
            | Reference _ -> "A .NET assembly that the program uses. Repeatable."
            | Release -> "Optimize the program. Runtime errors then name fewer places."
            | Native -> "Run the tests as a native executable, which 'i publish' makes of a program."

type private FmtArguments =
    | [<MainCommand>] Paths of path: string list
    | [<Unique>] Check

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Paths _ -> "Files and directories to format; '-' formats standard input. The default is '.'."
            | Check -> "List the files that are not formatted, and change nothing."

/// The commands of packages are those of the package manager, which reads their arguments itself. These only describe
/// them.
type private PackageArguments =
    | [<MainCommand>] Given of argument: string list

    interface IArgParserTemplate with
        member this.Usage = "Arguments of the package manager."

type private Arguments =
    | [<Unique>] Version
    | [<CliPrefix(CliPrefix.None)>] Run of ParseResults<SourceArguments>
    | [<CliPrefix(CliPrefix.None)>] Build of ParseResults<BuildArguments>
    | [<CliPrefix(CliPrefix.None)>] Publish of ParseResults<PublishArguments>
    | [<CliPrefix(CliPrefix.None)>] Test of ParseResults<TestArguments>
    | [<CliPrefix(CliPrefix.None)>] Check of ParseResults<SourceArguments>
    | [<CliPrefix(CliPrefix.None)>] Types of ParseResults<SourceArguments>
    | [<CliPrefix(CliPrefix.None)>] Fmt of ParseResults<FmtArguments>
    | [<CliPrefix(CliPrefix.None)>] Lsp
    | [<CliPrefix(CliPrefix.None)>] Lock of ParseResults<PackageArguments>
    | [<CliPrefix(CliPrefix.None)>] Fetch of ParseResults<PackageArguments>
    | [<CliPrefix(CliPrefix.None)>] Add of ParseResults<PackageArguments>
    | [<CliPrefix(CliPrefix.None)>] Remove of ParseResults<PackageArguments>
    | [<CliPrefix(CliPrefix.None)>] Update of ParseResults<PackageArguments>
    | [<CliPrefix(CliPrefix.None)>] List of ParseResults<PackageArguments>
    | [<CliPrefix(CliPrefix.None)>] Why of ParseResults<PackageArguments>
    | [<CliPrefix(CliPrefix.None)>] Upgrade of ParseResults<PackageArguments>

    interface IArgParserTemplate with
        member this.Usage =
            match this with
            | Version -> "Display the version of the toolchain."
            | Run _ -> "Compile and run a program."
            | Build _ -> "Compile a program to an assembly."
            | Publish _ -> "Compile a program to a native executable, which needs no .NET to run."
            | Test _ -> "Run the tests of a project."
            | Check _ -> "Check a program, and the tests of a project, without generating output."
            | Types _ -> "Display the type of each top-level definition."
            | Fmt _ -> "Write source files in their one layout."
            | Lsp -> "Serve an editor with the Language Server Protocol."
            | Lock _ -> "Choose versions for what i.toml asks, record them in i.lock, and fetch them."
            | Fetch _ -> "Fetch the packages that i.lock records."
            | Add _ -> "Add dependencies to i.toml, and lock."
            | Remove _ -> "Take dependencies out of i.toml, and lock."
            | Update _ -> "Take the newest versions that i.toml allows."
            | List _ -> "List the packages that the build takes."
            | Why _ -> "Show what brings a package into the build."
            | Upgrade _ -> "Install the latest version of i, or a given one."

type private TestRun =
    | Once
    | Native
    | Watched

type private Command =
    | Running
    | Building of output: string option
    | Compiling of tests: bool * assembly: string * output: string option
    | Publishing of output: string option
    /// The arguments are for 'main' of 'std/testing'.
    | Testing of kind: TestRun * arguments: string list
    | Checking
    | ShowingTypes

type private Invocation =
    { Command: Command
      Files: string list
      References: string list
      Configuration: Compiler.Configuration
      /// What follows '--' on the command line.
      Arguments: string[] }

let private invocation (arguments: ParseResults<Arguments>) : Invocation =
    let sources command (a: ParseResults<SourceArguments>) =
        { Command = command
          Files = a.GetResult(<@ SourceArguments.Files @>, [])
          References = a.GetResults <@ SourceArguments.Reference @>
          Configuration = if a.Contains <@ SourceArguments.Release @> then Compiler.Release else Compiler.Debug
          Arguments = [||] }
    match arguments.GetSubCommand() with
    | Version
    | Lsp
    | Fmt _
    | Lock _
    | Fetch _
    | Add _
    | Remove _
    | Update _
    | List _
    | Why _
    | Upgrade _ -> failwith "The command has no program to compile."
    | Run a -> sources Running a
    | Check a -> sources Checking a
    | Types a -> sources ShowingTypes a
    | Publish a ->
        { Command = Publishing(a.TryGetResult <@ PublishArguments.Output @>)
          Files = a.GetResult(<@ PublishArguments.Files @>, [])
          References = a.GetResults <@ PublishArguments.Reference @>
          Configuration = Compiler.Release
          Arguments = [||] }
    | Test a ->
        if a.Contains <@ TestArguments.Watch @> && a.Contains <@ TestArguments.Native @> then
            a.Raise "'--native' takes too long to build after each change. Leave out '--native' or '--watch'."
        if a.Contains <@ TestArguments.Coverage @> then
            for other, name in
                [ a.Contains <@ TestArguments.Bench @>, "--bench"
                  a.Contains <@ TestArguments.Release @>, "--release"
                  a.Contains <@ TestArguments.Native @>, "--native" ] do
                if other then a.Raise $"'{name}' makes a release build, which does not note what runs. Leave out '{name}' or '--coverage'."
        { Command =
            Testing(
                (if a.Contains <@ TestArguments.Native @> then Native
                 elif a.Contains <@ TestArguments.Watch @> then Watched
                 else Once),
                [ match a.TryGetResult <@ TestArguments.Filter @> with
                  | Some text -> "--filter=" + text
                  | None -> ()
                  match a.TryGetResult <@ TestArguments.Timeout @> with
                  | Some seconds -> $"--timeout={seconds}"
                  | None -> ()
                  match a.TryGetResult <@ TestArguments.Seed @> with
                  | Some number -> $"--seed={number}"
                  | None -> ()
                  if a.Contains <@ TestArguments.Update @> then "--update"
                  if a.Contains <@ TestArguments.Bench @> then "--bench"
                  if a.Contains <@ TestArguments.Coverage @> then "--coverage"
                  if a.Contains <@ TestArguments.Verbose @> then "--verbose"
                  if a.Contains <@ TestArguments.Json @> then "--json"
                  if a.Contains <@ TestArguments.Fresh @> then "--fresh" ])
          Files = Option.toList (a.TryGetResult <@ TestArguments.Project @>)
          References = a.GetResults <@ TestArguments.Reference @>
          Configuration =
            if a.Contains <@ TestArguments.Release @> || a.Contains <@ TestArguments.Bench @> then Compiler.Release
            else Compiler.Debug
          Arguments = [||] }
    | Build a ->
        { Command =
            match a.TryGetResult <@ BuildArguments.Assembly @> with
            | Some path -> Compiling(a.Contains <@ BuildArguments.Tests @>, path, a.TryGetResult <@ BuildArguments.Output @>)
            | None -> Building(a.TryGetResult <@ BuildArguments.Output @>)
          Files = a.GetResult(<@ BuildArguments.Files @>, [])
          References =
            a.GetResults <@ BuildArguments.Reference @>
            @ (match a.TryGetResult <@ BuildArguments.References @> with
               | Some file -> List.ofArray (File.ReadAllLines file)
               | None -> [])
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
        with Compiler.Rejected faults ->
            eprintfn "%s" (Compiler.render [ Project.script path source ] faults)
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

/// Builds a project and publishes the result. Both directories are relative to that of the project.
let private publish (project: Project.Project) (intermediate: string) (output: string) : Result<string, int> =
    let path name = Path.GetFullPath(name, project.Directory)
    Build.alone project <| fun () ->
    Build.build project Compiler.Release (intermediate + "/managed")
    |> Result.bind (fun assembly ->
        let assemblies = string (Path.GetDirectoryName assembly)
        let frameworks = Compiler.frameworks project.Sources
        Publish.publish project.Name assemblies (Build.locked project) frameworks (path (intermediate + "/native")) (path output))

/// Shows the errors that stop 'body'. 0: success. 1: the program has errors. 2: the command line or a file is wrong.
let private guarded (sources: Project.Source list ref) (keep: string -> unit) (body: unit -> int) : int =
    try body ()
    with
    | Compiler.Rejected faults ->
        let diagnostics = Compiler.render sources.Value faults
        eprintfn "%s" diagnostics
        keep diagnostics
        1
    | :? IOException
    | :? UnauthorizedAccessException
    | :? BadImageFormatException as e ->
        eprintfn "error: %s" e.Message
        2

let private execute (invocation: Invocation) : int =
    let sources = ref []
    // MSBuild keeps only the first line of a diagnostic, so the command that started it reads the file.
    let keep (diagnostics: string) =
        match invocation.Command with
        | Compiling(tests, _, _) -> File.WriteAllText(Build.diagnosticsFile tests ".", diagnostics + "\n")
        | _ -> ()
    guarded sources keep (fun () ->
        Languages.Register(I.Languages.CSharp())
        Languages.Register(I.Languages.FSharp())
        let compileNoting note name references =
            List.iter Interop.addReference references
            Compiler.compileNoting note invocation.Configuration name [] sources.Value
        let compile = compileNoting ignore
        let inspect references =
            List.iter Interop.addReference references
            match invocation.Command with
            | ShowingTypes ->
                let package = Project.packageOf sources.Value.Head.Module
                for n, t in Compiler.types package (Compiler.check [] sources.Value) do printfn "%s : %s" n t
            | _ -> Compiler.check [] sources.Value |> ignore
            0
        match projectDirectory invocation.Files with
        | None ->
            let file = List.exactlyOne invocation.Files
            sources.Value <- [ Project.file file ]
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
            | Testing _ ->
                eprintfn "error: 'i test' runs the tests of a project, which is a directory with an 'i.toml' file."
                2
            | Publishing output ->
                let image = compile name invocation.References
                let work = Directory.CreateTempSubdirectory "i-publish-"
                try
                    let assemblies = Path.Combine(work.FullName, "managed")
                    Compiler.write assemblies name image invocation.References |> ignore
                    let frameworks = Compiler.frameworks sources.Value
                    Publish.publish name assemblies [] frameworks (Path.Combine(work.FullName, "native")) (defaultArg output "publish")
                    |> published sources.Value
                finally work.Delete true
            | Running ->
                let image = compile name invocation.References
                let entry = nonNull (Assembly.Load image).EntryPoint
                I.Runtime.Runtime.Arguments <- invocation.Arguments
                unbox (entry.Invoke(null, [| box Array.empty<string> |]))
        | Some directory ->
            let tests =
                match invocation.Command with
                | Testing _
                | Checking -> true
                | Compiling(tests, _, _) -> tests
                | _ -> false
            let project = Packages.load tests directory
            sources.Value <- project.Sources
            match invocation.Command with
            | Compiling(_, path, outputDirectory) ->
                // MSBuild passes every reference, including those of the project.
                let image = compileNoting (Reads.save (Build.readsFile path)) project.Name invocation.References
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
                match Build.references project |> Option.map Ok |> Option.defaultWith (fun () -> Build.restore project) with
                | Ok references -> inspect (references @ invocation.References)
                | Error output ->
                    eprintf "%s" output
                    1
            | Testing _ when not (sources.Value |> List.exists (fun s -> Project.isTest s.Module)) ->
                printfn "The package '%s' has no tests. A test is a function that a module exports whose name ends with '_test'." project.Name
                0
            | Testing(kind, arguments) ->
                let arguments =
                    [ yield! arguments
                      // With these, the tests run for what they do, and not only to find out whether they pass.
                      if not (List.exists (fun option -> List.contains option arguments) [ "--bench"; "--coverage"; "--update" ]) then
                          let build = if kind = Native then "native" else (string invocation.Configuration).ToLowerInvariant()
                          yield $"--results={Build.results build}" ]
                let load () =
                    let project = Packages.load true directory
                    sources.Value <- project.Sources
                    { project with References = project.References @ List.map Path.GetFullPath invocation.References }
                match kind with
                | Watched ->
                    let compile note (project: Project.Project) =
                        compileNoting note project.Name (Build.references project |> Option.defaultValue project.References)
                    Watch.tests invocation.Configuration arguments load compile (guarded sources ignore)
                | _ ->
                    let built =
                        if kind = Native then publish (load ()) "obj/test/publish" "obj/test/publish/out"
                        else Build.build (load ()) invocation.Configuration "obj/test/bin"
                    match built with
                    | Ok program -> Build.run project.Directory program (Array.ofList arguments)
                    | Error code -> code
            | Building output ->
                let project = { project with References = project.References @ List.map Path.GetFullPath invocation.References }
                match Build.build project invocation.Configuration (defaultArg output "bin") with
                | Ok assembly ->
                    printfn "%s" assembly
                    0
                | Error code -> code
            | Publishing output ->
                let project = { project with References = project.References @ List.map Path.GetFullPath invocation.References }
                publish project "obj/publish" (defaultArg output "publish") |> published sources.Value
            | Running ->
                let project = { project with References = project.References @ List.map Path.GetFullPath invocation.References }
                match Build.build project invocation.Configuration "bin" with
                | Ok assembly -> Build.run Environment.CurrentDirectory assembly invocation.Arguments
                | Error code -> code)

[<EntryPoint>]
let main argv =
    Console.OutputEncoding <- Text.Encoding.UTF8
    let parser = ArgumentParser.Create<Arguments>(programName = "i")
    try
        // Without arguments, display the help.
        let argv = if argv.Length = 0 then [| "--help" |] else argv
        if List.contains argv[0] Packages.commands then Packages.run argv
        else
        // What follows '--' belongs to the program that runs.
        let argv, given =
            match Array.tryFindIndex ((=) "--") argv with
            | Some at -> argv[.. at - 1], argv[at + 1 ..]
            | None -> argv, [||]
        let parsed = parser.ParseCommandLine(argv, raiseOnUsage = true)
        if parsed.Contains <@ Version @> then
            printfn "%s" LanguageServer.version
            0
        else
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
