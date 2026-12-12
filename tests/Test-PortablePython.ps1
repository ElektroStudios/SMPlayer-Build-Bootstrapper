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
$BaseDir = Join-Path ([IO.Path]::GetTempPath()) ('Qt tools ' + [guid]::NewGuid().ToString('N'))
$script:aqtPython = ''
$script:ready = $false
$script:actions = @()
$previous = $env:UV_CACHE_DIR
$aqtVersion = '3.3.0'
function Find-Python { return '' }
function Find-Uv { return '' }
function Get-PortableTool($Root,$Name,$Repo) {
    if ($Name -ne 'uv' -or $Repo -ne 'astral-sh/uv') { throw 'Unexpected uv source' }
    return 'uv.exe'
}
function Test-Python($Exe) { return [IO.File]::Exists($Exe) }
function Capture($Exe,$Arguments) {
    if ($Arguments -contains 'find') {
        if (-not $script:ready) { throw 'Python missing' }
        return (Join-Path $BaseDir 'Python/python.exe')
    }
    if ($Arguments -contains '-c') { return $aqtVersion }
    throw 'Unexpected probe'
}
function uv.exe { Run 'uv.exe' $args; $script:LASTEXITCODE = 0 }
function Run($Exe,$Arguments) {
    if ($Exe -ne 'uv.exe') { return }
    if ($env:UV_PYTHON_INSTALL_REGISTRY -ne '0' -or $env:UV_PYTHON_INSTALL_DIR -ne (Join-Path $BaseDir 'Python')) { throw 'Global interpreter requested' }
    if ($Arguments -contains 'python') {
        if ($Arguments -notcontains '--no-bin' -or $Arguments -notcontains '--no-registry') { throw 'Global registration possible' }
        [void][IO.Directory]::CreateDirectory($env:UV_PYTHON_INSTALL_DIR)
        [IO.File]::WriteAllText((Join-Path $env:UV_PYTHON_INSTALL_DIR 'python.exe'),'fixture')
        $script:ready = $true
        $script:actions += 'python'
    } elseif ($Arguments -contains 'venv') {
        $bin = Join-Path $Arguments[-1] 'Scripts'
        [void][IO.Directory]::CreateDirectory($bin)
        [IO.File]::WriteAllText((Join-Path $bin 'python.exe'),'fixture')
        $script:actions += 'venv'
    } elseif ($Arguments -contains "aqtinstall==$aqtVersion") { $script:actions += 'aqt' }
}
try {
    $env:UV_CACHE_DIR = 'original'
    $NoInstall = $true
    Assert-Rejected { Ensure-Aqt } 'NoInstall'
    $NoInstall = $false
    $exe = Ensure-Aqt
    $script:aqtPython = ''
    if ((Ensure-Aqt) -ne $exe -or ($script:actions -join ',') -ne 'python,venv,aqt' -or $env:UV_CACHE_DIR -ne 'original') { throw 'Cache reuse or environment restoration failed' }
    Write-Host 'PASS: private Python, uv, aqt and process environment'
} finally {
    $env:UV_CACHE_DIR = $previous
    if ([IO.Directory]::Exists($BaseDir)) { [IO.Directory]::Delete($BaseDir,$true) }
}
