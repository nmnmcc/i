// SPDX-License-Identifier: GPL-3.0-or-later

/// The .NET that runs 'i'. Everything that the toolchain starts runs on it as well, so that it need not be on the path:
/// the installer can give 'i' a .NET of its own.
module I.Cli.DotNet

open System
open System.Diagnostics
open System.IO
open System.Runtime.InteropServices

/// The 'dotnet' command of the .NET that runs this program.
let host =
    // The runtime is in '<root>/shared/Microsoft.NETCore.App/<version>/', and the command is '<root>/dotnet'.
    let root = Path.GetFullPath(Path.Combine(RuntimeEnvironment.GetRuntimeDirectory(), "..", "..", ".."))
    let file = Path.Combine(root, (if OperatingSystem.IsWindows() then "dotnet.exe" else "dotnet"))
    if File.Exists file then file else "dotnet"

/// The start of a command of the .NET SDK for the toolchain. It shows no welcome, makes no certificate, and sends no
/// telemetry, unless the environment says otherwise: the person who runs 'i' has not chosen to run 'dotnet'.
let start (arguments: string seq) =
    let info = ProcessStartInfo(host, arguments)
    for name, value in
        [ "DOTNET_NOLOGO", "true"
          "DOTNET_GENERATE_ASPNET_CERTIFICATE", "false"
          "DOTNET_CLI_TELEMETRY_OPTOUT", "true" ] do
        if isNull (Environment.GetEnvironmentVariable name) then info.Environment[name] <- value
    info
