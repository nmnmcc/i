// SPDX-License-Identifier: GPL-3.0-or-later

module I.Tests.Support

open System
open System.Diagnostics
open System.IO
open System.Reflection
open Xunit
open I.Compiler

let private root =
    let rec find (directory: string) =
        if File.Exists(Path.Combine(directory, "SPEC.md")) then directory
        else find (string (Path.GetDirectoryName directory))
    find AppContext.BaseDirectory

let pathOf (relative: string) = Path.Combine(root, relative)

let private languages =
    lazy
        Languages.Register(I.Languages.CSharp())
        Languages.Register(I.Languages.FSharp())

/// Registers the languages of foreign regions.
let register () = languages.Force()

/// Compiles a program that must be valid, and verifies the IL.
let compileValid (outer: Compiler.Source list) (sources: Compiler.Source list) : byte[] =
    register ()
    let image = Compiler.compile Compiler.Debug Verifier.AssemblyName outer sources
    Assert.Empty(Verifier.verify image)
    image

/// Runs the top-level definitions of a compiled program in this process.
let evaluate (image: byte[]) =
    let program = nonNull ((Assembly.Load image).GetType "$Program")
    (nonNull (program.GetMethod "Run")).Invoke(null, null) |> ignore

/// Runs a compiled program in a separate process, as a user would.
let run (image: byte[]) : int * string * string =
    let directory = Directory.CreateTempSubdirectory "i-test-"
    try
        let path = Compiler.write directory.FullName Verifier.AssemblyName image []
        let start = ProcessStartInfo("dotnet", [ path ], RedirectStandardOutput = true, RedirectStandardError = true)
        let result = Process.RunAndCaptureText start
        result.ExitStatus.ExitCode, result.StandardOutput, result.StandardError
    finally directory.Delete(recursive = true)
