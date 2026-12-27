// SPDX-License-Identifier: GPL-3.0-or-later

/// Builds a project with MSBuild. The MSBuild project is generated from 'i.toml'; its CoreCompile target calls
/// this program. MSBuild restores NuGet packages and writes the files that 'dotnet' needs.
module I.Cli.Build

open System
open System.Diagnostics
open System.IO
open System.Runtime.InteropServices
open System.Reflection
open System.Security
open System.Security.Cryptography
open System.Text.Json
open System.Threading
open I.Compiler

/// Where a build keeps its files, below the directory of the project. A build with the tests is another program.
let private intermediate (tests: bool) = if tests then "obj/test" else "obj"

/// The name of the lock file of NuGet, which 'i lock' writes, and which a build keeps to.
[<Literal>]
let NuGetLockName = "packages.lock.json"

/// The lock file of NuGet of a project.
let nugetLock (project: Project.Project) = Path.Combine(project.Directory, NuGetLockName)

/// What the lock file of NuGet holds, or "" if the project has none or asks for no NuGet package.
let private lockText (project: Project.Project) =
    let file = nugetLock project
    if not project.NuGet.IsEmpty && File.Exists file then File.ReadAllText file else ""

/// What to do where NuGet says that the lock file does not match the project.
let private hint (output: string) =
    if output.Contains "NU1004" then $"note: Run 'i lock' to record in {NuGetLockName} what i.toml asks for.\n" else ""

/// The file, relative to the project directory, with the assemblies that MSBuild finds for a project. Its name depends
/// on what the project asks for, so that it is never that of an earlier 'i.toml'.
let private referencesFile (project: Project.Project) =
    let wanted =
        [ for name, version in project.NuGet do yield! [ name; version ]
          yield! project.References
          yield string Environment.Version
          yield lockText project ]
    let digest = String.Join('\n', wanted) |> Text.Encoding.UTF8.GetBytes |> SHA256.HashData |> Convert.ToHexStringLower
    $"obj/references-{digest.Substring(0, 16)}.txt"

/// The assemblies that a project references, with those of its NuGet packages, or None if these have to be restored.
/// The file may be that of another version of the toolchain, so the libraries of this one take the place of its own.
let references (project: Project.Project) : string list option =
    let own = [ typeof<I.Runtime.SetValue>.Assembly; typeof<list<int>>.Assembly ] |> List.map (fun a -> Path.GetFileName a.Location)
    let file = Path.Combine(project.Directory, referencesFile project)
    if project.NuGet.IsEmpty then Some project.References
    elif not (File.Exists file) then None
    else
        let found = File.ReadAllLines file |> List.ofArray |> List.filter (fun path -> not (List.contains (Path.GetFileName path) own))
        if List.forall File.Exists found then Some found else None

/// Where the compiler that MSBuild runs writes the errors of a program. MSBuild keeps only the first line of each,
/// so the command line shows this file in place of the output of MSBuild.
let diagnosticsFile (tests: bool) (directory: string) =
    Path.Combine(directory, intermediate tests, "diagnostics.txt")

/// The assembly that the compiler writes for a project, which MSBuild copies to where it is wanted.
let private compiled (project: Project.Project) (configuration: Compiler.Configuration) =
    let version = Environment.Version
    let directory = $"{intermediate project.Tests}/{configuration}/net{version.Major}.{version.Minor}"
    Path.Combine(project.Directory, directory, project.Name + ".dll")

/// Where the compiler that MSBuild runs keeps what a program has read while it was compiled, beside its assembly.
let readsFile (assembly: string) = Path.ChangeExtension(assembly, ".reads.json")

/// What the program had read when it was compiled last.
let reads (project: Project.Project) (configuration: Compiler.Configuration) : Reads.Read list =
    Reads.load (readsFile (compiled project configuration))

/// Where the tests that have passed are kept, below the project directory. Each build has results of its own.
let results (build: string) = Path.Combine(intermediate true, $"results-{build}.json")

/// The builds of the compiler, the standard library, the runtime, and the languages of regions, and the version of .NET:
/// another one of them must build a program again.
let private toolchain =
    lazy
        ([ for a in
               [ Assembly.GetExecutingAssembly()
                 typeof<Compiler.Configuration>.Assembly
                 typeof<I.Runtime.SetValue>.Assembly ] do
               yield string a.ManifestModule.ModuleVersionId
           yield! Languages.Identities
           yield string Environment.Version ]
         |> String.concat " ")

let private generate (project: Project.Project) (output: string) : string =
    let compiler = Assembly.GetExecutingAssembly().Location
    let version = Environment.Version
    let lines (format: 'a -> string) (items: 'a list) = String.Join("\n", List.map format items)
    let assemblies =
        [ typeof<I.Runtime.SetValue>.Assembly.Location; typeof<list<int>>.Assembly.Location ] @ project.References
    let reference (path: string) =
        $"""    <Reference Include="{MSBuild.literal (string (Path.GetFileNameWithoutExtension path))}" HintPath="{MSBuild.literal path}" />"""
    let package (name: string, packageVersion: string) =
        $"""    <PackageReference Include="{SecurityElement.Escape name}" Version="{SecurityElement.Escape packageVersion}" />"""
    let framework (name: string) = $"""    <FrameworkReference Include="{SecurityElement.Escape name}" />"""
    // The sources can be wrong in ways that the compilation reports, so an error here is left to it.
    let frameworks =
        Compiler.frameworks project.Sources
    let inputs =
        [ for source in project.Sources -> source.Path
          yield Path.Combine(project.Directory, Project.FileName) ]
    let input (path: string) = $"""    <ICompile Include="{MSBuild.literal path}" />"""
    let files = intermediate project.Tests
    let references = referencesFile project
    let directory = MSBuild.literal (Path.GetFullPath(files, project.Directory) + string Path.DirectorySeparatorChar)
    // The command of the compiler names files below the project directory, so no path of the user is in it, which the
    // shell could read as something else.
    let relative = files + "/$(Configuration)/$(TargetFramework)"
    let tests = if project.Tests then " --tests" else ""
    // The identity of the toolchain is written here, so that the file changes, and the file is an input of the
    // compilation.
    let identity = toolchain.Value
    // With a lock file, NuGet restores what it records, and fails where the project asks for something else.
    let locked =
        if lockText project = "" then ""
        else
            $"""
    <RestorePackagesWithLockFile>true</RestorePackagesWithLockFile>
    <NuGetLockFilePath>{MSBuild.literal (nugetLock project)}</NuGetLockFilePath>
    <RestoreLockedMode>true</RestoreLockedMode>"""
    $"""<!-- Generated from {Project.FileName}. Changes are overwritten. -->
<Project>
  <PropertyGroup>
    <!-- MSBuild reads the variables of the environment as properties, and some computers set 'Platform'. The compiler
         writes where 'compiled' in this file says, so none of these moves the intermediate directory. -->
    <Platform>AnyCPU</Platform>
    <IntermediateOutputPath></IntermediateOutputPath>
    <UseArtifactsOutput>false</UseArtifactsOutput>
    <BaseIntermediateOutputPath>{directory}</BaseIntermediateOutputPath>
    <MSBuildProjectExtensionsPath>{directory}</MSBuildProjectExtensionsPath>
    <ImportDirectoryBuildProps>false</ImportDirectoryBuildProps>
    <ImportDirectoryBuildTargets>false</ImportDirectoryBuildTargets>
    <ImportDirectoryPackagesProps>false</ImportDirectoryPackagesProps>{locked}
  </PropertyGroup>
  <Import Project="Sdk.props" Sdk="Microsoft.NET.Sdk" />
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net{version.Major}.{version.Minor}</TargetFramework>
    <AssemblyName>{project.Name}</AssemblyName>
    <OutDir>{MSBuild.literal output}{Path.DirectorySeparatorChar}</OutDir>
    <EnableDefaultItems>false</EnableDefaultItems>
    <GenerateAssemblyInfo>false</GenerateAssemblyInfo>
    <GenerateTargetFrameworkAttribute>false</GenerateTargetFrameworkAttribute>
    <ProduceReferenceAssembly>false</ProduceReferenceAssembly>
    <DebugType>none</DebugType>
    <ICompilerIdentity>{identity}</ICompilerIdentity>
    <!-- Without it, 'dotnet' loads every assembly beside the program, including those of foreign regions. -->
    <GenerateDependencyFile>false</GenerateDependencyFile>
  </PropertyGroup>
  <ItemGroup>
{lines reference assemblies}
{lines package project.NuGet}
{lines framework frameworks}
{lines input inputs}
  </ItemGroup>
  <Import Project="Sdk.targets" Sdk="Microsoft.NET.Sdk" />
  <!-- A language provides this target. The sources have no embedded resources. -->
  <Target Name="CreateManifestResourceNames" />
  <Target Name="WriteReferences" DependsOnTargets="ResolveReferences">
    <ItemGroup>
      <IReference Include="@(ReferenceCopyLocalPaths)" Condition="'%%(Extension)' == '.dll'" />
    </ItemGroup>
    <WriteLinesToFile File="{MSBuild.literal (Path.GetFullPath(references, project.Directory))}" Lines="@(IReference->'%%(FullPath)')" Overwrite="true" />
  </Target>
  <Target Name="CoreCompile" DependsOnTargets="WriteReferences" Inputs="@(ICompile);@(ReferencePath);$(MSBuildProjectFullPath)" Outputs="@(IntermediateAssembly)">
    <PropertyGroup>
      <IOptions Condition="'$(Configuration)' == 'Release'">--release</IOptions>
    </PropertyGroup>
    <Exec Command="&quot;{MSBuild.literal DotNet.host}&quot; &quot;{MSBuild.literal compiler}&quot; build $(IOptions){tests} --assembly &quot;{relative}/{project.Name}.dll&quot; -o &quot;{relative}/generated&quot; --references {references}"
          WorkingDirectory="{MSBuild.literal project.Directory}" />
  </Target>
  <!-- The compiler writes the assemblies that it generates beside the program. MSBuild copies them to the output
       directory, also when the program is up to date and only the output directory is new. -->
  <Target Name="IncludeGeneratedAssemblies" AfterTargets="CoreCompile">
    <ItemGroup>
      <ReferenceCopyLocalPaths Include="$(IntermediateOutputPath)generated/*.dll" />
    </ItemGroup>
  </Target>
</Project>
"""

/// Runs 'work' when no other process of the user builds the project. MSBuild and the compiler replace files that another
/// build is about to read. If a process ends without giving way, the system does it.
let alone (project: Project.Project) (work: unit -> 'a) : 'a =
    let digest = Text.Encoding.UTF8.GetBytes project.Directory |> SHA256.HashData |> Convert.ToHexStringLower
    // A session is a terminal, and the other build can run in another one.
    use turn = new Mutex("i-build-" + digest.Substring(0, 32), NamedWaitHandleOptions(CurrentSessionOnly = false))
    let isFree =
        try turn.WaitOne 0
        with :? AbandonedMutexException -> true
    if not isFree then
        eprintfn "Waiting for another build of the project."
        try turn.WaitOne() |> ignore
        with :? AbandonedMutexException -> ()
    try work ()
    finally turn.ReleaseMutex()

/// Runs a 'dotnet' command, and fails with an explanation if there is none.
let private dotnet (start: ProcessStartInfo -> 'a) (arguments: string list) : 'a =
    try start (DotNet.start arguments)
    with :? ComponentModel.Win32Exception ->
        raise (IOException "The .NET SDK was not found. Install it and make sure that 'dotnet' is on the path.")

/// Writes the MSBuild project, and runs targets of it.
let private msbuild (project: Project.Project) (output: string) (options: string list) : ProcessTextOutput =
    let directory = Path.Combine(project.Directory, intermediate project.Tests)
    Directory.CreateDirectory directory |> ignore
    let file = Path.Combine(directory, project.Name + ".iproj")
    let content = generate project output
    if not (File.Exists file) || File.ReadAllText file <> content then File.WriteAllText(file, content)
    [ "msbuild"; file; "-restore"; "-nologo"; "-verbosity:quiet"; "-tl:off" ] @ options
    |> dotnet (fun start ->
        start.RedirectStandardOutput <- true
        start.RedirectStandardError <- true
        Process.RunAndCaptureText start)

/// Restores the NuGet packages of a project, and returns the assemblies that it references, or what MSBuild says.
let restore (project: Project.Project) : Result<string list, string> =
    alone project <| fun () ->
    let result = msbuild project (Path.GetFullPath("bin", project.Directory)) [ "-t:WriteReferences" ]
    match references project with
    | Some found when result.ExitStatus.ExitCode = 0 -> Ok found
    | _ ->
        let output = result.StandardOutput + result.StandardError
        Error(output + hint output)

/// Records in the lock file of NuGet what the project asks for, keeping what it records where that still fits, or with
/// 'evaluate' resolving anew. A project without NuGet packages has no lock file.
let lockPackages (project: Project.Project) (evaluate: bool) : Result<unit, string> =
    let file = nugetLock project
    if project.NuGet.IsEmpty then
        File.Delete file
        Ok()
    else
        alone project <| fun () ->
        let options =
            [ "-t:WriteReferences"; "-p:RestorePackagesWithLockFile=true"; $"-p:NuGetLockFilePath={MSBuild.escape file}"
              "-p:RestoreLockedMode=false" ]
            @ (if evaluate then [ "-p:RestoreForceEvaluate=true" ] else [])
        let result = msbuild project (Path.GetFullPath("bin", project.Directory)) options
        if result.ExitStatus.ExitCode = 0 then Ok() else Error(result.StandardOutput + result.StandardError)

/// The NuGet packages of a project, at the versions that the lock file records for them.
let locked (project: Project.Project) : (string * string) list =
    let text = lockText project
    if text = "" then project.NuGet
    else
        use document = JsonDocument.Parse text
        let resolved =
            dict
                [ for framework in document.RootElement.GetProperty("dependencies").EnumerateObject() do
                      if not (framework.Name.Contains '/') then
                          for package in framework.Value.EnumerateObject() do
                              match package.Value.TryGetProperty "resolved" with
                              | true, version -> yield package.Name.ToLowerInvariant(), nonNull (version.GetString())
                              | _ -> () ]
        [ for name, range in project.NuGet ->
              match resolved.TryGetValue(name.ToLowerInvariant()) with
              | true, version -> name, $"[{version}]"
              | _ -> name, range ]

/// All that a build is made of: the toolchain, the configuration, the output, the sources of the project and of the
/// packages that it depends on, and the packages and assemblies that these ask for.
let private digest (project: Project.Project) (configuration: Compiler.Configuration) (output: string) : string =
    use hash = IncrementalHash.CreateHash HashAlgorithmName.SHA256
    let add (text: string) =
        hash.AppendData(Text.Encoding.UTF8.GetBytes text)
        hash.AppendData [| 0uy |]
    add toolchain.Value
    add (Assembly.GetExecutingAssembly().Location)
    add (string configuration)
    add output
    add (File.ReadAllText(Path.Combine(project.Directory, Project.FileName)))
    add (lockText project)
    for source in project.Sources do
        add source.Path
        add source.Module
        add (String.Join(' ', source.Packages))
        add source.Text
    for name, version in project.NuGet do
        add name
        add version
    for reference in project.References do
        let file = FileInfo reference
        add reference
        add (if file.Exists then $"{file.Length} {file.LastWriteTimeUtc.Ticks}" else "")
    Convert.ToHexStringLower(hash.GetHashAndReset())

/// The files of a build with their sizes, one on each line.
let private listed (output: string) =
    [ for file in Directory.EnumerateFiles(output, "*", EnumerationOptions(RecurseSubdirectories = true)) ->
          $"{FileInfo(file).Length} {file}" ]

/// Whether the last build was made of what the digest is of, and its files are still there.
let private isCurrent (stamp: string) (digest: string) =
    File.Exists stamp
    && match List.ofArray (File.ReadAllLines stamp) with
       | made :: files when made = digest ->
           files
           |> List.forall (fun line ->
               match line.Split(' ', 2) with
               | [| length; name |] ->
                   let file = FileInfo name
                   file.Exists && string file.Length = length
               | _ -> false)
       | _ -> false

/// Builds the project into a directory. Returns the path of the assembly, or the exit code of a failed build.
let build (project: Project.Project) (configuration: Compiler.Configuration) (output: string) : Result<string, int> =
    alone project <| fun () ->
    let output = Path.GetFullPath(output, project.Directory)
    let diagnostics = diagnosticsFile project.Tests project.Directory
    if File.Exists diagnostics then File.Delete diagnostics
    let assembly = Path.Combine(output, project.Name + ".dll")
    // MSBuild takes a second or more to find that nothing has changed, so what the last build was made of is kept, and
    // MSBuild is not asked about the same again.
    let stamp = Path.Combine(project.Directory, intermediate project.Tests, "build.stamp")
    let made = digest project configuration output
    // MSBuild knows the sources. The files that calls of '@' have read are a part of the program as well.
    let haveChanged = not (List.forall Reads.isCurrent (reads project configuration))
    if not haveChanged && isCurrent stamp made then Ok assembly
    else
        if File.Exists stamp then File.Delete stamp
        if haveChanged then File.Delete(compiled project configuration)
        let result = msbuild project output [ $"-p:Configuration={configuration}" ]
        let succeeded = result.ExitStatus.ExitCode = 0
        if not succeeded && File.Exists diagnostics then eprintf "%s" (File.ReadAllText diagnostics)
        else
            printf "%s" result.StandardOutput
            eprintf "%s" result.StandardError
            eprintf "%s" (hint (result.StandardOutput + result.StandardError))
        if succeeded then
            File.WriteAllLines(stamp, made :: listed output)
            Ok assembly
        else Error 1

/// Replaces this process with another one. It returns only if that fails.
[<DllImport("libc")>]
extern int private execvp(string file, string[] arguments)

/// Runs a program that was built, with the console of this process. Where the system can, the program takes the place
/// of this process, so that a signal that is sent to it, such as by a service manager that stops it, reaches the
/// program. It starts in the given directory.
let run (directory: string) (program: string) (arguments: string[]) : int =
    // An assembly needs the host of .NET. A native executable is a program itself.
    let file, arguments =
        if program.EndsWith(".dll", StringComparison.Ordinal) then DotNet.host, [| program; yield! arguments |]
        else program, arguments
    if not (OperatingSystem.IsWindows()) then
        Console.Out.Flush()
        Console.Error.Flush()
        Environment.CurrentDirectory <- directory
        // The array of arguments that C expects ends with a null pointer.
        execvp (file, [| file; yield! arguments; Unchecked.defaultof<string> |]) |> ignore
    // Windows sends Ctrl+C to every process of the console, so this one only waits for the program.
    use child = nonNull (Process.Start(ProcessStartInfo(file, arguments, WorkingDirectory = directory)))
    use _ = Console.CancelKeyPress.Subscribe(fun press -> press.Cancel <- true)
    child.WaitForExit()
    child.ExitCode
