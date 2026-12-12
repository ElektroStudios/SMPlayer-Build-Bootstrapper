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
$root = Join-Path ([IO.Path]::GetTempPath()) ('qt-' + [guid]::NewGuid().ToString('N'))
$path = Join-Path $root '.github/workflows/build-windows-64.yml'
try {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    $workflow = @'
  - uses: jurplel/install-qt-action@v3
    with:
      version: "5.15.9"
      arch: win64_mingw81
      #tools: ignored
      tools: 'tools_mingw,qt.tools.win64_mingw810'
'@
    [IO.File]::WriteAllText($path,$workflow)
    $kit = Read-WindowsKit $root
    if ($kit.Qt -ne '5.15.9' -or $kit.GCC -ne '8.1.0' -or $kit.CompilerFolder -ne 'mingw810_64' -or $kit.QtFolder -ne 'mingw81_64') { throw 'Wrong kit' }
    foreach ($bad in @($workflow.Replace('5.15.9','latest'),$workflow.Replace('mingw810','mingw730'),($workflow + "`n      version: 5.12.0"))) {
        [IO.File]::WriteAllText($path,$bad)
        Assert-Rejected { Read-WindowsKit $root } 'kit|input'
    }
    Write-Host 'PASS: workflow selectors, mismatched and ambiguous kits'
} finally { Remove-Item -LiteralPath $root -Recurse -Force }
