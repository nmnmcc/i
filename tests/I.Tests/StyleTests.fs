// SPDX-License-Identifier: GPL-3.0-or-later

/// The style documents of 'style/', whose examples are programs that the compiler accepts and 'i fmt' does not change.
module I.Tests.StyleTests

open System.IO
open System.Text.RegularExpressions
open Xunit
open I.Compiler

/// Each '```i' block of the documents, by its file and the line that it starts on.
let private blocks =
    [ for path in Directory.GetFiles(Support.pathOf "style", "*.md") |> Array.sort do
          let text = File.ReadAllText(path).Replace("\r\n", "\n")
          for found in Regex.Matches(text, "(?ms)^```i\n(.*?)^```$") do
              let line = text.Substring(0, found.Index).Split('\n').Length + 1
              yield $"{Path.GetFileName path}:{line}", found.Groups[1].Value ]

let examples = TheoryData<string>([| for name, _ in blocks -> name |])

[<Theory; MemberData(nameof examples)>]
let ``An example of the style documents compiles and is formatted`` (name: string) =
    let source = blocks |> List.find (fun (other, _) -> other = name) |> snd
    Support.register ()
    Compiler.compile Compiler.Debug "style" [] [ Project.script "example.i" source ] |> ignore
    Assert.Equal(source, Compiler.onLargeStack (fun () -> Formatter.format 0 "example.i" source))
