// SPDX-License-Identifier: GPL-3.0-or-later

/// The files of a release, which 'tools/package.sh' builds.
module I.Tests.ReleaseTests

open System
open System.IO
open System.Text.Json
open Xunit

[<Fact>]
let ``The notices of a release name every library that it contains`` () =
    // 'i.deps.json' lists the NuGet packages of the command line, which a release contains.
    use deps = JsonDocument.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "i.deps.json")))
    let notices = File.ReadAllText(Support.pathOf "THIRD-PARTY-NOTICES.md")
    let unlisted =
        [ for library in deps.RootElement.GetProperty("libraries").EnumerateObject() do
              let name = library.Name.Split('/')[0]
              if library.Value.GetProperty("type").GetString() = "package" && not (notices.Contains $"| {name} |") then
                  yield name ]
    Assert.Empty unlisted
