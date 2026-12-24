// SPDX-License-Identifier: GPL-3.0-or-later

/// Writes the values of generated MSBuild projects and of the MSBuild command line.
module I.Cli.MSBuild

open System.Security
open System.Text.RegularExpressions

/// A value that MSBuild reads as it is: the characters that mean something to it are written as their codes.
let escape (text: string) : string =
    Regex.Replace(text, "[%$@';,?*()]", fun m -> $"%%%02X{int m.Value[0]}")

/// The value in the XML of a project.
let literal (text: string) : string = SecurityElement.Escape(escape text)
