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
    Reuses compatible tools and provisions portable Git, Python, uv, aqtinstall,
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
    Windows PowerShell 5.1, x64 Windows 10/11.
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
$script:CurrentBuildStep = 'Initial checks'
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
$cacheLock = $null
$sourceLock = $null
$exitCode = 1
$cancelled = $false
$script:aqtPython = ''

# Read a complete line so users can edit the choice before pressing Enter.
function Assert-WindowsFilePath([string] $FilePath, [switch] $Directory) {
    # Count UTF-16 code units before legacy APIs try to normalize the path.
    $parentLength = [Math]::Max($FilePath.LastIndexOf('/'),$FilePath.LastIndexOf('\'))
    if ($Directory) { $parentLength = $FilePath.TrimEnd([char[]]'\/').Length }
    if ($FilePath.Length -ge 260 -or $parentLength -ge 248) {
        throw "Windows path too long for legacy tools ($($FilePath.Length.ToString('N0')) characters, directory $($parentLength.ToString('N0'))). Use a shorter workspace. Path: $FilePath"
    }
}

# The short key names the file only. Callers must verify the complete published digest.
function Get-CompactCacheFile([string] $Directory, [string] $Digest, [string] $Suffix, [string] $Prefix = '') {
    if ($Digest -notmatch '^(?:[a-f0-9]{40}|[a-f0-9]{64}|[a-f0-9]{128})$') { throw 'Invalid cache digest.' }
    $short = [IO.Path]::Combine($Directory,($Prefix + $Digest.Substring(0,16) + $Suffix))
    $old = [IO.Path]::Combine($Directory,($Prefix + $Digest + $Suffix))
    if (-not [IO.File]::Exists($short) -and $old.Length -lt 260 -and [IO.File]::Exists($old)) { return $old }
    return $short
}

function New-StagingPath(
    [string] $Parent,
    [ValidatePattern('^\.[a-z]+(?:-[a-z]+)*-$|^\.f$')][string] $Prefix,
    [ValidateRange(8,12)][int] $TokenLength = 12
) {
    # Keep a short random suffix and reject collisions before creating anything.
    $token = [guid]::NewGuid().ToString('N').Substring(0,$TokenLength)
    $candidate = [IO.Path]::Combine($Parent,($Prefix + $token))
    Assert-WindowsFilePath $candidate -Directory
    if (Test-Path -LiteralPath $candidate) { throw "Staging path already exists: $candidate" }
    return $candidate
}

function New-DownloadStagingPath([string]$FinalPath) {
    # Keep the digest in the verified cache filename, not in the temporary name.
    # Windows curl can misreport long output paths as 'bad output glob' (exit 3).
    if ($FinalPath.Length -ge 260) { throw 'Download cache path is too long for legacy Windows tools. Use a shorter toolchain path; existing cache files are preserved.' }
    $directory = [IO.Path]::GetDirectoryName($FinalPath)
    if ([string]::IsNullOrWhiteSpace($directory)) { throw 'Expected an absolute download cache path.' }
    $temporary = [IO.Path]::Combine($directory,('.dl-' + [Guid]::NewGuid().ToString('N').Substring(0,12) + '.part'))
    if ($temporary.Length -ge 260) { throw 'Download staging path is too long. Use a shorter toolchain path.' }
    if ([IO.File]::Exists($temporary) -or [IO.Directory]::Exists($temporary)) { throw 'Download staging path already exists; preserved.' }
    $temporary
}

# Only pass private paths created by this run. Never descend into links or junctions.
function Remove-OwnedTree([string] $Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $pending = [Collections.Generic.Stack[string]]::new()
    $directories = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Path)
    while ($pending.Count) {
        $current = $pending.Pop()
        $attributes = [IO.File]::GetAttributes($current)
        $directory = $attributes -band [IO.FileAttributes]::Directory
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
            if ($directory) { [IO.Directory]::Delete($current,$false) }
            else { [IO.File]::Delete($current) }
            continue
        }
        if ($attributes -band [IO.FileAttributes]::ReadOnly) {
            [IO.File]::SetAttributes($current,($attributes -band (-bnot [IO.FileAttributes]::ReadOnly)))
        }
        if ($directory) {
            $directories.Push($current)
            foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($current)) { $pending.Push($child) }
        } else { [IO.File]::Delete($current) }
    }
    while ($directories.Count) { [IO.Directory]::Delete($directories.Pop(),$false) }
}

function Clear-BuildTemporaryPath([string] $Path) {
    if (-not $Path) { return }
    try { Remove-OwnedTree $Path }
    catch { Write-Warning "Could not remove temporary path '$Path'. $($_.Exception.Message)" }
}

function Acquire-Lock([string] $Path) {
    if (Test-Path -LiteralPath $Path) { if ((Get-Item -LiteralPath $Path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unsafe lock file: $Path" } }
    try { return [IO.File]::Open($Path,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None) }
    catch { throw "Could not acquire exclusive lock: $Path. Another build may be running. $($_.Exception.Message)" }
}

function Get-SourceLock([string] $Source, [string] $Project) {
    $directory = Join-Path $env:LOCALAPPDATA "$Project\locks"
    Assert-PortableDirectory $directory
    [void][IO.Directory]::CreateDirectory($directory)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Source.TrimEnd('\').ToUpperInvariant())
        $key = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','')
    } finally { $sha.Dispose() }
    return Acquire-Lock (Join-Path $directory "$key.lock")
}

function Update-StandaloneCheckout([string] $Git, [string] $Directory, [string] $Branch) {
    if (Capture $Git @('-C',$Directory,'status','--porcelain','--untracked-files=normal')) {
        throw "Cannot update a checkout with local changes. Commit or move them first. Source: $Directory"
    }
    Step 'Updating the official checkout'
    Run $Git @('-C',$Directory,'fetch','--tags','origin',$Branch)
    Run $Git @('-C',$Directory,'merge-base','--is-ancestor','HEAD','FETCH_HEAD')
    Run $Git @('-C',$Directory,'merge','--ff-only','FETCH_HEAD')
    Run $Git @('-C',$Directory,'submodule','update','--init','--recursive')
}

function New-StandaloneCheckout([string] $Git, [string] $Destination, [string] $Url, [string] $Branch, [scriptblock] $Validate) {
    Step "Cloning official sources ($Branch)"
    $stage = New-StagingPath ([IO.Path]::GetDirectoryName($Destination)) '.clone-'
    New-Item -ItemType Directory -Path $stage -ErrorAction Stop | Out-Null
    try {
        Run $Git @('clone','--branch',$Branch,'--recurse-submodules','--',$Url,$stage)
        & $Validate $Git $stage
        [IO.Directory]::Move($stage,$Destination)
        $stage = ''
    } finally { Clear-BuildTemporaryPath $stage }
}

# Local publication time. Division slash (U+2215) and ratio sign (U+2236) are literal filename characters.
function Get-BuildOutputPath([string] $Root, [datetime] $Time = [datetime]::Now) {
    $label = $Time.ToString('yyyy∕MM∕dd HH∶mm∶ss', [Globalization.CultureInfo]::InvariantCulture)
    $path = Join-Path $Root $label
    $index = 1
    while (Test-Path -LiteralPath $path) {
        $index++
        $path = Join-Path $Root ('{0} ({1})' -f $label,$index)
    }
    return $path
}

function Write-BuildFailure([System.Management.Automation.ErrorRecord] $Failure) {
    Write-Host "`n[ERROR] [$script:CurrentBuildStep] $($Failure.Exception.Message)" -ForegroundColor Red
    if ($Failure.ScriptStackTrace) { Write-Host $Failure.ScriptStackTrace -ForegroundColor DarkGray }
}

function Wait-BuildExit([bool] $Skip) {
    if ($Skip -or [Console]::IsInputRedirected) { return }
    try { [void](Read-Host 'Press Enter to exit') }
    catch { Write-Verbose 'Interactive pause unavailable.' }
}

function Read-BuildSelection([string[]] $Options) {
    Write-Host "`nSelect build target:`n" -ForegroundColor Cyan
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host ('  [{0}] {1}' -f ($i + 1),$Options[$i])
    }
    Write-Host "`n  [0] Exit`n"
    return (Read-MenuChoice "Select an option [0-$($Options.Count)]" ([string[]](0..$Options.Count)))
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
    $script:CurrentBuildStep = $Message
    # The prompt already printed the separator before the next stage.
    if (-not (Get-Variable -Name MenuGapWritten -Scope Script -ValueOnly -ErrorAction Ignore)) { Write-Host '' }
    $script:MenuGapWritten = $false
    Write-Host "=== $Message ===" -ForegroundColor Cyan
}

# Native stdout is displayed rather than leaked into a function's return value.
function Run([string] $Exe, [string[]] $Arguments, [int[]] $Accepted = @(0)) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $Exe @Arguments | Out-Host
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($Accepted -notcontains $code) { throw "Command failed ($code): $Exe $($Arguments -join ' ')" }
}
function Capture([string] $Exe, [string[]] $Arguments, [int[]] $Accepted = @(0)) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { throw "Executable not found: $Exe" }
    $previous = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $output = @(& $Exe @Arguments 2>$null)
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    if ($Accepted -notcontains $code) { throw "Command failed ($code): $Exe $($Arguments -join ' ')" }
    return ($output -join "`n").Trim()
}
function Find-Exe([string] $Name) {
    $cmd = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $cmd) { return $cmd.Source }
    return ''
}
function Quote-NativeArgument([string]$Value) {
    # Windows CommandLineToArgvW/CRT-compatible quoting, including trailing backslashes.
    if ($Value.Length -gt 0 -and $Value -notmatch '[\s"]') { return $Value }
    $b = [System.Text.StringBuilder]::new()
    [void]$b.Append('"'); $slashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') { $slashes++; continue }
        if ($ch -eq '"') { [void]$b.Append(('\' * (2 * $slashes + 1))); [void]$b.Append('"') }
        else { [void]$b.Append(('\' * $slashes)); [void]$b.Append($ch) }
        $slashes = 0
    }
    [void]$b.Append(('\' * (2 * $slashes))); [void]$b.Append('"'); $b.ToString()
}
function Join-NativeArguments([string[]]$Arguments) { (($Arguments | ForEach-Object { Quote-NativeArgument $_ }) -join ' ') }
function Get-DownloadCurl {
    # Prefer the Windows-provided executable. Never resolve PowerShell's curl alias.
    $systemCurl = Join-Path $env:SystemRoot 'System32\curl.exe'
    if ([IO.File]::Exists($systemCurl)) { return $systemCurl }
    # An elevated bootstrapper must not execute a user-controlled PATH binary.
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if ($principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { return $null }
    } finally { $identity.Dispose() }
    $command = Get-Command -Name 'curl.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($null -ne $command) { return $command.Source }
    return $null
}
function Invoke-CurlDownload([string]$Curl,[string]$Uri,[string]$Path) {
    # Ignore .curlrc. Use the directory and leaf separately to avoid Windows output glob errors.
    $arguments = @('--disable','--globoff','--fail','--location','--proto','=https','--proto-redir','=https',
        '--connect-timeout','30','--speed-limit','1','--speed-time','120','--retry','2')
    $arguments += @('--output',[IO.Path]::GetFileName($Path),'--url',$Uri)
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = $Curl
    $info.WorkingDirectory = [IO.Path]::GetDirectoryName($Path)
    $info.Arguments = Join-NativeArguments $arguments
    $info.UseShellExecute = $false
    # Inherit stdout/stderr so the native meter is visible and never enters a PS pipeline.
    $process = [Diagnostics.Process]::new(); $process.StartInfo = $info
    $started = $false
    try {
        if (-not $process.Start()) { throw 'Unable to start curl.exe.' }
        $started = $true
        while (-not $process.WaitForExit(250)) { }
        if ($process.ExitCode -ne 0) { throw "curl.exe download failed (exit $($process.ExitCode))." }
    } finally {
        # Cancel only this operation's own process, never other curl sessions.
        if ($started -and -not $process.HasExited) {
            try { $process.Kill(); $process.WaitForExit() } catch { if (-not $process.HasExited) { throw } }
        }
        $process.Dispose()
    }
}
function Invoke-BitsDownload([string]$Uri,[string]$Path) {
    $job = $null
    try {
        Import-Module BitsTransfer -ErrorAction Stop
        $job = Start-BitsTransfer -Source $Uri -Destination $Path -Priority Foreground -Asynchronous -DisplayName ('Bootstrapper-download-'+[Guid]::NewGuid().ToString('N')) -ErrorAction Stop
        $lastBytes = [uint64]0; $idle = [Diagnostics.Stopwatch]::StartNew()
        do {
            try { $state = Get-BitsTransfer -JobId $job.JobId -ErrorAction Stop }
            catch {
                if ($_.CategoryInfo.Category -eq 'ObjectNotFound') { throw [OperationCanceledException]::new('BITS job no longer exists.') }
                throw
            }
            if ($null -eq $state) { throw [OperationCanceledException]::new('BITS job no longer exists.') }
            $job = $state
            switch ([string]$job.JobState) {
                'Transferred' { Complete-BitsTransfer -BitsJob $job -ErrorAction Stop | Out-Null; $job = $null; return }
                'Error' { throw "BITS transfer failed: $($job.ErrorDescription)" }
                'TransientError' { throw "BITS transient transfer error: $($job.ErrorDescription)" }
                { $_ -in @('Cancelled','Canceled') } { throw [OperationCanceledException]::new('BITS transfer was cancelled.') }
                'Suspended' { throw [OperationCanceledException]::new('BITS transfer was suspended.') }
                'Acknowledged' { throw 'BITS transfer ended unexpectedly.' }
            }
            $received = [uint64]$job.BytesTransferred
            if ($received -ne $lastBytes) { $lastBytes = $received; $idle.Restart() }
            if ($idle.Elapsed.TotalSeconds -ge 120) { throw 'BITS transfer made no progress for 120 seconds.' }
            if ($job.BytesTotal -gt 0 -and $job.BytesTotal -ne [uint64]::MaxValue) {
                Write-Host ('  BITS: {0:N1} / {1:N1} MiB ({2:N1}%)' -f ($received/1MB),($job.BytesTotal/1MB),(100.0*$received/$job.BytesTotal))
            } else { Write-Host ('  BITS: {0:N1} MiB received' -f ($received/1MB)) }
            Start-Sleep -Seconds 5
        } while ($true)
    } finally {
        if ($null -ne $job) { Remove-BitsTransfer -BitsJob $job -Confirm:$false -ErrorAction SilentlyContinue }
    }
}
# Public HTTPS files only. The caller owns staging, verification, promotion and cleanup.
function Receive-DownloadFile([string]$Uri,[string]$Path,[int]$TimeoutSec=900) {
    if (-not [IO.Path]::IsPathRooted($Path) -or $Path.Length -ge 260) { throw 'Use a shorter, absolute download path.' }
    if (-not ([uri]$Uri).IsAbsoluteUri -or ([uri]$Uri).Scheme -ne 'https') { throw 'Only HTTPS downloads are supported.' }
    if (Test-Path -LiteralPath $Path) { throw 'Download destination already exists; refusing to overwrite it.' }
    $curl = Get-DownloadCurl
    if ($curl) {
        Write-Host 'Download transport: curl.exe'
        try { Invoke-CurlDownload $curl $Uri $Path }
        catch {
            if ($_.Exception.Message -notmatch '^curl\.exe download failed \(exit (5|6|7|16|18|22|28|52|55|56|92)\)\.$') { throw }
            Write-Warning "$($_.Exception.Message) Trying another HTTPS transport."
            if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
            $curl = $null
        }
    }
    if (-not $curl) {
        $completed = $false
        if (Get-Command -Name Start-BitsTransfer -ErrorAction SilentlyContinue) {
            Write-Host 'Download transport: BITS (foreground)'
            try { Invoke-BitsDownload $Uri $Path; $completed = $true }
            catch {
                if ($_.Exception -is [System.Management.Automation.PipelineStoppedException] -or $_.Exception -is [OperationCanceledException]) { throw }
                Write-Warning "BITS failed: $($_.Exception.Message). Falling back to Invoke-WebRequest."
                if ([IO.File]::Exists($Path)) { [IO.File]::Delete($Path) }
            }
        }
        if (-not $completed) {
            Write-Host 'Download transport: Invoke-WebRequest (console progress disabled)'
            # Local preference only: avoid the Windows PowerShell 5.1 rendering bottleneck.
            $ProgressPreference = 'SilentlyContinue'
            Invoke-WebRequest -UseBasicParsing -Uri $Uri -TimeoutSec $TimeoutSec -OutFile $Path -ErrorAction Stop
        }
    }
    if (-not [IO.File]::Exists($Path) -or (Get-Item -LiteralPath $Path -Force).Length -le 0) { throw 'Download did not produce a nonempty file.' }
}

function Expand-ToolZip([string] $Archive, [string] $Stage, [string] $FinalRoot = '') {
    $ProgressPreference = 'Continue'
    $activity = 'Extracting ' + [IO.Path]::GetFileName($Archive)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    Add-Type -AssemblyName System.IO.Compression -ErrorAction Stop
    $stream = [IO.File]::OpenRead($Archive)
    $zip = $null
    try {
        $zip = [IO.Compression.ZipArchive]::new($stream,[IO.Compression.ZipArchiveMode]::Read,$true)
        $total = $zip.Entries.Count
        if (-not $total) { throw "Empty ZIP: $Archive" }
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $paths = [Collections.Generic.List[string]]::new($total)
        $separator = [IO.Path]::DirectorySeparatorChar
        $prefix = [IO.Path]::GetFullPath($Stage) + $separator
        $longestPrefix = $prefix
        if ($FinalRoot) {
            $published = [IO.Path]::GetFullPath($FinalRoot) + $separator
            if ($published.Length -gt $prefix.Length) { $longestPrefix = $published }
        }
        $attributesAvailable = $null -ne $zip.Entries[0].PSObject.Properties['ExternalAttributes']
        Write-Progress -Id 31 -Activity $activity -Status ('Checking {0:N0} entries' -f $total) -PercentComplete 0
        foreach ($entry in $zip.Entries) {
            $name = $entry.FullName.Replace('\','/')
            $directory = $name.EndsWith('/')
            if ($name -match '(^/|//|[\x00-\x1f:<>|?*"]|[ .](/|$)|(^|/)(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|/|$))' -or
                -not $name -or ($directory -and $entry.Length) -or
                ($attributesAvailable -and (($entry.ExternalAttributes -band 0x400) -or
                    (($entry.ExternalAttributes -shr 16) -band 0xF000) -eq 0xA000))) {
                throw "Unsafe ZIP entry: $name"
            }
            # Check the deeper tree before writing anything or trying either extractor.
            if ($longestPrefix.Length + $name.Length -ge 248) {
                Assert-WindowsFilePath ($longestPrefix + $name) -Directory:$directory
            }
            $path = [IO.Path]::GetFullPath($prefix + $name.Replace([char]'/',$separator))
            if (-not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
                -not $seen.Add($path.TrimEnd($separator))) { throw "Unsafe or duplicate ZIP entry: $name" }
            $paths.Add($path)
        }
        New-Item -ItemType Directory -Path $Stage -ErrorAction Stop | Out-Null
        try {
            Expand-ZipEntries $zip $paths $activity
        } catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -is [OperationCanceledException] -or $cause -is [Management.Automation.PipelineStoppedException] -or
                $cause -is [IO.InvalidDataException] -or $cause -is [UnauthorizedAccessException] -or
                $cause -is [Security.SecurityException] -or $cause -is [IO.PathTooLongException] -or
                ($cause.HResult -band 65535) -in @(39,112)) { throw }
            Write-Warning ".NET extraction failed: $($cause.Message). Retrying with Expand-Archive."
            [IO.Directory]::Delete($Stage,$true)
            New-Item -ItemType Directory -Path $Stage -ErrorAction Stop | Out-Null
            Write-Progress -Id 31 -Activity $activity -Status 'Retrying with Expand-Archive' -PercentComplete -1
            & {
                $ProgressPreference = 'SilentlyContinue'
                Expand-Archive -LiteralPath $Archive -DestinationPath $Stage -ErrorAction Stop
            }
            # Older module versions can skip entries. Check the complete retry.
            for ($i = 0; $i -lt $total; $i++) {
                $path = $paths[$i]
                if ($path.EndsWith([string]$separator)) {
                    [void][IO.Directory]::CreateDirectory($path)
                } elseif (-not [IO.File]::Exists($path) -or [IO.FileInfo]::new($path).Length -ne $zip.Entries[$i].Length) {
                    throw "Incomplete Expand-Archive output: $path"
                }
            }
        }
        Write-Host ('Extracted {0:N0} entries in {1:N1} s.' -f $total,$clock.Elapsed.TotalSeconds)
    } finally {
        if ($null -ne $zip) { $zip.Dispose() }
        $stream.Dispose()
        Write-Progress -Id 31 -Activity $activity -Completed
    }
}

function Expand-ZipEntries($Zip, $Paths, [string] $Activity) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $total = $Zip.Entries.Count
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $parents = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $done = 0
    foreach ($entry in $Zip.Entries) {
        $path = $Paths[$done]
        if ($path.EndsWith([string][IO.Path]::DirectorySeparatorChar)) {
            [void][IO.Directory]::CreateDirectory($path)
        } else {
            $parent = [IO.Path]::GetDirectoryName($path)
            if ($parents.Add($parent)) { [void][IO.Directory]::CreateDirectory($parent) }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$path,$false)
        }
        $done++
        if ($timer.ElapsedMilliseconds -ge 500 -or $done -eq $total) {
            $percent = [Math]::Floor(100.0 * $done / $total)
            Write-Progress -Id 31 -Activity $Activity -Status ('{0}% ({1:N0} / {2:N0} entries)' -f $percent,$done,$total) -PercentComplete $percent
            $timer.Restart()
        }
    }
}

function Assert-PortableDirectory([string] $Directory) {
    $item = [IO.DirectoryInfo]::new($Directory)
    while ($null -ne $item) {
        if ((Test-Path -LiteralPath $item.FullName) -and
            (-not $item.Exists -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint))) {
            throw "Unsafe tool directory: $($item.FullName)"
        }
        $item = $item.Parent
    }
}

function Test-PortableTool([string] $Exe, [string] $VersionPattern) {
    if (-not [IO.File]::Exists($Exe)) { return $false }
    Assert-PortableDirectory ([IO.Path]::GetDirectoryName($Exe))
    if ([IO.File]::GetAttributes($Exe) -band [IO.FileAttributes]::ReparsePoint) { throw "Linked executable: $Exe" }
    return ((Capture $Exe @('--version')) -match $VersionPattern)
}

function Refresh-FallbackPath {
    $entries = @($env:Path -split ';') + @([Environment]::GetEnvironmentVariable('Path','Machine') -split ';') + @([Environment]::GetEnvironmentVariable('Path','User') -split ';')
    $env:Path = (($entries | Where-Object { $_ } | ForEach-Object { [Environment]::ExpandEnvironmentVariables($_) } | Select-Object -Unique) -join ';')
}

# A command alias may exist without a working App Installer registration.
# Probe the actual executable and also check the standard per-user alias path
# when the current console inherited an old PATH.
function Find-WorkingWinGet {
    $candidates = @(Get-Command 'winget.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    $localAppData = [Environment]::GetFolderPath('LocalApplicationData')
    if ($localAppData) {
        $aliasPath = Join-Path $localAppData 'Microsoft\WindowsApps\winget.exe'
        if (Test-Path -LiteralPath $aliasPath -PathType Leaf) { $candidates += $aliasPath }
    }
    foreach ($candidate in ($candidates | Where-Object { $_ } | Select-Object -Unique)) {
        try { $version = & $candidate --version 2>$null; if ($LASTEXITCODE -ne 0) { continue } } catch { continue }
        if ($version -match '(?m)^v?\d+\.\d+') { return $candidate }
    }
    return $null
}

# Register an existing/provisioned App Installer without downloading an update.
# This is a recovery probe, not a mandatory prerequisite: a clean Windows image
# may have no package to register yet.
function Register-ExistingAppInstaller {
    $command = Get-Command 'Add-AppxPackage' -ErrorAction SilentlyContinue
    if ($null -eq $command -or -not $command.Parameters.ContainsKey('RegisterByFamilyName')) { return }
    try {
        Add-AppxPackage -RegisterByFamilyName -MainPackage 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe' -ErrorAction Stop | Out-Null
    } catch {
        Write-Warning "App Installer registration did not succeed: $($_.Exception.Message)"
    }
}

function Install-WinGetClient {
    if ($NoInstall) { throw 'WinGet setup disabled by -NoInstall.' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    if ([Environment]::OSVersion.Version.Build -lt 17763) {
        throw 'WinGet requires Windows 10 version 1809 (build 17763) or a newer supported Windows release.'
    }
    Step 'Bootstrapping WinGet using Microsoft.WinGet.Client'
    try {
        $module = Get-Module -ListAvailable -Name 'Microsoft.WinGet.Client' | Sort-Object Version -Descending | Select-Object -First 1
        if ($null -eq $module) {
            # Older Windows PowerShell installations may lack the NuGet provider.
            # TLS 1.2 has already been enabled by the main script.
            $provider = Get-PackageProvider -Name NuGet -ListAvailable -ErrorAction SilentlyContinue | Where-Object { $_.Version -ge [version]'2.8.5.201' } | Select-Object -First 1
            if ($null -eq $provider) {
                Write-Host 'Installing NuGet package provider (current user)...'
                Install-PackageProvider -Name NuGet -MinimumVersion '2.8.5.201' -Scope CurrentUser -Force -ErrorAction Stop | Out-Null
            }
            $gallery = Get-PSRepository -Name PSGallery -ErrorAction Stop
            if ($gallery.SourceLocation.TrimEnd('/') -notin @('https://www.powershellgallery.com/api/v2','https://powershellgallery.com/api/v2')) {
                throw "PSGallery does not point to the official PowerShell Gallery: $($gallery.SourceLocation)"
            }
            Write-Host 'Installing Microsoft.WinGet.Client from PSGallery (current user)...'
            Install-Module -Name Microsoft.WinGet.Client -Repository PSGallery -Scope CurrentUser -Force -Confirm:$false -ErrorAction Stop
            $module = Get-Module -ListAvailable -Name 'Microsoft.WinGet.Client' | Sort-Object Version -Descending | Select-Object -First 1
        }
        if ($null -eq $module) { throw 'Microsoft.WinGet.Client could not be located after installation.' }
        Import-Module -Name $module.Path -ErrorAction Stop
        $repair = Get-Command 'Microsoft.WinGet.Client\Repair-WinGetPackageManager' -ErrorAction Stop
        if (-not $repair.Parameters.ContainsKey('Latest')) { throw 'The installed Microsoft.WinGet.Client module does not support -Latest. Update the module before retrying.' }
        Write-Host 'Installing or repairing the stable WinGet client for the current user...'
        # Do not use -Force: it can terminate a running WinGet client.
        & $repair -Latest -ErrorAction Stop | Out-Host
    } catch {
        throw "WinGet bootstrap failed: $($_.Exception.Message). AppX deployment, PowerShell Gallery and GitHub release downloads must be available. See https://learn.microsoft.com/windows/package-manager/winget/ for supported setup methods."
    }
}

function Ensure-WinGet {
    $ProgressPreference = 'SilentlyContinue'
    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if ($winget) { return $winget }
    if ($NoInstall) { throw 'WinGet is unavailable; installation disabled by -NoInstall.' }

    Step 'Checking App Installer registration'
    Register-ExistingAppInstaller
    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if ($winget) { return $winget }

    Install-WinGetClient

    Refresh-FallbackPath
    $winget = Find-WorkingWinGet
    if (-not $winget) {
        Register-ExistingAppInstaller
        Refresh-FallbackPath
        $winget = Find-WorkingWinGet
    }
    if (-not $winget) {
        throw 'WinGet bootstrap completed but winget.exe is still unavailable or cannot run. Check the App Installer execution alias, AppX deployment logs and applicable Windows policies, then rerun the script.'
    }
    Write-Host "WinGet available: $winget" -ForegroundColor Green
    return $winget
}

function Install-FallbackPackage([string] $Id, [string] $Version = '', [switch] $AutoArchitecture) {
    if ($NoInstall) { throw "Missing prerequisite: $Id. Installation disabled by -NoInstall." }
    $winget = Ensure-WinGet
    Step "Installing $Id"
    $arguments = @('install','--id',$Id,'--exact','--source','winget','--silent','--disable-interactivity','--accept-package-agreements','--accept-source-agreements')
    if (-not $AutoArchitecture) { $arguments += @('--architecture','x64') }
    if ($Version) { $arguments += @('--version',$Version) }
    # Never force an upgrade or downgrade of a developer's existing tools.
    $arguments += '--no-upgrade'
    # PACKAGE_ALREADY_INSTALLED is acceptable only if the subsequent tool check succeeds.
    # WinGet emits UTF-8 and redraws its progress in the native console.
    # Do not route its stdout through the PowerShell object pipeline.
    $previousEncoding = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        Write-Host "> $winget $($arguments -join ' ')" -ForegroundColor DarkGray
        # The arguments above are whitespace-free switches, package IDs and versions.
        $process = Start-Process -FilePath $winget -ArgumentList $arguments -NoNewWindow -Wait -PassThru
        $code = $process.ExitCode
        if (@(0,-1978335135) -notcontains $code) {
            throw "$winget failed with exit code $code (0x$('{0:X8}' -f $code))."
        }
    } finally {
        [Console]::OutputEncoding = $previousEncoding
    }
    Refresh-FallbackPath
}

function Test-ToolUnavailable([Exception] $Failure) {
    # Only availability failures may switch providers or start an installer.
    while ($null -ne $Failure) {
        if ($Failure -is [OperationCanceledException] -or $Failure -is [System.Management.Automation.PipelineStoppedException]) { return $false }
        if ($Failure -is [Net.WebException]) {
            return ($Failure.Status.ToString() -in @('NameResolutionFailure','ProxyNameResolutionFailure','ConnectFailure','ConnectionClosed','ProtocolError','Timeout','ReceiveFailure','SendFailure','KeepAliveFailure'))
        }
        if ($Failure -is [TimeoutException] -or $Failure -is [Net.Sockets.SocketException] -or
            $Failure.GetType().Name -eq 'HttpResponseException' -or $Failure.Data['MissingReleaseAsset']) { return $true }
        $Failure = $Failure.InnerException
    }
    return $false
}

function Stop-MissingAsset([string] $Name) {
    $failure = [InvalidOperationException]::new("No compatible portable release for $Name.")
    $failure.Data['MissingReleaseAsset'] = $true
    throw $failure
}

function Get-PortableTool([string] $Root, [string] $Name, [string] $Repository,
                          [string] $AssetPattern, [string] $RelativeExe, [string] $VersionPattern) {
    $destination = Join-Path $Root $Name
    $exe = Join-Path $destination $RelativeExe
    Assert-PortableDirectory $destination
    if (Test-Path -LiteralPath $destination) {
        if (Test-PortableTool $exe $VersionPattern) { return $exe }
        throw "Incomplete $Name cache. Inspect or move it aside: $destination"
    }
    if ($NoInstall) { throw "$Name unavailable (-NoInstall)." }
    Step "Resolving portable $Name for Windows x64"
    $ProgressPreference = 'SilentlyContinue'
    try { $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/releases/latest" -UseBasicParsing -TimeoutSec 60 -Headers @{ 'User-Agent' = 'Windows-Build-Bootstrapper' } }
    catch {
        if ($Name -ne 'MinGit' -or -not (Test-ToolUnavailable $_.Exception)) { throw }
        Write-Warning 'GitHub release API unavailable. Checking MinGit metadata from Scoop Main.'
        $manifest = Invoke-RestMethod -Uri 'https://raw.githubusercontent.com/ScoopInstaller/Main/master/bucket/mingit.json' -UseBasicParsing -TimeoutSec 60
        $entry = $manifest.architecture.'64bit'
        if ($entry.url -cnotmatch '^https://github\.com/git-for-windows/git/releases/download/(v[0-9.]+windows\.[0-9]+)/(MinGit-[0-9.]+-64-bit\.zip)$') { throw 'Unexpected MinGit manifest URL.' }
        $release = [pscustomobject]@{tag_name=$Matches[1];draft=$false;prerelease=$false;assets=@(
            [pscustomobject]@{name=$Matches[2];browser_download_url=$entry.url;digest="sha256:$($entry.hash)"}
        )}
    }
    $assets = @($release.assets | Where-Object { $_.name -cmatch $AssetPattern })
    if (-not $release.draft -and -not $release.prerelease -and $assets.Count -eq 0) { Stop-MissingAsset $Name }
    if ($release.draft -or $release.prerelease -or $assets.Count -ne 1) { throw "Expected one stable $Name x64 ZIP." }
    $asset = $assets[0]
    $tag = $release.tag_name
    $url = "https://github.com/$Repository/releases/download/$tag/$($asset.name)"
    if ($tag -cnotmatch '^v?[0-9][0-9A-Za-z.-]*$' -or $asset.browser_download_url -cne $url -or
        -not $asset.PSObject.Properties['digest'] -or $asset.digest -notmatch '^sha256:([a-f0-9]{64})$') {
        throw "Missing or invalid official $Name release URL or SHA-256."
    }
    $hash = $Matches[1]
    $downloads = Join-Path $Root 'downloads'
    Assert-PortableDirectory $downloads
    $archive = Get-CompactCacheFile $downloads $hash '.zip' "$Name-"
    Assert-WindowsFilePath $archive
    [void][IO.Directory]::CreateDirectory($downloads)
    if (-not (Test-Path -LiteralPath $archive)) {
        $partial = New-DownloadStagingPath $archive
        try {
            Write-Host "Downloading: $url"
            Receive-DownloadFile -Uri $url -Path $partial
            if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ine $hash) { throw "$Name SHA-256 mismatch." }
            [IO.File]::Move($partial,$archive)
        } finally {
            if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
        }
    } elseif (([IO.File]::GetAttributes($archive) -band [IO.FileAttributes]::ReparsePoint) -or
              (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $hash) {
        throw "Unsafe or corrupt cached ZIP: $archive"
    }
    $stage = New-StagingPath $Root '.kit-'
    try {
        Expand-ToolZip $archive $stage -FinalRoot $destination
        if (-not (Test-PortableTool (Join-Path $stage $RelativeExe) $VersionPattern)) { throw "Invalid portable $Name executable." }
        [IO.Directory]::Move($stage,$destination)
    } finally {
        Clear-BuildTemporaryPath $stage
    }
    if (-not (Test-PortableTool $exe $VersionPattern)) { throw "$Name failed validation at $exe" }
    return $exe
}

function Find-Git {
    $candidates = @(Get-Command 'git.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    foreach ($root in @($env:ProgramFiles,$env:LOCALAPPDATA)) {
        if ($root) { $candidates += Join-Path $root 'Git/cmd/git.exe'; $candidates += Join-Path $root 'Programs/Git/cmd/git.exe' }
    }
    foreach ($candidate in ($candidates | Select-Object -Unique)) {
        if ([IO.File]::Exists($candidate)) {
            try { if ((Capture $candidate @('--version')) -match '^git version \d+\.') { return $candidate } }
            catch { Write-Verbose $_.Exception.Message }
        }
    }
    return ''
}

function Ensure-Git([string] $Root) {
    $exe = Find-Git
    if (-not $exe) {
        try { $exe = Get-PortableTool $Root 'MinGit' 'git-for-windows/git' '^MinGit-[0-9]+(?:\.[0-9]+)+-64-bit\.zip$' 'cmd/git.exe' '^git version \d+\.' }
        catch {
            if ($NoInstall -or -not (Test-ToolUnavailable $_.Exception)) { throw }
            Write-Warning $_.Exception.Message
            Install-FallbackPackage 'Git.Git'
            $exe = Find-Git
            if (-not $exe) { throw 'Git unavailable after WinGet installation.' }
        }
    }
    # Expose Git to subprocesses only. The outer finally restores PATH.
    $env:Path = [IO.Path]::GetDirectoryName($exe) + [IO.Path]::PathSeparator + $env:Path
    Write-Host "Git: $exe"
    return $exe
}

function Test-Python([string] $Exe) {
    if (-not $Exe -or $Exe -match '\\Microsoft\\WindowsApps\\') { return $false }
    try {
        return ((Capture $Exe @('-I','-c',"import sys,struct; print('OK' if (3,9)<=sys.version_info[:2]<=(3,13) and struct.calcsize('P')==8 else 'NO')")) -ceq 'OK')
    } catch { Write-Verbose $_.Exception.Message; return $false }
}
function Find-Python {
    $candidates = @((Find-Exe 'python.exe'), (Join-Path $env:LOCALAPPDATA 'Programs\Python\Python312\python.exe'), (Join-Path $env:ProgramFiles 'Python312\python.exe'))
    Assert-PortableDirectory (Join-Path $BaseDir 'py-nuget/tools')
    $candidates += (Join-Path $BaseDir 'py-nuget/tools/python.exe')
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
function Find-Uv {
    $candidates = @(Get-Command 'uv.exe' -CommandType Application -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source })
    Assert-PortableDirectory (Join-Path $BaseDir 'uv-pypi')
    $candidates += (Join-Path $BaseDir 'uv-pypi/uv.exe')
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
function Get-AlternateKit($Name,$Url,$Digest,$Algorithm,$Member) {
    if ($NoInstall) { throw 'Portable downloads disabled by -NoInstall.' }
    $destination = Join-Path $BaseDir $Name
    $downloads = Join-Path $BaseDir 'downloads'
    Assert-PortableDirectory $destination
    Assert-PortableDirectory $downloads
    if (Test-Path -LiteralPath $destination) { throw "Inspect incompatible cache: $destination" }
    $archive = Get-CompactCacheFile $downloads $Digest '.zip' "$Name-"
    Assert-WindowsFilePath $archive
    [void][IO.Directory]::CreateDirectory($downloads)
    if (-not (Test-Path -LiteralPath $archive)) {
        $partial = New-DownloadStagingPath $archive
        try {
            Write-Host "Downloading: $Url"
            Receive-DownloadFile -Uri $Url -Path $partial
            if ((Get-FileHash -LiteralPath $partial -Algorithm $Algorithm).Hash -ine $Digest) { throw "$Name $Algorithm mismatch." }
            [IO.File]::Move($partial,$archive)
        } finally { if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) } }
    } elseif (([IO.File]::GetAttributes($archive) -band [IO.FileAttributes]::ReparsePoint) -or
              (Get-FileHash -LiteralPath $archive -Algorithm $Algorithm).Hash -ine $Digest) {
        throw "Unsafe or corrupt cached ZIP: $archive"
    }
    $stage = New-StagingPath $BaseDir '.kit-'
    try {
        Expand-ToolZip $archive $stage -FinalRoot $destination
        $exe = Join-Path $stage $Member
        if ($Name -eq 'uv-pypi') {
            if (-not (Test-PortableTool $exe '^uv \d+\.')) { throw 'Invalid uv wheel.' }
            $Member = 'uv.exe'
            [IO.File]::Move($exe,(Join-Path $stage $Member))
        } elseif (-not (Test-Python $exe)) { throw 'Invalid Python package.' }
        [IO.Directory]::Move($stage,$destination)
    } finally { Clear-BuildTemporaryPath $stage }
    return (Join-Path $destination $Member)
}

function Get-PyPiUv {
    $meta = Invoke-RestMethod -Uri 'https://pypi.org/pypi/uv/json' -UseBasicParsing -TimeoutSec 60
    $v = $meta.info.version
    if ($v -notmatch '^\d+\.\d+\.\d+$') { throw 'Invalid uv version.' }
    $leaf = "uv-$v-py3-none-win_amd64.whl"
    $wheels = @($meta.urls | Where-Object { $_.filename -ceq $leaf -and -not $_.yanked })
    if (!$wheels.Count) { Stop-MissingAsset 'uv wheel' }
    if ($wheels.Count -ne 1 -or $wheels[0].url -cnotmatch ('^https://files\.pythonhosted\.org/packages/[a-f0-9/]+/' + [regex]::Escape($leaf) + '$') -or
        $wheels[0].digests.sha256 -notmatch '^[a-f0-9]{64}$') { throw 'Invalid PyPI wheel metadata.' }
    return Get-AlternateKit 'uv-pypi' $wheels[0].url $wheels[0].digests.sha256 'SHA256' "uv-$v.data/scripts/uv.exe"
}

function Get-NuGetPython {
    $feed = 'https://api.nuget.org/v3-flatcontainer/python'
    $index = Invoke-RestMethod -Uri "$feed/index.json" -UseBasicParsing -TimeoutSec 60
    $v = $index.versions | Where-Object { $_ -match '^3\.12\.\d+$' } | Sort-Object { [version]$_ } -Descending | Select-Object -First 1
    if (-not $v) { Stop-MissingAsset 'Python 3.12' }
    $reg = Invoke-RestMethod -Uri "https://api.nuget.org/v3/registration5-gz-semver2/python/$v.json" -UseBasicParsing -TimeoutSec 60
    $url = "$feed/$v/python.$v.nupkg"
    if (-not $reg.listed -or $reg.packageContent -cne $url -or
        $reg.catalogEntry -cnotmatch ('^https://api\.nuget\.org/v3/catalog0/data/[0-9.]+/python\.' + [regex]::Escape($v) + '\.json$')) { throw 'Invalid Python registration.' }
    $item = Invoke-RestMethod -Uri $reg.catalogEntry -UseBasicParsing -TimeoutSec 60
    $hash = [BitConverter]::ToString([Convert]::FromBase64String($item.packageHash)).Replace('-','')
    if ($item.id -ne 'python' -or $item.version -ne $v -or $item.packageHashAlgorithm -ne 'SHA512' -or $hash.Length -ne 128) { throw 'Invalid Python catalog entry.' }
    return Get-AlternateKit 'py-nuget' $url $hash 'SHA512' 'tools/python.exe'
}

function Install-PrivatePython([string] $Uv, [string[]] $FindArgs) {
    if ($NoInstall) { throw 'Python provisioning disabled by -NoInstall.' }
    $previous = $ErrorActionPreference
    try {
        # PS 5.1 turns native stderr into error records when redirected.
        $ErrorActionPreference = 'Continue'
        $output = & $Uv --no-config python install --no-bin --no-registry 3.12 2>&1
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previous }
    $message = $output -join "`n"
    Write-Host $message
    if ($code -eq 0) { return Capture $Uv $FindArgs }
    if ($code -notin @(1,2) -or $message -match 'checksum|digest|certificate|hash mismatch|cancel|permission denied|disk full' -or
        $message -notmatch 'timed? out|timeout|dns error|connect error|connection (reset|refused)|HTTP status|[45]\d\d (Forbidden|Not Found|Too Many Requests|Bad Gateway|Service Unavailable)') {
        throw "uv python install failed ($code)."
    }
    try { return Get-NuGetPython }
    catch {
        if (-not (Test-ToolUnavailable $_.Exception)) { throw }
        Write-Warning $_.Exception.Message
        Install-FallbackPackage 'Python.Python.3.12'
        return Find-Python
    }
}

function Ensure-Aqt {
    if ($script:aqtPython) { return $script:aqtPython }
    if ($NoInstall) { throw 'A missing toolchain cannot be installed with -NoInstall.' }
    $venv = Join-Path $BaseDir "aqt-$aqtVersion"
    $exe = Join-Path $venv 'Scripts/python.exe'
    Assert-PortableDirectory $venv
    if (Test-Path -LiteralPath $venv) {
        Assert-PortableDirectory (Join-Path $venv 'Scripts')
        if (-not (Test-Python $exe) -or (Capture $exe @('-I','-c',"import importlib.metadata as m; print(m.version('aqtinstall'))")) -ne $aqtVersion) {
            throw "Incompatible aqtinstall environment. Inspect or move it aside: $venv"
        }
        Run $exe @('-I','-m','aqt','version')
        $script:aqtPython = $exe
        return $exe
    }
    $saved = @{}
    $created = $false
    try {
        foreach ($entry in @(Get-ChildItem Env: | Where-Object { $_.Name -like 'UV_*' })) {
            $saved[$entry.Name] = $entry.Value
            [Environment]::SetEnvironmentVariable($entry.Name,$null,'Process')
        }
        $env:UV_CACHE_DIR = Join-Path $BaseDir 'uv-cache'
        $env:UV_PYTHON_INSTALL_DIR = Join-Path $BaseDir 'Python'
        $env:UV_PYTHON_INSTALL_REGISTRY = '0'
        $env:UV_PYTHON_NO_REGISTRY = '1'
        Assert-PortableDirectory $env:UV_CACHE_DIR
        Assert-PortableDirectory $env:UV_PYTHON_INSTALL_DIR
        $python = Find-Python
        $uv = Find-Uv
        if ($uv -and -not $python) {
            try {
                $help = Capture $uv @('--no-config','python','install','--help')
                if ($help -notmatch '--no-bin' -or $help -notmatch '--no-registry') { $uv = '' }
            } catch { $uv = '' }
        }
        if (-not $uv) {
            try { $uv = Get-PortableTool $BaseDir 'uv' 'astral-sh/uv' '^uv-x86_64-pc-windows-msvc\.zip$' 'uv.exe' '^uv \d+\.' }
            catch {
                if ($NoInstall -or -not (Test-ToolUnavailable $_.Exception)) { throw }
                Write-Warning $_.Exception.Message
                try { $uv = Get-PyPiUv }
                catch {
                    if (-not (Test-ToolUnavailable $_.Exception)) { throw }
                    Write-Warning $_.Exception.Message
                    Install-FallbackPackage 'astral-sh.uv'
                    $uv = Find-Uv
                    if (-not $uv) { throw 'uv unavailable after WinGet installation.' }
                }
            }
        }
        if (-not $python) {
            # Reuse an existing managed interpreter without checking for upgrades.
            $find = @('--no-config','--no-python-downloads','python','find','--no-project','--system','--managed-python','3.12')
            try { $python = Capture $uv $find } catch { $python = '' }
            if (-not $python) {
                Step 'Preparing private Python runtime for aqtinstall'
                $python = Install-PrivatePython $uv $find
            }
            if (-not (Test-Python $python)) { throw "Incompatible managed Python: $python" }
        }
        Step "Preparing isolated aqtinstall $aqtVersion environment"
        # Create at the final path because virtual environments are not relocatable.
        New-Item -ItemType Directory -Path $venv -ErrorAction Stop | Out-Null
        $created = $true
        Run $uv @('--no-config','--no-python-downloads','venv','--python',$python,$venv)
        Run $uv @('--no-config','--no-python-downloads','pip','install','--python',$exe,'--index-url','https://pypi.org/simple',"aqtinstall==$aqtVersion")
        Run $exe @('-I','-m','aqt','version')
        $script:aqtPython = $exe
        return $exe
    } finally {
        foreach ($name in @('UV_CACHE_DIR','UV_PYTHON_INSTALL_DIR','UV_PYTHON_INSTALL_REGISTRY','UV_PYTHON_NO_REGISTRY')) {
            [Environment]::SetEnvironmentVariable($name,$null,'Process')
        }
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name,$saved[$name],'Process') }
        if ($created -and -not $script:aqtPython -and [IO.Directory]::Exists($venv)) { [IO.Directory]::Delete($venv,$true) }
    }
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
    if ($Path -match '[^\x20-\x7E]' -or $Path -match '[#&%!;]') { throw "Use printable ASCII without shell metacharacters for Qt/MinGW (spaces are allowed): $Path" }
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
        if ($qtBin -match '[ ()]') {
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
    $editions = @('Portable','Standard' | Where-Object { $Selection -eq 'Both' -or $_ -eq $Selection })
    $hashes = [ordered]@{}
    New-Item -ItemType Directory -Path $DistDir -Force | Out-Null
    $stageRoot = New-StagingPath $DistDir '.staging-'
    New-Item -ItemType Directory -Path $stageRoot | Out-Null
    try {
        foreach ($item in $editions) {
            $destination = Join-Path $stageRoot $item
            New-Item -ItemType Directory -Path $destination | Out-Null
            $hashes[$item] = Build-Edition $item $destination
        }
        if ($null -ne $sourceStatus) {
            $statusAfter = Capture $git @('-C',$RepoDir,'status','--porcelain','--untracked-files=all')
            if ($statusAfter -cne $sourceStatus) { Write-Warning 'Git working-tree status changed during the build. Inspect git status; no changes have been discarded.' }
        }
        $outDir = Get-BuildOutputPath $DistDir
        [IO.Directory]::Move($stageRoot,$outDir)
        $stageRoot = ''
        Step 'Build completed'
        Write-Host "Output: $outDir" -ForegroundColor Green
        foreach ($item in $editions) {
            $published = Join-Path $outDir $item
            Write-Host "$item output: $published" -ForegroundColor Green
            Write-Host "SHA-256: $($hashes[$item])"
        }
    } finally {
        Clear-BuildTemporaryPath $stageRoot
    }
}

function Read-BuildTarget {
    $choice = Read-BuildSelection @('Portable','Standard','Both')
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
    $selectedTarget = Resolve-BuildTarget $PSBoundParameters ([Console]::IsInputRedirected)
    if (-not $selectedTarget) { $cancelled = $true; $exitCode = 0; return }
    Step 'SMPlayer - Build configuration'
    Write-Host "Source        : $RepoDir"
    Write-Host "Source mode   : $(if ($standalone) { 'Standalone' } else { 'Existing checkout' })"
    Write-Host "Toolchain     : $BaseDir (Qt / MinGW from Windows x64 workflow)"
    Write-Host "Output        : $DistDir"
    Write-Host "Target        : $selectedTarget"
    Write-Host "Themes        : $(if ($NoThemes) { 'Skipped' } else { 'Official icon themes and skins (Git cache in toolchain)' })"
    Write-Host "Jobs          : $($Jobs.ToString('N0'))"
    Write-Host "Update        : $UpdateSource"
    Write-Host "Install       : $(-not $NoInstall)"
    if (-not $NoInstall) { Write-Host 'Fallback      : WinGet if portable tools are unavailable (includes WinGet setup if needed).' }
    Write-Host "Legacy TLS    : $(if ($OpenSslDir) { $OpenSslDir } elseif ($IncludeLegacyOpenSsl) { 'Opt-in download' } else { 'Not bundled' })"
    Write-Host "MPV           : $(if ($MpvDir) { $MpvDir } else { 'Not bundled' })"
    if (-not (Confirm-Build)) { $cancelled = $true; $exitCode = 0; Write-Host 'Build cancelled.'; return }

    New-Item -ItemType Directory -Path $BaseDir -Force | Out-Null
    $cacheLock = Acquire-Lock (Join-Path $BaseDir '.bootstrapper.lock')
    $sourceLock = Get-SourceLock $RepoDir 'SMPlayer-Build-Bootstrapper'
    if ($standalone) {
        $git = Ensure-Git $BaseDir
        if (-not (Test-Path -LiteralPath $RepoDir)) {
            New-StandaloneCheckout $git $RepoDir $sourceUrl 'master' { param($g,$checkout) Assert-StandaloneSource $g $checkout }
        } else {
            Assert-StandaloneSource $git $RepoDir
            if ($UpdateSource) {
                Update-StandaloneCheckout $git $RepoDir 'master'
                Assert-StandaloneSource $git $RepoDir
            }
        }
    } else {
        $git = if (Test-Path -LiteralPath (Join-Path $RepoDir '.git')) { Ensure-Git $BaseDir } else { Find-Git }
    }
    if (-not (Test-Source $RepoDir)) { throw 'Source checkout validation failed.' }
    if (-not $NoThemes -and -not $git) { $git = Ensure-Git $BaseDir }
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
    $workDir = New-StagingPath $BaseDir '.work-'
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
                Run $python @('-I','-m','aqt','install-qt','-O',$stage,'windows','desktop',$qtVersion,$kit.Arch)
                $stagedQt = Join-Path $stage "$qtVersion/$($kit.QtFolder)"
                Assert-Files $stagedQt $qtRequired
                # The kit is relocated to the original script's descriptive cache directory.
                [IO.File]::WriteAllText((Join-Path $stagedQt 'bin\qt.conf'),"[Paths]`r`nPrefix=..`r`n",[Text.Encoding]::ASCII)
                [IO.Directory]::Move($stagedQt,$qtRoot)
            }
            if ($needMingw) {
                Step "Downloading MinGW $gccVersion x64"
                Run $python @('-I','-m','aqt','install-tool','-O',$stage,'windows','desktop','tools_mingw',$kit.Tool)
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
                    $tools = (Capture $python @('-I','-m','aqt','list-tool','windows','desktop')) -split '\s+'
                    $found = $false
                    foreach ($tool in @('tools_openssl_x64','tools_openssl')) {
                        if ($tool -notin $tools) { continue }
                        $variants = (Capture $python @('-I','-m','aqt','list-tool','windows','desktop',$tool)) -split '\s+'
                        $variant = 'qt.tools.openssl.win_x64'
                        if ($variant -notin $variants) { continue }
                        Run $python @('-I','-m','aqt','install-tool','-O',$sslStage,'windows','desktop',$tool,$variant)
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
    Write-BuildFailure $_
} finally {
    foreach ($temporary in @($workDir)) { Clear-BuildTemporaryPath $temporary }
    if ($null -ne $sourceLock) { $sourceLock.Dispose() }
    if ($null -ne $cacheLock) { $cacheLock.Dispose() }
    $env:Path = $originalPath
    foreach ($name in $qtEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name,$qtEnvironment[$name],'Process') }
    [Net.ServicePointManager]::SecurityProtocol = $originalTls
    Wait-BuildExit ($NoPause -or $cancelled)
}
exit $exitCode
