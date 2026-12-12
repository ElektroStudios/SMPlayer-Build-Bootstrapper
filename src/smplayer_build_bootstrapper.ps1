<#PSScriptInfo
.VERSION 1.2
#>

# Copyright 2026 ElektroStudios

# SPDX-License-Identifier: MIT

#Requires -Version 5.1

<#
.SYNOPSIS
    Bootstraps and builds SMPlayer for 64-bit Windows.
.DESCRIPTION
    Clones the official master branch when run outside an existing SMPlayer checkout.
    Reuses compatible tools and installs missing Git, WinGet, Python, uv, aqtinstall,
    Qt 5 and MinGW as declared by the Windows x64 workflow. Builds outside the source tree and deploys
    the frontend to a new timestamped directory. Playback engines are separate.
.PARAMETER RepoDir
    Existing SMPlayer checkout to build. No source update is performed in this mode.
.PARAMETER DistDir
    Parent of timestamped build directories. Defaults to smplayer-build beside the source.
.PARAMETER BaseDir
    Toolchain cache. Defaults to smplayer-toolchain beside the source.
.PARAMETER Portable
    Legacy Boolean selector. True selects Portable and false selects Standard.
    Do not combine with -Target.
.PARAMETER Target
    Portable, Standard or Both. Omit both selectors to display the menu.
    Both builds separate distributions under a single timestamped directory.
.PARAMETER UpdateSource
    Fast-forward a clean, official standalone clone on master. Never resets local changes.
.PARAMETER NoThemes
    Skip external icon themes and skins, including their Git downloads.
.PARAMETER NoInstall
    Do not install missing tools. Source cloning and updating are still allowed.
.PARAMETER AssumeYes
    Skip confirmation. Requires an explicit -Target or -Portable value.
.PARAMETER NoPause
    Skip the final console pause.
.PARAMETER Jobs
    Number of parallel make jobs (defaults to the logical processor count).
.PARAMETER IncludeLegacyOpenSsl
    Attempt to retrieve legacy OpenSSL 1.1 from Qt mirrors if no cached pair is present.
    This is opt-in because OpenSSL 1.1 is end-of-life; failure is reported as a warning.
.PARAMETER OpenSslDir
    Optional directory containing a matched pair of legacy OpenSSL 1.1 x64 DLLs.
.PARAMETER MpvDir
    Optional directory containing an existing mpv.exe distribution to copy into the output.
.NOTES
    Windows PowerShell 5.1, x64 Windows 10/11 with working AppX/WinGet support when needed.
    Source and toolchain paths may contain spaces. Use printable ASCII. Internet access
    and permissions to install missing prerequisites are required on a clean system.
    The script is not an installer builder and does not compile mpv or MPlayer.
#>
[CmdletBinding()]
param(
    [string] $RepoDir = '',
    [string] $DistDir = '',
    [string] $BaseDir = '',
    [bool] $Portable,
    [switch] $UpdateSource,
    [switch] $NoInstall,
    [switch] $AssumeYes,
    [switch] $NoPause,
    [ValidateRange(1,1024)] [int] $Jobs = [Environment]::ProcessorCount,
    [switch] $IncludeLegacyOpenSsl,
    [string] $OpenSslDir = '',
    [string] $MpvDir = '',
    [ValidateSet('Portable','Standard','Both')] [string] $Target,
    [switch] $NoThemes
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$originalPath = $env:Path
$originalTls = [Net.ServicePointManager]::SecurityProtocol
$qtEnvironment = @{}
foreach ($name in @('QTDIR','QT_PLUGIN_PATH','QT_QPA_PLATFORM_PLUGIN_PATH','QML_IMPORT_PATH','QML2_IMPORT_PATH','QMAKESPEC','QMAKEFEATURES','MAKEFLAGS')) {
    $qtEnvironment[$name] = [Environment]::GetEnvironmentVariable($name,'Process')
}
$sourceUrl = 'https://github.com/smplayer-dev/smplayer.git'
$aqtVersion = '3.3.0'
$workDir = ''
$cloneStage = ''
$cacheLock = $null
$exitCode = 1
$cancelled = $false
$script:aqtPython = ''

# Read a complete line so users can edit the choice before pressing Enter.
function Assert-WindowsFilePath([string] $FilePath, [switch] $Directory) {
    # Count UTF-16 code units before legacy APIs try to normalize the path.
    $parentLength = [Math]::Max($FilePath.LastIndexOf('/'),$FilePath.LastIndexOf('\'))
    if ($Directory) { $parentLength = $FilePath.TrimEnd([char[]]'\/').Length }
    if ($FilePath.Length -ge 260 -or $parentLength -ge 248) {
        throw "Windows path too long for legacy tools ($($FilePath.Length) characters, directory $parentLength). Use a shorter workspace. Path: $FilePath"
    }
}

function New-StagingPath([string] $Parent, [string] $Prefix) {
    # Keep the entire GUID while reducing its filename representation to 22 characters.
    $token = [Convert]::ToBase64String([guid]::NewGuid().ToByteArray()).TrimEnd('=').Replace('+','-').Replace('/','_')
    $candidate = [IO.Path]::Combine($Parent,($Prefix + $token))
    Assert-WindowsFilePath $candidate -Directory
    if (Test-Path -LiteralPath $candidate) { throw "Staging path already exists: $candidate" }
    return $candidate
}

function Read-MenuChoice([string] $Prompt, [string[]] $Allowed) {
    while ($true) {
        $line = Read-Host $Prompt
        if ($null -eq $line) { throw 'Input ended before a choice was submitted.' }
        $choice = $line.Trim()
        Write-Host ''
        if ($choice -in $Allowed) {
            $script:MenuGapWritten = $true
            return $choice
        }
        Write-Host ("Enter one of the following options: {0}." -f ($Allowed -join ', ')) -ForegroundColor Yellow
    }
}

function Step([string] $Message) {
    # The prompt already printed the separator before the next stage.
    if (-not (Get-Variable -Name MenuGapWritten -Scope Script -ValueOnly -ErrorAction Ignore)) { Write-Host '' }
    $script:MenuGapWritten = $false
    Write-Host "=== $Message ===" -ForegroundColor Cyan
}

# Native stdout is displayed rather than leaked into a function's return value.
function Run([string] $Exe, [string[]] $Arguments) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $Exe @Arguments | Out-Host
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($code -ne 0) { throw "Command failed ($code): $Exe $($Arguments -join ' ')" }
}
function Capture([string] $Exe, [string[]] $Arguments) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $Exe @Arguments 2>$null)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($code -ne 0) { throw "Command failed ($code): $Exe $($Arguments -join ' ')" }
    return ($output -join "`n").Trim()
}
function Find-Exe([string] $Name) {
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $cmd) { return $cmd.Source }
    return ''
}
function Refresh-Path {
    $parts = @($env:Path, [Environment]::GetEnvironmentVariable('Path','Machine'), [Environment]::GetEnvironmentVariable('Path','User'))
    $env:Path = (($parts -join ';') -split ';' | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) } | Select-Object -Unique) -join ';'
}
function Find-WorkingWinGet {
    $candidates = @(Get-Command 'winget.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    $candidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe')
    foreach ($exe in ($candidates | Where-Object { $_ } | Select-Object -Unique)) {
        try {
            if ((Capture $exe @('--version')) -match '(?m)^v?\d+\.\d+') { return $exe }
        } catch { Write-Verbose $_.Exception.Message }
    }
    return ''
}
function Register-AppInstaller {
    $cmd = Get-Command Add-AppxPackage -ErrorAction SilentlyContinue
    if ($null -ne $cmd -and $cmd.Parameters.ContainsKey('RegisterByFamilyName')) {
        try {
            Add-AppxPackage -RegisterByFamilyName -MainPackage 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe' -ErrorAction Stop | Out-Null
        } catch { Write-Verbose $_.Exception.Message }
    }
}
function Ensure-WinGet {
    $ProgressPreference = 'SilentlyContinue'
    Refresh-Path
    $exe = Find-WorkingWinGet
    if ($exe) { return $exe }
    if ($NoInstall) { throw 'WinGet is unavailable; installation is disabled by -NoInstall.' }
    if ([Environment]::OSVersion.Version.Build -lt 17763) { throw 'WinGet requires a supported Windows release (Windows 10 1809 or later).' }
    Step 'Checking App Installer registration'
    Register-AppInstaller
    Refresh-Path
    $exe = Find-WorkingWinGet
    if ($exe) { return $exe }
    Step 'Bootstrapping WinGet using Microsoft.WinGet.Client'
    $module = Get-Module -ListAvailable -Name Microsoft.WinGet.Client | Sort-Object Version -Descending | Select-Object -First 1
    if ($null -eq $module) {
        $gallery = Get-PSRepository -Name PSGallery -ErrorAction Stop
        if ($gallery.SourceLocation.TrimEnd('/') -notin @('https://www.powershellgallery.com/api/v2','https://powershellgallery.com/api/v2')) {
            throw 'PSGallery does not point to the official PowerShell Gallery.'
        }
        $provider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]'2.8.5.201' } | Select-Object -First 1
        if ($null -eq $provider) {
            Write-Host 'Installing the NuGet package provider for the current user...'
            Install-PackageProvider -Name NuGet -MinimumVersion '2.8.5.201' -Scope CurrentUser -Force | Out-Null
        }
        Write-Host 'Downloading Microsoft.WinGet.Client from the PowerShell Gallery...'
        Install-Module -Name Microsoft.WinGet.Client -Repository PSGallery -Scope CurrentUser -Force -Confirm:$false
        $module = Get-Module -ListAvailable -Name Microsoft.WinGet.Client | Sort-Object Version -Descending | Select-Object -First 1
    }
    if ($null -eq $module) { throw 'Microsoft.WinGet.Client could not be located.' }
    Import-Module $module.Path -ErrorAction Stop
    $repair = Get-Command 'Microsoft.WinGet.Client\Repair-WinGetPackageManager' -ErrorAction Stop
    if (-not $repair.Parameters.ContainsKey('Latest')) { throw 'Microsoft.WinGet.Client does not support -Latest; update the module and retry.' }
    Write-Host 'Restoring WinGet with Microsoft.WinGet.Client...'
    & $repair -Latest -ErrorAction Stop | Out-Host
    Refresh-Path
    $exe = Find-WorkingWinGet
    if (-not $exe) { Register-AppInstaller; Refresh-Path; $exe = Find-WorkingWinGet }
    if (-not $exe) { throw 'WinGet is still unavailable. Check App Installer, AppX deployment, network and Windows policies.' }
    return $exe
}
function Install-WinGetPackage([string] $Id) {
    if ($NoInstall) { throw "Missing prerequisite: $Id. Installation disabled by -NoInstall." }
    $exe = Ensure-WinGet
    Step "Installing $Id"
    $arguments = @('install','--id',$Id,'--exact','--source','winget','--architecture','x64','--silent','--disable-interactivity','--accept-package-agreements','--accept-source-agreements','--no-upgrade')
    $process = Start-Process -FilePath $exe -ArgumentList $arguments -NoNewWindow -Wait -PassThru
    if ($process.ExitCode -notin @(0,-1978335135)) { throw "WinGet failed for $Id ($($process.ExitCode))." }
    Refresh-Path
}
function Find-Git {
    foreach ($candidate in @((Find-Exe 'git.exe'), (Join-Path $env:ProgramFiles 'Git\cmd\git.exe'), (Join-Path $env:LOCALAPPDATA 'Programs\Git\cmd\git.exe'))) {
        if ($candidate) {
            try { if ((Capture $candidate @('--version')) -match '^git version ') { return $candidate } }
            catch { Write-Verbose $_.Exception.Message }
        }
    }
    return ''
}
function Ensure-Git {
    Refresh-Path
    $exe = Find-Git
    if (-not $exe) { Install-WinGetPackage 'Git.Git'; $exe = Find-Git }
    if (-not $exe) { throw 'Git was not found or cannot run after provisioning.' }
    return $exe
}
function Test-Python([string] $Exe) {
    if (-not $Exe -or $Exe -match '\\Microsoft\\WindowsApps\\') { return $false }
    try {
        return ((Capture $Exe @('-c',"import sys,struct; print('OK' if (3,9)<=sys.version_info[:2]<=(3,13) and struct.calcsize('P')==8 else 'NO')")) -ceq 'OK')
    } catch { Write-Verbose $_.Exception.Message; return $false }
}
function Find-Python {
    $candidates = @((Find-Exe 'python.exe'), (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'), (Join-Path $env:ProgramFiles 'Python312\python.exe'))
    $launcher = Find-Exe 'py.exe'
    if ($launcher -and $launcher -notmatch '\\Microsoft\\WindowsApps\\') {
        foreach ($version in @('-3.12','-3.13','-3.11','-3.10','-3.9')) {
            try { $candidates += (Capture $launcher @($version,'-c','import sys; print(sys.executable)')) } catch { Write-Verbose $_.Exception.Message }
        }
    }
    foreach ($root in @('HKCU:\Software\Python\PythonCore','HKLM:\Software\Python\PythonCore')) {
        foreach ($version in @('3.12','3.13','3.11','3.10','3.9')) {
            $key = Get-Item -LiteralPath "$root\$version\InstallPath" -ErrorAction SilentlyContinue
            if ($null -ne $key) {
                $path = $key.GetValue('ExecutablePath')
                if (-not $path -and $key.GetValue('')) { $path = Join-Path ($key.GetValue('')) 'python.exe' }
                if ($path) { $candidates += $path }
            }
        }
    }
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if (Test-Python $candidate) { return $candidate }
    }
    return ''
}
function Ensure-Python {
    Refresh-Path
    $exe = Find-Python
    if (-not $exe) { Install-WinGetPackage 'Python.Python.3.12'; $exe = Find-Python }
    if (-not $exe) { throw 'A compatible 64-bit Python 3.9-3.13 interpreter was not found after provisioning.' }
    return $exe
}
function Find-Uv {
    $candidates = @(Get-Command 'uv.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    $candidates += @(
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\uv.exe'),
        (Join-Path $env:ProgramFiles 'WinGet\Links\uv.exe'),
        (Join-Path $env:USERPROFILE '.local\bin\uv.exe'),
        (Join-Path $env:USERPROFILE '.cargo\bin\uv.exe')
    )
    foreach ($candidate in ($candidates | Where-Object { $_ } | Select-Object -Unique)) {
        try {
            if ((Capture $candidate @('--version')) -match '^uv \d+\.\d+\.\d+') { return $candidate }
        } catch { Write-Verbose $_.Exception.Message }
    }
    return ''
}
# Use an isolated PyPI installation only when WinGet cannot extract its archive.
# The fallback venv hosts uv itself, not aqtinstall; uv still provisions aqtinstall.
function Install-TemporaryUv([string] $Python) {
    $uvHome = Join-Path $workDir 'uv'
    Step 'Installing uv from PyPI into an isolated temporary environment'
    Run $Python @('-I','-m','venv',$uvHome)
    $bootstrapPython = Join-Path $uvHome 'Scripts\python.exe'
    $previousConfig = [Environment]::GetEnvironmentVariable('PIP_CONFIG_FILE','Process')
    try {
        [Environment]::SetEnvironmentVariable('PIP_CONFIG_FILE','NUL','Process')
        Run $bootstrapPython @('-I','-m','pip','--isolated','install','--disable-pip-version-check','--no-input','--no-user','--only-binary=:all:','--no-deps','--index-url','https://pypi.org/simple','uv')
    } finally {
        [Environment]::SetEnvironmentVariable('PIP_CONFIG_FILE',$previousConfig,'Process')
    }
    $exe = Join-Path $uvHome 'Scripts\uv.exe'
    if ((Capture $exe @('--version')) -notmatch '^uv \d+\.\d+\.\d+') {
        throw "The temporary PyPI installation did not provide a working uv executable: $exe"
    }
    return $exe
}
function Ensure-Uv([string] $Python) {
    Refresh-Path
    $exe = Find-Uv
    if ($exe) { return $exe }
    if ($NoInstall) { throw 'uv is unavailable; installation is disabled by -NoInstall.' }
    try {
        Install-WinGetPackage 'astral-sh.uv'
    } catch {
        # 0x8A15005C = APPINSTALLER_CLI_ERROR_EXTRACT_ARCHIVE_FAILED.
        # Do not bypass other failures (e.g. hash mismatch or policy blocks).
        if ($_.Exception.Message -ne 'WinGet failed for astral-sh.uv (-1978335140).') { throw }
        Write-Warning $_.Exception.Message
        Write-Warning 'WinGet could not extract the uv archive. Trying the official PyPI wheel instead.'
        Refresh-Path
        $exe = Find-Uv
        if ($exe) { return $exe }
        return (Install-TemporaryUv $Python)
    }
    $exe = Find-Uv
    if (-not $exe) { throw 'uv was not found or cannot run after provisioning.' }
    return $exe
}
function Ensure-Aqt {
    if ($script:aqtPython) { return $script:aqtPython }
    if ($NoInstall) { throw 'A missing toolchain cannot be installed with -NoInstall.' }
    $python = Ensure-Python
    $uv = Ensure-Uv $python
    $venv = Join-Path $workDir 'aqt'
    $exe = Join-Path $venv 'Scripts\python.exe'
    Step "Preparing isolated aqtinstall $aqtVersion environment with uv"

    # Ignore inherited uv settings that could redirect the environment, package
    # index or installation target. Restore them even if provisioning fails.
    $uvEnvironment = @{}
    try {
        foreach ($entry in @(Get-ChildItem Env: | Where-Object { $_.Name -like 'UV_*' })) {
            $uvEnvironment[$entry.Name] = $entry.Value
            [Environment]::SetEnvironmentVariable($entry.Name, $null, 'Process')
        }
        Run $uv @('--no-config','--no-python-downloads','venv','--python',$python,$venv)
        Run $uv @('--no-config','--no-python-downloads','pip','install','--python',$exe,'--index-url','https://pypi.org/simple',"aqtinstall==$aqtVersion")
    } finally {
        foreach ($name in $uvEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $uvEnvironment[$name], 'Process')
        }
    }
    Run $exe @('-m','aqt','version')
    $script:aqtPython = $exe
    return $exe
}
function Get-ArtworkSource([string] $Name, [string] $Revision) {
    $url = "https://github.com/smplayer-dev/$Name.git"
    $cache = Join-Path $BaseDir "$Name-$Revision"
    $root = $cache
    if (-not (Test-Path -LiteralPath $cache)) {
        Step "Fetching $Name at $Revision"
        $root = Join-Path $workDir $Name
        Run $git @('init','--quiet',$root)
        Run $git @('-C',$root,'remote','add','origin',$url)
        Run $git @('-C',$root,'fetch','--depth=1','--no-tags','origin',$Revision)
        Run $git @('-C',$root,'checkout','--quiet','--detach',$Revision)
    }
    if (-not (Test-Path -LiteralPath (Join-Path $root '.git') -PathType Container) -or
        (Capture $git @('-C',$root,'remote','get-url','origin')) -ne $url -or
        (Capture $git @('-C',$root,'rev-parse','HEAD')) -ne $Revision -or
        (Capture $git @('-C',$root,'status','--porcelain','--untracked-files=all','--ignored'))) {
        throw "Unexpected or modified artwork cache: $root. Move it aside to fetch a clean copy."
    }
    Assert-Files $root @('themes/Makefile','README.txt','COPYING_GPL.txt')
    if ($root -ne $cache) { [IO.Directory]::Move($root,$cache) }
    return $cache
}

function Build-Artwork([string] $Source, [string] $Name, [string] $Destination, [string] $Compiler) {
    $icons = $Name -eq 'smplayer-themes'
    $sourceThemes = Join-Path $Source 'themes'
    $resources = @(Get-ChildItem -LiteralPath $sourceThemes -File -Filter '*.qrc' | Sort-Object Name)
    if (-not $resources.Count) { throw "No Qt resources found in $sourceThemes" }
    $notices = Join-Path $Destination "licenses/$Name"
    New-Item -ItemType Directory -Path $notices -Force | Out-Null
    Get-ChildItem -LiteralPath $Source -File | Where-Object { $_.Name -like 'COPYING*.txt' -or $_.Name -eq 'README.txt' } |
        Copy-Item -Destination $notices
    foreach ($resource in $resources) {
        $id = $resource.BaseName
        $from = Join-Path $sourceThemes $id
        $to = Join-Path $Destination "themes/$id"
        New-Item -ItemType Directory -Path $to | Out-Null
        $output = Join-Path $to "$id.rcc"
        Run $Compiler @('-binary',$resource.FullName,'-o',$output)
        if (-not (Test-Path -LiteralPath $output -PathType Leaf) -or (Get-Item -LiteralPath $output).Length -eq 0) {
            throw "Missing or empty Qt resource: $output"
        }
        if ($icons) {
            Get-ChildItem -LiteralPath $from -File | Where-Object { $_.Name -like '*.qss' -or $_.Name -eq 'README.txt' } |
                Copy-Item -Destination $to
        } else {
            Copy-Item -LiteralPath (Join-Path $from 'main.css') -Destination $to
        }
    }
    Write-Host "Compiled $($resources.Count.ToString('N0')) resources from $Name."
}

# Parse only literal inputs of the Windows x64 Qt action. Never run workflow code.
function Read-WindowsKit([string] $Root) {
    $path = Join-Path $Root '.github/workflows/build-windows-64.yml'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing Windows x64 workflow: $path" }
    $lines = [IO.File]::ReadAllLines($path)
    $found = 0
    $indent = -1
    $inputs = @{}
    foreach ($line in $lines) {
        if ($line -match '^\s*(#|$)') { continue }
        if ($line -match '^([ ]*)(?:- +)?uses: +["'']?jurplel/install-qt-action@[^\s"''#]+["'']? *(?:#.*)?$') {
            $found++
            $indent = $Matches[1].Length
            continue
        }
        if ($indent -lt 0) { continue }
        if ($line.Length - $line.TrimStart().Length -lt $indent -or $line -match '^ *- ') { $indent = -1; continue }
        if ($line -match '^ +(version|arch|tools): *(.*)$') {
            $key = $Matches[1]
            $raw = $Matches[2]
            if ($inputs.ContainsKey($key) -or $raw -notmatch '^(["'']?)([a-zA-Z0-9_.,-]+)\1 *(?:#.*)?$') {
                throw "Unsupported or repeated Qt input: $key"
            }
            $inputs[$key] = $Matches[2]
        }
    }
    if ($found -ne 1 -or $inputs.version -notmatch '^5\.\d+\.\d+$' -or
        $inputs.arch -notmatch '^win64_mingw\d{2,3}$' -or
        $inputs.tools -notmatch '^tools_mingw,(qt\.tools\.win64_mingw([1-9][0-9]?)([0-9])([0-9]))$') {
        throw "Expected one literal Qt 5 / MinGW x64 kit in $path. Review the workflow before provisioning."
    }
    $tool = $Matches[1]
    $gcc = "$($Matches[2]).$($Matches[3]).$($Matches[4])"
    $arch = $inputs.arch.Substring(6)
    if ($tool -cne "qt.tools.win64_$arch$($Matches[4])") { throw 'Qt and MinGW kit identifiers disagree.' }
    return [pscustomobject]@{
        Qt=$inputs.version; Arch=$inputs.arch; Tool=$tool; GCC=$gcc
        QtFolder="${arch}_64"; CompilerFolder="${arch}$($Matches[4])_64"
    }
}

function Test-Source([string] $Path) {
    foreach ($relative in @('src\smplayer.pro','src\version.cpp','webserver','src\translations')) {
        if (-not (Test-Path -LiteralPath (Join-Path $Path $relative))) { return $false }
    }
    return $true
}
function Assert-StandaloneSource([string] $Git, [string] $Path) {
    if (-not (Test-Source $Path)) { throw "Incomplete SMPlayer source directory: $Path" }
    $top = Capture $Git @('-C',$Path,'rev-parse','--show-toplevel')
    if ([IO.Path]::GetFullPath($top).TrimEnd('\') -ne $Path.TrimEnd('\')) { throw "Not a Git repository root: $Path" }
    $origin = Capture $Git @('-C',$Path,'remote','get-url','origin')
    if ($origin -notmatch '^https://github\.com/smplayer-dev/smplayer(?:\.git)?/?$') { throw "Unexpected standalone origin: $origin. Use -RepoDir for another checkout." }
    $branch = Capture $Git @('-C',$Path,'symbolic-ref','--short','HEAD')
    if ($branch -cne 'master') { throw "Standalone clone is on '$branch'; use -RepoDir to build that checkout without switching branches." }
}
function Resolve-FullPath([string] $Path) {
    $absolute = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if ($absolute.TrimEnd('\') -eq [IO.Path]::GetPathRoot($absolute).TrimEnd('\')) { throw "A drive or share root cannot be used: $absolute" }
    return $absolute.TrimEnd('\')
}
function Assert-BuildPath([string] $Path) {
    if ($Path -match '[^\x20-\x7E]' -or $Path -match '[#&%()!;]') { throw "Use printable ASCII without shell metacharacters for Qt/MinGW (spaces are allowed): $Path" }
}
function Is-Within([string] $Child, [string] $Parent) {
    $c = $Child.TrimEnd('\') + '\'
    $p = $Parent.TrimEnd('\') + '\'
    return $c.StartsWith($p,[StringComparison]::OrdinalIgnoreCase)
}
function Assert-Files([string] $Root, [string[]] $Files) {
    foreach ($relative in $Files) {
        $path = Join-Path $Root $relative
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "Required file missing: $path" }
    }
}
function Copy-Optional([string] $Source, [string] $Target) {
    if (Test-Path -LiteralPath $Source -PathType Leaf) { Copy-Item -LiteralPath $Source -Destination $Target -Force }
}
# windeployqt can fail to discover the Windows plugin in a relocated Qt 5 kit.
# Only this specific error permits manual deployment; other failures remain fatal.
function Invoke-QtDeployment([string] $Exe, [string] $Target, [string] $Application) {
    $arguments = @('--release','--no-translations','--compiler-runtime','--dir',$Target,$Application)
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $Exe @arguments 2>&1)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    $message = ($output | ForEach-Object { [string] $_ }) -join "`n"
    if ($message) { Write-Host $message }
    if ($code -eq 0) { return $true }
    if ($code -eq 1 -and $message -match '(?im)^\s*Unable to find the platform plugin\.\s*$') {
        Write-Warning 'windeployqt could not discover the platform plugin. Using explicit Qt/MinGW deployment with PE import validation.'
        return $false
    }
    throw "Command failed ($code): $Exe $($arguments -join ' ')"
}

# Follow PE imports iteratively using the exact MinGW objdump executable. Only
# copy dependencies from the selected kits; never search arbitrary PATH entries.
function Complete-ManualDeployment([string] $Target, [string] $QtBin, [string] $MingwBin) {
    $objdump = Join-Path $MingwBin 'objdump.exe'
    Assert-Files $MingwBin @('objdump.exe')
    $systemDir = [Environment]::SystemDirectory
    $pending = New-Object 'System.Collections.Generic.Queue[string]'
    $visited = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in (Get-ChildItem -LiteralPath $Target -Recurse -File | Where-Object { $_.Extension -in @('.exe','.dll') } | Sort-Object FullName)) {
        $pending.Enqueue($file.FullName)
    }
    while ($pending.Count -gt 0) {
        $file = $pending.Dequeue()
        if (-not $visited.Add($file)) { continue }
        $headers = Capture $objdump @('-p',$file)
        if ($headers -notmatch '(?im)\bfile format pei-x86-64\s*$') { throw "Not an x64 PE binary: $file" }
        foreach ($match in [regex]::Matches($headers,'(?im)^\s*DLL Name:\s*([^\r\n]+)')) {
            $dll = $match.Groups[1].Value.Trim()
            if ($dll -notmatch '^[A-Za-z0-9_.+-]+\.dll$') { throw "Unexpected PE import name in ${file}: $dll" }
            $destination = Join-Path $Target $dll
            if (Test-Path -LiteralPath $destination -PathType Leaf) {
                $pending.Enqueue($destination)
                continue
            }
            if ($dll -match '^(api-ms-win-|ext-ms-win-)') { continue }
            $source = ''
            foreach ($bin in @($QtBin,$MingwBin)) {
                $candidate = Join-Path $bin $dll
                if (Test-Path -LiteralPath $candidate -PathType Leaf) { $source = $candidate; break }
            }
            if ($source) {
                Write-Host "Deploying imported dependency: $dll"
                Copy-Item -LiteralPath $source -Destination $destination
                $pending.Enqueue($destination)
                continue
            }
            if (Test-Path -LiteralPath (Join-Path $systemDir $dll) -PathType Leaf) { continue }
            throw "Unresolved imported dependency '$dll' required by '$file'."
        }
    }
    Write-Host "Validated x64 PE imports for $($visited.Count.ToString('N0')) deployed binaries."
}

# One qmake tree per edition prevents stale Makefiles and objects crossing builds.
function Build-Edition([ValidateSet('Portable','Standard')] [string] $Edition, [string] $PublishStage) {
    $buildDir = Join-Path $workDir $Edition
    New-Item -ItemType Directory -Path $buildDir | Out-Null
    Push-Location -LiteralPath $buildDir
    try {
        Step "Compiling SMPlayer - $Edition"
        Copy-Item -LiteralPath (Join-Path $workDir 'svn_revision.h') -Destination $buildDir
        # Let qmake resolve the revision header directory as a single value.
        $qmakeArgs = @('-spec','win32-g++',(Join-Path $RepoDir 'src\smplayer.pro'),
            'INCLUDEPATH+=$$quote($$OUT_PWD)','CONFIG+=release','CONFIG-=debug','CONFIG-=debug_and_release')
        $makeArgs = @("-j$Jobs")
        if ($qtBin.Contains(' ')) {
            # Qt 5 also invokes these generators while scanning dependencies.
            # PATH starts with the verified kit. Bare tool names are not local
            # Makefile prerequisites, so skip only their timestamp checks.
            foreach ($tool in @('rcc','uic','moc')) {
                $qmakeArgs += "QT_TOOL.$tool.binary=$tool.exe"
                $makeArgs += @('-o',"$tool.exe")
            }
        }
        if ($Edition -eq 'Portable') { $qmakeArgs += 'DEFINES+=PORTABLE_APP' }
        Run $qmake $qmakeArgs
        Run $make $makeArgs
        $compiled = Join-Path $buildDir 'release\smplayer.exe'
        if (-not (Test-Path -LiteralPath $compiled -PathType Leaf)) { $compiled = Join-Path $buildDir 'smplayer.exe' }
        if (-not (Test-Path -LiteralPath $compiled -PathType Leaf)) { throw 'Compiled smplayer.exe was not found.' }
    } finally { Pop-Location }

    Step "Preparing distribution - $Edition"
    Copy-Item -LiteralPath $compiled -Destination (Join-Path $PublishStage 'smplayer.exe')
    Copy-Item -LiteralPath $webExe -Destination $PublishStage
    # Deploy to an ASCII build path: older Qt tools can mishandle Unicode arguments.
    $deploy = Join-Path $buildDir 'deploy'
    New-Item -ItemType Directory -Path $deploy | Out-Null
    Copy-Item -LiteralPath $compiled -Destination (Join-Path $deploy 'smplayer.exe')
    $automaticDeployment = $false
    if ($qtDeploymentPathsValid) {
        $automaticDeployment = Invoke-QtDeployment (Join-Path $qtBin 'windeployqt.exe') $deploy (Join-Path $deploy 'smplayer.exe')
    }
    if ($automaticDeployment) {
        Get-ChildItem -LiteralPath $deploy -Force | Copy-Item -Destination $PublishStage -Recurse -Force
    } else {
        Step 'Deploying Qt and MinGW runtimes explicitly'
    }
    foreach ($dll in @('Qt5Core.dll','Qt5Gui.dll','Qt5Network.dll','Qt5Qml.dll','Qt5Widgets.dll','Qt5Xml.dll','Qt5Svg.dll','Qt5DBus.dll','libEGL.dll','libGLESv2.dll','d3dcompiler_47.dll','opengl32sw.dll')) {
        $destination = Join-Path $PublishStage $dll
        if (-not (Test-Path -LiteralPath $destination)) { Copy-Optional (Join-Path $qtBin $dll) $PublishStage }
    }
    foreach ($dll in @('libgcc_s_seh-1.dll','libstdc++-6.dll','libwinpthread-1.dll')) { Copy-Item -LiteralPath (Join-Path $mingwBin $dll) -Destination $PublishStage -Force }
    $plugins = [ordered]@{
        platforms = @('qwindows.dll')
        styles = @('qwindowsvistastyle.dll')
        iconengines = @('qsvgicon.dll')
        bearer = @('qgenericbearer.dll')
        imageformats = @('qgif.dll','qicns.dll','qico.dll','qjpeg.dll','qsvg.dll','qtga.dll','qtiff.dll','qwbmp.dll','qwebp.dll')
    }
    foreach ($group in $plugins.Keys) {
        foreach ($dll in $plugins[$group]) {
            $from = Join-Path $qtRoot "plugins\$group\$dll"
            if (Test-Path -LiteralPath $from -PathType Leaf) {
                $to = Join-Path $PublishStage $group
                New-Item -ItemType Directory -Path $to -Force | Out-Null
                Copy-Item -LiteralPath $from -Destination $to -Force
            }
        }
    }
    # Resolve runtime paths relative to smplayer.exe, including when the
    # unpatched Qt5Core.dll is copied directly from the relocated kit.
    [IO.File]::WriteAllText((Join-Path $PublishStage 'qt.conf'),"[Paths]`r`nPrefix=.`r`nPlugins=.`r`nTranslations=translations`r`nQml2Imports=qml`r`n",[Text.Encoding]::ASCII)
    if (-not $automaticDeployment) {
        Assert-Files $PublishStage @('Qt5Core.dll','Qt5Gui.dll','Qt5Network.dll','Qt5Qml.dll','Qt5Widgets.dll','Qt5Xml.dll','platforms\qwindows.dll')
        Complete-ManualDeployment $PublishStage $qtBin $mingwBin
    }
    $transDst = Join-Path $PublishStage 'translations'
    New-Item -ItemType Directory -Path $transDst | Out-Null
    Get-ChildItem -LiteralPath $transTemp -Filter '*.qm' -File | Copy-Item -Destination $transDst
    foreach ($dir in @((Join-Path $qtRoot 'translations'),(Join-Path $RepoDir 'qt-translations'))) {
        if (Test-Path -LiteralPath $dir -PathType Container) {
            # SMPlayer loads qt and qtbase. Only qt locale overrides come from the source tree.
            $catalogPattern = if ($dir -eq (Join-Path $qtRoot 'translations')) {
                '^(?:qt|qtbase)_[a-z]{2}(?:_[A-Z]{2})?\.qm$'
            } else {
                '^qt_[a-z]{2}(?:_[A-Z]{2})?\.qm$'
            }
            Get-ChildItem -LiteralPath $dir -Filter '*.qm' -File |
                Where-Object { $_.Name -match $catalogPattern } |
                Copy-Item -Destination $transDst -Force
        }
    }
    if ($artwork.Count) {
        Get-ChildItem -LiteralPath $artworkStage -Directory | Copy-Item -Destination $PublishStage -Recurse
    }
    $shortcutFiles = @()
    foreach ($dir in @((Join-Path $RepoDir 'src\shortcuts'),(Join-Path $RepoDir 'shortcuts'))) {
        if (Test-Path -LiteralPath $dir -PathType Container) { $shortcutFiles += @(Get-ChildItem -LiteralPath $dir -Filter '*.keys' -File) }
    }
    if ($shortcutFiles.Count -gt 0) {
        $copyDir = Join-Path $PublishStage 'shortcuts'
        New-Item -ItemType Directory -Path $copyDir -Force | Out-Null
        $shortcutFiles | Copy-Item -Destination $copyDir -Force
    } else { Write-Warning 'No default shortcut presets were found.' }
    # Preserve source notices alongside the build; redistribution requires more than notices alone.
    foreach ($notice in (Get-ChildItem -LiteralPath $RepoDir -Filter 'Copying*.txt' -File)) { Copy-Item -LiteralPath $notice.FullName -Destination $PublishStage }
    if ($OpenSslDir) {
        foreach ($dll in @('libcrypto-1_1-x64.dll','libssl-1_1-x64.dll')) { Copy-Item -LiteralPath (Join-Path $OpenSslDir $dll) -Destination $PublishStage }
        Write-Warning 'Legacy OpenSSL 1.1 is end-of-life; use only where necessary and do not assume secure HTTPS.'
    } else { Write-Warning 'Legacy OpenSSL 1.1 DLLs are not bundled; Qt HTTPS-dependent features may be unavailable.' }
    if ($MpvDir) {
        $copyDir = Join-Path $PublishStage 'mpv'
        New-Item -ItemType Directory -Path $copyDir | Out-Null
        Get-ChildItem -LiteralPath $MpvDir -Force | Copy-Item -Destination $copyDir -Recurse -Force
        Assert-Files $copyDir @('mpv.exe')
    } else { Write-Warning 'No playback engine bundled. Configure an existing mpv/MPlayer executable or supply -MpvDir.' }
    Assert-Files $PublishStage @('smplayer.exe','simple_web_server.exe','qt.conf','Qt5Core.dll','Qt5Gui.dll','Qt5Network.dll','Qt5Qml.dll','Qt5Widgets.dll','Qt5Xml.dll','platforms\qwindows.dll','libgcc_s_seh-1.dll','libstdc++-6.dll','libwinpthread-1.dll')
    if ((Get-Item -LiteralPath (Join-Path $PublishStage 'smplayer.exe')).Length -eq 0) { throw "Empty executable for $Edition." }
    $hash = (Get-FileHash -LiteralPath (Join-Path $PublishStage 'smplayer.exe') -Algorithm SHA256).Hash
    $manifest = @("Source: $RepoDir","Git commit: $commit","Revision: $revision","Edition: $Edition","Qt: $qtVersion","MinGW: $gccVersion x64","smplayer.exe SHA-256: $hash")
    foreach ($package in $artwork.Keys) { $manifest += "${package}: $($artwork[$package])" }
    [IO.File]::WriteAllLines((Join-Path $PublishStage 'build-info.txt'),[string[]]$manifest,[Text.Encoding]::UTF8)
    return $hash
}

# One same-volume rename publishes the full selection only after every edition succeeds.
function Publish-Editions([ValidateSet('Portable','Standard','Both')] [string] $Selection) {
    $editions = if ($Selection -eq 'Both') { @('Portable','Standard') } else { @($Selection) }
    $hashes = [ordered]@{}
    New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
    $stageRoot = New-StagingPath $DistDir '.staging-'
    New-Item -ItemType Directory -Path $stageRoot | Out-Null
    try {
        foreach ($item in $editions) {
            $destination = $stageRoot
            if ($Selection -eq 'Both') {
                $destination = Join-Path $stageRoot $item
                New-Item -ItemType Directory -Path $destination | Out-Null
            }
            $hashes[$item] = Build-Edition $item $destination
        }
        if ($null -ne $sourceStatus) {
            $statusAfter = Capture $git @('-C',$RepoDir,'status','--porcelain','--untracked-files=all')
            if ($statusAfter -cne $sourceStatus) { Write-Warning 'Git working-tree status changed during the build. Inspect git status; no changes have been discarded.' }
        }
        $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss-fff'
        $outDir = Join-Path $DistDir $stamp
        if (Test-Path -LiteralPath $outDir) { $outDir = Join-Path $DistDir ($stamp + '-' + [guid]::NewGuid().ToString('N').Substring(0,8)) }
        [IO.Directory]::Move($stageRoot,$outDir)
        $stageRoot = ''
        Step 'Build succeeded'
        foreach ($item in $editions) {
            $published = if ($Selection -eq 'Both') { Join-Path $outDir $item } else { $outDir }
            Write-Host "$item output: $published" -ForegroundColor Green
            Write-Host "SHA-256: $($hashes[$item])"
        }
    } finally {
        if ($stageRoot -and (Test-Path -LiteralPath $stageRoot)) {
            try { Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction Stop }
            catch { Write-Warning "Could not remove staging directory '$stageRoot': $($_.Exception.Message)" }
        }
    }
}

function Read-BuildTarget {
    Write-Host "`nSelect build target:`n" -ForegroundColor Cyan
    Write-Host "  [1] Portable`n  [2] Standard`n  [3] Both`n`n  [0] Exit`n"
    $choice = Read-MenuChoice 'Select an option [0-3]' ([string[]](0..3))
    return @('','Portable','Standard','Both')[[int]$choice]
}

function Resolve-BuildTarget($Options, [bool] $Redirected) {
    if ($Options.ContainsKey('Target') -and $Options.ContainsKey('Portable')) {
        throw 'Specify either -Target or -Portable, not both.'
    }
    if ($Options.ContainsKey('Target')) {
        switch ($Options['Target']) {
            'Portable' { return 'Portable' }
            'Standard' { return 'Standard' }
            'Both' { return 'Both' }
            default { throw 'Invalid build target.' }
        }
    }
    # An omitted Boolean and an explicitly bound false select different paths.
    if ($Options.ContainsKey('Portable')) {
        if ($Options['Portable']) { return 'Portable' }
        return 'Standard'
    }
    if ($Options['AssumeYes'] -or $Redirected) {
        throw 'An explicit build target is required. Specify -Target Portable, -Target Standard or -Target Both.'
    }
    return Read-BuildTarget
}

function Confirm-Build {
    if ($AssumeYes) { return $true }
    if ([Console]::IsInputRedirected) { throw 'An interactive console is required, or specify -AssumeYes.' }
    return ((Read-MenuChoice 'Continue? [Y/N]' @('Y','N')) -ieq 'Y')
}

try {
    if ($env:OS -ne 'Windows_NT' -or -not [Environment]::Is64BitProcess -or $env:PROCESSOR_ARCHITECTURE -ne 'AMD64') {
        throw 'Run this script in a 64-bit Windows PowerShell console on x64 Windows.'
    }
    $selectedTarget = Resolve-BuildTarget $PSBoundParameters ([Console]::IsInputRedirected)
    if (-not $selectedTarget) { $cancelled = $true; $exitCode = 0; return }
    [Net.ServicePointManager]::SecurityProtocol = $originalTls -bor [Net.SecurityProtocolType]::Tls12
    $bootstrapRoot = $PSScriptRoot
    $standalone = -not $RepoDir -and -not (Test-Source $bootstrapRoot)
    if ($standalone -and (Test-Path -LiteralPath (Join-Path $bootstrapRoot 'src\smplayer.pro'))) { throw 'The local SMPlayer source checkout is incomplete.' }
    if (-not $RepoDir) { $RepoDir = if ($standalone) { Join-Path $bootstrapRoot 'smplayer' } else { $bootstrapRoot } }
    $RepoDir = Resolve-FullPath $RepoDir
    $parent = Split-Path -Path $RepoDir -Parent
    if (-not $DistDir) { $DistDir = Join-Path $parent 'smplayer-build' }
    if (-not $BaseDir) { $BaseDir = Join-Path $parent 'smplayer-toolchain' }
    $DistDir = Resolve-FullPath $DistDir
    $BaseDir = Resolve-FullPath $BaseDir
    Assert-BuildPath $RepoDir
    Assert-BuildPath $BaseDir
    if ((Is-Within $BaseDir $RepoDir) -or (Is-Within $DistDir $RepoDir) -or (Is-Within $RepoDir $BaseDir) -or (Is-Within $RepoDir $DistDir) -or (Is-Within $BaseDir $DistDir) -or (Is-Within $DistDir $BaseDir)) {
        throw 'Source, toolchain and output roots must be separate, non-nested directories.'
    }
    if ($UpdateSource -and -not $standalone) { throw '-UpdateSource applies only to the automatic standalone checkout.' }
    if (-not $standalone -and -not (Test-Source $RepoDir)) { throw "Not a complete SMPlayer source checkout: $RepoDir" }
    if ($OpenSslDir) {
        $OpenSslDir = Resolve-FullPath $OpenSslDir
        Assert-Files $OpenSslDir @('libcrypto-1_1-x64.dll','libssl-1_1-x64.dll')
    }
    if ($MpvDir) {
        $MpvDir = Resolve-FullPath $MpvDir
        Assert-Files $MpvDir @('mpv.exe')
        if (Is-Within $DistDir $MpvDir) { throw 'MpvDir cannot contain the output root.' }
    }
    Step 'SMPlayer - Build configuration'
    Write-Host "Source      : $RepoDir"
    Write-Host "Source mode : $(if ($standalone) { 'Standalone' } else { 'Existing checkout' })"
    Write-Host "Toolchain   : $BaseDir (Qt / MinGW from Windows x64 workflow)"
    Write-Host "Output      : $DistDir"
    Write-Host "Target      : $selectedTarget"
    Write-Host "Themes      : $(if ($NoThemes) { 'Skipped' } else { 'Official icon themes and skins (Git cache in toolchain)' })"
    Write-Host "Jobs        : $($Jobs.ToString('N0'))"
    Write-Host "Update      : $UpdateSource"
    Write-Host "Install     : $(-not $NoInstall)"
    Write-Host "Legacy TLS  : $(if ($OpenSslDir) { $OpenSslDir } elseif ($IncludeLegacyOpenSsl) { 'Opt-in download' } else { 'Not bundled' })"
    Write-Host "MPV         : $(if ($MpvDir) { $MpvDir } else { 'Not bundled' })"
    Write-Host 'Missing prerequisites may be installed. Existing source changes are never reset.'
    if (-not (Confirm-Build)) { $cancelled = $true; $exitCode = 0; Write-Host 'Build cancelled.'; return }

    New-Item -ItemType Directory -Path $BaseDir -Force | Out-Null
    $cacheLock = [IO.File]::Open((Join-Path $BaseDir '.bootstrap.lock'),[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    if ($standalone) {
        $git = Ensure-Git
        if (-not (Test-Path -LiteralPath $RepoDir)) {
            Step 'Cloning official SMPlayer master branch'
            $cloneStage = New-StagingPath $parent '.smplayer-clone-'
            Run $git @('clone','--branch','master','--recurse-submodules','--',$sourceUrl,$cloneStage)
            Assert-StandaloneSource $git $cloneStage
            [IO.Directory]::Move($cloneStage,$RepoDir)
            $cloneStage = ''
        } else {
            Assert-StandaloneSource $git $RepoDir
            if ($UpdateSource) {
                if (Capture $git @('-C',$RepoDir,'status','--porcelain','--untracked-files=all')) { throw 'The standalone checkout is not clean. Commit or move local changes before updating.' }
                Step 'Fetching and fast-forwarding official master'
                Run $git @('-C',$RepoDir,'fetch','origin','refs/heads/master:refs/remotes/origin/master')
                Run $git @('-C',$RepoDir,'merge-base','--is-ancestor','HEAD','refs/remotes/origin/master')
                Run $git @('-C',$RepoDir,'merge','--ff-only','refs/remotes/origin/master')
                Run $git @('-C',$RepoDir,'submodule','update','--init','--recursive')
            }
        }
    } else {
        $git = if (Test-Path -LiteralPath (Join-Path $RepoDir '.git')) { Ensure-Git } else { Find-Git }
    }
    if (-not (Test-Source $RepoDir)) { throw 'Source checkout validation failed.' }
    if (-not $NoThemes -and -not $git) { $git = Ensure-Git }
    $sourceStatus = $null
    $revision = '0'
    $commit = 'unknown (source archive)'
    if (Test-Path -LiteralPath (Join-Path $RepoDir '.git')) {
        $revision = Capture $git @('-C',$RepoDir,'rev-list','--count','HEAD')
        if ($revision -notmatch '^\d+$') { throw 'Git returned an invalid commit count.' }
        $commit = Capture $git @('-C',$RepoDir,'rev-parse','HEAD')
        $sourceStatus = Capture $git @('-C',$RepoDir,'status','--porcelain','--untracked-files=all')
        if ((Capture $git @('-C',$RepoDir,'rev-parse','--is-shallow-repository')) -eq 'true') { Write-Warning 'Shallow checkout: the generated revision is based on available history only.' }
    } else { Write-Warning 'Source archive: generated revision is 0.' }
    $kit = Read-WindowsKit $RepoDir
    $qtVersion = $kit.Qt
    $gccVersion = $kit.GCC
    Write-Host "Required kit: Qt $qtVersion ($($kit.Arch)), MinGW $gccVersion x64"
    # Keep the original cache name for the previously supported MinGW ABI.
    $qtCacheName = if ($kit.Arch -eq 'win64_mingw81') { "Qt-$qtVersion" } else { "Qt-$qtVersion-$($kit.Arch)" }
    $qtRoot = Join-Path $BaseDir $qtCacheName
    $mingwRoot = Join-Path $BaseDir "MinGW-$gccVersion"
    $qtBin = Join-Path $qtRoot 'bin'
    $mingwBin = Join-Path $mingwRoot 'bin'
    $workDir = New-StagingPath $BaseDir '_build_'
    New-Item -ItemType Directory -Path $workDir | Out-Null
    $qtRequired = @('bin\qmake.exe','bin\rcc.exe','bin\uic.exe','bin\moc.exe','bin\lrelease.exe','bin\windeployqt.exe','bin\Qt5Core.dll','bin\Qt5Gui.dll','bin\Qt5Network.dll','bin\Qt5Qml.dll','bin\Qt5Widgets.dll','bin\Qt5Xml.dll','plugins\platforms\qwindows.dll')
    $mingwRequired = @('bin\mingw32-make.exe','bin\gcc.exe','bin\g++.exe','bin\windres.exe','bin\libgcc_s_seh-1.dll','bin\libstdc++-6.dll','bin\libwinpthread-1.dll')
    $needQt = -not (Test-Path -LiteralPath $qtRoot)
    $needMingw = -not (Test-Path -LiteralPath $mingwRoot)
    if (-not $needQt) { Assert-Files $qtRoot $qtRequired }
    if (-not $needMingw) { Assert-Files $mingwRoot $mingwRequired }
    Push-Location -LiteralPath $workDir
    try {
        if ($needQt -or $needMingw) {
            $stage = Join-Path $workDir 'qt'
            if ($needQt) {
                foreach ($leaf in $qtRequired) { Assert-WindowsFilePath "$stage\$qtVersion\$($kit.QtFolder)\$leaf" }
            }
            if ($needMingw) {
                foreach ($leaf in $mingwRequired) { Assert-WindowsFilePath "$stage\Tools\$($kit.CompilerFolder)\$leaf" }
            }
            $python = Ensure-Aqt
            New-Item -ItemType Directory -Path $stage | Out-Null
            if ($needQt) {
                Step "Downloading Qt $qtVersion ($($kit.Arch))"
                Run $python @('-m','aqt','install-qt','-O',$stage,'windows','desktop',$qtVersion,$kit.Arch)
                $stagedQt = Join-Path $stage "$qtVersion/$($kit.QtFolder)"
                Assert-Files $stagedQt $qtRequired
                # The kit is relocated to the original script's descriptive cache directory.
                [IO.File]::WriteAllText((Join-Path $stagedQt 'bin\qt.conf'),"[Paths]`r`nPrefix=..`r`n",[Text.Encoding]::ASCII)
                [IO.Directory]::Move($stagedQt,$qtRoot)
            }
            if ($needMingw) {
                Step "Downloading MinGW $gccVersion x64"
                Run $python @('-m','aqt','install-tool','-O',$stage,'windows','desktop','tools_mingw',$kit.Tool)
                $stagedMingw = Join-Path $stage "Tools/$($kit.CompilerFolder)"
                Assert-Files $stagedMingw $mingwRequired
                [IO.Directory]::Move($stagedMingw,$mingwRoot)
            }
        }
        Assert-Files $qtRoot $qtRequired
        Assert-Files $mingwRoot $mingwRequired
        foreach ($name in $qtEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name,$null,'Process') }
        $env:Path = "$qtBin;$mingwBin;$env:Path"
        $qmake = Join-Path $qtBin 'qmake.exe'
        $gcc = Join-Path $mingwBin 'gcc.exe'
        $make = Join-Path $mingwBin 'mingw32-make.exe'
        if ((Capture $qmake @('-query','QT_VERSION')) -cne $qtVersion) { throw 'Unexpected Qt version in the toolchain cache.' }
        $qtPrefix = Capture $qmake @('-query','QT_INSTALL_PREFIX')
        if ([IO.Path]::GetFullPath($qtPrefix).TrimEnd('\') -ne $qtRoot) { throw "Qt installation prefix does not match the cache directory: $qtPrefix" }
        $qtPluginPath = Capture $qmake @('-query','QT_INSTALL_PLUGINS')
        $qtLibraryPath = Capture $qmake @('-query','QT_INSTALL_BINS')
        $expectedPlugins = Join-Path $qtRoot 'plugins'
        $qtDeploymentPathsValid = ($qtPluginPath -and $qtLibraryPath -and
            ([IO.Path]::GetFullPath($qtPluginPath).TrimEnd('\') -eq $expectedPlugins) -and
            ([IO.Path]::GetFullPath($qtLibraryPath).TrimEnd('\') -eq $qtBin))
        if (-not $qtDeploymentPathsValid) {
            Write-Warning "Unexpected Qt deployment paths reported by qmake: plugins='$qtPluginPath'; binaries='$qtLibraryPath'. Explicit deployment will be used."
        }
        if ((Capture $gcc @('-dumpfullversion','-dumpversion')) -cne $gccVersion -or (Capture $gcc @('-dumpmachine')) -cne 'x86_64-w64-mingw32') { throw 'Unexpected MinGW compiler version or target architecture.' }
        Step 'Generating revision header'
        if (Test-Path -LiteralPath (Join-Path $RepoDir 'src\svn_revision.h')) { Write-Warning 'An existing src\svn_revision.h may take precedence over the generated header. It will not be overwritten.' }
        [IO.File]::WriteAllText((Join-Path $workDir 'svn_revision.h'),"#define SVN_REVISION `"$revision`"`r`n",[Text.Encoding]::ASCII)
        Step 'Compiling simple_web_server.exe'
        $webRoot = Join-Path $RepoDir 'webserver'
        $sources = @(Get-ChildItem -LiteralPath $webRoot -Filter '*.c' -File | Sort-Object Name | ForEach-Object { $_.FullName })
        if ($sources.Count -eq 0) { throw 'No webserver C sources were found.' }
        $webExe = Join-Path $workDir 'simple_web_server.exe'
        Run $gcc (@('-O2',"-I$webRoot") + $sources + @('-o',$webExe,'-lws2_32'))
        Assert-Files $workDir @('simple_web_server.exe')
        $artwork = [ordered]@{}
        $artworkStage = Join-Path $workDir 'artwork'
        if (-not $NoThemes) {
            $artwork['smplayer-themes'] = 'db50b8a875aa051faf4ab35471757fa1ece6e67e'
            $artwork['smplayer-skins'] = 'c3d8454ffa2e97190a6da5c0fb8d62bafaa7de20'
            foreach ($package in $artwork.Keys) {
                $sourceRoot = Get-ArtworkSource $package $artwork[$package]
                Step "Compiling $package"
                Build-Artwork $sourceRoot $package $artworkStage (Join-Path $qtBin 'rcc.exe')
            }
        }
        Step 'Compiling and copying translations'
        $transTemp = Join-Path $workDir 'translations'
        New-Item -ItemType Directory -Path $transTemp | Out-Null
        $tsFiles = @(Get-ChildItem -LiteralPath (Join-Path $RepoDir 'src\translations') -Filter '*.ts' -File | Sort-Object Name)
        if ($tsFiles.Count -eq 0) { throw 'No SMPlayer translation sources were found.' }
        foreach ($ts in $tsFiles) {
            $qm = Join-Path $transTemp ($ts.BaseName + '.qm')
            Run (Join-Path $qtBin 'lrelease.exe') @('-silent',$ts.FullName,'-qm',$qm)
            if (-not (Test-Path -LiteralPath $qm -PathType Leaf)) { throw "Translation output missing: $qm" }
        }
        if ($IncludeLegacyOpenSsl -and -not $OpenSslDir) {
            try {
                $sslCache = Join-Path $BaseDir 'OpenSSL-1.1'
                $sslFiles = @('libcrypto-1_1-x64.dll','libssl-1_1-x64.dll')
                if (-not (Test-Path -LiteralPath $sslCache)) {
                    $python = Ensure-Aqt
                    $sslStage = Join-Path $workDir 'ssl-stage'
                    New-Item -ItemType Directory -Path $sslStage | Out-Null
                    Step 'Checking legacy OpenSSL availability on Qt mirrors'
                    $tools = (Capture $python @('-m','aqt','list-tool','windows','desktop')) -split '\s+'
                    $found = $false
                    foreach ($tool in @('tools_openssl_x64','tools_openssl')) {
                        if ($tool -notin $tools) { continue }
                        $variants = (Capture $python @('-m','aqt','list-tool','windows','desktop',$tool)) -split '\s+'
                        $variant = 'qt.tools.openssl.win_x64'
                        if ($variant -notin $variants) { continue }
                        Run $python @('-m','aqt','install-tool','-O',$sslStage,'windows','desktop',$tool,$variant)
                        $pairs = @(Get-ChildItem -LiteralPath $sslStage -Filter $sslFiles[0] -File -Recurse | Where-Object { Test-Path -LiteralPath (Join-Path $_.DirectoryName $sslFiles[1]) -PathType Leaf })
                        if ($pairs.Count -ne 1) { throw 'No unique matching OpenSSL 1.1 x64 DLL pair was found.' }
                        $sslReady = Join-Path $workDir 'ssl-ready'
                        New-Item -ItemType Directory -Path $sslReady | Out-Null
                        foreach ($dll in $sslFiles) { Copy-Item -LiteralPath (Join-Path $pairs[0].DirectoryName $dll) -Destination $sslReady }
                        [IO.Directory]::Move($sslReady,$sslCache)
                        $found = $true
                        break
                    }
                    if (-not $found) { throw 'The expected legacy OpenSSL x64 tool is not available on the Qt mirrors.' }
                }
                Assert-Files $sslCache $sslFiles
                $OpenSslDir = $sslCache
            } catch { Write-Warning "Optional legacy OpenSSL provisioning did not succeed: $($_.Exception.Message)" }
        }
        Publish-Editions $selectedTarget
        $exitCode = 0
    } finally { Pop-Location }
} catch {
    Write-Host "`n[ERROR] $($_.Exception.Message)" -ForegroundColor Red
    Write-Verbose ($_ | Out-String)
} finally {
    foreach ($path in @($workDir,$cloneStage)) {
        if ($path -and (Test-Path -LiteralPath $path)) {
            try { Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop }
            catch { Write-Warning "Could not remove temporary directory '$path': $($_.Exception.Message)" }
        }
    }
    if ($null -ne $cacheLock) { $cacheLock.Dispose() }
    $env:Path = $originalPath
    foreach ($name in $qtEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name,$qtEnvironment[$name],'Process') }
    [Net.ServicePointManager]::SecurityProtocol = $originalTls
    if (-not $NoPause -and -not $cancelled -and -not [Console]::IsInputRedirected) { [void](Read-Host 'Press Enter to exit') }
}
exit $exitCode
