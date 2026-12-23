// SPDX-License-Identifier: GPL-3.0-or-later

/// Builds a project with MSBuild. The MSBuild project is generated from 'i.toml'; its CoreCompile target calls
/// this program. MSBuild restores NuGet packages and writes the files that 'dotnet' needs.
module I.Cli.Build

open System
open System.Diagnostics
open System.IO
open System.Reflection
open System.Security
open I.Compiler

/// The assemblies that the last build passed to the compiler, one on each line.
let referencesFile (project: Project.Project) =
    Path.Combine(project.Directory, "obj", "references.txt")

let private escape (text: string) : string = SecurityElement.Escape text

let private generate (project: Project.Project) (output: string) : string =
    let compiler = Assembly.GetExecutingAssembly().Location
    let version = Environment.Version
    let lines (format: 'a -> string) (items: 'a list) = String.Join("\n", List.map format items)
    let references =
        [ typeof<I.Runtime.Data>.Assembly.Location; typeof<list<int>>.Assembly.Location ] @ project.References
    let reference (path: string) =
        $"""    <Reference Include="{escape (string (Path.GetFileNameWithoutExtension path))}" HintPath="{escape path}" />"""
    let package (name: string, packageVersion: string) =
        $"""    <PackageReference Include="{escape name}" Version="{escape packageVersion}" />"""
    let inputs =
        [ for source in project.Sources -> source.Path
          yield Path.Combine(project.Directory, Project.FileName) ]
    let input (path: string) = $"""    <ICompile Include="{escape path}" />"""
    $"""<!-- Generated from {Project.FileName}. Changes are overwritten. -->
<Project>
  <PropertyGroup>
    <BaseIntermediateOutputPath>$(MSBuildThisFileDirectory)</BaseIntermediateOutputPath>
    <MSBuildProjectExtensionsPath>$(MSBuildThisFileDirectory)</MSBuildProjectExtensionsPath>
    <ImportDirectoryBuildProps>false</ImportDirectoryBuildProps>
    <ImportDirectoryBuildTargets>false</ImportDirectoryBuildTargets>
    <ImportDirectoryPackagesProps>false</ImportDirectoryPackagesProps>
  </PropertyGroup>
  <Import Project="Sdk.props" Sdk="Microsoft.NET.Sdk" />
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net{version.Major}.{version.Minor}</TargetFramework>
    <AssemblyName>{project.Name}</AssemblyName>
    <OutDir>{escape output}{Path.DirectorySeparatorChar}</OutDir>
    <EnableDefaultItems>false</EnableDefaultItems>
    <GenerateAssemblyInfo>false</GenerateAssemblyInfo>
    <GenerateTargetFrameworkAttribute>false</GenerateTargetFrameworkAttribute>
    <ProduceReferenceAssembly>false</ProduceReferenceAssembly>
    <DebugType>none</DebugType>
    <!-- Without it, 'dotnet' loads every assembly beside the program, including those of foreign regions. -->
    <GenerateDependencyFile>false</GenerateDependencyFile>
  </PropertyGroup>
  <ItemGroup>
{lines reference references}
{lines package project.Packages}
{lines input inputs}
  </ItemGroup>
  <Import Project="Sdk.targets" Sdk="Microsoft.NET.Sdk" />
  <!-- A language provides this target. The sources have no embedded resources. -->
  <Target Name="CreateManifestResourceNames" />
  <Target Name="CoreCompile" Inputs="@(ICompile);@(ReferencePath)" Outputs="@(IntermediateAssembly)">
    <PropertyGroup>
      <IOptions Condition="'$(Configuration)' == 'Release'">--release</IOptions>
    </PropertyGroup>
    <ItemGroup>
      <IReference Include="@(ReferenceCopyLocalPaths)" Condition="'%%(Extension)' == '.dll'" />
    </ItemGroup>
    <WriteLinesToFile File="$(MSBuildThisFileDirectory)references.txt" Lines="@(IReference->'%%(FullPath)')" Overwrite="true" />
    <Exec Command="dotnet &quot;{escape compiler}&quot; build $(IOptions) --assembly &quot;@(IntermediateAssembly->'%%(FullPath)')&quot; -o &quot;$(OutDir.TrimEnd('\\/'))&quot; @(IReference->'-r &quot;%%(FullPath)&quot;', ' ')"
          WorkingDirectory="{escape project.Directory}" />
  </Target>
</Project>
"""

let private dotnet (arguments: string list) : int =
    try
        use child = nonNull (Process.Start(ProcessStartInfo("dotnet", arguments)))
        child.WaitForExit()
        child.ExitCode
    with :? ComponentModel.Win32Exception ->
        raise (IOException "The .NET SDK was not found. Install it and make sure that 'dotnet' is on the path.")

/// Builds the project into a directory. Returns the path of the assembly, or the exit code of a failed build.
let build (project: Project.Project) (configuration: Compiler.Configuration) (output: string) : Result<string, int> =
    let output = Path.GetFullPath(output, project.Directory)
    let intermediate = Path.Combine(project.Directory, "obj")
    Directory.CreateDirectory intermediate |> ignore
    let file = Path.Combine(intermediate, project.Name + ".iproj")
    let content = generate project output
    if not (File.Exists file) || File.ReadAllText file <> content then File.WriteAllText(file, content)
    match dotnet [ "msbuild"; file; "-restore"; "-nologo"; "-verbosity:quiet"; "-tl:off"; $"-p:Configuration={configuration}" ] with
    | 0 -> Ok(Path.Combine(output, project.Name + ".dll"))
    | _ -> Error 1

let run (assembly: string) (arguments: string[]) : int = dotnet (assembly :: List.ofArray arguments)
