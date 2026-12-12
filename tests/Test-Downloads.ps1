#Requires -Version 5.1
# Load definitions only. No bootstrapper entry point, network, BITS service or installation.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$path = Join-Path (Split-Path -Parent $PSScriptRoot) 'src/smplayer_build_bootstrapper.ps1'
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path,[ref]$null,[ref]$errors)
if ($errors.Count) { throw ($errors | Out-String) }
foreach ($fn in $ast.EndBlock.Statements) {
    if ($fn -is [System.Management.Automation.Language.FunctionDefinitionAst]) { . ([scriptblock]::Create($fn.Extent.Text)) }
}
function Assert-Rejected([scriptblock]$Action,[string]$Pattern) {
    try { & $Action } catch { if ($_.Exception.Message -match $Pattern) { return }; throw }
    throw "Expected an error matching $Pattern"
}
$ProgressPreference = 'Continue'
$NoInstall = $true
function Refresh-Path {}
function Find-WorkingWinGet {
    if ($ProgressPreference -ne 'SilentlyContinue') { throw 'Unexpected WinGet progress preference' }
    return 'fixture.exe'
}
if ((Ensure-WinGet) -ne 'fixture.exe') { throw 'Existing WinGet was not reused' }
function Find-WorkingWinGet { return $null }
Assert-Rejected { Ensure-WinGet } 'disabled by -NoInstall'
if ($ProgressPreference -ne 'Continue') { throw 'Caller progress changed' }
Write-Host 'PASS: WinGet reuse, NoInstall and local progress'
