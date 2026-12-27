# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installs i from a mirror of 'tools/mirror.sh' as a user does, on Windows, and uses it: runs an example, adds a NuGet
# package, and upgrades to the made-up next release and back. It installs into the home directory, so run it on a machine
# that is thrown away.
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
