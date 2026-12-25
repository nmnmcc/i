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
open I.Compiler

/// Where a build keeps its files, below the directory of the project. A build with the tests is another program.
let private intermediate (tests: bool) = if tests then "obj/test" else "obj"

/// The assemblies that the last build of a project passed to the compiler, or that of its tests, if there was one. The
/// build may have been that of another version of the toolchain, so the libraries of this one take the place of its own.
let references (project: Project.Project) : string list option =
    let own = [ typeof<I.Runtime.SetValue>.Assembly; typeof<list<int>>.Assembly ] |> List.map (fun a -> Path.GetFileName a.Location)
    [ for tests in [ false; true ] -> Path.Combine(project.Directory, intermediate tests, "references.txt") ]
    |> List.tryFind File.Exists
    |> Option.map (fun file ->
        [ for path in File.ReadAllLines file do
              if not (List.contains (Path.GetFileName path) own) then path ])

/// Where the compiler that MSBuild runs writes the errors of a program. MSBuild keeps only the first line of each,
/// so the command line shows this file in place of the output of MSBuild.
let diagnosticsFile (tests: bool) (directory: string) =
    Path.Combine(directory, intermediate tests, "diagnostics.txt")

/// Where the tests that have passed are kept, below the project directory. Each build has results of its own.
let results (build: string) = Path.Combine(intermediate true, $"results-{build}.json")

let private generate (project: Project.Project) (output: string) : string =
    let compiler = Assembly.GetExecutingAssembly().Location
    let version = Environment.Version
    let lines (format: 'a -> string) (items: 'a list) = String.Join("\n", List.map format items)
    let references =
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
    let directory = MSBuild.literal (Path.GetFullPath(files, project.Directory) + string Path.DirectorySeparatorChar)
    // The command of the compiler names files below the project directory, so no path of the user is in it, which the
    // shell could read as something else.
    let relative = files + "/$(Configuration)/$(TargetFramework)"
    let tests = if project.Tests then " --tests" else ""
    // Another build of the compiler, with another standard library, or another version of .NET must build the program
    // again. The identity of the assemblies is written here, so that the file changes, and the file is an input of the
    // compilation.
    let identity =
        [ for a in
              [ Assembly.GetExecutingAssembly()
                typeof<Compiler.Configuration>.Assembly
                typeof<I.Runtime.SetValue>.Assembly ] do
              yield string a.ManifestModule.ModuleVersionId
          yield! Languages.Identities
          yield string version ]
        |> String.concat " "
    $"""<!-- Generated from {Project.FileName}. Changes are overwritten. -->
<Project>
  <PropertyGroup>
    <BaseIntermediateOutputPath>{directory}</BaseIntermediateOutputPath>
    <MSBuildProjectExtensionsPath>{directory}</MSBuildProjectExtensionsPath>
    <ImportDirectoryBuildProps>false</ImportDirectoryBuildProps>
    <ImportDirectoryBuildTargets>false</ImportDirectoryBuildTargets>
    <ImportDirectoryPackagesProps>false</ImportDirectoryPackagesProps>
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
{lines reference references}
{lines package project.Packages}
{lines framework frameworks}
{lines input inputs}
  </ItemGroup>
  <Import Project="Sdk.targets" Sdk="Microsoft.NET.Sdk" />
  <!-- A language provides this target. The sources have no embedded resources. -->
  <Target Name="CreateManifestResourceNames" />
  <Target Name="CoreCompile" Inputs="@(ICompile);@(ReferencePath);$(MSBuildProjectFullPath)" Outputs="@(IntermediateAssembly)">
    <PropertyGroup>
      <IOptions Condition="'$(Configuration)' == 'Release'">--release</IOptions>
    </PropertyGroup>
    <ItemGroup>
      <IReference Include="@(ReferenceCopyLocalPaths)" Condition="'%%(Extension)' == '.dll'" />
    </ItemGroup>
    <WriteLinesToFile File="$(BaseIntermediateOutputPath)references.txt" Lines="@(IReference->'%%(FullPath)')" Overwrite="true" />
    <Exec Command="dotnet &quot;{MSBuild.literal compiler}&quot; build $(IOptions){tests} --assembly &quot;{relative}/{project.Name}.dll&quot; -o &quot;{relative}/generated&quot; --references {files}/references.txt"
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

/// Runs a 'dotnet' command, and fails with an explanation if there is none.
let private dotnet (start: ProcessStartInfo -> 'a) (arguments: string list) : 'a =
    try start (ProcessStartInfo("dotnet", arguments))
    with :? ComponentModel.Win32Exception ->
        raise (IOException "The .NET SDK was not found. Install it and make sure that 'dotnet' is on the path.")

/// Builds the project into a directory. Returns the path of the assembly, or the exit code of a failed build.
let build (project: Project.Project) (configuration: Compiler.Configuration) (output: string) : Result<string, int> =
    let output = Path.GetFullPath(output, project.Directory)
    let directory = Path.Combine(project.Directory, intermediate project.Tests)
    Directory.CreateDirectory directory |> ignore
    let file = Path.Combine(directory, project.Name + ".iproj")
    let content = generate project output
    if not (File.Exists file) || File.ReadAllText file <> content then File.WriteAllText(file, content)
    let diagnostics = diagnosticsFile project.Tests project.Directory
    File.Delete diagnostics
    let result =
        [ "msbuild"; file; "-restore"; "-nologo"; "-verbosity:quiet"; "-tl:off"; $"-p:Configuration={configuration}" ]
        |> dotnet (fun start ->
            start.RedirectStandardOutput <- true
            start.RedirectStandardError <- true
            Process.RunAndCaptureText start)
    let succeeded = result.ExitStatus.ExitCode = 0
    if not succeeded && File.Exists diagnostics then eprintf "%s" (File.ReadAllText diagnostics)
    else
        printf "%s" result.StandardOutput
        eprintf "%s" result.StandardError
    if succeeded then Ok(Path.Combine(output, project.Name + ".dll")) else Error 1

/// Replaces this process with another one. It returns only if that fails.
[<DllImport("libc")>]
extern int private execvp(string file, string[] arguments)

/// Runs a program that was built, with the console of this process. Where the system can, the program takes the place
/// of this process, so that a signal that is sent to it, such as by a service manager that stops it, reaches the
/// program. It starts in the given directory.
let run (directory: string) (program: string) (arguments: string[]) : int =
    // An assembly needs the host of .NET. A native executable is a program itself.
    let file, arguments =
        if program.EndsWith(".dll", StringComparison.Ordinal) then "dotnet", [| program; yield! arguments |]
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
