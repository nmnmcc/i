# SPDX-License-Identifier: GPL-3.0-or-later
#
# Installs i for the current user on Windows, or installs another version of it:
#
#     irm https://github.com/nmnmcc/i/releases/latest/download/install.ps1 | iex
#     & ([scriptblock]::Create((irm https://github.com/nmnmcc/i/releases/latest/download/install.ps1))) 0.1.0
#
# Everything goes into the home directory, and nothing needs administrator rights:
#
#     %USERPROFILE%\.i\versions\<version>  each installed version; 'current' is a junction to the one that runs
#     %USERPROFILE%\.i\dotnet              the .NET SDK that i uses: a junction to one of the system, or one of its own
#
# 'versions\current' is added to the PATH of the user. I_HOME takes the place of %USERPROFILE%\.i, and I_RELEASE_URL
# that of https://github.com/nmnmcc/i/releases, as a mirror with the same layout. 'i upgrade' runs this script, so it keeps
# installing the files of older releases.

# The script runs in a scope of its own, so that it leaves nothing in the session of a user who runs it with 'iex', and a
# failure does not end that session.
& {
    param([string]$Version = "")

    Set-StrictMode -Version Latest
    $ErrorActionPreference = "Stop"
    $ProgressPreference = "SilentlyContinue"
    # Windows PowerShell below PowerShell 7, as 'i upgrade' starts it from a terminal of PowerShell 7, would look for the
    # modules of PowerShell 7 first, which it cannot load.
    if ($PSVersionTable.PSEdition -eq "Desktop") { $env:PSModulePath = "$PSHOME\Modules;$env:PSModulePath" }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

    # The directory of the .NET that has an SDK of version 11 that 'dotnet' finds, or nothing. A preview does not count.
    function Get-SdkRoot([string]$Dotnet) {
        & $Dotnet --list-sdks | ForEach-Object { if ($_ -match '^11\.\d+\.\d+ \[(.*)\\sdk\]$') { $Matches[1] } } |
            Select-Object -Last 1
    }

    # Whether the .NET in a directory has what i needs: an SDK of version 11, and the runtimes of .NET and ASP.NET Core.
    function Test-Dotnet([string]$Directory) {
        $dotnet = Join-Path $Directory "dotnet.exe"
        if (-not (Test-Path $dotnet)) { return $false }
        # A 'dotnet' of another architecture cannot even start.
        try {
            if (-not (Get-SdkRoot $dotnet)) { return $false }
            $runtimes = @(& $dotnet --list-runtimes)
        }
        catch { return $false }
        return [bool]($runtimes -match '^Microsoft\.NETCore\.App 11\.\d+\.\d+ ') -and
            [bool]($runtimes -match '^Microsoft\.AspNetCore\.App 11\.\d+\.\d+ ')
    }

    # The directory of a usable .NET of the computer, whose 'dotnet' is on the PATH, or nothing.
    function Find-Dotnet {
        $command = Get-Command dotnet -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if (-not $command) { return }
        try { $found = Get-SdkRoot $command.Source }
        catch { return }
        if ($found -and (Test-Dotnet $found)) { $found }
    }

    # Removes '<home>\dotnet', which is a junction to a .NET of the computer, or the .NET of this installation. Removing a
    # junction with its content would remove the .NET of the computer.
    function Remove-Dotnet([string]$Directory) {
        $item = Get-Item $Directory -Force -ErrorAction SilentlyContinue
        if (-not $item) { return }
        if ($item.LinkType) { [IO.Directory]::Delete($Directory) }
        else { Remove-Item -Recurse -Force $Directory }
    }

    # Installs the .NET SDK for i into '<home>\dotnet' with the installer of Microsoft. It installs into the work
    # directory first, so that an installation that breaks off leaves nothing that looks whole.
    function Install-Dotnet([string]$Directory, [string]$Work, [string]$Architecture, [Net.WebClient]$Client) {
        Write-Host "Installing the .NET 11 SDK into $Directory, with the installer of Microsoft..."
        $script = Join-Path $Work "dotnet-install.ps1"
        $Client.DownloadFile("https://dot.net/v1/dotnet-install.ps1", $script)
        $made = Join-Path $Work "dotnet"
        # As a script block, it runs whatever the execution policy says about files.
        & ([scriptblock]::Create((Get-Content -Raw $script))) -Channel 11.0 -Architecture $Architecture -InstallDir $made -NoPath
        if (-not (Test-Dotnet $made)) { throw "The .NET SDK could not be installed." }
        Remove-Dotnet $Directory
        [IO.Directory]::Move($made, $Directory)
    }

    # Provides the .NET SDK that i uses at '<home>\dotnet', where the command 'i' looks for .NET first.
    function Add-Dotnet([string]$Directory, [string]$Work, [string]$Architecture, [Net.WebClient]$Client) {
        if (Test-Dotnet $Directory) { return }
        $found = Find-Dotnet
        if ($found) {
            Remove-Dotnet $Directory
            New-Item -ItemType Junction -Path $Directory -Target $found | Out-Null
            Write-Host "i uses the .NET SDK in $found."
        }
        else { Install-Dotnet $Directory $Work $Architecture $Client }
    }

    # Builds and runs a project with the i that was downloaded, so that a version that cannot work here is not installed.
    # A project is built by the .NET SDK, which a single file is not. It runs in the directory of the project, so that no
    # 'global.json' of the current directory takes part.
    function Test-I([string]$Work) {
        $check = Join-Path $Work "check"
        if (Test-Path $check) { Remove-Item -Recurse -Force $check }
        New-Item -ItemType Directory -Path (Join-Path $check "src") | Out-Null
        Set-Content -Path (Join-Path $check "i.toml") -Value 'name = "check"' -Encoding ASCII
        Set-Content -Path (Join-Path $check "src\main.i") -Value 'main = () { print("ok") }' -Encoding ASCII
        Push-Location $check
        try {
            # Windows PowerShell takes what a program writes to standard error for an error of its own.
            $ErrorActionPreference = "Continue"
            $said = @(& (Join-Path $Work "i\i.exe") run . 2>&1 | ForEach-Object { "$_" })
            if ($LASTEXITCODE -eq 0 -and $said.Count -gt 0 -and $said[$said.Count - 1] -eq "ok") { return $true }
            $said | ForEach-Object { Write-Host $_ }
            return $false
        }
        finally { Pop-Location }
    }

    # Adds a directory to the PATH of the user, and of this session. The value in the registry is written as it is, so
    # that variables in it such as %USERPROFILE% stay variables.
    function Add-Path([string]$Directory) {
        $key = Get-Item "HKCU:\Environment"
        $path = [string]$key.GetValue("Path", "", [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if (($path -split ";") -notcontains $Directory) {
            $kind = if ($key.GetValueNames() -contains "Path") { $key.GetValueKind("Path") } else { "ExpandString" }
            $entries = @($Directory) + @($path -split ";" | Where-Object { $_ })
            Set-ItemProperty "HKCU:\Environment" -Name Path -Value ($entries -join ";") -Type $kind
            # Setting any variable of the user this way tells running programs that the environment has changed.
            [Environment]::SetEnvironmentVariable("I_INSTALLED", $null, "User")
            Write-Host "Added $Directory to your PATH. Open a new terminal to use 'i'."
        }
        else {
            Write-Host "Run 'i --help' to start."
        }
        if (($env:Path -split ";") -notcontains $Directory) { $env:Path = "$Directory;$env:Path" }
    }

    $releases = if ($env:I_RELEASE_URL) { $env:I_RELEASE_URL } else { "https://github.com/nmnmcc/i/releases" }
    $root = if ($env:I_HOME) { $env:I_HOME } else { Join-Path $env:USERPROFILE ".i" }
    if (-not [IO.Path]::IsPathRooted($root)) { throw "I_HOME must be an absolute path, and '$root' is not one." }
    $client = New-Object Net.WebClient

    # A 32-bit PowerShell on 64-bit Windows names the architecture of Windows in PROCESSOR_ARCHITEW6432.
    $architecture = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    $processor = switch ($architecture) {
        "AMD64" { "x64" }
        "ARM64" { "arm64" }
        default { throw "There is no build for the architecture $architecture." }
    }
    $build = "win-$processor"

    $versions = Join-Path $root "versions"
    New-Item -ItemType Directory -Force -Path $versions | Out-Null
    $work = Join-Path $root ("install." + [IO.Path]::GetRandomFileName())
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        if (-not $Version) { $Version = $client.DownloadString("$releases/latest/download/VERSION").Trim() }
        if ($Version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$') { throw "'$Version' is not a version, such as 0.2.0." }

        $archive = "i-$build.zip"
        Write-Host "Downloading i $Version for $build..."
        try { $client.DownloadFile("$releases/download/v$Version/SHA256SUMS", (Join-Path $work "SHA256SUMS")) }
        catch { throw "There is no release v$Version. $_" }
        # A '*' before a name stands for a checksum of the bytes of a file, which all of these are.
        $expected = Get-Content (Join-Path $work "SHA256SUMS") | ForEach-Object {
            $hash, $name = $_ -split "\s+\*?", 2
            if ($name -eq $archive) { $hash }
        }
        if (-not $expected) { throw "The release v$Version has no build for $build." }
        $downloaded = Join-Path $work $archive
        $client.DownloadFile("$releases/download/v$Version/$archive", $downloaded)
        if ((Get-FileHash -Algorithm SHA256 -Path $downloaded).Hash -ne $expected) { throw "The checksum of $archive does not match." }
        Expand-Archive -Path $downloaded -DestinationPath $work

        $dotnet = Join-Path $root "dotnet"
        Add-Dotnet $dotnet $work $processor $client
        if (-not (Test-I $work)) {
            # The .NET of the computer can lack something that i needs.
            if (-not (Get-Item $dotnet -Force).LinkType) { throw "i cannot build and run a program here. See the message above." }
            Write-Host "i cannot run with the .NET of the computer, so the installer installs a .NET for i."
            Install-Dotnet $dotnet $work $processor $client
            if (-not (Test-I $work)) { throw "i cannot build and run a program here. See the message above." }
        }

        $target = Join-Path $versions $Version
        $replaced = Join-Path $work "replaced"
        if (Test-Path $target) {
            try { [IO.Directory]::Move($target, $replaced) }
            catch { throw "i $Version is running. Close it, and run the installer again." }
        }
        try { [IO.Directory]::Move((Join-Path $work "i"), $target) }
        catch {
            if (Test-Path $replaced) { [IO.Directory]::Move($replaced, $target) }
            throw
        }
        $current = Join-Path $versions "current"
        $previous = ""
        if (Test-Path $current) {
            $previous = Split-Path -Leaf ([string](Get-Item $current -Force).Target)
            # Removes the junction, and not what it points to.
            [IO.Directory]::Delete($current)
        }
        New-Item -ItemType Junction -Path $current -Target $target | Out-Null

        # The version before stays, because programs such as 'i lsp' can still run from it. A version that is in use
        # cannot be moved, and stays as well.
        Get-ChildItem $versions -Directory |
            Where-Object { $_.Name -match '^\d' -and $_.Name -ne $Version -and $_.Name -ne $previous } |
            ForEach-Object { try { [IO.Directory]::Move($_.FullName, (Join-Path $work $_.Name)) } catch { } }

        Write-Host "i $Version is installed."
        Add-Path $current
    }
    finally {
        Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
    }
} @args
