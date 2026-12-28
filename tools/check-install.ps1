# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installs i from a mirror of 'tools/mirror.sh' as a user does, on Windows, and uses it: runs an example, adds a NuGet
# package, and upgrades to the made-up next release and back. It checks first that without the .NET SDK the installer
# stops. It installs into the home directory, so run it on a machine that is thrown away.
#
#     tools\check-install.ps1 -Mirror <mirror> -Repository <repository>

param([Parameter(Mandatory)][string]$Mirror, [Parameter(Mandatory)][string]$Repository)

$ErrorActionPreference = "Stop"
# i writes UTF-8.
[Console]::OutputEncoding = [Text.Encoding]::UTF8

function Assert([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw "Failed: $Message" }
}

function Get-Installed { (Get-Content (Join-Path $env:USERPROFILE ".i\versions\current\VERSION")).Trim() }

# The mirror can still be starting.
for ($attempt = 1; ; $attempt++) {
    try { $version = (New-Object Net.WebClient).DownloadString("$Mirror/latest/download/VERSION").Trim(); break }
    catch { if ($attempt -eq 30) { throw }; Start-Sleep -Seconds 1 }
}
$env:I_RELEASE_URL = $Mirror

# Without the .NET SDK, the installer installs nothing, and says where to get it. For this run, the variables that lead
# to the .NET of this machine lead nowhere.
$saved = $env:Path, $env:DOTNET_ROOT, $env:ProgramW6432, $env:ProgramFiles, $env:LOCALAPPDATA
$nowhere = Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())
$env:Path = "$env:SystemRoot\System32"
$env:DOTNET_ROOT = $null
$env:ProgramW6432 = $env:ProgramFiles = $env:LOCALAPPDATA = $nowhere
$said = ""
try { Invoke-RestMethod "$Mirror/latest/download/install.ps1" | Invoke-Expression }
catch { $said = $_.Exception.Message }
finally { $env:Path, $env:DOTNET_ROOT, $env:ProgramW6432, $env:ProgramFiles, $env:LOCALAPPDATA = $saved }
Assert ($said.Contains("https://dotnet.microsoft.com/download/dotnet/11.0")) "without an SDK: $said"
Assert (-not (Test-Path (Join-Path $env:USERPROFILE ".i"))) "nothing is installed without an SDK"

Invoke-RestMethod "$Mirror/latest/download/install.ps1" | Invoke-Expression
Assert ((i --version).StartsWith($version)) "i --version"

$work = Join-Path ([IO.Path]::GetTempPath()) ([IO.Path]::GetRandomFileName())
New-Item -ItemType Directory -Path "$work\app\src" | Out-Null
Copy-Item -Recurse "$Repository\examples\tour" "$work\tour"
$said = (i run "$work\tour") -join "`n"
$expected = (Get-Content -Raw -Encoding UTF8 "$Repository\examples\tour\expected.out") -replace "`r`n", "`n"
Assert ($said.TrimEnd() -eq $expected.TrimEnd()) "the tour"

Set-Content -Path "$work\app\i.toml" -Value 'name = "app"' -Encoding ASCII
Set-Content -Path "$work\app\src\main.i" -Value 'main = () { print("ok") }' -Encoding ASCII
Push-Location "$work\app"
i add Newtonsoft.Json
Assert ($LASTEXITCODE -eq 0) "i add"
Assert ((i run .) -eq "ok") "i run"

$env:I_RELEASE_URL = "$Mirror/next"
i upgrade
Assert ($LASTEXITCODE -eq 0 -and (Get-Installed) -eq "99.0.0") "i upgrade"
# From PowerShell 7, whose modules Windows PowerShell, which runs the installer, cannot load.
pwsh -NoProfile -Command "i upgrade $version; exit `$LASTEXITCODE"
Assert ($LASTEXITCODE -eq 0 -and (Get-Installed) -eq $version) "i upgrade $version from PowerShell 7"
Assert ((i run .) -eq "ok") "i run after the upgrades"
Pop-Location
