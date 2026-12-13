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
# Bind the actual public parameters without invoking the top-level build.
$bind = [scriptblock]::Create($ast.ParamBlock.Extent.Text + "`n" + 'Resolve-BuildTarget $PSBoundParameters $false')
function Read-Host {
    if (-not $script:answers.Count) { throw 'Unexpected prompt' }
    return $script:answers.Dequeue()
}
$script:answers = New-Object System.Collections.Queue
foreach ($key in @('1','2','3','0')) {
    foreach ($answer in @('', ' ', '4', '01', 'x', '', $key)) { $script:answers.Enqueue($answer) }
    $expected = @{'1'='Portable';'2'='Standard';'3'='Both';'0'=''}
    $selection = & $bind
    if ($selection -cne $expected[$key] -or $script:answers.Count -ne 0) { throw "Invalid menu handling for $key" }
}
foreach ($choice in @('Portable','Standard','Both')) {
    if ((& $bind -Target $choice.ToLowerInvariant() -AssumeYes) -cne $choice) { throw "Target mismatch for $choice" }
}
if ((& $bind -Portable:$false -AssumeYes) -cne 'Standard') { throw 'Legacy false' }
if ((& $bind -Portable:$true) -cne 'Portable') { throw 'Legacy true' }
Assert-Rejected { & $bind -AssumeYes -NoPause } 'explicit build target'
Assert-Rejected { & $bind -Target Both -Portable:$false } 'either -Target'
Assert-Rejected { Resolve-BuildTarget @{} $true } 'explicit build target'
Assert-Rejected { & $bind -Target Invalid } '.'
Write-Host 'PASS: empty and invalid input, explicit targets, exit, legacy flags and unattended checks'

Assert-BuildPath 'C:\Nueva carpeta\SMPlayer Build\src\smplayer'
Assert-BuildPath 'C:\Qt Kit\MinGW 8.1.0'
Assert-BuildPath 'C:\Qt(5)'
foreach ($invalid in @('C:\a&b',"C:\a`tb",('C:\x' + [char]0xE9))) {
    Assert-Rejected { Assert-BuildPath $invalid } 'printable ASCII'
}

# Exercise the production staging, deployment, manifest and publication code.
# Only the native tool execution is simulated.
function Run([string] $Exe, [string[]] $Arguments) {
    $label = Split-Path -Leaf (Get-Location).Path
    if ($Exe -eq 'rcc') {
        if ($Arguments[0] -ne '-binary' -or $Arguments[2] -ne '-o') { throw 'Incorrect rcc command' }
        [IO.File]::WriteAllText($Arguments[3],'resource')
    } elseif ($Exe -eq 'qmake') {
        if ($Arguments[2] -ne (Join-Path $RepoDir 'src\smplayer.pro') -or
            $Arguments -cnotcontains 'INCLUDEPATH+=$$quote($$OUT_PWD)') { throw 'Broken project or include path' }
        foreach ($tool in @('rcc','uic','moc')) {
            if ($Arguments -cnotcontains "QT_TOOL.${tool}.binary=${tool}.exe") { throw "Missing $tool override" }
        }
        $script:commands += $label
        if (($Arguments -contains 'DEFINES+=PORTABLE_APP') -ne ($label -eq 'Portable')) { throw 'Wrong qmake defines' }
    } elseif ($Exe -eq 'make') {
        if (($Arguments -join ' ') -cne '-j4 -o rcc.exe -o uic.exe -o moc.exe') { throw 'Incorrect Makefile tool handling' }
        if ($failSecond -and $label -eq 'Standard') { throw 'Simulated second build failure' }
        [IO.File]::WriteAllText((Join-Path (Get-Location).Path 'smplayer.exe'),$label)
    } else { throw "Unexpected tool $Exe" }
}
function Invoke-QtDeployment { return $true }
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('Nueva carpeta(2) smplayer-targets-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($fixture)
try {
    $RepoDir = Join-Path $fixture 'source'
    $qtRoot = Join-Path $fixture 'Qt'
    $qtBin = Join-Path $qtRoot 'bin'
    $mingwBin = Join-Path $fixture 'MinGW'
    $transTemp = Join-Path $fixture 'translations'
    $webExe = Join-Path $fixture 'simple_web_server.exe'
    $qmake = 'qmake'; $make = 'make'; $Jobs = 4
    $gccVersion = 'fixture'; $qtVersion = 'fixture'; $qtDeploymentPathsValid = $true
    $revision = '1'; $commit = 'fixture'; $sourceStatus = $null
    $MpvDir = ''; $OpenSslDir = ''
    foreach ($folder in @($RepoDir,$qtBin,$mingwBin,$transTemp,(Join-Path $qtRoot 'plugins/platforms'))) {
        [void][IO.Directory]::CreateDirectory($folder)
    }
    foreach ($name in @('Qt5Core','Qt5Gui','Qt5Network','Qt5Qml','Qt5Widgets','Qt5Xml')) {
        [IO.File]::WriteAllText((Join-Path $qtBin "$name.dll"),'qt')
    }
    foreach ($name in @('libgcc_s_seh-1','libstdc++-6','libwinpthread-1')) {
        [IO.File]::WriteAllText((Join-Path $mingwBin "$name.dll"),'mingw')
    }
    [IO.File]::WriteAllText((Join-Path $qtRoot 'plugins/platforms/qwindows.dll'),'plugin')
    [IO.File]::WriteAllText((Join-Path $transTemp 'sample.qm'),'translation')
    $kitLanguages = Join-Path $qtRoot 'translations'
    $overrides = Join-Path $RepoDir 'qt-translations'
    [void][IO.Directory]::CreateDirectory($kitLanguages)
    [void][IO.Directory]::CreateDirectory($overrides)
    foreach ($name in @('qt_ja','qt_zh_CN','qtbase_es','qtbase_pt_BR','qt_help_es','qtdeclarative_es','qtmultimedia_de','qt_tools','qtbase_other')) {
        [IO.File]::WriteAllText((Join-Path $kitLanguages "$name.qm"),'kit')
    }
    foreach ($name in @('qt_ja','qt_eu','qtbase_es','qt_help_fr','qtdeclarative_fr')) {
        [IO.File]::WriteAllText((Join-Path $overrides "$name.qm"),'source')
    }
    [IO.File]::WriteAllText($webExe,'server')
    $artworkStage = Join-Path $fixture 'artwork'
    $artwork = [ordered]@{'smplayer-themes'='icons-ref';'smplayer-skins'='skins-ref'}
    foreach ($name in $artwork.Keys) {
        $src = Join-Path $fixture $name
        $id = if ($name -eq 'smplayer-themes') { 'Dark' } else { 'Black' }
        $dir = Join-Path $src "themes/$id"
        [void][IO.Directory]::CreateDirectory($dir)
        [IO.File]::WriteAllText((Join-Path $src "themes/$id.qrc"),'source')
        [IO.File]::WriteAllText((Join-Path $src 'COPYING_GPL.txt'),'license')
        foreach ($file in @('README.txt','style.qss','main.css','unwanted.png')) {
            [IO.File]::WriteAllText((Join-Path $dir $file),'data')
        }
        Build-Artwork $src $name $artworkStage 'rcc'
    }
    foreach ($case in @('Portable','Standard','Both','Failure','Skip')) {
        if ($case -eq 'Skip') { $artwork.Clear() }
        $script:commands = @()
        $workDir = Join-Path $fixture "work-$case"
        $DistDir = Join-Path $fixture "output-$case"
        [void][IO.Directory]::CreateDirectory($workDir)
        [IO.File]::WriteAllText((Join-Path $workDir 'svn_revision.h'),'header')
        $failSecond = $case -eq 'Failure'
        if ($failSecond) {
            $prior = Join-Path $DistDir 'prior'
            [void][IO.Directory]::CreateDirectory($prior)
            Assert-Rejected { Publish-Editions Both } 'Simulated second build failure'
            if (@(Get-ChildItem -LiteralPath $DistDir -Force).Count -ne 1 -or -not (Test-Path -LiteralPath $prior)) { throw 'Failure leaked output or lost previous build' }
            continue
        }
        if ($case -eq 'Skip') { $case = 'Standard' }
        Publish-Editions $case
        $result = @(Get-ChildItem -LiteralPath $DistDir -Directory -Force)
        if ($result.Count -ne 1 -or $result[0].Name -like '.staging-*') { throw 'Unexpected published layout' }
        $wanted = if ($case -eq 'Both') { 'Portable,Standard' } else { $case }
        if (($script:commands -join ',') -cne $wanted) { throw 'Unexpected build order' }
        foreach ($label in $script:commands) {
            $folder = Join-Path $result[0].FullName $label
            if (Test-Path -LiteralPath (Join-Path $result[0].FullName 'smplayer.exe')) { throw 'Flat publication' }
            if (@(Get-ChildItem -LiteralPath $result[0].FullName -Force).Count -ne $script:commands.Count) { throw 'Unexpected edition' }
            $languages = Join-Path $folder 'translations'
            $actual = @(Get-ChildItem -LiteralPath $languages -File | ForEach-Object { $_.Name })
            $expected = @('sample.qm','qt_ja.qm','qt_eu.qm','qt_zh_CN.qm','qtbase_es.qm','qtbase_pt_BR.qm')
            if (Compare-Object $expected $actual) { throw "Unexpected catalogs for $label - $actual" }
            if ([IO.File]::ReadAllText((Join-Path $languages 'qt_ja.qm')) -ne 'source' -or
                [IO.File]::ReadAllText((Join-Path $languages 'qtbase_es.qm')) -ne 'kit') { throw 'Incorrect catalog precedence' }
            $exe = Join-Path $folder 'smplayer.exe'
            $manifest = Get-Content -LiteralPath (Join-Path $folder 'build-info.txt')
            if ($artwork.Count) {
                Assert-Files $folder @('themes/Dark/Dark.rcc','themes/Dark/style.qss','themes/Dark/README.txt','themes/Black/Black.rcc','themes/Black/main.css','licenses/smplayer-skins/COPYING_GPL.txt','licenses/smplayer-themes/COPYING_GPL.txt')
                if (@(Get-ChildItem (Join-Path $folder 'themes') -Recurse -File).Count -ne 5) { throw 'Unexpected artwork files' }
                if ($manifest -notcontains 'smplayer-skins: skins-ref' -or $manifest -notcontains 'smplayer-themes: icons-ref') { throw 'Missing artwork revisions' }
            } elseif (Test-Path -LiteralPath (Join-Path $folder 'themes')) { throw 'Unexpected theme deployment' }
            $hash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
            if ([IO.File]::ReadAllText($exe) -cne $label -or $manifest -cnotcontains "Edition: $label" -or $manifest -cnotcontains "smplayer.exe SHA-256: $hash") { throw 'Invalid distribution identity' }
            Assert-Files $folder @('translations/sample.qm','simple_web_server.exe','platforms/qwindows.dll')
        }
    }
    Write-Host 'PASS: isolated editions, shared assets, hashes and failed second build cleanup'
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force }
