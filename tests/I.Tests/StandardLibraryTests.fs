// SPDX-License-Identifier: GPL-3.0-or-later

/// The compiler checks only the parts of the standard library that a program uses, so these tests check all of it.
module I.Tests.StandardLibraryTests

open System
open System.IO
open System.Reflection.Metadata
open System.Reflection.PortableExecutable
open Xunit
open I.Compiler

/// The modules of the standard library with the names that they export.
let private modules =
    [ for file in Directory.GetFiles(Support.pathOf "std/src", "*.i") ->
        let name = Path.GetFileNameWithoutExtension file |> string
        let text, _ = Regions.split name (File.ReadAllText file)
        name, (Parser.parseModule 0 text).Exports ]

/// A program that refers to every export of the standard library, so that the compiler checks and compiles all of
/// it.
let everyExport () =
    // The prelude only imports, and 'host' runs 'main', so the program reaches it that way.
    let library = modules |> List.filter (fun (name, _) -> name <> "prelude" && name <> "host")
    let imports = [ for name, _ in library -> $"m_{name} = std/{name}" ] |> String.concat ",\n\t"
    let references =
        [ for name, exports in library do
              for export in exports do
                  if Char.IsAsciiLetterLower export.Name[0] then yield $"\t_ = m_{name}.{export.Name}" ]
    let body = String.concat "\n" references
    $"(\n\t{imports},\n)\n\nreferences = () {{\n{body}\n\t()\n}}\n\nmain = () {{ print(\"\") }}\n"

[<Fact>]
let ``Every export of the standard library type-checks`` () =
    Support.register ()
    Support.compileValid [] [ Compiler.script "library.i" (everyExport ()) ] |> ignore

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
    let image = Support.compileValid [] [ Compiler.script "hello.i" "main = () { print(\"Hello\") }" ]
    // One region runs 'main', and one unwinds the stack when a failure is raised. The regions of the collections and
    // of the fakes of the services are not compiled.
    Assert.Equal(2, (regions image).Length)
